# Notemark

English | [简体中文](README.md)

Notemark is a local-first Windows desktop knowledge management app built with Flutter. Notes, knowledge-base documents, todos and AI conversations all live in on-device "spaces", so it works offline. The repository is organised as a Dart Pub Workspace: domain models, data access, application state, the rich-text editor, the design system and the AI protocol layer are separate packages assembled by the desktop client.

## Highlights

- **Local-first, space isolation**: every space owns its own SQLite database and attachment directory, so data never leaves the machine; the space registry uses optimistic concurrency checks.
- **Block-based Markdown editor**: headings, lists, tables, code blocks, math formulas, Mermaid diagrams, annotations and outlines; auto-save on blur, find and replace, wiki-link insertion and DOCX/PDF export.
- **Knowledge organisation**: knowledge-base documents (nested folders), notes (single root directory), todos (project grouping and tag filters), tags, link sets, a wiki-link graph and global search.
- **Multi-tab workbench**: up to three columns with horizontally or vertically nested splits; tabs can be dragged across columns, pinned, reopened after close (Ctrl+Shift+T), cycled with Ctrl+Tab and located with Ctrl+1..9.
- **PI-based AI assistant (AGENT)**: streaming chat across multiple providers, tool calls, MCP services, skills, sub-agents, team collaboration, goals and worklists, runtime memory and memory graph, and token usage statistics.
- **Background jobs and a real terminal**: the AGENT can run commands as asynchronous background jobs; the terminal is built on Windows ConPTY and supports PowerShell / CMD / WSL and SSH, including full-screen programs such as vim and less.
- **Data and attachments**: JSONL / ZIP / Markdown import and export, space backup and restore, attachment reference scanning and a recycle bin (soft delete, restorable).
- **Appearance**: light and dark themes with custom theme JSON, font and font-size settings, system tray and notifications.

## Screenshots

| Workbench home | Memory graph |
|:---:|:---:|
| ![Workbench home: search, quick start, recent items and todo overview](image/工作台首页.png) | ![Memory graph: object catalogue and relationship overview of AI memory](image/记忆图谱.png) |
| **Terminal** | **AGENT interface** |
| ![Terminal: a ConPTY-based PowerShell session that can run full-screen programs](image/终端.png) | ![AGENT interface: new-session input, model selection and permission status](image/agent界面.png) |
| **Theme library** | **Todos and search** |
| ![Theme library: light and dark palettes of the built-in themes](image/主题库.png) | ![Todos and search: the global search overlay inside a task panel](image/待办与搜索.png) |

## Tech stack

| Area | Choice |
| --- | --- |
| Language / framework | Dart `^3.13.0`, Flutter `>=3.47.0` (Windows x64) |
| State management / routing | Riverpod 3, go_router |
| Local storage | SQLite (`sqlite3`, native library shipped through build hooks) |
| Desktop capabilities | `nativeapi` + `nativeapi_flutter` (window/tray/displays), `local_notifier`, Windows ConPTY (`dart:ffi`) |
| Secure storage | `flutter_secure_storage` plus an encrypted credential store |
| Rich text | In-house block editing core, `flutter_math_fork`, code highlighting, native Mermaid rendering |
| AI runtime | Node child process `notemark_pi_worker`, talking to the desktop app over a private stdio IPC |

## Repository layout

```
.
├─ apps/notemark_desktop/       # Windows desktop client: pages, workbench, infrastructure adapters, startup wiring
├─ packages/
│  ├─ notemark_core/            # Pure domain layer: models, ports, repository contracts, routing and workbench models
│  ├─ notemark_data/            # Data layer: SQLite schema, repository implementations, space sessions, import/export
│  ├─ notemark_application/     # Application layer: Riverpod controllers, providers, space orchestration
│  ├─ notemark_richtext/        # Block-level rich-text editor core and rendering widgets (including Mermaid)
│  ├─ notemark_design_system/   # Design system: themes, tokens, widgets, fonts and icons
│  ├─ notemark_ai/              # AI protocol layer: Pi gateway, tools, MCP, sub-agents, memory
│  ├─ notemark_diagnostics/     # Diagnostics: in-memory log aggregation
│  └─ notemark_pi_worker/       # Node child process: AGENT runtime host (not part of the Dart workspace)
├─ third_party/aoci/            # AOCI cognition engine shipped with the app
├─ docs/                        # Topic docs such as the tool inventory and the memory graph
├─ wiki/                        # Inventories of feature modules, UI functions and capability layers
├─ readme/                      # Detailed feature notes and build/run documentation
├─ pubspec.yaml                 # Workspace root manifest
└─ LICENSE                      # Apache License 2.0
```

Dependencies point downwards, and the domain layer never depends on UI or infrastructure in reverse: repository contracts live in `notemark_core`, implementations in `notemark_data`, and the UI never touches the database directly.

## Data locations

Resolved at startup in this order:

- **Content data root**: command line `--data-root=<path>` → environment variable `NOTEMARK_DATA_ROOT` → `%APPDATA%\Notemark`.
- **AI configuration root** (assistant preferences, provider profiles, skills and prompts): command line `--ai-data-root=<path>` → environment variable `NOTEMARK_AI_DATA_ROOT` → `%APPDATA%\com.notemark`.

Conversation libraries, Pi session files and raw wire payloads are space runtime data and follow the content space directory, so the AI configuration directory stays small and can be backed up or moved on its own. When no separate AI configuration root is given, it shares the location of the content data root.

## Getting started

Requirements: Windows 10/11 x64, Flutter `>=3.47.0` (Dart `^3.13.0`), Visual Studio 2022 with the "Desktop development with C++" workload, and PowerShell 7 (`pwsh`).

```powershell
# Fetch dependencies (repository root)
dart pub get

# Run the desktop app
cd apps/notemark_desktop
flutter run -d windows

# Run with a specific data directory
flutter run -d windows -- --data-root=D:\NotemarkData
```

Release builds must enable identifier obfuscation and ship the single-file Pi worker; the `exe` cannot be distributed on its own. To build the installer:

```powershell
apps\notemark_desktop\installer\build-installer.cmd
```

Tests run inside each package: pure Dart packages use `dart test`, Flutter packages and the desktop app use `flutter test`. The first build must generate the Pi worker executable even if you never use AI; rebuild it after changing the worker.

For complete build, packaging and command-line options see [readme/构建与运行.md](readme/构建与运行.md) and [readme/README.md](readme/README.md) (both in Chinese).

## Documentation

- [readme/README.md](readme/README.md) — feature overview, architecture, data and storage, editor and AGENT details (Chinese)
- [readme/构建与运行.md](readme/构建与运行.md) — requirements, release build, installer and single-file packaging (Chinese)
- [docs/agent-tools.md](docs/agent-tools.md) — AGENT tool layers and the full inventory (Chinese)
- [docs/memory-graph.md](docs/memory-graph.md) — AI memory graph and project cognition (Chinese)
- [CONTEXT.md](CONTEXT.md) — glossary for the wiki-link graph, memory and project cognition (Chinese)

## License

This project is licensed under the Apache License 2.0; see [LICENSE](LICENSE).
