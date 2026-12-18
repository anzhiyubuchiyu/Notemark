# AGENT 工具职责与分层

工具层分为三层，避免定义、权限与执行逻辑混在一个文件：

- **目录层** `lib/features/assistant/tools/assistant_tool_catalog.dart`：工具定义、职责规格与动作解析。
- **执行层** `lib/features/assistant/tools/assistant_tool_dispatch.dart`：按工具名执行领域逻辑，不处理权限与 UI 路由。
- **编排层** `lib/features/assistant/assistant_tools.dart`：权限裁决、用户确认、UI 工具桥、MCP 转发、数据库生命周期与共享辅助方法。

## 职责原则

- Pi 内置工具负责文件和命令操作，包括 `read`、`write`、`edit`、`grep`、`find`、`ls`、`bash`、`powershell`。它们使用本轮解析出的工作目录。
- 宿主工具负责 Pi 无法覆盖的领域对象：SQLite 内容、待办、标签、链接、记忆、技能、附件元数据与子代理。
- 读写类工具必须先经过 `AssistantPermissionGate`；UI 修改还要求读取令牌。
- 子代理和团队成员自动继承主代理当前的执行模式、写入、数据域、记忆权限和可派工具，无需在任务中单独授权。运行中撤权即时生效，新增权限从下一轮开始生效。只有主代理能继续派发、等待或中断代理、向用户提问、建队、切换团队调度，以及使用 `terminal_*`、`job_*`。团队成员还可使用已开放的共享任务板和目标工具。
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

升级时在 `packages/notemark_pi_worker` 运行 `rtk npm run verify:pi`。该命令构建 Worker、运行 Node 测试，并用桌面端真实目录、Dart 网关与本地模拟模型服务检验打包产物。跨语言检查需要已解析依赖的 Flutter 工作区，覆盖中文检索首位命中、工具声明体积、技能点名、工具回调与跨轮收起。

## 文件写入并发控制

多个 AGENT 会话可能同时用内置 `read`/`write`/`edit` 修改同一个工作区文件。worker 在 Pi 内置文件工具外统一套一层并发控制（`packages/notemark_pi_worker/src/concurrency.mjs`），一个 worker 进程内的所有会话共享同一份状态，默认启用，宿主可在 start 帧下发 `fileConcurrency: false` 关闭。

- **认领（advisory 锁）**：`write`/`edit` 前先认领目标路径。路径被另一个存活会话占用时拒绝写入并回告模型改做其它文件，而不是挂起等锁。认领带租约（默认 120 秒），过期自动失效，不会因会话崩溃或忘记释放而永久占用；只有持有者本人能释放。
- **乐观并发（CAS）**：`read` 成功后把读到的那一版内容哈希记为基线；`write`/`edit` 前比对磁盘现状，若已不是自己读过的那一版（被别的会话、应用内编辑器或人工改动）则拒绝写入并提示重新 `read`，避免静默覆盖。写入成功后刷新基线，同一会话的连续修改正常工作。
- **最近写入来源**由宿主按绝对路径在内存中保留一条记录。Pi `write`/`edit` 成功或本地编辑器保存成功后登记 SHA-256。模型在 `read` 结果里收到英文 `FileState`，在 CAS 冲突时收到 `FileConflict`。`self` 仅指本次运行，`agent` 附带其他运行的 `agent_id` 和 `run_id`，`human` 指本地编辑器保存。无记录、文件消失或指纹不符时为 `unknown`。来源不参与授权和冲突裁决，标记不写入文件、会话或诊断报文。
- **边界**：认领只约束检查本层的会话写者；非协作写者（应用内编辑器、人工、其它进程）只能由 CAS 的内容哈希在落笔时兜住。CAS 校验与内置工具实际写盘之间是极短窗口，单 worker 进程内可忽略。Windows 路径按大小写不敏感归一处理。

## 系统提示词分层

系统提示词按“职责归属”分段，不把工具参数说明塞进人格段：

- **人格与身份**：用户可覆盖的系统提示词保持原样；根、子代理、团队负责人与团队成员的身份段只描述本轮可见的通信工具。
- **项目规则**：工作区及上级的 `AGENTS.md`/`CLAUDE.md` 与 `.local.md` 覆盖层，用 `<system-reminder>` 包装；声明为项目规则且优先级在全局规则之后；以 `.git` 为项目边界。
- **工具行为规则**：文件读/写/编辑/查找/搜索、命令退出码与命令路由、后台任务、后台终端、终端人机边界；工作清单规则在 `worklist_write` 可用时独立下发。每条只在对应工具实际可见时注入；只读档不出现写文件与命令规则。宿主 `read/grep/find/ls` 不经过 shell；全局或项目规则要求 RTK 等包装器时，只有 `bash/powershell` 命令显式写出包装器，不能假设 hook 自动改写。
- **子代理与团队**：并行派发、等待策略、结果收集、文件冲突协调；团队负责人与普通成员使用不同规则，普通成员不引用 `wait_agent`、`team.mode`、`sub_agent` 等负责人工具。任务就绪不会自动唤醒成员。
- **运行时事实**：平台、当天日期与时区、工作目录名；只给名称不给绝对路径。
- **记忆与 MCP**。宿主在每轮提示中提供记忆规范、可用模块、MCP 服务说明和连接失败信息。主会话、子代理与团队成员按项目登记的根目录共享内置 Codebase Memory 索引。没有项目目录时不会索引全局工作目录。Pi 继续连接用户启用的普通 MCP 服务。

人格段与项目规则只有 `AssistantService.loadSystemPrompt` 一个来源：它在每轮开始按本轮工作目录现读全局提示词与工作区规则，原文不改写。`assistant_prompt.dart` 的统一装配器再按实际工具集拼接内置规则，主轮、排队轮次、后台唤醒、子代理、团队成员与团队负责人共用同一顺序并去除完全重复段。

## 工具清单

NoteMark 的 63 个内置函数由 `desktopToolSpecs` 定义。每个入口只属于一种授权，`action` 选择同组操作。内置函数页保存个人开关，权限面板按当前配置显示可用数量和限制原因。Pi 自带工具、用户配置的 MCP 和内置项目查询工具单独管理。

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
- `notes` 列出待办关联的笔记与文档（含 `todoNote` 附属笔记），`note` 用 `noteId` 读其中一条的正文。两者都归待办任务域：附属笔记始终可见，普通笔记与知识库条目各自按其数据域裁剪，被略去的条目计入 `omitted`。只传该待办关联的 `noteId`，否则返回 `note_not_attached`。
- `update` 支持批量改 `completed`；改 `title`、`parentId`、`projectId` 一次只能一条，移动时校验父项存在、同项目且不落在自身子树内。`delete` 连同子任务与附属笔记一起进回收站，`restore` 一并带回；已删除的待办按 `missing_todo` 返回。会话用 `list_conversations` 浏览或按标题检索，`read_conversation_history` 查看历史，`manage_conversation` 新建或改名。

### 工具发现与分组

“工具按需检索”由 `toolSearchEnabled` 控制。关闭时，当前角色获准的宿主工具全部直接声明。开启后，34 个业务入口具备按需加载资格，具体数量由当前授权决定。数据工具沿用 `AssistantToolSpec.dataAccess.domain`，其余组由工具规格指定。

| 入口 | 首次请求与使用方式 |
| --- | --- |
| 笔记、知识库、待办任务、记忆库、附件、会话、全局指令、主题 | 按领域注册为 `deferred`，首次提供组名 |
| 技能、提问、工作清单、代理协作、运行控制和必要的 Pi 文件工具 | 按授权直接声明 |
| 单项发现 | 用 Pi 的 `tool_search` 搜索动作、对象或工具名，BM25 检索名称、命名空间、说明和参数，默认最多返回 8 项 |
| 批量激活 | 用 `load_tool_group` 指定一个确切组名，加载该组已授权但尚未激活的宿主工具 |

命中的工具从下一次模型请求开始提供参数定义。新用户轮收起已发现的宿主业务工具，同一轮的工具往返可继续使用。搜索和按组加载只改变声明范围。子代理与团队成员先按角色和白名单裁剪，再参与发现。

普通 MCP 服务独立配置。直连服务按注册名调用，`deferred` 服务使用同一个 Pi 检索入口，`codemode` 服务可在脚本中用 `searchTools()` 发现。单个服务启用按需检索不会切换宿主业务工具的声明策略。MCP 资源和资源模板按资源接口访问。

### 权限与会话

主会话、子代理和团队先按配置裁剪工具，再按角色和本轮白名单收窄。下发与界面共用 `AssistantToolSpec`，执行时再次校验授权和确认结果。手动禁用的单项归入对应工具组，不因数据权限重新开启而自动恢复。

工作区只读档启用 Pi 的 `read`、`grep`、`find`、`ls`；编辑档增加 `write`、`edit`；全部权限再增加 `bash`、`powershell`。编辑档下启动或停止后台命令、打开或控制终端需要确认。远程许可关闭时本地终端仍可使用，SSH 参数、输出和会话列表受限。

运行中收回工具权限时，Worker 用同名 `hidden` 定义替换已撤销的入口，Pi 同步更新模型声明、检索候选和脚本可调用集合。参数收窄时重新注册对应定义，在宿主回调前按当前参数再次校验。后续请求使用更新后的提示词，已经发出的请求无法改写。新增授权从新轮次生效。工具签名变化时从会话文件恢复历史。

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

宿主负责确定技能根、过滤禁用项并按名称去重。当前目录和仓库内上级目录的 `.agents/skills` 就近优先。Pi 负责解析授权文件与模板，模型按简要目录选择技能。启用 `skill` 时，当前用户正文和已送达的追加指令可用 `$技能名` 点名，正文在本轮请求内复用。长技能按 `next_offset` 续读。隐式选择策略、目录预算与 MCP 依赖见 [提示词审计](../prompt-audit.md)。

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

团队创建、成员与任务调度、消息投递，以及目标与暂停/恢复控制。团队成员是特殊子代理（共享目标、运行中可继续收消息）。

任务流转集中在 `team.update_task`：`action` 取 `claim`（认领无主任务给自己并进入 `inProgress`）、`start`（自己的任务进入 `inProgress`）、`complete`、`reopen`（完成的退回 `pending`）、`release`（清空 owner，仅负责人）、`edit`（改标题/描述）、`reassign`（改派 owner，仅负责人）。每次都要带 `team.snapshot` 给出的 `expected_revision` 做 CAS；进入 `inProgress` 或 `completed` 要求依赖已全部完成且无循环依赖。

创建任务时可用 `write_scopes` 声明预期改写的文件或目录前缀（相对工作区根）。它只是协作提示：写范围重叠会被提示，但不阻止执行，也不构成锁。

调度开关集中在 `team.mode`：`pause` 保留消息但不唤醒成员，`resume` 恢复调度并重新触发未读，`close` 结束团队（之后同一会话可重新建团）。

`team.snapshot` 面向模型只给流转必需的信息：团队标识、成员（id/name/role/status）、任务与共享目标；收件箱不进快照，消息由 `send_message` 与运行注入承担。界面侧仍读完整快照。

团队成员不单独建：用 `sub_agent` 的 `persistent=true`（仅 `action=run`）把该子代理注册为常驻成员，再从派发方投一条任务消息给这个成员；成员是子代理，靠消息被唤醒，派发本身不直接启动运行，因此名册状态、团队工具授权与完成上报都只有一条路径。缺团队上下文或用于 `delegate` 时明确报错，不静默降级。

成员正常结束且有正文时向负责人发送完成报告。提前收尾时使用普通消息告知停止原因并附已有输出，没有正文也会通知。成员本次已显式发送完成报告时，宿主不再自动重复上报。任务板状态由任务操作更新。

工具：`team.create_task`, `team.create_team`, `team.mode`, `team.snapshot`, `team.update_goal`, `team.update_task`

### 后台终端

需要 stdin、TUI、REPL 或跨命令保留 shell 状态时使用持久终端。短的非交互命令直接执行，耗时命令用 `job_start` 启动并用 `job_output` 核对输出和退出码。

- `terminal_open` 可打开本机 `powershell`、`cmd`、`wsl` 或已保存的 SSH 主机。把返回的 `session_id` 作为后续调用的 `sessionId`。本机终端受工作区权限约束，SSH 还要求「远程」许可和主机开启「允许 AI 访问」。AI 新建的本机终端默认设置 `GIT_PAGER=cat`。用户手工创建的终端保留原设置。子代理不可使用这组工具。
- `terminal_read` 用 `list` 列出本对话关联的终端，用 `screen` 读屏。`count` 默认 40 行，范围 1–200，`offset` 从最新行起算。保持相同的 `count` 并把上次的 `screen_cursor` 传给 `since`，可按 `screen_mode` 区分新增行（`append`）、无变化（`unchanged`）和完整窗口（`full`）。翻页不覆盖尾屏游标。重绘导致前后内容无法对齐、尺寸变化、备用屏幕或游标失效时返回完整窗口。
- `terminal_send` 默认追加回车，`submit: false` 仅写入指定文本。完整发送后约 500 毫秒回读，不接受 `timeout`。`input_sent: true` 表示后端接收了全部输入字节，管道模式只确认输入已进入写入队列。如果 `input_sent: false` 且 `input_partial: true`，请先检查屏幕和输入行，避免重复发送。`command_status: unknown` 表示单条命令的结果仍待确认。`status`、`exit_code` 描述终端进程。屏幕静默不能证明命令已完成，遇到分页器或交互程序时先确认已返回 shell。
- 读屏时可查看 `can_send`、`columns`、`rows` 和 `alternate_screen`。SSH 额外返回 `reconnect_state` 和 `reconnect_attempt`，重连期间不可输入。

| 终端状态 | 用户操作 | 原对话权限 | 结束通知 |
| --- | --- | --- | --- |
| AI 控制 | 查看、选中、复制，点击「接管」取得输入权 | 可读写，`terminal_close` 结束进程 | 自然退出、用户关闭或空闲回收可携带屏幕尾部唤醒原对话。AI 主动关闭和启动失败除外 |
| 用户控制 · AI 可查看 | 输入、关闭进程或「断开 AI 关联」 | 仅可读屏，`terminal_close` 只断开关联 | 不发送屏幕或唤醒原对话 |
| 用户独立控制 | 进程与屏幕由用户管理 | 不可列出、读取、输入或关闭 | 不通知原对话 |

只读查看时，终端保持原有行列数，窗口较窄时可横向滚动。接管后终端适应当前窗口，保留已发出的输入和正在运行的程序。助手侧栏在接管后只提供「断开 AI 关联」。接管和断开会提示正在运行的模型暂停相关操作，等待中的打开或发送回执不再附带屏幕。停止生成会保留终端，并暂停终端退出唤醒，直到用户再次发送或恢复队列。

工具：`terminal_close`, `terminal_open`, `terminal_read`, `terminal_send`

### 后台任务

`job_start` 把一条命令作为独立子进程运行，立即返回 `job_id`。`job_output` 用 `list` 列出本会话的任务，用 `output` 读取上次之后的新输出（`from` 可显式指定偏移）；`wait=true` 或给出 `timeout_ms` 时等待任务结算（默认 30 秒、上限 10 分钟）。`job_kill` 结束进程。任务结算时宿主通知发起会话。只能读取自己启动的任务。适合构建、测试等耗时非交互命令；需要交互的程序使用 `terminal_*`。

`cwd` 的相对路径按当前会话工作目录解析，省略时也用该目录。进程根本起不来（可执行程序缺失、起始目录无效等）时不登记任务：`job_start` 直接返回 `ok:false` 与原因，不投递后台通知，模型在本轮工具结果里当场处理。

工具：`job_kill`, `job_output`, `job_start`

### Agent 控制

子代理树、结果卡片与向用户提问。

子代理树的主会话是根，面向模型固定叫 `lead`；每个子代理有一个在兄弟之间唯一的名称（`sub_agent` 的 `name` 参数，省略时依次取 `agent-1`、`agent-2`），完整名是从根起的路径，例如 `reviewer/checker`。名称只在小写字母、数字与连字符内，且不能占用 `lead`。

`list_agents` 返回整棵树的快照：首行是共享容量 `running`/`limit`（上限 8），随后是 `lead` 与全部可达后代，每行 `<名称> [running|inactive] — 描述`。`running` 表示正在执行，`inactive` 表示当前没有轮次在跑，都不代表任务完成或失败。

`send_message` 在树内任意成员之间投递消息：工作中的目标在下一次步骤收到；目标是常驻团队成员时落进团队收件箱并重新唤醒它，目标是一次性子代理时按「已结束就拒绝」处理；`agent` 传 `all` 表示扇出给团队其余成员，结果回报实际收件人数。`attachments` 只送图片，`kind` 标记消息类型（`text`/`taskAssignment`/`completion`/`goalUpdate`，省略按 `text`）。目标是根时按「代理消息」投递——根正在生成就随下一次模型请求一次性注入（正文带「【代理消息 · 来自 <名称>】… 不是用户本人指令」前缀），根空闲时只在会话里留一条 `system` 留痕，不主动开新一轮，也不进用户的引导/排队队列。同一来源在 90 秒内重复送来的同一段内容只投递一次，已被追加消息唤醒的子代理不必把上一轮结论原样重报。`interrupt_agent` 只有根可用，只停目标当前轮并立即返回；常驻团队成员之后仍可通过 `send_message` 继续，一次性子代理被停后不会再跑，需要重新派发。子代理自身不可再派发子代理（委派深度上限 1）。

`wait_agent` 等待子代理或团队成员结算，等待期间不占用模型轮次：`until=settled`（默认）等到目标结束或它给根发来消息，`until=progress` 在任何状态变化时即返回；到期未满足条件时返回当前快照并标记 `timed_out=true`，可以再次等待。`agent_id` 可传 `list_agents` 输出的名称（含从根起的路径）或运行标识，与 `send_message` 同一口径；名字不在树上时直接报 `unknown_agent`，不会空等到超时。需要等待时优先用它，不要反复轮询 `list_agents`。

子代理结束时，宿主以一条「后台子代理 <名称> 已完成」的代理消息把结局与结尾正文送给父会话（被停止、失败各有对应文案；因轮次上限或重复调用保护提前收尾时写「已提前收尾（原因），结论仍有效」）：父会话仍在运行时随下一次模型请求注入；父会话空闲时作为新一轮的输入自动唤醒，派发方结束本轮后无需挂起轮询，完成时会被唤醒接着处理。

提前收尾不是失败：worker 用 `{stop, stopReason}` 事件上报轮次上限与重复调用保护，宿主把它映射成 `AssistantSubAgentResult.stopReason`（`error` 为空），正文照常作为报告交付。重复调用保护首次越界只拒绝该次调用并把原因回给模型，让模型有机会写出结论；同一签名继续越界 2 次才整轮截断。这类代理消息以 `system` 角色留痕：会话里可见、导出可见，但历史种子与上下文重建不把它当作用户输入，用户也无法在待发送区取消它。

`sub_agent` 只负责启动：`action=run` 起一个任务、`action=delegate` 一次起多个独立任务，返回子代理名称后立即结束。读树用 `list_agents`、等结果用 `wait_agent`、停止用 `interrupt_agent`、续聊用 `send_message`；子代理的结论由完成通知带回，不需要额外的轮询动作。

上下文来源由 `fork_from` 决定：省略时沿用默认（继承父会话的 user 消息）、`none` 从空上下文开始、其余值按 `list_agents` 的 agent 名取该代理的已完成轮次。名不存在时直接回报错误，不静默退化成空上下文。

跨代理的图片交接只走附件 id：`sub_agent` 的 `task` / `tasks[]` 与 `send_message` 都接受 `attachments`（`file_objects` id 数组），由宿主统一解析成入模图片，挂在与该任务正文同一条 user 消息上，每条消息最多 8 张；非图片或已删除的附件 id 被跳过。团队成员被唤醒时按本轮消息的附件 id 解析图片，运行中追加的消息同样带图注入。

图片回传到主代理只有文本通道：子代理报告与团队消息都只返回文本，需要把图带回来时只能先落成附件再给出 id。

工具：`ask_user_question`, `show_result_card`, `sub_agent`, `send_message`, `interrupt_agent`, `list_agents`, `wait_agent`
