# Notemark

简体中文 | [English](README.en.md)

Notemark 是一款本地优先的 Windows 桌面知识管理应用，使用 Flutter 构建。笔记、知识库文档、待办与 AI 会话都保存在本机的「数据空间」里，离线可用。仓库采用 Dart Pub Workspace 组织，把领域模型、数据访问、应用状态、富文本编辑器、设计系统与 AI 协议层拆分成独立包，由桌面客户端统一装配。

## 核心特性

- **本地优先、空间隔离**：每个数据空间拥有独立的 SQLite 数据库与附件目录，数据完全留在本地；空间注册表带乐观并发校验。
- **块级 Markdown 编辑器**：标题、列表、表格、代码块、数学公式、Mermaid 图表、批注与大纲；支持失焦自动保存、查找替换、双链插入与 DOCX/PDF 导出。
- **知识组织**：知识库文档（多级文件夹）、笔记（单一根目录）、待办（项目分组与标签筛选）、标签、链接集、双链图谱与全局搜索。
- **多标签工作台**：最多三栏、水平/垂直嵌套分屏；标签可跨栏拖拽移动，支持固定标签、关闭后重开（Ctrl+Shift+T）、Ctrl+Tab 循环与 Ctrl+1..9 定位。
- **基于PI的 AI 助手（AGENT）**：多供应商流式对话、工具调用、MCP 服务、技能、子代理、团队协作、目标与工作清单、运行时记忆与记忆图谱、Token 用量统计。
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
├─ third_party/aoci/            # 随应用发布的 AOCI 认知引擎
├─ docs/                        # 工具清单、记忆图谱等专题文档
├─ wiki/                        # 功能模块、界面功能与能力层清单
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
