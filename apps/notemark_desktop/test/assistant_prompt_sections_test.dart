import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_prompt.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  String assemble({
    Set<String> tools = const {},
    bool skills = false,
    bool directMcp = false,
    List<AssistantMcpServerConfig> servers = const [],
  }) => buildAssistantSystemPrompt(
    basePrompt: '自定义说明',
    memoryContext: '',
    runtimeContext: '',
    identityInstruction: '',
    config: const AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: 'test',
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
    ),
    toolNames: tools,
    hasSkills: skills,
    hasDirectMcpTools: directMcp,
    mcpServers: servers,
  );

  test('专用工具选择独立于自定义说明，按资源注入技能和服务策略', () {
    final plain = assemble(tools: {'skill'});
    expect(plain, startsWith('自定义说明\n\n'));
    expect(plain, contains('proactively choose'));
    expect(plain, isNot(contains(skillUsageInstruction)));
    expect(plain, isNot(contains('MCP')));
    final skills = assemble(skills: true);
    expect(skills, contains(skillUsageInstruction));
    expect(skills, contains('using read'));
    expect(skills, isNot(contains('Call skill')));
    expect(skills, isNot(contains('MCP')));
    final byName = assemble(skills: true, tools: {'skill'});
    expect(byName, contains('clearly matches a skill description'));
    expect(byName, contains('read the corresponding SKILL.md completely'));
    expect(byName, contains('Call skill using the exact name from the list'));
    expect(byName, contains('next_offset'));
    expect(byName, isNot(contains('using read')));
    expect(
      desktopToolSpecsByName['skill']!.tool.description,
      contains('skip if already expanded'),
    );
  });

  test('MCP 提供服务别名与实际发现入口，服务说明由 Pi 装配', () {
    const app = AssistantMcpServerConfig(
      name: 'mcp-123',
      displayName: '知识检索',
      command: 'demo',
      exposure: AssistantMcpExposure.deferred,
    );
    const global = AssistantMcpServerConfig(
      name: 'docs',
      description: '按标题查询',
      command: 'docs',
    );
    expect(app.toPayload()!['config'], isNot(contains('description')));
    expect(global.toPayload()!['config'], containsPair('description', '按标题查询'));
    expect(assemble(servers: [global]), isNot(contains('tool_search')));
    final text = assemble(servers: [app, global]);
    expect(text, contains('mcp__mcp_123=知识检索'));
    expect(text, contains('Call tool_search first'));
    expect(text, contains('cannot replace tool search'));
    expect(text, contains('next request\'s tool list'));
    expect(text, isNot(contains('按标题查询')));
    expect(text, isNot(contains('codemode')));
    expect(text, isNot(contains(skillUsageInstruction)));
  });

  test('检索与脚本提示按服务模式组合，宿主直连与 Pi 共用一条选择规则', () {
    const scripts = AssistantMcpServerConfig(
      name: 'scripts',
      command: 'demo',
      exposure: AssistantMcpExposure.codemode,
    );
    const docs = AssistantMcpServerConfig(
      name: 'docs',
      command: 'docs',
      exposure: AssistantMcpExposure.deferred,
    );
    final scriptOnly = assemble(servers: [scripts]);
    expect(scriptOnly, contains('searchTools() inside codemode'));
    expect(scriptOnly, isNot(contains('tool_search')));
    final mixed = assemble(directMcp: true, servers: [scripts, docs]);
    expect('prefer the relevant MCP'.allMatches(mixed), hasLength(1));
    expect(mixed, contains('search before call'));
    expect(mixed, contains('scripted call'));
    expect(mixed, contains('tool_search'));
    expect(mixed, contains('codemode'));
    final directOnly = assemble(directMcp: true);
    expect(directOnly, contains('prefer the relevant MCP'));
    expect(directOnly, isNot(contains('tool_search')));
    expect(directOnly, isNot(contains('codemode')));
  });

  test('终端不承诺自动唤醒，派发与阻塞等待只给一套规则', () {
    expect(assemble(tools: {'terminal_open'}), isNot(contains('await notification')));
    final dispatch = assemble(tools: {'sub_agent'});
    expect(dispatch, contains('await notification'));
    expect(dispatch, isNot(contains('blocking wait')));
    final wait = assemble(tools: {'sub_agent', 'wait_agent'});
    expect('await notification'.allMatches(wait), hasLength(1));
    expect(wait, contains('single bounded blocking wait'));
  });

  test('业务组沿用数据域，权限和手动禁用先于发现，常驻入口不分组', () {
    for (final spec in desktopToolSpecs) {
      if (spec.dataAccess case final access?) {
        expect(spec.tool.discoveryGroup, access.domain.label, reason: spec.name);
      }
    }
    final visible = availableDesktopTools(
      const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: '',
        model: 'test',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        toolSearchEnabled: true,
        disabledToolNames: {'read_theme'},
        dataPermissions: AssistantDataPermissions(
          read: {AssistantDataDomain.notes},
          write: {},
        ),
      ),
    );
    final groups = {for (final tool in visible) tool.name: tool.discoveryGroup};
    expect(groups['read_notes'], '笔记');
    expect(groups['list_attachments'], '附件');
    expect(groups['read_conversation_history'], '会话');
    for (final name in ['write_note', 'read_todos', 'read_theme', 'write_theme']) {
      expect(groups.containsKey(name), isFalse, reason: name);
    }
    for (final name in [
      'skill', 'ask_user_question', 'worklist_write', 'sub_agent',
      'team.snapshot', 'job_kill', 'manage_file',
    ]) {
      expect(groups, containsPair(name, null));
    }
  });

  test('只有接受正文快照的工具触发版本检查，多个入口只注入一次', () {
    for (final tool in desktopAssistantTools) {
      final needsSnapshot = tool.parameters.toString().contains(
        'snapshot_token',
      );
      expect(
        assemble(tools: {tool.name}).contains(writeSafetyInstruction),
        needsSnapshot,
        reason: tool.name,
      );
    }
    final text = assemble(tools: {'write_notes', 'edit_library_item'});
    expect(writeSafetyInstruction.allMatches(text), hasLength(1));
    expect(text, contains('re-read on conflict'));
    expect(text, contains('do not modify if the version cannot be read or verified'));
  });

  test('应用删除与工作区文件删除的恢复说明各自对应实际操作', () {
    String description(String name) =>
        desktopToolSpecsByName[name]!.tool.description;
    for (final name in ['manage_note', 'manage_library_item', 'todo_update']) {
      expect(description(name), contains('recycle bin'), reason: name);
      expect(description(name), contains('desktop app'), reason: name);
      expect(description(name), isNot(contains('irreversible')), reason: name);
    }
    expect(description('manage_file'), contains('deletion is irreversible'));
    expect(description('read_todos'), contains('Query the todo list'));
    expect(description('worklist_write'), contains('worklist'));
  });

  test('文件来源说明按读取和写入权限分别注入', () {
    final readOnly = builtinFileInstructions(['read']).join('\n');
    expect(readOnly, contains('FileState'));
    expect(readOnly, contains('self (this turn)'));
    expect(readOnly, isNot(contains('FileConflict')));
    final editable = builtinFileInstructions(['read', 'edit', 'write'])
        .join('\n');
    expect(editable, contains('On FileConflict, re-read first'));
    expect(builtinFileInstructions([]), isEmpty);
  });

  test('文件规则只保留各自行为约定', () {
    expect(fileReadInstruction, contains('Use read'));
    expect(fileReadInstruction, contains('in chunks'));
    expect(fileWriteInstruction, contains('Read an existing file'));
    expect(fileEditInstruction, contains('match uniquely'));
    expect(fileFindInstruction, contains('Use find'));
    expect(fileGrepInstruction, contains('Use grep'));
  });

  test('工作清单规则只登记本轮步骤', () {
    expect(planToolInstruction, contains('completing the current task'));
    expect(planToolInstruction, contains('only one item in progress at a time'));
  });

  test('子代理派发只保留并发、边界和结果收集', () {
    final String persistent = subAgentDelegationInstructionFor(
      canPersist: true,
    );
    expect(persistent, contains('independent, parallelizable'));
    expect(persistent, contains('persistent members'));
    expect(persistent, contains('file conflicts'));
    expect(subAgentDelegationInstructionFor(), isNot(contains('persistent members')));
    expect(AssistantSubAgentSpec.defaultSystemPrompt, contains('final report'));
  });

  test('团队角色包含协作规则且成员不引用负责人工具', () {
    expect(teamLeadInstruction, contains('team lead'));
    expect(teamLeadInstruction, contains('Assigning a task does not mean the member has started'));
    expect(teamLeadInstruction, contains('non-overlapping write scopes'));
    expect(teamMemberInstruction, contains('team member'));
    expect(teamMemberInstruction, contains('do not reassign tasks'));
    expect(teamMemberInstruction, isNot(contains('team.mode')));
    expect(teamMemberInstruction, isNot(contains('sub_agent')));
  });

  test('只有终端时提示核实命令结果、接管只读与输入限制', () {
    final text = assemble(tools: {'terminal_open', 'terminal_send'});
    expect(text, contains('terminal_send only sends input; confirm command results separately'));
    expect(text, contains('After user takeover, switch to read-only'));
    expect(text, contains('Do not enter passwords, verification codes, or keys'));
    expect(text, isNot(contains('job_start')));
  });

  test('后台任务与终端共用一段跨工具策略', () {
    expect(backgroundExecutionInstruction, contains('background jobs'));
    expect(backgroundExecutionInstruction, contains('persistent terminal'));
    expect(backgroundExecutionInstruction, isNot(contains('non-zero exit code')));
    expect(backgroundExecutionInstruction, contains('After user takeover, stay read-only'));
    expect(backgroundExecutionInstruction, contains('do not repeatedly reopen'));
  });

  test('等待策略只保留一套三档判据', () {
    expect(waitPolicyInstruction, contains('Continue independent work when available'));
    expect(waitPolicyInstruction, contains('end this turn'));
    expect(waitPolicyInstruction, contains('single bounded blocking wait'));
    expect(waitPolicyInstruction, contains('do not poll status'));
    expect(waitPolicyInstruction, isNot(contains('job_output')));
    expect(waitPolicyInstruction, isNot(contains('wait_agent')));
  });

  test('统一装配器按规范顺序注入并按实际工具裁剪', () {
    const String basePrompt =
        '用户全局提示词\n\n<system-reminder>项目规则</system-reminder>\n';
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: 'test',
      maxTokens: 4096,
      allowWrites: true,
      mode: AssistantPermissionMode.fullAccess,
    );
    final String prompt = buildAssistantSystemPrompt(
      basePrompt: basePrompt,
      memoryContext: '记忆上下文',
      runtimeContext: '运行时事实',
      identityInstruction: '身份事实',
      config: config,
      toolNames: const <String>{
        'read',
        'grep',
        'find',
        'write_note',
        'worklist_write',
        'job_start',
        'job_output',
        'terminal_open',
        'sub_agent',
        'team.create_team',
        'team.snapshot',
        'team.create_task',
        'send_message',
        'list_agents',
        'wait_agent',
      },
      roleInstruction: teamLeadInstruction,
    );

    expect(prompt.substring(0, basePrompt.length), basePrompt);
    expect(prompt, contains('身份事实'));
    expect(prompt, contains('运行时事实'));
    expect(prompt, contains(teamLeadInstruction.trim()));
    expect(prompt, contains(dataAndToolBoundaryInstruction.trim()));
    expect(prompt, contains(writeSafetyInstruction.trim()));
    expect(prompt, contains(autonomousWorkInstruction.trim()));
    expect(prompt, contains(planToolInstruction.trim()));
    expect(prompt, isNot(contains('文件工具路由')));
    expect(prompt, contains(commandToolInstruction.trim()));
    expect(prompt, contains(backgroundExecutionInstruction.trim()));
    expect(prompt, contains(waitPolicyInstruction.trim()));
    expect(prompt, endsWith('记忆上下文'));
    expect(prompt, isNot(contains('codebase-memory')));
    expect(joinPromptSections(<String>['同一段', '同一段']), '同一段');
  });
}
