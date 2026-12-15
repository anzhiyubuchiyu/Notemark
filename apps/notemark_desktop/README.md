# notemark_desktop

Notemark 桌面端（Flutter，Windows）。

## AI 运行链

聊天由 `packages/notemark_pi_worker` 的 Pi worker 承担完整 Agent 会话：模型调用、工具循环、自动压缩与重试都在 Pi 侧。Flutter 通过私有 stdio IPC 传递会话标识、本轮输入与业务注入，并接收流式文本、工具活动与用量。

- 宿主在空间的 Pi 目录下按会话标识指定 `sessions/notemark/<SHA-256>.jsonl`。Pi 负责创建与恢复会话上下文。
- SQLite 保存聊天展示、记忆、目标、提案等领域数据；清空上下文与删除会话会重置对应 Pi 会话。
- Pi 内置文件和命令工具使用本轮工作目录。普通 MCP、工具检索、模板和斜杠技能展开由 Pi 提供。宿主负责业务工具授权与执行、技能来源、记忆和目标调度。详见 [工具职责与分层](../../docs/agent-tools.md)。
- 聊天支持图片输入与附件；不提供图像生成与编辑。

## Getting Started

```powershell
flutter pub get
flutter run -d windows
```

Windows 构建前置：`super_native_extensions` 由 Cargokit 在 CMake 阶段用 Rust 工具链编译，需要 `rustup` 安装 stable-x86_64-pc-windows-msvc。仓库根 `.cargo/config.toml` 固定了 crates 镜像与 HTTP 超时，依赖下载中断后重新执行构建即可续用已下载的 crate。

日常使用请运行 Release 产物 `build\windows\x64\runner\Release\notemark_desktop.exe`；Debug 构建用于开发调试，JIT 与调试引擎的 CPU、内存开销明显更高。

发布构建：

```powershell
flutter build windows --release
```

Pi worker 以单一可执行文件随程序发布到 `Release/notemark_pi_worker/notemark_pi_worker.exe`：Node 运行时、worker bundle 与运行资源（QuickJS wasm、脚本沙箱入口、图片缩放用的 photon wasm）收在同一个 exe 内，源码不以明文落盘。启动器把资源还原到进程私有的临时目录，按依赖链的解析规则布置后再加载。见 `windows/CMakeLists.txt` 与 `packages/notemark_pi_worker/scripts/build-sea.mjs`。

开发态直接跑 bundle 时，`packages/notemark_pi_worker/scripts/bundle.mjs` 会把 photon 的 `photon_rs_bg.wasm` 复制到 `dist/` 并给 ESM 产物补出 `__filename`/`__dirname`；两者缺一，图片都会被静默降级成文本提示。

生成安装包（需要 Inno Setup 6.5+）：

```powershell
pwsh -File installer\build-installer.ps1
```

脚本默认先执行发布构建，再从 `pubspec.yaml` 取版本号，产物为 `dist\Notemark-<版本>-setup.exe`。已有 Release 时加 `-SkipBuild` 只重编安装包。安装按当前用户进行，不需要管理员权限，卸载保留用户数据。

测试：

```powershell
flutter test
```
