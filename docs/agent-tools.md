# AGENT 工具职责与分层

工具层分为三层，避免定义、权限与执行逻辑混在一个文件：

- **目录层** `apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart`：工具定义、职责规格与动作解析。
- **执行层** `apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_dispatch.dart`：按工具名执行领域逻辑，不处理权限与 UI 路由。
- **编排层** `apps/notemark_desktop/lib/features/assistant/assistant_tools.dart`：权限裁决、用户确认、UI 工具桥、MCP 转发、数据库生命周期与共享辅助方法。

## 职责原则

- Pi 内置工具负责文件和命令操作，包括 `read`、`write`、`edit`、`grep`、`find`、`ls`、`bash`、`powershell`。它们使用本轮解析出的工作目录。
- 宿主工具负责 Pi 无法覆盖的领域对象：SQLite 内容、待办、标签、链接、记忆、技能、附件元数据与子代理。
- 读写类工具必须先经过 `AssistantPermissionGate`；UI 修改还要求读取令牌。
- 子代理和团队成员自动继承主代理当前的执行模式、写入、数据域、记忆权限和可派工具，无需在任务中单独授权。运行中撤权即时生效，新增权限从下一轮开始生效。只有主代理能继续派发、等待或中断代理、向用户提问、建队、切换团队调度，以及使用 `terminal_*`、`remote_file`、`job_*`。团队成员可查看共同目标、登记任务、认领和提交自己的任务。共同目标由负责人更新。
- 工具描述要写明调用后果与终态：必带的快照令牌、分页上限、失败是否可重试、返回结构是 JSON 还是纯文本。模型看到「重试无效」就不会空转，看到「须带 snapshot_token」就不会先写后读。

## Pi 与宿主的边界

| 责任 | 实现 |
| --- | --- |
| 会话、历史、压缩、模型请求、流式重试和工具循环 | Pi 的 `AgentSession`、`SessionManager` 和 `ModelRuntime` |
| 文件与命令工具、模板和斜杠技能展开、普通 MCP 服务、BM25 检索与脚本 | Pi 内置工具、`DefaultResourceLoader` 和官方扩展 |
| 角色和权限、用户确认、业务数据、协作与目标调度 | Dart 宿主 |
| 会话接入、运行期限、工作区并发、能力提示和事件转发 | [Worker](../packages/notemark_pi_worker/src/runtime.mjs) 通过 Pi 公开接口装配 |

宿主指定 `<agentDir>/sessions/notemark/<SHA-256>.jsonl`，摘要取去除首尾空白后会话标识的 UTF-8 字节。Pi 通过 `SessionManager.open` 创建和恢复该文件。工作目录变化不改变会话路径。首次建档可接收当前会话的历史种子，后续上下文由 Pi 会话文件提供。手动压缩读取已有文件，一次性运行使用内存会话。

[会话适配层](../packages/notemark_pi_worker/src/pi_session.mjs) 通过 `registerTool` 装配工具，使用公开事件处理权限、上下文和模型请求。轮次上限串接 `Agent.finishTurn`，先执行 Pi 自身的回调，再决定是否结束工具循环。会话释放依次执行中止、扩展关闭通知和销毁。

升级时在 `packages/notemark_pi_worker` 运行 `npm run verify:pi`。该命令构建 Worker、运行 Node 测试，并用桌面端真实目录、Dart 网关与本地模拟模型服务检验打包产物。跨语言检查需要已解析依赖的 Flutter 工作区，覆盖中文检索首位命中、工具声明体积、技能点名、工具回调与跨轮收起。

### 调用结果与报文

宿主用顶层 `ok: false` 表示失败，网关据此设置 `isError`。参数错误、拒绝授权和项目认知查询失败附带 `code`、`error`、`retriable`。批量写入部分失败时，先核对 `items` 中各项结果。

Pi 报文的 `diagnostics` 以 `runId`、`sequence` 和 `requestId` 关联每次模型请求。记录包含请求长度、截断标志、工具声明总数和 SHA-256、至多 256 个工具名、结束原因以及至多 64 次直接工具调用的 ID、名称和状态。请求正文超过 65536 字符时保留首尾各 32768 字符。模型输出仅记录摘要，`responseBody` 为空。网关在取消或 worker 异常中断时可从请求开始事件补记摘要，此时可能没有正文和执行结果。

## 文件写入并发控制

多个 AGENT 会话可能同时用内置 `read`/`write`/`edit` 修改同一个工作区文件。worker 在 Pi 内置文件工具外统一套一层并发控制（`packages/notemark_pi_worker/src/concurrency.mjs`），一个 worker 进程内的所有会话共享同一份状态，默认启用，宿主可在 start 帧下发 `fileConcurrency: false` 关闭。

- **路径认领**。同一 worker 内，`write` 和 `edit` 从版本检查开始独占目标路径，底层写入和复核结束后释放。即使调用已超时，在途写入仍持有路径。普通非写入认领按租约过期。
- **乐观并发（CAS）**：`read` 成功后把读到的那一版内容哈希记为基线；`write`/`edit` 前比对磁盘现状，若已不是自己读过的那一版（被别的会话、应用内编辑器或人工改动）则拒绝写入并提示重新 `read`，避免静默覆盖。写入成功后刷新基线，同一会话的连续修改正常工作。
- **最近写入来源**由宿主按绝对路径在内存中保留一条记录。Pi `write`/`edit` 成功或本地编辑器保存成功后登记 SHA-256。模型在 `read` 结果里收到英文 `FileState`，在 CAS 冲突时收到 `FileConflict`。`self` 仅指本次运行，`agent` 附带其他运行的 `agent_id` 和 `run_id`，`human` 指本地编辑器保存。无记录、文件消失或指纹不符时为 `unknown`。来源不参与授权和冲突裁决，标记不写入文件、会话或诊断报文。
- **取消与超时**。通过 Pi 公开的工具工厂注入文件操作，落笔前再次检查版本，写完后比对目标字节的 SHA-256 和磁盘内容。已核实的写入即使被取消也更新本地基线。若尚未核实，需重新 `read` 后再修改。CodeMode 可以先报告 `cancelled`，此时原调用仍可能完成写入。
- **边界**。路径认领只约束同一 worker。内容检查与实际写盘之间仍有时间窗口，无法提供跨进程原子性。Windows 路径按大小写不敏感归一处理。

## 系统提示词分层

系统提示词按“职责归属”分段，不把工具参数说明塞进人格段：

- **人格与身份**：用户可覆盖的系统提示词保持原样；根、子代理、团队负责人与团队成员的身份段只描述本轮可见的通信工具。
- **项目规则**：工作区及上级的 `AGENTS.md`/`CLAUDE.md` 与 `.local.md` 覆盖层，用 `<system-reminder>` 包装；声明为项目规则且优先级在全局规则之后；以 `.git` 为项目边界。
- **工具行为规则**：文件读/写/编辑/查找/搜索、命令退出码与命令路由、后台任务、后台终端、终端人机边界；工作清单规则在 `worklist_write` 可用时独立下发。每条只在对应工具实际可见时注入；只读档不出现写文件与命令规则。宿主 `read/grep/find/ls` 不经过 shell；全局或项目规则要求命令包装器时，只有 `bash/powershell` 命令显式写出包装器，不能假设 hook 自动改写。
- **子代理与团队**：并行派发、等待策略、结果收集、文件冲突协调；团队负责人与普通成员使用不同规则，普通成员不引用 `wait_agent`、`team.mode`、`sub_agent` 等负责人工具。只有明确开启通知的任务才会在依赖满足后投递。
- **运行时事实**：平台、当天日期与时区、工作目录名；只给名称不给绝对路径。
- **记忆与 MCP**。宿主在每轮提示中提供记忆规范、可用模块、MCP 服务说明和连接失败信息。主会话、子代理与团队成员按项目登记的根目录共享内置 Codebase Memory 索引。没有项目目录时不会索引全局工作目录。Pi 继续连接用户启用的普通 MCP 服务。

人格段与项目规则只有 `AssistantService.loadSystemPrompt` 一个来源：它在每轮开始按本轮工作目录现读全局提示词与工作区规则，原文不改写。`assistant_prompt.dart` 的统一装配器再按实际工具集拼接内置规则，主轮、排队轮次、后台唤醒、子代理、团队成员与团队负责人共用同一顺序并去除完全重复段。

## 工具清单

Cubird 的 67 个内置函数由 `desktopToolSpecs` 定义。`action` 选择同组操作，执行时按具体动作检查权限。内置函数页保存个人开关，权限面板按当前配置显示可用数量和限制原因。Pi 自带工具、用户配置的 MCP 和内置项目查询工具单独管理。

项目认知工具使用 `codebase_` 前缀。用 `codebase_get_architecture` 了解结构，`codebase_search_graph` 查找符号，`codebase_trace_path` 跟踪调用，`codebase_detect_changes` 查看改动影响。宿主绑定项目、启动后台索引并核对索引目录。模型只能发起当前项目的查询。索引建立中或不可用时，可以直接核对源码。

主代理、子代理和团队成员共用项目索引。项目会话的子代理及恢复运行的团队使用登记的项目根加载规则、工作区技能和文件工具。每轮只提示当前开放的查询，未绑定项目时不挂载查询工具。

| 数据域 | 读取 | 写入 |
| --- | --- | --- |
| 笔记 | `read_notes`、`read_note` | `create_note`、`write_note`、`write_notes`、`edit_note`、`note_block`、`manage_note` |
| 知识库 | `read_library_items`、`read_library_item`、`list_tags`、`search_links` | `create_library_item`、`write_library_item`、`edit_library_item`、`library_block`、`manage_library_item`、`tag_update`、`link_update` |
| 待办任务 | `read_todos` | `todo_update` |
| 记忆库 | `read_memory_graph`、`search_memory_graph`、`list_memory_modules` | `remember_memory`、`write_memory_graph`、`initialize_memory_modules` |

- 笔记与文档的列表入口用 `list` / `search`；单项读取用 `body` / `editor` / `outline`。编辑器视图返回实时块、选区和 `snapshot_token`。
- `edit_note` 和 `edit_library_item` 用 `append` / `replace` / `patch` 局部修改；`replace` 默认只替换第一处，`all: true` 替换全部。块操作用 `insert` / `delete` / `move`，整篇替换用写入入口。
- 内容管理用 `rename` / `attach` / `trash`，知识库还支持 `move`。标签用 `create` / `assign` / `remove`，双链用 `create` / `delete`；`search_links` 可选 `backlinks`。以内容 id 操作时还要检查实际目标的数据域。
- 待办读取用 `list` / `get` / `notes` / `note`，写入用 `create` / `update` / `delete` / `restore`。`list` 返回 `id`、`title`、`completed`、`projectId`、`parentId`、`orderIndex`、`updatedMs`，用 `limit` / `offset` 分页并回 `hasMore`、`nextOffset`；`get` 额外带 `noteCount`、`fileCount`、`issueCount`、`activityCount`。
- `notes` 列出待办关联的笔记与文档（含 `todoNote` 附属笔记），`note` 用 `noteId` 读其中一条的正文。两者都归待办任务域：附属笔记始终可见，普通笔记与知识库条目各自按其数据域裁剪，被略去的条目计入 `omitted`。已移入回收站的关联笔记仍保留原类型并标记 `available: false`。只传该待办关联的 `noteId`，否则返回 `note_not_attached`。
- `create` 校验 `projectId` 存在且为待办项目，并按同级最大 `orderIndex + 1` 排在末尾。`update` 支持批量改 `completed`；改 `title`、`parentId`、`projectId` 一次只能一条，移动时校验项目存在、父项存在、同项目且不落在自身子树内；换项目时整棵子树跟随，原父项不在新项目时根节点回到顶层。`delete` 连同子任务与附属笔记一起进回收站，`restore` 一并带回；已删除的待办按 `missing_todo` 返回。

### 会话与调用历史

- `list_conversations` 的 `list` 和 `search` 返回同形分页对象。搜索在当前空间按标题做字面匹配，先过滤再按创建顺序倒序分页。默认每页 30 条，上限 100 条。读取 `items`，有下一页时将 `nextOffset` 传给 `offset`。新建或改名使用 `manage_conversation`。
- `search_conversation_history` 跨当前空间历史会话检索消息正文（`messages_fts` 词索引、`messages_fts_trigram` 中文与子串索引、`LIKE` 回退及隐式 `AND` 无结果时的 `OR` 放宽重试），按会话去重并过滤仅调用历史/工具检索且无正文的回声消息。默认排除当前会话（`excludeCurrent: true`）与内部代理会话（`--sub--` / `team:`，`includeInternal: false`），支持 `after` / `before`（ISO 日期/时间或 `24h` / `7d` / `2w`）、`sort`（`relevance` / `newest` / `oldest`）及 `detail`（默认 `adaptive` 仅展开首位，`full` 尽量展开全部）。未授权或已关闭的 `tool` 正文与参数不参与命中；所有摘要均先脱敏再定位切片与高亮（`>>>...<<<`），仅命中脱敏敏感值时不返回。
- `read_conversation_history` 按消息顺序分页，支持 `role`、`toolName`、`toolCallId`、`errorsOnly`。传 `aroundPosition` 时返回围绕该 `position` 的前后 `window`（1–20，默认 5）条上下文窗口，锚点缺失时吸附到最近消息并返回 `snappedFrom`；传 `query` 时在单会话内检索匹配消息（`aroundPosition` 优先于 `query`）。默认只返回工具调用关系和状态，参数及结果正文分别由 `includeToolArguments` 和 `includeToolResults` 请求，受权限和脱敏处理约束（且禁止回读 `read_conversation_history` 与 `search_conversation_history` 自身载荷）。
- 历史页的 `maxBytes` 按编码后 JSON 的 UTF-8 字节数计算，默认 16384，范围 1024 至 49152。若 `hasMore` 为真，保留筛选与详情选项，将 `nextOffset` 和 `nextContentOffset` 分别传回 `offset` 和 `contentOffset`。缺省的正文偏移为 0。

### 工具发现与分组

“工具按需检索”由 `toolSearchEnabled` 控制。关闭时，当前角色获准的宿主工具全部直接声明。开启后，35 个业务入口具备按需加载资格，具体数量由当前授权决定。数据工具沿用 `AssistantToolSpec.dataAccess.domain`，其余组由工具规格指定。

| 入口 | 首次请求与使用方式 |
| --- | --- |
| 笔记、知识库、待办任务、记忆库、附件、会话、全局指令、主题 | 按领域注册为 `deferred`，首次提供组名 |
| 技能、提问、工作清单、代理协作、运行控制和必要的 Pi 文件工具 | 按授权直接声明 |
| 单项发现 | `tool_search` 按完整注册名搜索只加载该工具。自然语言查询由 Pi 的 BM25 检索名称、命名空间、说明和参数，默认最多返回 8 项 |
| 批量激活 | 用 `load_tool_group` 指定一个确切组名，加载该组已授权但尚未激活的宿主工具 |

命中的工具从下一次模型请求开始提供参数定义。新用户轮收起已发现的宿主业务工具，同一轮的工具往返可继续使用。搜索和按组加载只改变声明范围。子代理与团队成员先按角色和白名单裁剪，再参与发现。

每个 MCP 服务独立设置**连接方式**和**工具调用方式**。STDIO 启动本地进程，HTTP 连接服务地址。工具调用方式决定模型如何找到和使用工具。

| 工具调用方式 | `exposure` | 模型如何使用 |
| --- | --- | --- |
| 直接调用 | `direct` | 服务连接后，模型直接从工具表中选择工具 |
| 检索后调用 | `deferred` | 模型先用 `tool_search` 搜索，再从下一次请求的工具表中调用匹配项 |
| 脚本调用 | `codemode` | 模型在脚本中用 `searchTools()` 查找工具，并在脚本中调用 |

服务需要的扩展会自动加载。单个服务选择“检索后调用”不影响宿主的“工具按需检索”开关。检索和脚本同时可用时，两者都能找到尚未列入工具表的 MCP 工具。MCP 资源和资源模板按资源接口访问。

应用自建服务可以在设置页更改调用方式。Pi 全局服务的调用方式由 `mcp.json` 指定，在应用内只读。服务级 `hidden` 显示为“已隐藏”，该服务不进入模型提示词和 Worker 连接清单。

### 权限与会话

主会话、子代理和团队先按配置裁剪工具，再按角色和本轮白名单收窄。下发与界面共用 `AssistantToolSpec`，执行时再次校验授权和确认结果。手动禁用的单项归入对应工具组，不因数据权限重新开启而自动恢复。

工作区只读档启用 Pi 的 `read`、`grep`、`find`、`ls`；编辑档增加 `write`、`edit`；全部权限再增加 `bash`、`powershell`。编辑档下启动或停止后台命令、打开或控制终端需要确认。远程许可关闭时本地终端仍可使用，SSH 参数、输出和会话列表受限。

运行中收回工具权限时，Worker 用同名 `hidden` 定义替换已撤销的入口，Pi 同步更新模型声明、检索候选和脚本可调用集合。参数收窄时重新注册对应定义，在宿主回调前按当前参数再次校验。后续请求使用更新后的提示词，已经发出的请求无法改写。新增授权从新轮次生效。工具签名变化时从会话文件恢复历史。

每轮首次请求前，Worker 比较工具与技能清单。配置未变的 MCP 服务重连时，上轮工具名仅用于比较，工具实际注册后才能使用。停用服务、隐藏工具或撤回授权时正常报告移除。启动连接失败或清单为空时，Worker 在启动结束后的首次比较中报告缺失的工具。

关闭记忆库读取同时关闭历史记忆、补充检索与模块路径注入。运行时记忆写入还要求记忆库写入授权。

### 目标与指令

目标、计划与系统指令的写入。目标用 `objective` 表达要达成的结果，`create_goal` 只允许一个进行中的目标；`get_goal` 读当前目标并给出 `goal_id` 与 `revision`，`update_goal` 用这对值做 CAS，动作取 `edit`/`pause`/`resume`/`complete`/`abandon`/`blocked`。阻塞时必须带 `blocked_reason`，解除阻塞后可恢复。完成与放弃为终态。

自动续轮等待会话、队列和子代理空闲，并按目标版本提交轮次计数。等待期间改动目标或提交时出现版本冲突，调度器释放当前驱动标记后重新读取目标，再复核激活状态与轮次上限。

`worklist_write` 一次提交完整工作清单并替换旧清单（最多 20 项、最多一个 `in_progress`），状态取 `pending`/`in_progress`/`completed`；有进行中目标时工作清单挂在该目标上。`worklist_read` 读取当前清单和三类状态计数。它们记录本轮执行步骤，不操作用户待办。

工具：`create_goal`, `get_goal`, `update_goal`, `worklist_read`, `worklist_write`, `write_instructions`

### 记忆与技能

`remember_memory` 保存用户明确表达且有长期价值的偏好、约定、决定和确认事实。涉及代码时可通过 `objectRefs` 关联当前项目内实际存在的文件，格式为 `code:lib/main.dart`。每条记忆最多关联 8 个文件。代码结构和调用关系由索引提供，无需复制进记忆。

`runtimeMemoryEnabled` 独立控制记忆写入，子代理继承父代理的开关。开启后即使文档权限为只读也可写入记忆，文档、笔记和待办权限保持原值。相同调用按 turnId 与调用 id 幂等，重试会保留人工归属和首次保存的 `objectRefs`。

`initialize_memory_modules` 一次提交当前项目的记忆侧导航模块树；`objectRefs` 只表示模块归类，不表示实现关系。`list_memory_modules` 只读返回当前项目模块路径、导航说明和归类对象。

内置 [codebase-memory](../apps/notemark_desktop/assets/skills/codebase-memory/SKILL.md) 随应用分发，在技能清单中可查看原文，始终启用且不可移除。同名用户技能无法覆盖内置项。技能只说明现有查询的使用方式，项目范围与工具权限仍由宿主决定。

宿主负责确定技能根、过滤禁用项并按名称去重。当前目录和仓库内上级目录的 `.agents/skills` 就近优先。Pi 负责解析授权文件与模板，模型按简要目录选择技能。启用 `skill` 时，当前用户正文和已送达的追加指令可用 `$技能名` 点名，正文在本轮请求内复用。长技能按 `next_offset` 续读。隐式选择策略、目录预算与 MCP 依赖见 [提示词位置索引](../prompt-audit.md)。

工具：`initialize_memory_modules`, `list_memory_modules`, `read_memory_graph`, `skill`, `remember_memory`, `search_memory_graph`, `write_memory_graph`

### 附件与文件

`list_attachments` 默认列出附件，`action: get` 按 id 读取。图片进入模型视觉输入，每批最多 8 张，可用 `image_offset` 翻页。`manage_note` 和 `manage_library_item` 的 `attach` 动作分别按笔记、知识库写入权限关联已有附件。

`manage_file` 在工作目录内移动、重命名或删除文件，动作取 `move` / `delete`。基础文件读写交给 Pi。

### 时间与网页

当前时间与网页正文抓取。

工具：`current_time`, `web_fetch`

### 界面状态

`read_theme` 读取当前主题和版本令牌。`write_theme` 的 `edit` 动作修改当前主题，`create` 动作创建并应用新主题；两者都需要本轮读取的 `expected_revision` 和用户确认。

### 团队协作

负责人用 `team.create_team` 建团，用 `team.manage_member` 添加、停用或恢复常驻成员。添加时可传 `role` 说明分工，用 `write_scopes` 标明工作区内的文件或目录。写入范围用于提示重叠，不提供路径锁或额外授权。成员状态为 `idle`、`busy`、`disabled`。停用会请求取消在途运行，停用期间不接收新消息。负责人不可停用。

`team.create_task` 记录标题、验收说明、`assigned_to`、`depends_on` 和写入范围。默认只登记。负责人为其他成员设置 `notify: true` 时，依赖全部通过验收后才投递。任务的 `notification` 为 `none`、`waiting` 或 `queued`，分别表示无需通知、等待条件、通知已入队。任务与收件箱消息在同一事务内保存。调度开启且通知入队时 `scheduled` 为真，实际开工和结果需查看成员运行与任务状态。

`team.update_task` 使用 `task_id` 和 `expected_revision`。遇到 `revision_conflict` 应重新读取 `team.snapshot` 并检查最新状态。成员用 `claim` 认领无主任务，用 `start` 开始或恢复工作，受阻时用 `block`，交付时用 `submit` 提交验收。负责人核实后用 `complete` 验收，或用 `reopen` 重开。还可用 `edit` 修改标题或描述、`release` 释放任务，负责人用 `reassign` 改派。任务状态依次涉及 `pending`、`claimed`、`in_progress`、`blocked`、`submitted` 和 `completed`。成员运行结束后任务仍按任务板操作流转。

`team.mode` 的 `pause` 暂停调度，`resume` 重查未读消息，`close` 关闭团队并保留任务各自的状态。`team.snapshot` 给出成员身份、分工、状态、最近运行、任务和目标，收件箱正文单独注入。成员已显式发送完成报告时，宿主不会重复发送自动完成报告。

工具包括 `team.create_team`、`team.manage_member`、`team.create_task`、`team.update_task`、`team.update_goal`、`team.mode` 和 `team.snapshot`。

### 后台终端

需要 stdin、TUI、REPL 或跨命令保留 shell 状态时使用持久终端。短的非交互命令直接执行，耗时命令用 `job_start` 启动并用 `job_output` 核对输出和退出码。

- `terminal_open` 可打开本机 `powershell`、`cmd`、`wsl` 或已保存的 SSH 主机。把返回的 `session_id` 作为后续调用的 `sessionId`。本机终端受工作区权限约束，SSH 还要求「远程」许可和主机开启「允许 AI 访问」。AI 新建的本机终端默认设置 `GIT_PAGER=cat`。用户手工创建的终端保留原设置。子代理不可使用这组工具。
- `terminal_read` 用 `list` 列出本工作空间和本对话关联的终端。开启「远程」后，`saved_hosts` 同时列出允许 AI 访问的 SSH 主机 ID、名称、地址和端口。没有运行中终端时也可查询。`terminal_open` 的 `host` 可填此处的 ID。用 `screen` 读屏。`count` 默认 40 行，范围 1–200，`offset` 从最新行起算。保持相同的 `count` 并把上次的 `screen_cursor` 传给 `since`，可按 `screen_mode` 区分新增行（`append`）、无变化（`unchanged`）和完整窗口（`full`）。翻页不覆盖尾屏游标。重绘导致前后内容无法对齐、尺寸变化、备用屏幕或游标失效时返回完整窗口。
- `terminal_send` 默认追加回车，`submit: false` 仅写入指定文本。完整发送后约 500 毫秒回读，不接受 `timeout`。`input_sent: true` 表示后端接收了全部输入字节，管道模式只确认输入已进入写入队列。如果 `input_sent: false` 且 `input_partial: true`，请先检查屏幕和输入行，避免重复发送。`command_status: unknown` 表示单条命令的结果仍待确认。`status`、`exit_code` 描述终端进程。屏幕静默不能证明命令已完成，遇到分页器或交互程序时先确认已返回 shell。
- 读屏时可查看 `can_send`、`columns`、`rows` 和 `alternate_screen`。SSH 额外返回 `reconnect_state` 和 `reconnect_attempt`，重连期间不可输入。

| 终端状态 | 用户操作 | 原对话权限 | 结束通知 |
| --- | --- | --- | --- |
| AI 控制 | 查看、选中、复制，点击「接管」取得输入权 | 可读写，`terminal_close` 结束进程 | 自然退出、用户关闭或空闲回收可携带屏幕尾部唤醒原对话。AI 主动关闭和启动失败除外 |
| 用户控制 · AI 可查看 | 输入、关闭进程或「断开 AI 关联」 | 仅可读屏，`terminal_close` 只断开关联 | 不发送屏幕或唤醒原对话 |
| 用户独立控制 | 进程与屏幕由用户管理 | 不可列出、读取、输入或关闭 | 不通知原对话 |

只读查看时，终端保持原有行列数，窗口较窄时可横向滚动。接管后终端适应当前窗口，保留已发出的输入和正在运行的程序。助手侧栏在接管后只提供「断开 AI 关联」。接管和断开会提示正在运行的模型暂停相关操作，等待中的打开或发送回执不再附带屏幕。停止生成会保留终端，并暂停终端退出唤醒，直到用户再次发送或恢复队列。

工具：`terminal_close`, `terminal_open`, `terminal_read`, `terminal_send`

### 远程文件

终端的 SSH 主机自动显示在远程文件的已保存连接中。SSH 工具栏的「远程文件」打开对应主机，重复打开相同连接时保留当前目录。派生连接由 SSH 连接管理维护，沿用同一口令、指定私钥和主机信任记录。独立保存的 SFTP、FTP、SMB 连接各自管理。

`remote_file` 使用 `terminal_read` 的 `list` 结果中的主机 ID 作为 `hostId`，只接受已允许 AI 访问的 SSH 主机。后台 SFTP 使用单独的客户端，首次使用前由用户在终端或远程文件中核验指纹。后台认证需要已保存的密码或显式指定的可用私钥。

- `list` 按 `remotePath` 列出目录，默认家目录。用 `count` 和 `offset` 分页，每页默认 100 项，最多 200 项。存在下一页时返回 `next_offset`。
- `upload` 和 `download` 均要求工作区写入权限，默认档和编辑档需逐次确认。`remotePath` 包含文件名，`localPath` 是当前工作目录中的相对路径。目标文件必须不存在。下载可传 `sha256` 校验，失败会清理未完成的本地文件。

### 后台任务

`job_start` 把一条命令作为独立子进程运行，立即返回 `job_id`。`job_output` 用 `list` 列出本会话的任务，用 `output` 读取上次之后的新输出（`from` 可显式指定偏移）；`wait=true` 或给出 `timeout_ms` 时等待任务结算（默认 30 秒、上限 10 分钟）。`job_kill` 结束进程。任务结算时宿主通知发起会话。只能读取自己启动的任务。适合构建、测试等耗时非交互命令；需要交互的程序使用 `terminal_*`。

`cwd` 的相对路径按当前会话工作目录解析，省略时也用该目录。进程根本起不来（可执行程序缺失、起始目录无效等）时不登记任务：`job_start` 直接返回 `ok:false` 与原因，不投递后台通知，模型在本轮工具结果里当场处理。

工具：`job_kill`, `job_output`, `job_start`

### Agent 控制

子代理树、结果卡片与向用户提问。

主会话固定叫 `lead`。`list_agents` 返回当前会话的代理、各自的 `last_run` 和并发计数 `running`、`limit`、`remaining`。常驻成员每次唤醒都有新的 `run_id`。运行状态包括 `queued`、`running`、`cancelling`、`succeeded`、`failed`、`cancelled`、`interrupted`。重启恢复时，未结算的运行标记为 `interrupted`。

`send_message` 按当前会话中的名称或标识投递。团队消息经持久收件箱投递，`all` 发给其他可用团队成员。临时代理只在运行期间接收补充消息。向 `lead` 发送 `kind: completion` 时可附 `attachments` 和 `remaining_issues`。消息不结束运行。只有主代理可用 `interrupt_agent` 按 `run_id` 请求停止，旧轮次无法中止新轮次。

`wait_agent` 的 `run_ids` 省略时锁定当前活跃运行，`mode` 选 `any` 或 `all`。`until` 默认 `report`，在汇报或结束时返回，`progress` 等状态变化，`finished` 只等终态。返回 `reason`、`timed_out` 和 `runs`。等待默认 60 秒，最长 300 秒，超时不取消运行。`include_text` 开启时返回简短摘要。

子代理结束时，宿主以「【子代理结束】<名称>：<状态>」的代理消息把结局与结尾正文送给父会话（状态为 `已完成`、`已停止`、`失败` 或 `提前收尾（<原因>）`）：父会话仍在运行时随下一次模型请求注入；父会话空闲时作为新一轮的输入自动唤醒，派发方结束本轮后无需挂起轮询，完成时会被唤醒接着处理。

提前收尾不是失败：worker 用 `{stop, stopReason}` 事件上报轮次上限与重复调用保护，宿主把它映射成 `AssistantSubAgentResult.stopReason`（`error` 为空），正文照常作为报告交付。重复调用保护首次越界只拒绝该次调用并把原因回给模型，让模型有机会写出结论；同一签名继续越界 2 次才整轮截断。这类代理消息以 `system` 角色留痕：会话里可见、导出可见，但历史种子与上下文重建不把它当作用户输入，用户也无法在待发送区取消它。

主代理用 `sub_agent` 的 `tasks` 数组派发独立临时任务。每轮最多六个新任务，每项包含 `task` 和可选的 `name`、`context_from`、`context_mode`、`attachments`、`write_scopes`。名称以小写字母开头，只用小写字母、数字与连字符，最长 32 位，保留 `lead`、`all`、`none`。派发前整批检查名称、附件、上下文、轮次和并发额度。同轮同任务、上下文、权限、附件与范围可复用在途运行。返回的 `runs` 按输入顺序列出代理和运行标识、名称、状态与 `reused`，写入范围重叠时附 `scope_conflicts`。

`context_from` 默认为 `lead`，按 `user_history` 继承清理后的用户消息。`none` 仅接收新任务。指定当前会话已结束的运行标识、代理标识或名称时默认使用 `handoff`，交接运行摘要、证据和有界正文。`task_only` 只传任务。代理交接不会增加权限。附件使用当前空间的文件 ID，缺失或已删除时拒绝整批派发。

`agent_result` 按 `run_id` 读取已结束运行。正文每页默认 2048，最多 8192 个字符串单元，分页会避开代理对中间位置，续读将 `next_offset` 传回 `offset`。宿主从成功的文件工具回执提取 `changed_files`，只为可识别且有明确退出码的验证命令生成 `verification`。两者都可能不完整，需另行核对工作区。交付正文、遗留问题和附件由代理报告。

工具包括 `ask_user_question`、`show_result_card`、`sub_agent`、`agent_result`、`send_message`、`interrupt_agent`、`list_agents` 和 `wait_agent`。
