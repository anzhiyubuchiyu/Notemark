<p align="center">
  <img src="image/logo.jpg" alt="Cubird Logo" width="108" />
</p>

<h1 align="center">Cubird</h1>

<p align="center">
  <strong>把 AI Agent、代码图谱、真终端、远程文件与个人知识库，装进同一个本地优先工作台。</strong>
</p>

<p align="center">
  简体中文 | <a href="README.en.md">English</a>
</p>

<p align="center">
  Windows 10/11 x64 · 本地优先（SQLite） · Flutter + Node Pi 运行时 · Codebase Memory MCP · Apache 2.0
</p>

---

别再在笔记软件、聊天窗口、IDE、终端和 FTP 工具之间反复横跳了。

**Cubird** 是一款面向个人与开发者的 **Windows 本地 AI Agent 工作台**：以完全离线的多工作空间知识库为底座，内置真正能动手干活的 **AGENT**——它读得懂你的笔记、文档与待办，看得清项目的代码符号与调用链，能在 Windows ConPTY 真终端和 SSH 主机上跑命令，还能替你读写 SFTP 远端文件、把长期偏好沉淀进可追溯的记忆图谱。所有数据留在你本机，只有调用大模型时才出网。

## 为什么是 Cubird

- **不是只会聊天的侧边栏**：AGENT 的会话、工作目录、权限和工具直接绑定当前工作空间与项目，查完资料就能直接落笔整理、建待办、改文件、跑命令。
- **一个窗口打通全链路**：笔记、知识库、待办、双链图谱、AI 记忆图谱、本地文件、ConPTY 终端、SSH/SFTP/FTP/SMB 远程文件全部融进三栏分屏多标签工作台。
- **本地优先，掌控权在你**：每个工作空间都是一份独立的 SQLite 数据库与附件目录，离线随时读写，备份迁移拷走目录即可；AI 写操作全过权限门，改动前先核对快照版本。
- **为开发者而造**：内置 Codebase Memory 代码索引引擎、Git 变更关联视图、Pi 全局配置兼容（`~/.pi/agent`），还能运行 vim、less、Claude Code 等全屏终端程序。

## 核心主角：真正能干活的内置 AGENT

Cubird 的 AGENT 由 **Pi 运行时（`notemark_pi_worker`）** 与 **Dart 宿主**协同驱动——模型调用、工具循环、自动压缩与重试在独立 Node 子进程中完成，业务工具、权限裁决与协作调度由桌面宿主掌控。

| 场景 | AGENT 能替你做什么 |
| --- | --- |
| **整理知识与待办** | 读写笔记、知识库文档、标签、双链与附件；新建、局部编辑、移动、重命名、归档；改写正文前先取编辑器快照，避免覆盖你正在编辑的内容；管理待办与子任务并挂接关联笔记 |
| **探索项目代码** | 通过随包分发的 **Codebase Memory** 引擎查询当前项目架构、文件、符号定义、调用链与变更影响，在记忆图谱中与长期记忆及 Git 变更并排核对 |
| **拆活给多代理与团队** | 派发子代理并行执行独立任务；组建常驻团队，维护共同目标、共享任务、依赖通知与写入范围提示；配合持久目标与工作清单跨轮推进 |
| **动手跑命令与真终端** | 异步启动后台任务（`job_start` / `job_output` / `job_kill`），常驻进程统一托管；打开本机 PowerShell / CMD / WSL 或授权 SSH 的 ConPTY 持久终端，支持人机随时接管或断开 AI 关联 |
| **操作远程文件** | 通过 `remote_file` 在已授权 SSH 主机上走 SFTP 列目录、上传与下载（支持 `sha256` 校验），独立于终端运行 |
| **沉淀长期记忆** | 把明确确认的事实、偏好、约定与决定存入项目记忆图谱，按模块归档、关联 `code:` 文件引用，并可随时追溯来源会话 |
| **检索文件与网页** | 在工作目录内用 `read` / `write` / `edit` / `grep` / `find` / `ls` 操作文件（带同进程乐观并发 CAS 与 `FileState` / `FileConflict` 来源提示），用 `web_fetch` 抓取网页正文并写回笔记 |

**灵活接入与按需扩展**

- **多供应商 & 会话级模型**：支持自定义供应商与 ChatGPT 登录，兼容 Chat Completions / Responses / Messages 协议，可从服务端拉取模型清单；模型与推理强度随会话记忆，互不串改。
- **MCP 全模式支持**：每个服务独立配置连接方式（`STDIO` / `HTTP`）与工具调用方式——直接调用（`direct`）、检索后调用（`deferred`）、脚本调用（`codemode`）或隐藏（`hidden`）。
- **技能与斜杠命令**：按「内置 `codebase-memory` → 工作区 `.agents/skills` & `.notemark/skills` → 全局与自定义目录 → Pi 兼容目录」发现 `SKILL.md`；输入框支持 `/compact`、提示词模板与 `/skill:<名>`，也可用 `$技能名` 点名注入正文。
- **按需工具发现**：开启 `tool_search` 后，业务工具按领域延迟加载，配合 `load_tool_group` 批量激活，把上下文留给真正重要的内容。
- **Pi 生态兼容**：可在设置中按开关显式复用 `~/.pi/agent` 下的全局规则、技能、MCP 服务，并逐项授权加载全局扩展；每轮同时自动加载工作区 `AGENTS.md` / `CLAUDE.md` / `.local.md` 项目规则。

**看得见的权限边界**

- 按数据域（笔记、知识库、待办、记忆库）独立开关读取与写入，另有「远程」与「运行时记忆」开关；运行中撤权即时生效。
- 所有写操作统一经过权限门；修改主题、远程文件传输等敏感操作要求版本校验或用户确认。
- 子代理与团队成员自动继承父代理本轮权限与可见工具，但不能递归派发、建队、直接向你提问或接管终端与远程任务。

## 顺手又强大的桌面底座

- **块级 Markdown 编辑器**：自研编辑内核，支持标题、列表、表格（跨格行列矩形选区与表头语义复制）、代码块高亮、数学公式、原生 Mermaid 图表、批注、大纲、查找替换、双链插入与 DOCX / PDF 导出；支持切换页面自动保存或手动保存。
- **知识组织与全局检索**：多级知识库目录、单根笔记、按项目与标签组织的待办、链接集、双链图谱、附件引用扫描与未引用清理、回收站（软删除可按原位置恢复）；全局搜索与 `Ctrl+K` 命令面板秒达页面与内容。
- **三栏分屏多标签工作台**：最多三栏水平/垂直嵌套分屏，支持跨栏拖拽、固定标签、关闭重开（`Ctrl+Shift+T`）、`Ctrl+Tab` 循环切换与 `Ctrl+1..9` 定位。
- **Windows ConPTY 真终端**：支持 PowerShell、CMD、WSL 与 SSH（密码 / 密钥 / Agent 认证，口令独立存系统安全存储），VT 屏幕模型完整支持 vim、less、Claude Code 等全屏程序；AI 控制期间支持一键「接管」或「断开 AI 关联」。
- **本地与远程文件管理**：左侧目录树浏览与编辑本地文本/Markdown 文件；内置独立 **远程文件** 模块，支持 **SFTP / FTP / SMB** 连接管理、主机指纹信任校验、传输队列与拖拽上传。
- **数据迁移与外观定制**：支持 MD / TXT / JSONL / 含附件便携 ZIP 导入导出与空间备份恢复；内置明暗主题与主题库（支持自定义主题 JSON 导入导出与自定义字体），提供系统托盘、桌面通知、单实例与数据目录锁。

## 界面预览

| 工作台首页 | 记忆图谱与项目认知 |
| :---: | :---: |
| ![工作台首页：搜索、快捷开始、最近打开与待办概览](image/工作台首页.png) | ![记忆图谱：记忆与项目认知双视图，展示代码结构与节点关系](image/记忆图谱.png) |
| **ConPTY 真终端** | **AGENT 界面** |
| ![终端：基于 ConPTY 的 PowerShell 会话，可直接运行 Claude Code 等全屏 TUI](image/终端.png) | ![AGENT 界面：按工作目录分组会话，底部显示模型、推理强度与权限状态](image/agent界面.png) |
| **主题库** | **待办与全局搜索** |
| ![主题库：内置 Claude 与经典蓝灰主题的浅色/深色配色](image/主题库.png) | ![待办与搜索：任务列表与全局搜索浮层](image/待办与搜索.png) |

## 面向开发者

> 产品品牌名为 **Cubird**；仓库内部包名、可执行文件、环境变量与默认数据目录当前沿用 `Notemark` / `notemark_*` 命名。

### 技术栈

| 领域 | 选型 |
| --- | --- |
| 语言 / 框架 | Dart `^3.13.0`、Flutter `>=3.47.0`（Windows x64） |
| 状态管理 / 路由 | Riverpod 3、`go_router` |
| 本地存储 | SQLite（`sqlite3`，通过 build hooks 自带原生库） |
| 桌面能力 | `nativeapi` + `nativeapi_flutter`（窗口 / 托盘 / 显示器）、`local_notifier`、Windows ConPTY（`dart:ffi`） |
| 安全存储 | `flutter_secure_storage` + 加密凭据库 |
| 远程协议 | `dartssh2`（SSH / SFTP）、`ftpconnect`（FTP）及 SMB 客户端 |
| 富文本与导出 | 自研块级编辑内核、`flutter_math_fork`、代码高亮、原生 Mermaid 渲染、`pdf` / `printing`、DOCX 导出 |
| AI 与代码索引 | Node 子进程 `notemark_pi_worker`（`@earendil-works/pi-coding-agent`、`@earendil-works/pi-ai` 经私有 stdio IPC）+ `codebase-memory-mcp` v0.12.1 |

### 仓库结构与分层

```text
.
├─ apps/notemark_desktop/        # Windows 桌面客户端（页面、工作台、基础设施适配、打包脚本）
├─ packages/
│  ├─ notemark_core/             # 纯领域层：模型、端口、仓储契约、路由与工作台模型
│  ├─ notemark_data/             # 数据层：SQLite Schema、仓储实现、空间会话、导入导出
│  ├─ notemark_application/      # 应用层：Riverpod 控制器、Provider、空间编排
│  ├─ notemark_richtext/         # 块级富文本编辑器内核与渲染组件（含 Mermaid）
│  ├─ notemark_design_system/    # 设计系统：主题、令牌、组件、动效、字体与图标
│  ├─ notemark_ai/               # AI 协议层：Pi 网关、工具、MCP、子代理、记忆
│  ├─ notemark_diagnostics/      # 诊断：内存环形日志
│  └─ notemark_pi_worker/        # Node 子进程：AGENT 运行时宿主（独立于 Dart workspace）
├─ third_party/codebase-memory/  # Codebase Memory MCP v0.12.1 发行包信息与许可说明
├─ docs/                         # 专题文档（工具分层与清单、记忆图谱）
├─ image/                        # README Logo 与界面截图
├─ prompt-audit.md               # 提示词源码位置索引
├─ CONTEXT.md                    # 领域术语表
├─ pubspec.yaml                  # Dart Pub Workspace 根清单
└─ LICENSE                       # Apache License 2.0
```

依赖方向自上而下：`notemark_core` 保持纯 Dart，不依赖 Flutter 或基础设施；仓储契约定义在 `notemark_core`，实现放在 `notemark_data`，UI 不直接访问数据库。

### 数据位置与隔离

启动时按以下优先级解析，数据根路径统一由 `NotemarkV2Paths` / `NotemarkAiPaths` 推导：

- **内容数据根**：`--data-root=<路径>` → `NOTEMARK_DATA_ROOT` → `%APPDATA%\Notemark`
  存放 `registry.db`、`user-settings.db`、`workbench-session.json`、`window-geometry.json`、`logs/`，以及每个空间独立的 `spaces/<spaceId>/`（`space.db`、附件、导出、Pi 会话 `assistant/pi/` 与报文 `assistant/wire/`）。
- **AI 配置根**：`--ai-data-root=<路径>` → `NOTEMARK_AI_DATA_ROOT` → `%APPDATA%\com.notemark`
  仅存放 AI 偏好与供应商档案（`user-settings.db`）、跨空间 `skills/` 与 `prompts/`，体积稳定，便于独立备份迁移；API Key 与敏感凭据存系统安全存储。

### 快速开始

#### 环境要求

- Windows 10/11 x64
- Flutter `>=3.47.0`（Dart `^3.13.0`），已执行 `flutter config --enable-windows-desktop`
- Visual Studio 2022（安装「使用 C++ 的桌面开发」工作负载）
- Rust `stable-x86_64-pc-windows-msvc`（Cargokit 在 CMake 阶段编译 `super_native_extensions`）
- Node.js `>=22.19.0`（支持 SEA，发布构建需将 `node.exe` 复制到 `packages\notemark_pi_worker\node-runtime\node.exe`）
- PowerShell 7（`pwsh`，`installer\` 脚本按 UTF-8 无 BOM 保存；`.cmd` 包装脚本会自动转交 `pwsh`）
- Inno Setup 6.5+（仅生成安装包时需要：`winget install -e --id JRSoftware.InnoSetup`）

#### 安装依赖与运行

```powershell
# 仓库根目录获取 Dart workspace 依赖
dart pub get

# 运行桌面客户端
cd apps/notemark_desktop
flutter run -d windows

# 可选：指定独立数据目录与 AI 配置目录
flutter run -d windows -- --data-root=D:\CubirdData --ai-data-root=D:\CubirdAiConfig
```

也可以通过环境变量指定：

```powershell
$env:NOTEMARK_DATA_ROOT = "D:\CubirdData"
$env:NOTEMARK_AI_DATA_ROOT = "D:\CubirdAiConfig"
```

#### 构建与打包

发布构建会同时打包单文件 **Pi worker**（内嵌 Node 运行时、worker bundle、`quickjs.wasm`、`photon_rs_bg.wasm`）与 **Codebase Memory MCP v0.12.1**（CMake 校验 SHA-256 后解包到 `notemark_codebase\`，无需另装引擎或改 `PATH`）。`notemark_desktop.exe` **不能单独拷走分发**。

```powershell
# 一键构建并生成安装包 -> apps\notemark_desktop\dist\Notemark-<版本>-setup.exe
apps\notemark_desktop\installer\build-installer.cmd

# 一键构建并打包为单文件 -> apps\notemark_desktop\dist\Notemark-<版本>-boxed.exe
apps\notemark_desktop\installer\build-boxed.cmd
```

<details>
<summary>手动发布构建、脚本参数与分发注意事项</summary>

1. **手动组装单文件 Pi worker**（在 `packages\notemark_pi_worker` 下执行，修改 worker 后需重新构建）：

   ```powershell
   node-runtime\node.exe scripts\build-sea.mjs dist\notemark_pi_worker.exe --node node-runtime\node.exe
   ```

2. **带标识符混淆的 Flutter 发布构建**（在 `apps\notemark_desktop` 下执行，崩溃栈用 `build\symbols` 配合 `flutter symbolize` 还原）：

   ```powershell
   flutter build windows --release --obfuscate --split-debug-info=build\symbols
   ```

3. **产物与校验**：输出位于 `apps\notemark_desktop\build\windows\x64\runner\Release\`，打包脚本会校验 `app.so` 混淆标识、Pi worker 内嵌资源以及 `notemark_codebase\` 引擎、许可与内置技能文件，且拒绝混入未登记的 `notemark_*` 目录。
4. **常用脚本参数**：
   - `build-installer.cmd -SkipBuild`：复用已带混淆构建的 Release 目录重新编译安装包。
   - `build-installer.cmd -IsccPath "<ISCC.exe 路径>"`：Inno Setup 不在默认位置时指定路径。
   - `build-boxed.cmd -SkipBuild [-ReleaseDir "<目录>"]`：仅复用现有 Release 目录打包为单文件（基于 Enigma Virtual Box，免费可商用；执行完整构建时 `-ReleaseDir` 无效）。
5. **安装与分发说明**：
   - 安装包按当前用户装到 `%LOCALAPPDATA%\Programs\Notemark`，无需管理员权限；卸载默认保留 `%APPDATA%\Notemark` 与 `%APPDATA%\com.notemark` 中的用户数据（卸载界面可显式勾选删除）。
   - 当前产物未签名，正式分发需配置代码签名证书（单文件版须在打包后再签名）；Inno Setup 6.5+ 商业分发前需确认其许可策略。
   - `flutter_windows.dll` 不可加 UPX 壳，`data\app.so` 为 ELF 格式，依靠 Dart 混淆保护；Enigma Virtual Box 并非加密保护。

</details>

#### 测试与校验

```powershell
# 纯 Dart 包（notemark_core / data / application / ai / diagnostics）
cd packages\notemark_core
dart test

# Flutter 包（notemark_design_system / richtext）与桌面客户端（apps\notemark_desktop）
cd apps\notemark_desktop
flutter test

# Pi worker 构建、单测与跨语言网关集成校验
cd packages\notemark_pi_worker
npm run verify:pi
```

#### 开发约定

- 界面与文档统一使用简体中文；所有文件采用 **UTF-8（无 BOM）**。
- 领域层保持纯 Dart，路径统一通过 `NotemarkV2Paths` / `NotemarkAiPaths` 推导。
- 临时探查文件置于工作区 `dshtmp/`（不入库）。

## 文档导航

- [docs/agent-tools.md](docs/agent-tools.md) — AGENT 工具分层、边界、并发控制与完整清单
- [docs/memory-graph.md](docs/memory-graph.md) — AI 记忆图谱、模块组织与项目认知
- [prompt-audit.md](prompt-audit.md) — 宿主与 Pi Worker 提示词源码位置索引
- [CONTEXT.md](CONTEXT.md) — 双链图谱、记忆、项目认知与 MCP 术语定义
- [third_party/codebase-memory/README.md](third_party/codebase-memory/README.md) — 内置代码索引引擎发行包与 SHA-256 说明

## 许可证

本项目采用 Apache License 2.0，详见 [LICENSE](LICENSE)。

随应用分发的第三方组件 [Codebase Memory MCP v0.12.1](third_party/codebase-memory/README.md) 采用 MIT 许可证，完整声明随构建产物附带于 `notemark_codebase\THIRD_PARTY_NOTICES.md`。
