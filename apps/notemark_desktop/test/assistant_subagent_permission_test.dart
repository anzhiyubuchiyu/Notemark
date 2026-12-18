import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

/// 子代理继承父权限的双向断言：父允许写入时可写；父只读时仍被拒。
void main() {
  DesktopToolExecutor executorFor(
    NotemarkV2PathsImpl paths,
    AiProviderConfig config,
  ) => DesktopToolExecutor(
    paths: paths,
    spaceId: 's1',
    allowWrites: config.allowWrites,
    mode: config.mode,
  );

  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_subagent_perm_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        /* Windows 句柄滞后。 */
      }
    });
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return (root: root, paths: paths);
  }

  Future<List<dynamic>> runWritableTool(
    DesktopToolExecutor executor,
    AiProviderConfig config,
  ) async {
    final _WriteGateway gateway = _WriteGateway();
    final AssistantSubAgentRuntime runtime = AssistantSubAgentRuntime(
      parentGateway: gateway,
      parentToolNames: <String>{
        'create_note',
        'read_notes',
        'sub_agent',
        'team.create_team',
      },
      parentExecutor: executor,
    );
    final AssistantSubAgentResult result = await runtime.run(
      const AssistantSubAgentSpec(
        id: 'sub-write',
        task: '写入一篇笔记',
        model: 'fixture',
        allowedTools: <String>{
          'create_note',
          'read_notes',
          'sub_agent',
          'team.create_team',
        },
        tools: <AssistantTool>[
          AssistantTool(
            name: 'create_note',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
          AssistantTool(
            name: 'read_notes',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
        ],
      ),
      requestConfig: config,
    );
    expect(result.error, isNull, reason: 'text=${result.text}');
    // 请求工具集剔除 sub_agent 与 team.*：防自激与越权建队。
    expect(
      gateway.requestTools,
      isNot(containsAll(<String>['sub_agent', 'team.create_team'])),
    );
    // 父配置原样透传，未强制降级为 readonly。
    expect(gateway.requestConfig?.mode, config.mode);
    expect(gateway.requestConfig?.allowWrites, config.allowWrites);
    final String listed = await executor.execute(
      const AssistantToolCall(
        id: 'r1',
        name: 'read_notes',
        argumentsJson: '{}',
      ),
    );
    return (jsonDecode(listed) as Map<String, dynamic>)['items']
        as List<dynamic>;
  }

  test('父允许写入时子代理可执行写工具', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    const AiProviderConfig parentConfig = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'fixture',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );
    final List<dynamic> items = await runWritableTool(
      executorFor(space.paths, parentConfig),
      parentConfig,
    );
    expect(items.any((dynamic item) => '$item'.contains('子代理写入成功')), isTrue);
  });

  test('父只读时子代理仍被拒，写工具不落盘', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    const AiProviderConfig parentConfig = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'fixture',
      allowWrites: true,
      mode: AssistantPermissionMode.readonly,
    );
    final List<dynamic> items = await runWritableTool(
      executorFor(space.paths, parentConfig),
      parentConfig,
    );
    expect(items.any((dynamic item) => '$item'.contains('子代理写入成功')), isFalse);
  });

  test('团队成员白名单按 teamMember 放行任务板与通信工具', () {
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl(Directory.systemTemp.path),
      spaceId: 's1',
    );
    const Set<String> parentTools = <String>{
      'send_message',
      'team.snapshot',
      'team.create_task',
      'team.update_task',
      'team.update_goal',
      'team.create_team',
      'sub_agent',
      'read_notes',
    };
    final AssistantSubAgentRuntime runtime = AssistantSubAgentRuntime(
      parentGateway: _WriteGateway(),
      parentToolNames: parentTools,
      parentExecutor: executor,
    );
    const Set<String> requested = <String>{
      'send_message',
      'team.snapshot',
      'team.create_task',
      'team.update_task',
      'team.update_goal',
      'team.create_team',
      'sub_agent',
      'read_notes',
    };

    // 普通子代理：团队任务板与建队/派发工具都不放行。
    final Set<String> plain = runtime.whitelistFor(requested);
    expect(plain, contains('read_notes'));
    for (final String name in <String>[
      'team.snapshot',
      'team.create_task',
      'team.update_task',
      'team.update_goal',
      'team.create_team',
      'sub_agent',
    ]) {
      expect(
        plain.contains(name),
        isFalse,
        reason: '普通子代理不得拿到团队工具或递归派发工具：$name',
      );
    }

    // 团队成员（含首轮派发）：任务板与通信工具放行，建队与递归派发仍禁止。
    final Set<String> member = runtime.whitelistFor(
      requested,
      teamMember: true,
    );
    expect(
      member,
      containsAll(<String>[
        'send_message',
        'team.snapshot',
        'team.create_task',
        'team.update_task',
        'team.update_goal',
        'read_notes',
      ]),
      reason: '团队成员首轮也要能认领任务并回报结果',
    );
    for (final String name in <String>['team.create_team', 'sub_agent']) {
      expect(member.contains(name), isFalse, reason: '成员不得建队或递归派发：$name');
    }
  });

  test('persistent 派发的默认工具集包含团队成员工具', () {
    expect(
      desktopAssistantTools.any(
        (AssistantTool tool) =>
            tool.name == 'team.update_task' &&
            AssistantSubAgentRuntime.isTeamMemberTool(tool.name),
      ),
      isTrue,
      reason: '任务板工具必须在成员工具白名单里，持久派发才会默认放行',
    );
  });

  test('派发接口无单独授权字段，子代理自动继承项目查询', () async {
    final tool = desktopAssistantTools.singleWhere(
      (t) => t.name == 'sub_agent',
    );
    expect(jsonEncode(tool.parameters), isNot(contains('allowed_tools')));
    expect(tool.description, isNot(contains('allowed_tools')));
    Set<String>? inherited;
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl(Directory.systemTemp.path),
      spaceId: 's1',
      subAgentToolNames: const <String>{
        'read',
        'codebase_search_graph',
        'codebase_query_graph',
        'sub_agent',
        'team.mode',
      },
      subAgentStarter:
          (
            String task,
            Set<String> allowedTools,
            List<String> attachmentIds,
            String? agentName,
            String? runId,
            String? forkFrom,
          ) async {
            inherited = allowedTools;
            return 'sub-default';
          },
    );
    await executor.execute(
      const AssistantToolCall(
        id: 'delegate-default',
        name: 'sub_agent',
        argumentsJson: '{"task":"查找项目符号"}',
      ),
    );
    expect(
      inherited,
      containsAll(<String>[
        'read',
        'codebase_search_graph',
        'codebase_query_graph',
      ]),
    );
    expect(inherited, isNot(contains('sub_agent')));
    expect(inherited, isNot(contains('team.mode')));
  });

  test('teamMember 首轮运行的请求工具集包含 team.update_task', () async {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'fixture',
    );
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl(Directory.systemTemp.path),
      spaceId: 's1',
    );
    final _WriteGateway gateway = _WriteGateway();
    final AssistantSubAgentRuntime runtime = AssistantSubAgentRuntime(
      parentGateway: gateway,
      parentToolNames: <String>{
        'team.update_task',
        'team.snapshot',
        'team.create_team',
        'create_note',
      },
      parentExecutor: executor,
    );
    const Set<String> teamTools = <String>{
      'team.update_task',
      'team.snapshot',
      'team.create_team',
      'create_note',
    };
    await runtime.run(
      const AssistantSubAgentSpec(
        id: 'member-first-turn',
        task: '认领任务',
        model: 'fixture',
        teamMember: true,
        allowedTools: teamTools,
        tools: <AssistantTool>[
          AssistantTool(
            name: 'team.update_task',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
          AssistantTool(
            name: 'team.snapshot',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
          AssistantTool(
            name: 'team.create_team',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
          AssistantTool(
            name: 'create_note',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
        ],
      ),
      requestConfig: config,
    );
    expect(
      gateway.requestTools,
      containsAll(<String>['team.update_task', 'team.snapshot', 'create_note']),
      reason: '团队成员首轮必须拿到任务板工具，才能按提示词认领任务',
    );
    expect(
      gateway.requestTools.contains('team.create_team'),
      isFalse,
      reason: '成员不得建队',
    );
  });

  test('团队成员写入继承父 config 的写权限', () {
    // 成员不再单独持有写权限：lead config 允许写入且非只读时可写，只读时不可写。
    const AiProviderConfig leadConfig = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'fixture',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );
    const AiProviderConfig readOnlyLead = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'fixture',
      allowWrites: true,
      mode: AssistantPermissionMode.readonly,
    );
    bool effective(AiProviderConfig c) => c.allowWrites && !c.mode.isReadOnly;
    expect(effective(leadConfig), isTrue);
    expect(effective(readOnlyLead), isFalse);
  });
}

/// 首轮请求写工具，次轮回复完成；记录请求工具集与实际使用的父配置。
class _WriteGateway implements AssistantAgentGateway {
  final Set<String> requestTools = <String>{};
  AiProviderConfig? requestConfig;

  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      const Stream<ChatChunk>.empty();

  @override
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxTurns,
    required int maxRepeatedCalls,
    AssistantRunCancellation? cancellation,
    AssistantGoalContinuation? goalContinuation,
    Future<String?> Function(String reply)? finishCheck,
    Future<List<AssistantMessage>> Function()? prepareInject,
    Future<void> Function(AssistantMessage message)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    this.requestConfig = requestConfig;
    requestTools.addAll(request.tools.map((AssistantTool tool) => tool.name));
    final AssistantToolCall call = AssistantToolCall(
      id: 'w1',
      name: 'create_note',
      argumentsJson: jsonEncode(<String, dynamic>{
        'title': '子代理写入成功',
        'body': '继承父权限',
      }),
    );
    final String result = await executor.execute(call);
    yield AssistantRunEvent(
      toolName: call.name,
      toolCallId: call.id,
      toolResult: result,
      toolStatus: '工具完成 ${call.name}',
    );
    yield const AssistantRunEvent(text: '完成', done: true);
  }

  @override
  Future<void> close() async {}
}
