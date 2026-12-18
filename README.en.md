# Notemark

English | [简体中文](README.md)

Notemark is a local-first Windows desktop knowledge app: notes, knowledge-base documents, todos and AI conversations live in one workspace, and all data stays on your machine — readable and writable without a network. At its centre is the built-in AGENT: it works on your own material — it can look things up, change them, and run commands for you.

**Who it is for**: people who want their personal knowledge to accumulate in one place, and want an AI that can read that material and help organise and execute.

**How "local-first" works**: each workspace is its own SQLite database plus attachment directory, so switching workspace switches datasets, and backup or migration only touches that directory. Network access happens only when calling an AI model.

## AGENT

The AGENT is the app's built-in AI assistant, not a chat sidebar: its conversation, working directory, permissions and tools are all bound to the current workspace, so it can read your notes and documents — and change them directly.

| Scenario | What the AGENT can do |
| --- | --- |
| Organise knowledge | Read notes, knowledge-base documents, tags, wiki links and attachments; create, edit in place, move, rename and archive; it takes an editor snapshot before touching a body, so it never overwrites what you are editing |
| Handle todos | Query, create and bulk-complete todos, attach notes or documents to them; deletion goes to the recycle bin and can be restored |
| Research and answer | Search files inside the working directory (read/grep/find/ls), fetch page text with web_fetch, then write the conclusion back into a note |
| Explore project code | Search files, symbols and calls with the bundled Codebase Memory engine. View related memories and Git changes in the graph. |
| Split work across agents | Dispatch sub-agents to run independent tasks in parallel; create teams with shared tasks and write scopes; drive multi-round work with goals and a worklist |
| Run commands | Execute one-off commands as background jobs; drive PowerShell / CMD / WSL / SSH in a ConPTY terminal, including full-screen programs such as vim and Claude Code |
| Remember your preferences | Save facts, preferences and decisions you explicitly confirm as memory, filed by project and module, traceable back to the source conversation in the memory graph |

**Models and capabilities**: streaming chat across multiple providers, with model and reasoning effort selectable; MCP services (direct, on-demand retrieval, or scripted access) and skills (SKILL.md, by name or `$skill-name` mention); with many tools available it retrieves on demand, so only the ones used this turn enter the context.

**Permissions and boundaries**: the permissions panel toggles read and write per data domain, plus "remote" and "runtime memory"; every write goes through the permission gate, and UI changes such as themes require reading the current revision and confirming first; sub-agents inherit the tools and permissions visible this turn, but cannot dispatch recursively, create teams, or ask you questions directly.

## Main features

- **Workspaces and local storage**: each workspace is independent and data never leaves the machine; the space registry uses optimistic concurrency checks.
- **Block-based Markdown editor**: headings, lists, tables, code blocks, math formulas, Mermaid diagrams, annotations and outlines; auto-save on blur, find and replace, wiki-link insertion and DOCX/PDF export.
- **Knowledge organisation**: knowledge-base documents (nested folders), notes (single root directory), todos (project grouping and tag filters), tags, link sets, a wiki-link graph and global search.
- **Multi-tab workbench**: up to three columns with horizontally or vertically nested splits; tabs can be dragged across columns, pinned, reopened after close (Ctrl+Shift+T), cycled with Ctrl+Tab and located with Ctrl+1..9.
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
├─ third_party/codebase-memory/ # Code index engine and licensing notes for Windows
├─ docs/                        # Topic docs such as the tool inventory and the memory graph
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
