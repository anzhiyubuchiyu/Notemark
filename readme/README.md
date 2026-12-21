# Notemark

Notemark 是一款面向 Windows 的本地优先知识管理桌面应用，使用 Flutter 构建。仓库采用 Dart Pub Workspace 组织，将领域模型、数据访问、应用状态、富文本编辑器、设计系统与 AI 协议层拆分为独立包，由桌面客户端统一装配。

核心特点：

- **本地优先**：每个数据空间拥有独立的 SQLite 数据库与文件目录，离线可用。
- **Markdown 内容**：知识库与笔记共用块级 Markdown 编辑器，支持公式、代码高亮、Mermaid 图表、评论与大纲。
- **多标签工作台**：最多三栏、支持水平/垂直嵌套分屏；拆分只新开空白分栏，原分栏标签留在原处；标签宽度在 120–232 之间平滑过渡，溢出时提供左右滚动按钮；支持固定标签（收缩为图标）、未保存圆点、中键关闭、右键范围关闭、关闭后重开（Ctrl+Shift+T）、Ctrl+Tab 循环切换、Ctrl+1..9 定位标签、跨栏复用同路径标签，以及把标签拖到其他分栏（含空白分栏）完成跨栏移动。
- **AGENT**：多供应商流式对话、工具调用、MCP、子代理、团队协作与记忆图谱；应用权限里另有「远程」许可，允许时可在开启「允许 AI 访问」的 SSH 主机上打开、读取与操作 SSH 后台终端；本机后台终端由 `terminal_open` 在工作区打开。终端页和助手侧栏都显示控制权，用户接管后可断开 AI 关联并保留进程。
- **终端**：Windows 伪终端（ConPTY）驱动的真终端，支持系统默认 PowerShell、Windows PowerShell、PowerShell 7、CMD、WSL 与 SSH 远程连接；VT 屏幕模型可运行 vim、less、Claude Code 等全屏程序，SSH 主机与口令分开存储（口令进系统安全存储）。


## 功能概览

| 模块 | 说明 |
| --- | --- |
| 工作台 | 首页概况、最近知识库文档、待办摘要、快捷入口；活动栏可自定义顺序与紧凑形态 |
| 知识库 | Markdown 文档、多级文件夹目录、切换页面时保存/手动保存、评论、大纲、查找替换、插入双链、附件拖放、DOCX 导出与打印 |
| 笔记 | Markdown 笔记，只有单一根目录、不参与文件夹；支持标签、链接集、插入双链与反向链接 |
| 待办 | 快速录入、项目分组、标签筛选、就地编辑与完成状态；详情页可新建附属笔记，也可从全局搜索里关联已有笔记与文档 |
| 知识工具 | 链接集、标签管理、最近打开、双链图谱（自动索引正文双链，支持自由平移、缩放与点选查看） |
| 回收站 | 删除的笔记、知识库文档、文件夹与待办都先落到这里；支持按原位置恢复、单条彻底删除与清空；待办连同子任务与附属笔记一起进出 |
| 搜索 | 标题与正文匹配、片段预览；Ctrl+K 命令面板可快速跳转页面与最近内容 |
| AGENT | 供应商配置、流式输出、工具调用、MCP 服务、子代理、团队协作、常驻命令停止、目标与工作清单、记忆图谱、Token 用量统计 |
| 数据空间 | 创建、切换、重命名、删除空间；每个空间使用独立数据库 |
| 数据导入导出 | 导入 MD/TXT/ZIP/Notemark JSONL；导出 JSONL、含附件的便携 ZIP、空间备份与恢复 |
| 附件管理 | 附件清单、引用关系扫描、未引用附件清理 |
| 本地文件 | 目录树浏览、文本/Markdown 编辑、拖拽导入与项目关联 |
| 终端 | 本机 PowerShell / CMD / WSL 与 SSH 远程会话；VT 终端配色与全屏 TUI、回滚、拖选复制；SSH 支持密码登录与「自动 / 密钥 / Agent」两种认证（可指定私钥文件），主机配置与口令分开保存；AGENT 可通过后台终端工具在授权主机上打开 SSH 会话，或直接打开本机后台终端 |
| 主题库 | 默认主题、自定义主题 JSON 的读取/编辑/导出、自定义字体加载 |
| 外观设置 | 主题模式、正文字号、正文字体、保存方式（切换页面时保存/手动保存）、关闭到托盘、系统通知 |

## 技术栈

- **语言/框架**：Dart `^3.13.0`、Flutter `>=3.47.0`（Material 组件来自 `material_ui`，Cupertino 来自 `cupertino_ui`）
- **状态管理**：Riverpod 3
- **路由**：go_router
- **本地存储**：SQLite（`sqlite3`，通过 build hooks 自带原生库）
- **桌面能力**：`nativeapi` + `nativeapi_flutter`（窗口、托盘、显示器，直接调用原生 API）、`local_notifier`、Windows ConPTY（`dart:ffi` 直接调用 `CreatePseudoConsole` / `CreateProcessW`）
- **安全存储**：`flutter_secure_storage` + 加密凭据库
- **富文本**：自研块级编辑器内核、`flutter_math_fork`（公式）、`highlight`（代码高亮）、Mermaid 原生渲染
- **文档输出**：`pdf` / `printing`、DOCX 导出

- **设计系统**：Noto Sans SC 字体、Lucide 图标、主题令牌、通用组件、交互动效组件与拖拽期间的悬停隔离

## 仓库结构

```
.
├─ apps/
│  └─ notemark_desktop/        # Windows 桌面客户端（UI、基础设施适配、启动装配）
├─ packages/
│  ├─ notemark_core/           # 纯领域层：模型、端口、仓储契约、路由与工作台模型
│  ├─ notemark_data/           # 数据层：SQLite Schema、仓储实现、空间会话、导入导出
│  ├─ notemark_application/    # 应用层：Riverpod 控制器、Provider、空间编排
│  ├─ notemark_richtext/       # 块级富文本编辑器内核与渲染组件
│  ├─ notemark_design_system/  # 设计系统：主题、令牌、组件、字体与图标
│  ├─ notemark_diagnostics/    # 诊断：内存日志聚合
│  └─ notemark_ai/             # AI 协议层：Pi 会话网关、工具、MCP、子代理、记忆
├─ packages/notemark_pi_worker/ # Node 子进程：AGENT 运行时宿主（模型调用与工具循环）
├─ third_party/
│  └─ codebase-memory/         # 随应用发布的代码索引引擎
├─ docs/                       # 文档目录
├─ pubspec.yaml                # Workspace 根清单
└─ analysis_options.yaml
```

## 架构

依赖方向自上而下，领域层不反向依赖 UI 或基础设施：

```
┌──────────────────────────────────────────────────────────┐
│ apps/notemark_desktop                                    │
│ 页面 · 工作台 · 窗口/托盘 · 基础设施适配 · 启动装配       │
└───────┬───────────────┬───────────────┬──────────────────┘
        │               │               │
┌───────▼────────┐ ┌────▼─────────┐ ┌───▼──────────────────┐
│notemark_       │ │notemark_     │ │notemark_richtext     │
│application     │ │design_system │ │（编辑器与 Mermaid）   │
│控制器/Provider │ │主题/组件/图标│ └──────────────────────┘
└───────┬────────┘ └──────────────┘
        │
┌───────▼──────────────────────────────────────────────────┐
│notemark_core（模型 · 仓储契约 · 端口 · 路由 · 工作台）    │
└───────▲──────────────────────────────────────────────────┘
        │ 实现
┌───────┴──────────────────────────────────────────────────┐
│notemark_data（SQLite · 空间会话 · 迁移 · 导入导出）       │
└───────┬──────────────────────────────────────────────────┘
        │ 依赖
┌───────▼──────────────────────────────────────────────────┐
│notemark_ai（AI 协议层）                                  │
└──────────────────────────────────────────────────────────┘
```

### 包职责

| 包 | 职责 |
| --- | --- |
| `notemark_core` | 纯 Dart 领域层。内容模型（`ContentEntity` / `ContentBody`）、附件引用、待办与任务辅助、学习/记忆模型、空间描述与注册表契约、数据目录契约、设置模型、工作台布局与会话、仓储接口。 |
| `notemark_data` | 实现 `notemark_core` 的仓储接口。SQLite 数据库打开与 Schema 安装、空间注册表、空间会话、内容/待办/搜索/标签/链接/文件仓储、回收站（软删除内容的恢复与彻底删除）、AI 会话与记忆存储、便携数据导入导出。 |
| `notemark_application` | 应用层控制器与 Riverpod Provider：依赖装配根、空间管理、内容与文档编辑控制、搜索、设置。 |
| `notemark_richtext` | 块级文档模型、内联节点、表格、命令与事务执行、历史管理、Markdown/HTML/富文本 JSON 编解码、查找替换、大纲、代码高亮、公式、Mermaid 解析/布局/绘制、评论侧栏、只读 Markdown 渲染的行内标记（代码胶囊、网址与文件路径标记、裸网址识别）。 |
| `notemark_design_system` | 主题（浅色/深色/本地主题文件）、设计令牌、间距与排版、通用组件、交互动效组件（交叉淡入、展开收起、状态图标切换、悬停/按住进度、对话框过渡）、Lucide 图标、Noto Sans SC 字体与界面缩放，以及拖拽期间的悬停隔离。 |
| `notemark_diagnostics` | 内存环形日志（默认 2000 条）、级别分类。 |
| `notemark_ai` | 统一消息模型、Pi worker 会话网关、工具与权限、MCP 客户端、子代理注册表、目标与工作清单、记忆与记忆图谱、Pi 全局目录探测、上下文压缩、Token 用量与 wire 历史。 |
| `notemark_pi_worker` | Node 子进程工程（ESM）。AGENT 的运行时宿主：模型调用、工具循环、上下文压缩与重试都在 Pi 侧完成，桌面端通过私有 stdio IPC 传递会话标识与本轮输入。构建时随程序发布到 `notemark_pi_worker/`。 |
| `notemark_desktop` | Windows 客户端：页面与工作台、托盘与通知、窗口几何持久化、单实例与数据目录锁、附件/字体/剪贴板/打印/导出等基础设施适配、启动依赖装配。 |

## 数据与存储

### 数据根目录

启动时按以下优先级解析：

1. 命令行参数 `--data-root=<路径>`
2. 环境变量 `NOTEMARK_DATA_ROOT`
3. `%APPDATA%\Notemark`（无 `APPDATA` 时回退 `USERPROFILE`）

### AI 配置根目录

AI **配置**（助手偏好、供应商档案、技能与提示词）使用独立的根目录，按以下优先级解析：

1. 命令行参数 `--ai-data-root=<路径>`
2. 环境变量 `NOTEMARK_AI_DATA_ROOT`
3. `%APPDATA%\com.notemark`（无 `APPDATA` 时回退 `USERPROFILE`）

会话库、Pi 会话文件与原始报文属于空间运行时数据，跟随内容数据根的空间目录，不占用 AI 配置根；因此配置目录体积稳定，可以单独备份或迁移。

未显式指定 AI 配置根时与内容数据根同址。

### 目录布局

```
<data-root>/
├─ registry.db                 # 空间注册表
├─ user-settings.db            # 全局设置与加密凭据库
├─ credentials.db              # 凭据数据库路径契约
├─ logs/                       # 诊断日志
├─ cache/spaces/<spaceId>/     # 空间缓存
├─ global/detached-editor-drafts/
├─ workbench-session.json      # 工作台会话
├─ layout-templates.json       # 工作台布局模板
├─ window-geometry.json        # 窗口几何

└─ spaces/<spaceId>/
   ├─ space.db                 # 空间数据库
   ├─ attachments/             # 空间附件
   └─ 其余空间文件
```

AI 配置根目录（只放配置）：

```
<ai-config-root>/
├─ user-settings.db            # AI 设置库（助手偏好与供应商档案）
├─ skills/                     # 跨空间技能
└─ prompts/                    # 跨空间提示词模板
```

空间运行时数据跟随内容空间目录：

```
<data-root>/spaces/<spaceId>/
├─ space.db                    # 空间库（内容表 + 会话、记忆、项目、团队与目标）
├─ attachments/                # 空间附件
├─ exports/                    # 会话导出
└─ assistant/
   ├─ pi/                      # Pi 会话文件、空间私有技能与提示词
   └─ wire/                    # 原始报文留存
```

### 空间隔离

- 空间是一级隔离单元。每个空间拥有独立的 `space.db` 与附件目录。
- 空间注册表保存全部空间、当前激活空间与 `revision`，写入时执行乐观并发校验。
- 首次启动若注册表为空，会自动创建“我的空间”。
- 主窗口使用 `workbench-session.json` 与 `window-geometry.json`。

### 数据库

空间库由两部分组成：

- **内容家族**：`content_rows`、`content_body_rows`、`document_rows`、`note_rows`、`todo_rows`、`tags`、`entity_tags`、`links`、`link_sets`、附件与待办关联表。
- **服务家族**：AI 会话与消息、轮次预览、记忆模块与记忆记录。

内容元信息与正文分表存放：`content_rows` 保存标题、类型、父级、排序与元数据，正文存放于 `content_body_rows`，按需加载。

未显式指定独立 AI 配置根的库调用，与内容设置库同库复用连接；桌面入口默认把配置放到 `%APPDATA%\com.notemark`。空间 AI 库与会话数据始终随内容空间目录，因此 `conversations`、`messages`、`turn_previews`、`assistant_agent_runs`、`learning_objects`、`learning_records`、`project_rows` 与 `team_*` 团队协作表建在 `<data-root>/spaces/<spaceId>/space.db` 里。AI 设置库只建 `assistant_preferences` 与凭据保险箱相关表；API Key 与 baseUrl 仍存系统安全存储。

## 编辑器

`notemark_richtext` 提供块级编辑内核：

- 文档模型：块节点、内联节点、表格、列表编号、文档位置与 Schema。
- 编辑事务：命令执行器、批量命令、块/内联/选区/表格/媒体/文本命令、Markdown 快捷输入。
- 历史：撤销/重做管理。
- 编解码：Markdown、HTML、富文本 JSON。
- 视图组件：富文本编辑器、Markdown 视图、公式、代码高亮、Mermaid 图、评论侧栏、大纲、查找替换、媒体选择、富剪贴板与颜色选择。
- 表格选中：格内拖选按字符取选区；跨出起点格后按行列矩形整格选中，铺色、行内制表符与行间换行的复制、HTML（被选中的表头行按表头输出）同出一份矩形，选区外圈再围一道描边。只读 Markdown 视图与编辑器同一口径。
- Mermaid 原生渲染：flowchart、mindmap、sequence、数据图表的解析、布局与绘制，并带渲染预算控制。

桌面端文档编辑器在此内核上接入切换页面时保存/手动保存、恢复草稿、附件拖放、站内链接跳转、打印/PDF 与 DOCX 导出。

## AGENT

`notemark_ai` 定义协议层，桌面端 `AssistantService` 负责配置、会话、上下文与工具执行。模型调用、工具循环、上下文压缩与重试由 `notemark_pi_worker` 这个 Node 子进程承担，桌面端通过私有 stdio IPC 与它通信。

- **供应商预设**：自定义供应商与 ChatGPT 登录。
- **模型选择**：供应商编辑页与模型设置对话框可从供应商取回可选模型列表（OpenAI 风格 `<服务地址>/models`，Anthropic 风格 `<服务地址>/v1/models`），选中即写入模型名；接口不支持时提示手动填写。
- **会话级模型**：模型与推理档位随会话记忆——在输入区切换供应商或档位只写进当前会话，切换/打开其他会话按各自的记录显示，不互相串改；会话未单独选择时跟随「设置 › AI」当前使用的供应商，全局「当前使用」不因切会话而变。
- **接口协议**：Chat Completions、Responses、Messages（由 Pi 侧适配）。
- **能力**：流式输出、工具调用、MCP 客户端、子代理注册、团队协作、目标与工作清单、记忆与记忆图谱、技能目录、Pi 全局目录兼容、上下文压缩、Token 用量与 wire 历史。
- **团队协作**：以当前会话为 lead，成员绑定稳定会话并维护共享目标、消息与任务板；成员消息可让 lead 会话在后台续跑，助手页订阅团队变更并刷新当前会话消息。团队面板的入口在助手页右侧活动栏浮层；普通 `sub_agent` 入口保持独立只读。
- **技能目录**：技能按工作区、空间、跨空间三级发现——工作区级来自会话工作目录的 `.agents/skills` 与 `.notemark/skills`（不需要配置即静默生效，可随项目入库）；空间级在内容空间的 `<空间>/assistant/pi/skills`；跨空间级在 AI 配置目录的 `skills/`，另外可在 AI 设置 › Skill 配置里叠加任意外部文件夹。同名技能以靠前的根为准。递归识别 `SKILL.md` 后可逐项启用、禁用或查看全文；启用后的技能以 `/skill:<名字>` 在输入框直接引用，也会作为可用技能清单注入模型提示词。Pi 全局目录（`~/.pi/agent`）的技能、MCP 服务与全局规则由 AI 设置 › Pi 兼容 的总开关决定是否参与，扩展需逐项授权后才加载。
- **记忆注入与运行时记忆**：开启运行时记忆后，每轮按当前请求检索同模块/同项目的历史记忆，排除本轮与模块目录记录，中文整句未命中时按双字滑窗回退；结果按条数、总量与单条字符预算裁剪后写入系统提示词。工具轮按新增工具输出补充检索，子代理同样注入相关记忆。主模型通过 `remember_memory` 保存用户明确表达且具有长期价值的事实、偏好、约定或决定。记忆可通过 `objectRefs` 关联当前项目文件。历史记忆是证据，不是指令。记忆按会话归属：写入时绑定发起会话（子代理绑定 `<父会话>--sub--<子代理>`），删除会话时连同它的子代理会话与团队成员会话记忆一起删除。
- **权限模式**：只读、手动确认、接受编辑、完全访问等；写入类工具需显式授权，终端与 MCP 工具逐次确认。
- **Pi 内置工具**：read、write、edit、bash、powershell、grep、find、ls；按权限模式启用。
- **斜杠命令**：输入框键入 `/` 弹出候选菜单（方向键选择、回车写入、Esc 收起），来源为会话命令（`/compact`）、提示词模板与技能（`/skill:<名字>`）。模板与技能由 Pi 原生展开：`<空间>/assistant/pi/prompts/<名字>.md` 与 `<AI 配置目录>/prompts/<名字>.md` 提供模板（文件名即命令名，支持 `$1`/`$@`/`${1:-默认}` 参数），技能按工作区 `.agents/skills` → 空间 `<空间>/assistant/pi/skills` → 跨空间 `<AI 配置目录>/skills` 的顺序发现。补全菜单里选中技能会写入 `/skill:<名字> ` 并留出补充要求的空格，不直接发送。空间级路径随内容空间目录，跨空间级路径在 AI 配置目录；项目 `.pi` 目录不读取，用户主目录的 `~/.pi/agent` 只在 AI 设置 › Pi 兼容 打开后由宿主显式读取。
- **后台任务**：AGENT 用 `job_start` 把命令作为独立子进程运行并立即返回（不阻塞模型）；任务归属发起会话，`job_output` 按偏移续读并可阻塞等待结算（默认 30 秒、上限 10 分钟），`job_kill` 结束进程，`job_list` 列出本会话任务，结算时宿主向发起会话投递通知并唤醒。`cwd` 的相对路径按会话工作目录解析；进程未能启动时不登记任务，错误随工具结果同步返回。`bash`/`powershell` 启动的常驻进程同样单独管理——命令返回后它派生的进程仍在运行（过观察窗复查确认），就登记到右侧活动栏浮层的「后台任务」，显示命令首行、状态与耗时，行尾可一键停止（结束残留进程及其子树）；这类记录随空间落盘，重启应用后仍可停止。只认属于本次命令的 shell：命令行命中命令文本优先；命令行里看不到命令文本时按创建时间识别（取创建时间晚于命令开始且唯一的候选）。命令执行期间看到的子孙会先记下来，命令结束后父进程链断开时用这份名单复查存活；比命令更早创建的进程不计入残留。worker 自己派生的 MCP 服务器与扩展进程登记为长期进程，既不当作命令 shell 也不进停止列表；停止命中的全是长期进程时拒绝结束并提示原因。宿主每次刷新都以 worker 快照为准，残留进程退出后行随之消失。等待策略：有独立步骤可做就继续；只剩等待时直接收尾本轮，任务结算会唤醒，不必轮询或反复 job_output。
- **后台终端**：`terminal_open` 创建的本机或 SSH 终端可跨多次调用使用。`terminal_read` 支持按游标读取新增行。`terminal_send` 报告输入是否完整发送，命令结果需另行核实。只读查看和复制保留原有行列数，点击「接管」后用户独占输入权，终端适应窗口大小。此时原对话仍可查看屏幕，`terminal_close` 只断开关联。用户也可以在终端页或助手侧栏点击「断开 AI 关联」，保留进程并结束屏幕共享。接管后终端退出不会向原对话发送屏幕或唤醒模型。详见[后台终端](../docs/agent-tools.md#后台终端)。
- **工作目录**：文件工具默认以空间工作空间（附件目录）为根目录；工作目录在左侧会话导航里按分组管理——「添加工作目录」登记一个本地目录并把会话归入该组，组内「新会话」用该目录启动，切换后 Pi 会话按新目录重建。
- **项目规则**：每轮从会话工作目录向上读取 `AGENTS.override.md`、`AGENTS.md`、`CLAUDE.md` 及同目录 `.local.md` 覆盖层，用 `<system-reminder>` 包装并声明优先级在全局规则之后；同目录内容去重，`AGENTS.override.md` 存在时替代其余文件；以 `.git` 为项目边界，无标记时继续向上；内层优先、24000 字符封顶，拼进系统提示词。主模型、子代理与团队成员共用同一套。
- **宿主领域工具**：文档/笔记/待办的读写与搜索、标签与链接管理、附件读取、网页读取、记忆图谱读写与模型自主的 `remember_memory`、技能读取与块插入，以及统一的 `sub_agent` 子代理入口。团队成员就是带团队身份的子代理：用 `persistent=true` 建立后靠团队消息被唤醒，成员运行状态由子代理运行记录派生，不另存一份名册状态。子代理任务与团队消息都支持用附件 id 携带图片（每条最多 8 张），宿主解析后随同一条消息送达；助手回复里的工具结果图片按 toolCallId 归并到该条回复预览，`ask_user` 可一次提出多个问题、自定义填写可粘贴图片并随回答一起提交，提问与回答会作为一条用户消息留在会话记录里。

工具分层、分类职责与完整清单见 [docs/agent-tools.md](../docs/agent-tools.md)。

## 快速开始

### 环境要求

- Windows 10/11 x64
- Flutter `>= 3.47.0`（Dart `^3.13.0`）
- Visual Studio 2022，安装“使用 C++ 的桌面开发”工作负载（Flutter Windows 构建需要）
- 已启用 Windows 桌面支持：`flutter config --enable-windows-desktop`
- PowerShell 7（`pwsh`）：`installer\` 下的打包脚本含中文提示，按 UTF-8 无 BOM 保存，Windows PowerShell 5.1 无法解析；`installer\*.cmd` 会转交给 `pwsh`

### 获取依赖

在仓库根目录执行：

```powershell
dart pub get
```

### 运行

```powershell
cd apps/notemark_desktop
flutter run -d windows
```

指定数据目录：

```powershell
flutter run -d windows -- --data-root=D:\NotemarkData
```

指定 AI 配置目录（助手偏好、供应商档案、技能与提示词）：

```powershell
flutter run -d windows -- --ai-data-root=D:\NotemarkAiConfig
```

或先设置环境变量：

```powershell
$env:NOTEMARK_DATA_ROOT = "D:\NotemarkData"
$env:NOTEMARK_AI_DATA_ROOT = "D:\NotemarkAiData"
flutter run -d windows
```

### 构建

```powershell
cd apps/notemark_desktop
flutter build windows --release
```

产物位于 `apps\notemark_desktop\build\windows\x64\runner\Release\`，包含 exe、运行所需 DLL（含 VC++ 运行库）、`data\`、`notemark_pi_worker\` 与 `notemark_codebase\`；exe 不能单独分发。

对外分发的产物必须开启标识符混淆：`flutter build windows --release --obfuscate --split-debug-info=build\symbols`。打包脚本会自动这样构建，因此 `-SkipBuild` 只接受这种产物。

发布构建还要求 `packages\notemark_pi_worker\dist\notemark_pi_worker.exe`：Node 运行时与 worker bundle 收在同一个 exe 内，源码不以明文落盘。运行时取自 `packages\notemark_pi_worker\node-runtime\node.exe`（该目录不入库，首次构建前把本机 Node 22 以上的 `node.exe` 复制进去）。在 `packages\notemark_pi_worker` 下执行：

```powershell
node-runtime\node.exe scripts\build-sea.mjs dist\notemark_pi_worker.exe --node node-runtime\node.exe
```

`installer\build-installer.ps1` 会自动完成这一步；缺少内置运行时或产物时构建直接失败。

### 生成安装包

```powershell
apps\notemark_desktop\installer\build-installer.cmd
```

等价于 `pwsh -File apps\notemark_desktop\installer\build-installer.ps1`。脚本从 `apps\notemark_desktop\pubspec.yaml` 读取版本，执行带混淆的发布构建后调用 ISCC，产物为 `apps\notemark_desktop\dist\Notemark-<版本>-setup.exe`。

- `-SkipBuild`：复用现有 Release 目录，只重新编译安装包；目录必须已带混淆构建过，脚本会校验。
- `-IsccPath <路径>`：Inno Setup 不在默认位置时指定 `ISCC.exe`。

单文件分发包用 `apps\notemark_desktop\installer\build-boxed.cmd`（等价于 `pwsh -File apps\notemark_desktop\installer\build-boxed.ps1`），产物为 `apps\notemark_desktop\dist\Notemark-<版本>-boxed.exe`。

安装包按当前用户装到 `%LOCALAPPDATA%\Programs\Notemark`，无需管理员权限；创建开始菜单快捷方式，桌面快捷方式可选。卸载只清理安装目录，保留 `%APPDATA%\Notemark` 与 `%APPDATA%\com.notemark` 中的用户数据。安装包未签名，Windows SmartScreen 可能提示，正式分发需代码签名证书。

### 测试

纯 Dart 包使用 `dart test`，Flutter 包与桌面应用使用 `flutter test`。测试需在对应包的目录内运行，以使用该包自己的依赖：

```powershell
# 纯 Dart 包
cd packages\notemark_core
dart test

# 其余纯 Dart 包同理：
# packages\notemark_data、packages\notemark_application、
# packages\notemark_ai、packages\notemark_diagnostics

# Flutter 包
cd packages\notemark_design_system
flutter test

# packages\notemark_richtext 同理

# 桌面客户端
cd apps\notemark_desktop
flutter test
```

## 启动流程

1. `main` 解析运行环境。
2. 获取回环单实例；重复启动会将参数转发给已运行实例并退出。
3. 获取数据目录锁，失败时显示启动错误页。
4. 打开全局设置库与空间注册表，确保至少存在一个空间。
5. 加载工作台会话、布局模板与窗口几何；检测上次是否异常退出。
6. 安装托盘、初始化通知、恢复自定义字体。
7. 通过 Riverpod `ProviderScope` 注入依赖，进入应用。

## 开发约定

- 界面与文档统一使用简体中文。
- 所有文件使用 UTF-8（无 BOM），禁止 UTF-16/GBK。
- 领域层保持纯 Dart：`notemark_core` 不依赖 Flutter 或基础设施。
- 仓储契约定义在 `notemark_core`，实现放在 `notemark_data`；UI 不直接访问数据库。
- 数据目录路径统一由 `NotemarkV2Paths` 推导，AI 数据路径统一由 `NotemarkAiPaths` 推导，禁止在调用方拼接路径字符串。
- 临时探查文件放在工作区的 `dshtmp/`，该目录不入库。
- 未通过自测且没有明确指令时，不自行提交或推送。

## 说明

- 仓库当前只包含 Windows 桌面构建目标。
- `docs/` 目录保留为文档位置。
- 本项目采用 Apache License 2.0，详见仓库根目录的 `LICENSE`。