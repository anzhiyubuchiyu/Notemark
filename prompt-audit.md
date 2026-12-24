# NoteMark Agent 提示词位置索引

本文件仅记录 NoteMark 宿主与 Pi Worker 组装提示词、工具描述和运行时消息模板的源码位置，不含提示词正文；具体内容与条件以对应源码为准。

## 1. 组装与注入入口

| 职责 | 源码位置 |
| --- | --- |
| 主对话、子代理、团队共用提示词入口 | [assistant_service.dart:37](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L37) |
| 系统提示词装配与注入顺序 | [assistant_prompt.dart:9](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L9-L88) |
| 运行中撤权后重算宿主提示词（`AssistantLivePrompt.restrict`） | [assistant_prompt.dart:168](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L168-L186) |
| 段落去空与去重（`joinPromptSections`） | [assistant_prompt.dart:205](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L205-L217) |
| 宿主绑定与动态上下文注入（`_bindPrompt`） | [assistant_service.dart:3590](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3590-L3651) |
| 写入 Pi `customPrompt` | [runtime.mjs:602](packages/notemark_pi_worker/src/runtime.mjs#L602) |
| 撤权后投影替换（`restrictedContext`） | [pi_session.mjs:220](packages/notemark_pi_worker/src/pi_session.mjs#L220-L253) |

## 2. 系统提示词段落

| 段落 | 源码位置 |
| --- | --- |
| 全局指令读取（`loadInstructions`） | [assistant_service.dart:2356](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L2356-L2360) |
| 全局指令默认兜底（`defaultSystemPrompt`） | [assistant_service.dart:1893](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1893-L1895) |
| 全局指令与项目规则拼接（`loadSystemPrompt`） | [assistant_service.dart:2384](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L2384-L2392) |
| 项目规则加载与包装（`loadProjectRules`） | [project_rules.dart:36](apps/notemark_desktop/lib/features/assistant/project_rules.dart#L36-L135) |
| 数据与工具总则（`dataAndToolBoundaryInstruction`） | [assistant_prompt.dart:91](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L91-L93) |
| 技能选择与读取规则（`skillUsageInstruction` 及按名/`read` 分支） | [assistant_prompt.dart:95](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L95-L99)、[assistant_prompt.dart:54](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L54-L60) |
| MCP 选择策略、调用方式与显示名映射（`mcpUsageInstruction`） | [assistant_prompt.dart:102](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L102-L121)、[assistant_prompt.dart:61](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L61-L62) |
| 可读/可写应用数据域 | [assistant_prompt.dart:28](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L28-L38)、[assistant_prompt.dart:63](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L63-L64) |
| 正文写入约束（`_bodyEditors`、`writeSafetyInstruction`） | [assistant_prompt.dart:124](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L124-L136)、[assistant_prompt.dart:65](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L65) |
| 根代理与子代理身份、通信及增量汇报（`agentIdentityInstruction`） | [assistant_tools.dart:113](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L113-L147) |
| 子代理默认任务规则（`AssistantSubAgentSpec.defaultSystemPrompt`） | [sub_agent.dart:48](packages/notemark_ai/lib/src/sub_agent.dart#L48-L51) |
| 子代理角色组装（`runSubAgent`） | [assistant_service.dart:3902](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3902-L3921) |
| 团队负责人规则（`teamLeadInstruction`） | [assistant_tools.dart:101](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L101-L103) |
| 团队成员规则（`teamMemberInstruction`） | [assistant_tools.dart:106](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L106-L108) |
| 团队角色组装 | [assistant_service.dart:7517](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7517-L7536) |
| 多步骤长任务（`autonomousWorkInstruction`） | [command_tool_status.dart:76](packages/notemark_ai/lib/src/command_tool_status.dart#L76)、[assistant_prompt.dart:66](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L66) |
| 工作清单（`planToolInstruction`） | [assistant_tools.dart:98](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L98)、[assistant_prompt.dart:67](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L67) |
| 子代理派发（`subAgentDelegationInstructionFor`） | [sub_agent.dart:55](packages/notemark_ai/lib/src/sub_agent.dart#L55-L58)、[assistant_prompt.dart:76](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L76-L81) |
| 等待策略（`waitPolicyInstruction` 及无等待入口分支） | [command_tool_status.dart:63](packages/notemark_ai/lib/src/command_tool_status.dart#L63-L65)、[assistant_prompt.dart:82](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L82-L85) |
| 内置文件工具约定（`builtinFileInstructions`） | [assistant_prompt.dart:191](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L191-L202)、[command_tool_status.dart:56](packages/notemark_ai/lib/src/command_tool_status.dart#L56-L60) |
| `FileState` / `FileConflict` 来源标记生成 | [concurrency.mjs:71](packages/notemark_pi_worker/src/concurrency.mjs#L71-L84) |
| 命令执行约定（`commandToolInstruction`） | [command_tool_status.dart:52](packages/notemark_ai/lib/src/command_tool_status.dart#L52-L53)、[assistant_prompt.dart:69](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L69) |
| 后台任务与持久终端（`backgroundExecutionInstruction` 及单能力分支） | [command_tool_status.dart:68](packages/notemark_ai/lib/src/command_tool_status.dart#L68-L73)、[assistant_prompt.dart:70](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L70-L75) |
| 运行时记忆保存规则（`_runtimeMemoryInstruction`） | [assistant_service.dart:1864](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1864-L1866)、[assistant_service.dart:3633](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3633) |
| 记忆模块清单（`_memoryModuleInstruction`） | [assistant_service.dart:1869](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1869-L1874)、[assistant_service.dart:3635](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3635) |
| 不可用 MCP 与项目认知提示（`_openMcpSession`） | [assistant_service.dart:8165](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L8165-L8176)、[assistant_service.dart:3636](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3636-L3638) |
| 项目认知工具指引（`CodebaseProject.guidance`） | [codebase_runtime.dart:291](apps/notemark_desktop/lib/features/assistant/codebase_runtime.dart#L291-L301)、[assistant_service.dart:3639](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3639-L3646) |
| 运行时环境事实（`_runtimeContextInstruction`） | [assistant_service.dart:3656](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3656-L3668) |
| Pi `windows_shell` 段落 | [runtime.mjs:613](packages/notemark_pi_worker/src/runtime.mjs#L613-L618) |
| Pi `codemode_limits` 段落 | [runtime.mjs:619](packages/notemark_pi_worker/src/runtime.mjs#L619-L621) |
| Pi `direct_mcp` 段落（`directMcpSection`） | [capability_discovery.mjs:101](packages/notemark_pi_worker/src/capability_discovery.mjs#L101-L111)、[runtime.mjs:622](packages/notemark_pi_worker/src/runtime.mjs#L622-L623) |
| Pi `notemark_tools` 按需工具组段落（`configureHostGroups`） | [capability_discovery.mjs:88](packages/notemark_pi_worker/src/capability_discovery.mjs#L88-L98) |

## 3. 工具提示词

桌面工具目录、按需注册与名称规范化入口：

- `desktopToolSpecs` 目录起点：[assistant_tool_catalog.dart:318](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L318)
- `AssistantToolSpec` 过滤与可见性（`unavailableReason` / `visibleTool`）：[assistant_tool_catalog.dart:37](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L37-L136)
- `load_tool_group` 定义（`groupToolDefinition`）：[tools.mjs:26](packages/notemark_pi_worker/src/tools.mjs#L26-L50)
- 延迟注册封装（`hostToolDefinition`）：[tools.mjs:53](packages/notemark_pi_worker/src/tools.mjs#L53-L69)
- 工具名规范化（`baseWireToolName` / `wireToolName`）：[runtime.mjs:235](packages/notemark_pi_worker/src/runtime.mjs#L235-L238)、[runtime.mjs:351](packages/notemark_pi_worker/src/runtime.mjs#L351-L369)

### 3.1 宿主工具描述位置

| 分类 / 工具 | 源码位置 |
| --- | --- |
| 笔记与知识库（`_contentTools`：`read_notes`、`read_note`、`create_note`、`write_note`、`edit_note`、`note_block`、`manage_note` 及 `*_library*`） | [assistant_tool_catalog.dart:203](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L203-L315) |
| `write_notes` | [assistant_tool_catalog.dart:321](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L321-L335) |
| `list_tags` / `tag_update` | [assistant_tool_catalog.dart:336](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L336-L347) |
| `search_links` / `link_update` | [assistant_tool_catalog.dart:349](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L349-L364) |
| `read_todos` / `todo_update` | [assistant_tool_catalog.dart:366](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L366-L408) |
| 记忆工具（`_memoryTools`：`read_memory_graph`、`search_memory_graph`、`list_memory_modules`、`initialize_memory_modules`、`remember_memory`、`write_memory_graph`） | [assistant_tool_catalog.dart:417](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L417-L473) |
| `terminal_open` / `terminal_read` / `remote_file` 构造器 | [assistant_tool_catalog.dart:492](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L492-L547) |
| `current_time` | [assistant_tool_catalog.dart:551](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L551) |
| `web_fetch` | [assistant_tool_catalog.dart:553](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L553-L557) |
| `skill` | [assistant_tool_catalog.dart:559](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L559-L564) |
| `list_attachments` | [assistant_tool_catalog.dart:566](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L566-L575) |
| `manage_file` | [assistant_tool_catalog.dart:577](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L577-L585) |
| `list_conversations` | [assistant_tool_catalog.dart:587](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L587-L601) |
| `search_conversation_history` | [assistant_tool_catalog.dart:603](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L603-L632) |
| `read_conversation_history` | [assistant_tool_catalog.dart:634](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L634-L661) |
| `manage_conversation` | [assistant_tool_catalog.dart:663](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L663-L672) |
| `write_instructions` | [assistant_tool_catalog.dart:674](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L674-L680) |
| `read_theme` / `write_theme` | [assistant_tool_catalog.dart:681](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L681-L699) |
| `show_result_card` | [assistant_tool_catalog.dart:701](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L701-L706) |
| `terminal_send` / `terminal_close` | [assistant_tool_catalog.dart:710](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L710-L728) |
| `job_start` / `job_output` / `job_kill` | [assistant_tool_catalog.dart:730](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L730-L762) |
| `ask_user_question` | [assistant_tool_catalog.dart:788](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L788-L808) |
| `create_goal` / `get_goal` / `update_goal` | [assistant_tool_catalog.dart:810](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L810-L835) |
| `worklist_read` / `worklist_write` | [assistant_tool_catalog.dart:836](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L836-L852) |
| 团队工具（`team.snapshot`、`team.create_team`、`team.manage_member`、`team.create_task`、`team.update_task`、`team.update_goal`、`team.mode`） | [assistant_tool_catalog.dart:853](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L853-L935) |
| 代理工具（`list_agents`、`send_message`、`sub_agent`、`agent_result`、`interrupt_agent`、`wait_agent`） | [assistant_tool_catalog.dart:936](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L936-L987) |

### 3.2 项目认知与外部 MCP

| 职责 | 源码位置 |
| --- | --- |
| `codebase_*` 查询表与工具挂接 | [codebase_runtime.dart:271](apps/notemark_desktop/lib/features/assistant/codebase_runtime.dart#L271-L283)、[codebase_runtime.dart:358](apps/notemark_desktop/lib/features/assistant/codebase_runtime.dart#L358-L381) |
| MCP 服务配置与暴露模式（`AssistantMcpServerConfig`） | [pi_runtime_options.dart:7](packages/notemark_ai/lib/src/pi_runtime_options.dart#L7-L85) |
| 应用显示名与 Pi 服务映射（`_piMcpServers`） | [assistant_service.dart:8330](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L8330-L8355) |
| Worker MCP / `codemode` / `tool_search` 扩展装配 | [extensions.mjs:39](packages/notemark_pi_worker/src/extensions.mjs#L39-L160) |

## 4. 技能目录与发现

| 职责 | 源码位置 |
| --- | --- |
| 内置技能注册（`builtInFiles`） | [assistant_service.dart:1126](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1126-L1128) |
| 技能根优先级与工作区查找（`_skillRoots`、`_workspaceSkillRoots`） | [assistant_service.dart:1775](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1775-L1849) |
| 技能目录发现与去重（`AssistantSkillCatalog`） | [skill_catalog.dart:35](packages/notemark_ai/lib/src/skill_catalog.dart#L35-L148) |
| 隐式选择策略与 MCP 依赖解析（`skillPolicy`、`applySkillPolicies`） | [capability_discovery.mjs:9](packages/notemark_pi_worker/src/capability_discovery.mjs#L9-L51) |
| 技能目录渲染与预算（`configureSkillCatalog`） | [capability_discovery.mjs:71](packages/notemark_pi_worker/src/capability_discovery.mjs#L71-L85) |
| `$技能名` 识别与正文注入（`mentionedSkills`、`TurnSkillMentions`） | [capability_discovery.mjs:118](packages/notemark_pi_worker/src/capability_discovery.mjs#L118-L169)、[runtime.mjs:1172](packages/notemark_pi_worker/src/runtime.mjs#L1172-L1174) |
| 按名分页续读（`readByName`、`_contentOf`） | [skill_catalog.dart:46](packages/notemark_ai/lib/src/skill_catalog.dart#L46)、[skill_catalog.dart:175](packages/notemark_ai/lib/src/skill_catalog.dart#L175-L218) |

## 5. 运行时消息模板

| 模板 | 源码位置 |
| --- | --- |
| 历史记忆 | [assistant_service.dart:854](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L854)、[assistant_service.dart:6373](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6373) |
| 工具轮补充记忆 | [assistant_service.dart:6669](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6669) |
| 队友消息 / 团队初始事件 | [assistant_service.dart:6635](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6635)、[assistant_service.dart:7437](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7437) |
| 团队补充消息 | [assistant_service.dart:7616](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7616) |
| 子代理附件提示 | [assistant_service.dart:3893](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3893) |
| 子代理结束通知 | [assistant_service.dart:4033](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L4033) |
| 成员直达消息 | [assistant_service.dart:4174](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L4174) |
| 代理消息注入 | [assistant_service.dart:6012](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6012) |
| 时间上下文与节流（`minInterval`、`readingFor`） | [assistant_time_context.dart:7](apps/notemark_desktop/lib/features/assistant/assistant_time_context.dart#L7-L36) |
| 能力变更通知（`capabilityNoticeText`、`notifyCapabilityChange`） | [runtime.mjs:114](packages/notemark_pi_worker/src/runtime.mjs#L114-L131)、[runtime.mjs:1000](packages/notemark_pi_worker/src/runtime.mjs#L1000-L1052) |
| 重建会话 MCP 通知基线（`pendingMcp`） | [pi_session.mjs:144](packages/notemark_pi_worker/src/pi_session.mjs#L144-L176) |
| 空回复自动重试提示（`EMPTY_RESPONSE_RETRY_PROMPT`） | [runtime.mjs:158](packages/notemark_pi_worker/src/runtime.mjs#L158-L160)、[runtime.mjs:1220](packages/notemark_pi_worker/src/runtime.mjs#L1220-L1223) |
| 文件冲突替换文本 | [runtime.mjs:389](packages/notemark_pi_worker/src/runtime.mjs#L389) |
| 取消 `codemode` 写入后的核对提示（`noteCancelledWrites`） | [pi_session.mjs:53](packages/notemark_pi_worker/src/pi_session.mjs#L53-L63) |

## 6. 不纳入本文

- 用户全局提示词正文。
- `AGENTS.md`、`CLAUDE.md`、`.local.md` 正文。
- `SKILL.md` 正文。
- 用户 MCP 服务自己的说明与工具 schema。
- Codebase Memory 的查询工具定义与说明。
- Pi 内置工具说明与官方扩展提示词（`codemode`、`tool_search` 等）。
