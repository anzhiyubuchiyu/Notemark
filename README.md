# Notemark

简体中文 | [English](README.en.md)

Notemark 是一款本地优先的 Windows 桌面知识管理应用：把笔记、知识库文档、待办和 AI 会话放进同一个工作空间，数据全部留在本机，不联网也能读写。核心是内置的 AGENT——它在你自己的资料上工作，既能查、也能改，还能替你跑命令。

**适合谁**：想把个人知识长期积累在一个地方，又希望 AI 能读到这些资料、替你整理和执行的人。

**本地优先怎么做**：每个工作空间是一套独立的 SQLite 数据库与附件目录，切换空间就是切换数据集，备份或迁移只需处理对应目录；只有调用 AI 模型时会出网。

## AGENT

AGENT 由 Pi 改编集成而来，不是一个只能聊天的侧边栏：会话、工作目录、权限和工具都与当前工作空间绑定，所以它读得到你的笔记和文档，也能直接改动它们。

| 场景 | AGENT 可以做什么 |
| --- | --- |
| 整理知识 | 读笔记、知识库文档、标签、双链与附件；新建、局部改写、移动、重命名、归档；改正文前先取编辑器快照，不覆盖你正在编辑的内容 |
| 处理待办 | 查询、新建、批量完成待办，把笔记或文档挂到待办上；删除进回收站，可恢复 |
| 查资料并回答 | 在工作目录内检索文件（read/grep/find/ls），用 web_fetch 取网页正文，再把结论写回笔记 |
| 联动项目认知 | 通过内置 Codebase Memory 查询当前项目的文件、符号和调用关系，在图谱中查看关联记忆与 Git 变更 |
| 拆活给多个代理 | 派子代理并行执行独立任务；建团队、共享任务与写入范围；用目标与工作清单跨轮推进 |
| 动手跑命令 | 后台任务执行一次性命令；在 ConPTY 终端里跑 PowerShell / CMD / WSL / SSH，vim、Claude Code 等全屏程序照用 |
| 记住你的偏好 | 把会话中明确确认的事实、偏好、决定存成记忆，按项目和模块归档，并能在记忆图谱里追溯来源会话 |

**模型与能力**：多供应商流式对话，可切模型与推理强度。每个 MCP 服务可以独立选择直接调用、检索后调用或脚本调用。技能通过 `SKILL.md` 提供，可用名称或 `$技能名` 点名。笔记、知识库等内置工具支持按需检索和按组加载。

**权限与边界**：权限面板按数据域分别开关读取与写入，另有「远程」与「运行时记忆」；写操作统一过权限门，改界面主题这类操作要先读版本并确认；子代理继承本轮可见的工具与权限，但不能递归派发、建团队或直接向你提问。

## 主要功能

- **工作空间与本地存储**：多个工作空间各自独立，数据完全留在本机；空间注册表带乐观并发校验。
- **块级 Markdown 编辑器**：标题、列表、表格、代码块、数学公式、Mermaid 图表、批注与大纲；支持切换页面时保存与手动保存、查找替换、双链插入与 DOCX/PDF 导出。
- **知识组织**：知识库文档（多级文件夹）、笔记（单一根目录）、待办（项目分组与标签筛选）、标签、链接集、双链图谱与全局搜索。
- **多标签工作台**：最多三栏、水平/垂直嵌套分屏；标签可跨栏拖拽移动，支持固定标签、关闭后重开（Ctrl+Shift+T）、Ctrl+Tab 循环与 Ctrl+1..9 定位。
- **后台任务与真终端**：AGENT 可将命令作为后台任务异步运行；终端基于 Windows ConPTY，支持 PowerShell / CMD / WSL 与 SSH，可运行 vim、less 等全屏程序。
- **数据与附件**：JSONL / ZIP / Markdown 导入导出、空间备份恢复、附件引用扫描与回收站（软删除可恢复）。
- **外观体验**：明暗主题与自定义主题 JSON、字体与字号设置、系统托盘与通知。

## 界面预览

| 工作台首页 | 记忆图谱 |
|:---:|:---:|
| ![工作台首页：搜索、快捷开始、最近打开与待办概览](image/工作台首页.png) | ![记忆图谱：AI 记忆的对象目录与关系总览](image/记忆图谱.png) |
| **终端** | **AGENT 界面** |
| ![终端：基于 ConPTY 的 PowerShell 会话，可运行全屏程序](image/终端.png) | ![AGENT 界面：新会话输入、模型选择与权限状态](image/agent界面.png) |
| **主题库** | **待办与搜索** |
| ![主题库：内置主题的浅色与深色配色](image/主题库.png) | ![待办与搜索：任务面板中的全局搜索浮层](image/待办与搜索.png) |

## 技术栈

| 领域 | 选型 |
| --- | --- |
| 语言 / 框架 | Dart `^3.13.0`、Flutter `>=3.47.0`（Windows x64） |
| 状态管理 / 路由 | Riverpod 3、go_router |
| 本地存储 | SQLite（`sqlite3`，通过 build hooks 自带原生库） |
| 桌面能力 | `nativeapi` + `nativeapi_flutter`（窗口/托盘/显示器）、`local_notifier`、Windows ConPTY（`dart:ffi`） |
| 安全存储 | `flutter_secure_storage` + 加密凭据库 |
| 富文本 | 自研块级编辑内核、`flutter_math_fork`、代码高亮、Mermaid 原生渲染 |
| AI 运行时 | Node 子进程 `notemark_pi_worker`，经私有 stdio IPC 与桌面端通信 |

## 仓库结构

```
.
├─ apps/notemark_desktop/       # Windows 桌面客户端：页面、工作台、基础设施适配、启动装配
├─ packages/
│  ├─ notemark_core/            # 纯领域层：模型、端口、仓储契约、路由与工作台模型
│  ├─ notemark_data/            # 数据层：SQLite Schema、仓储实现、空间会话、导入导出
│  ├─ notemark_application/     # 应用层：Riverpod 控制器、Provider、空间编排
│  ├─ notemark_richtext/        # 块级富文本编辑器内核与渲染组件（含 Mermaid）
│  ├─ notemark_design_system/   # 设计系统：主题、令牌、组件、字体与图标
│  ├─ notemark_ai/              # AI 协议层：Pi 网关、工具、MCP、子代理、记忆
│  ├─ notemark_diagnostics/     # 诊断：内存日志聚合
│  └─ notemark_pi_worker/       # Node 子进程：AGENT 运行时宿主（不在 Dart workspace）
├─ third_party/codebase-memory/ # 随 Windows 应用分发的代码索引引擎与许可说明
├─ docs/                        # 工具清单、记忆图谱等专题文档
├─ readme/                      # 详细功能说明与构建运行文档
├─ pubspec.yaml                 # Workspace 根清单
└─ LICENSE                      # Apache License 2.0
```

依赖方向自上而下，领域层不反向依赖 UI 或基础设施：仓储契约定义在 `notemark_core`，实现放在 `notemark_data`，UI 不直接访问数据库。

## 数据位置

启动时按以下优先级解析：

- **内容数据根**：命令行 `--data-root=<路径>` → 环境变量 `NOTEMARK_DATA_ROOT` → `%APPDATA%\Notemark`。
- **AI 配置根**（助手偏好、供应商档案、技能与提示词）：命令行 `--ai-data-root=<路径>` → 环境变量 `NOTEMARK_AI_DATA_ROOT` → `%APPDATA%\com.notemark`。

会话库、Pi 会话文件与原始报文属于空间运行时数据，跟随内容空间目录；因此 AI 配置目录体积稳定，可单独备份或迁移。未显式指定独立 AI 配置根时，与内容数据根同址。

## 快速开始

环境要求：Windows 10/11 x64、Flutter `>=3.47.0`（Dart `^3.13.0`）、Visual Studio 2022（“使用 C++ 的桌面开发”工作负载）、PowerShell 7（`pwsh`）。

```powershell
# 获取依赖（仓库根目录）
dart pub get

# 运行桌面应用
cd apps/notemark_desktop
flutter run -d windows

# 指定数据目录运行
flutter run -d windows -- --data-root=D:\NotemarkData
```

发布构建须开启标识符混淆并携带单文件 Pi worker；`exe` 不能单独分发。生成安装包：

```powershell
apps\notemark_desktop\installer\build-installer.cmd
```

测试在各包目录内运行：纯 Dart 包用 `dart test`，Flutter 包与桌面应用用 `flutter test`。首次构建即使不使用 AI，也需先生成 Pi worker 可执行文件；修改 worker 后须重新构建。

更完整的构建、打包与命令参数说明见 [readme/构建与运行.md](readme/构建与运行.md) 与 [readme/README.md](readme/README.md)。

## 相关文档

- [readme/README.md](readme/README.md) — 功能概览、架构、数据与存储、编辑器与 AGENT 详述
- [readme/构建与运行.md](readme/构建与运行.md) — 环境要求、发布构建、安装包与单文件打包
- [docs/agent-tools.md](docs/agent-tools.md) — AGENT 工具分层与完整清单
- [docs/memory-graph.md](docs/memory-graph.md) — AI 记忆图谱与项目认知
- [CONTEXT.md](CONTEXT.md) — 双链图谱、记忆、项目认知等术语定义

## 许可证

本项目采用 Apache License 2.0，详见 [LICENSE](LICENSE)。
