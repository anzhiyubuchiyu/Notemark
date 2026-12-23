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
    expect(plain, contains('主动选用'));
    expect(plain, isNot(contains(skillUsageInstruction)));
    expect(plain, isNot(contains('MCP')));
    final skills = assemble(skills: true);
    expect(skills, contains(skillUsageInstruction));
    expect(skills, contains('用 read 读取'));
    expect(skills, isNot(contains('调用 skill')));
    expect(skills, isNot(contains('MCP')));
    final byName = assemble(skills: true, tools: {'skill'});
    expect(byName, contains('任务明确匹配技能描述'));
    expect(byName, contains('执行任务前读完相应 SKILL.md'));
    expect(byName, contains('用 skill 按清单中的确切名称读取'));
    expect(byName, contains('next_offset'));
    expect(byName, isNot(contains('用 read 读取')));
    expect(
      desktopToolSpecsByName['skill']!.tool.description,
      contains('已展开则跳过'),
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
    expect(text, contains('须先调用 tool_search'));
    expect(text, contains('不可替代工具检索'));
    expect(text, contains('从下一次请求的工具列表中'));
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
    expect(scriptOnly, contains('codemode 中的 searchTools()'));
    expect(scriptOnly, isNot(contains('tool_search')));
    final mixed = assemble(directMcp: true, servers: [scripts, docs]);
    expect('优先用相关 MCP'.allMatches(mixed), hasLength(1));
    expect(mixed, contains('检索后调用'));
    expect(mixed, contains('脚本调用'));
    expect(mixed, contains('tool_search'));
    expect(mixed, contains('codemode'));
    final directOnly = assemble(directMcp: true);
    expect(directOnly, contains('优先用相关 MCP'));
    expect(directOnly, isNot(contains('tool_search')));
    expect(directOnly, isNot(contains('codemode')));
  });

  test('终端不承诺自动唤醒，派发与阻塞等待只给一套规则', () {
    expect(assemble(tools: {'terminal_open'}), isNot(contains('等通知唤醒')));
    final dispatch = assemble(tools: {'sub_agent'});
    expect(dispatch, contains('等通知唤醒'));
    expect(dispatch, isNot(contains('阻塞等待')));
    final wait = assemble(tools: {'sub_agent', 'wait_agent'});
    expect('等通知唤醒'.allMatches(wait), hasLength(1));
    expect(wait, contains('一次带超时的阻塞等待'));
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
    expect(text, contains('冲突先重读'));
    expect(text, contains('无法读取或核实版本则不修改'));
  });

  test('应用删除与工作区文件删除的恢复说明各自对应实际操作', () {
    String description(String name) =>
        desktopToolSpecsByName[name]!.tool.description;
    for (final name in ['manage_note', 'manage_library_item', 'todo_update']) {
      expect(description(name), contains('移入回收站'), reason: name);
      expect(description(name), contains('桌面端恢复'), reason: name);
      expect(description(name), isNot(contains('不可恢复')), reason: name);
    }
    expect(description('manage_file'), contains('删除操作不可恢复'));
    expect(description('read_todos'), contains('查询待办列表'));
    expect(description('worklist_write'), contains('本轮工作清单'));
  });

  test('文件来源说明按读取和写入权限分别注入', () {
    final readOnly = builtinFileInstructions(['read']).join('\n');
    expect(readOnly, contains('FileState'));
    expect(readOnly, contains('self（本轮）'));
    expect(readOnly, isNot(contains('FileConflict')));
    final editable = builtinFileInstructions(['read', 'edit', 'write'])
        .join('\n');
    expect(editable, contains('遇到 FileConflict 先重读'));
    expect(builtinFileInstructions([]), isEmpty);
  });

  test('文件规则只保留各自行为约定', () {
    expect(fileReadInstruction, contains('用 read'));
    expect(fileReadInstruction, contains('大文件分段'));
    expect(fileWriteInstruction, contains('先用 read'));
    expect(fileEditInstruction, contains('唯一命中'));
    expect(fileFindInstruction, contains('用 find'));
    expect(fileGrepInstruction, contains('用 grep'));
  });

  test('工作清单规则只登记本轮步骤', () {
    expect(planToolInstruction, contains('完成当前任务'));
    expect(planToolInstruction, contains('同一时间只保留一个进行中项'));
  });

  test('子代理派发只保留并发、边界和结果收集', () {
    final String persistent = subAgentDelegationInstructionFor(
      canPersist: true,
    );
    expect(persistent, contains('相互独立、可并行'));
    expect(persistent, contains('常驻成员'));
    expect(persistent, contains('文件冲突'));
    expect(subAgentDelegationInstructionFor(), isNot(contains('常驻成员')));
    expect(AssistantSubAgentSpec.defaultSystemPrompt, contains('最终报告'));
  });

  test('团队角色包含协作规则且成员不引用负责人工具', () {
    expect(teamLeadInstruction, contains('团队负责人'));
    expect(teamLeadInstruction, contains('任务分配不等于成员已开始行动'));
    expect(teamLeadInstruction, contains('写入范围应互不重叠'));
    expect(teamMemberInstruction, contains('团队成员'));
    expect(teamMemberInstruction, contains('不改派任务'));
    expect(teamMemberInstruction, isNot(contains('team.mode')));
    expect(teamMemberInstruction, isNot(contains('sub_agent')));
  });

  test('只有终端时提示核实命令结果、接管只读与输入限制', () {
    final text = assemble(tools: {'terminal_open', 'terminal_send'});
    expect(text, contains('terminal_send 只是输入，需另行确认命令结果'));
    expect(text, contains('用户接管后，回到只读'));
    expect(text, contains('不代输密码、验证码或密钥'));
    expect(text, isNot(contains('job_start')));
  });

  test('后台任务与终端共用一段跨工具策略', () {
    expect(backgroundExecutionInstruction, contains('后台任务'));
    expect(backgroundExecutionInstruction, contains('持久终端'));
    expect(backgroundExecutionInstruction, isNot(contains('非零退出码')));
    expect(backgroundExecutionInstruction, contains('用户接管后只读'));
    expect(backgroundExecutionInstruction, contains('勿反复重开'));
  });

  test('等待策略只保留一套三档判据', () {
    expect(waitPolicyInstruction, contains('有独立工作就继续做'));
    expect(waitPolicyInstruction, contains('结束本轮'));
    expect(waitPolicyInstruction, contains('一次带超时的阻塞等待'));
    expect(waitPolicyInstruction, contains('不轮询状态'));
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
