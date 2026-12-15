import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_runtime.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

const _releaseExe = String.fromEnvironment('AOCI_TEST_EXE');
const _spaceId = 'aoci-smoke-space';
const _projectId = 'aoci-smoke-project';
const _projectRoom = 'project-room';
const _ordinaryRoom = 'ordinary-room';
const _config = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: 'scripted-model',
  allowWrites: true,
  mode: AssistantPermissionMode.acceptEdits,
  runtimeMemoryEnabled: false,
);
const _officialNames = <String>{
  'aoci_get_entries',
  'aoci_header',
  'aoci_maintain',
  'aoci_overview',
  'aoci_remove_entry',
  'aoci_report',
  'aoci_rules',
  'aoci_search',
  'aoci_update_entry',
};

class _MemorySecureStorage implements SecureStoragePort {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _ScriptedGateway implements AssistantAgentGateway {
  _ScriptedGateway(this.calls);

  final List<AssistantToolCall> calls;
  late ChatRequest request;
  String? cwd;

  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      throw StateError('测试需要 Agent 工具调用入口。');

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
    this.request = request;
    cwd = session?.cwd;
    for (final call in calls) {
      yield AssistantRunEvent(
        toolName: call.name,
        toolCallId: call.id,
        toolArguments: call.argumentsJson,
        toolResult: await executor.execute(call),
        toolStatus: '工具完成 ${call.name}',
      );
    }
    yield const AssistantRunEvent(text: '完成验证', done: true);
  }

  @override
  Future<void> close() async {}
}

AssistantToolCall _cli(String id, List<String> args) => AssistantToolCall(
  id: id,
  name: 'aoci_cli',
  argumentsJson: jsonEncode({'args': args}),
);

Map<String, dynamic> _object(String text) =>
    jsonDecode(text) as Map<String, dynamic>;

void main() {
  late Directory workspace;
  late Directory scratch;
  late Directory repo;
  late Directory ordinaryWorkspace;
  late AssistantService service;

  setUpAll(() {
    workspace = Directory.current;
    while (!Directory(
      p.join(workspace.path, 'apps', 'notemark_desktop'),
    ).existsSync()) {
      final Directory parent = workspace.parent;
      if (parent.path == workspace.path) {
        throw StateError('找不到 NoteMark 工作区。');
      }
      workspace = parent;
    }
  });

  setUp(() async {
    final fixtures = Directory(p.join(workspace.path, 'dshtmp'))
      ..createSync(recursive: true);
    scratch = fixtures.createTempSync('notemark_aoci_integration_');
    addTearDown(() => scratch.deleteSync(recursive: true));
    repo = Directory(p.join(scratch.path, 'project with spaces'))..createSync();
    ordinaryWorkspace = Directory(p.join(scratch.path, 'ordinary workspace'))
      ..createSync();
    service = AssistantService(
      paths: NotemarkV2PathsImpl(p.join(scratch.path, 'notemark')),
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);
    await service.createConversation(
      _spaceId,
      id: _ordinaryRoom,
      nowMs: 1,
      title: '已有会话',
      workspaceDirectory: ordinaryWorkspace.path,
    );
  });

  Future<({_ScriptedGateway gateway, Map<String, String> results})> run(
    String room,
    List<AssistantToolCall> calls, {
    AssistantPermissionMode mode = AssistantPermissionMode.acceptEdits,
  }) async {
    final gateway = _ScriptedGateway(calls);
    service.gatewayFactory = (_) => gateway;
    final chunks = await service
        .streamReply(
          spaceId: _spaceId,
          conversationId: room,
          projectId: room == _ordinaryRoom ? _projectId : 'other-project',
          config: _config.copyWith(
            mode: mode,
            workspaceDirectory: ordinaryWorkspace.path,
          ),
          history: const [
            AssistantMessage(role: AssistantRole.user, content: '检查项目状态'),
          ],
        )
        .toList();
    expect(chunks.map((chunk) => chunk.text).join(), contains('完成验证'));
    return (
      gateway: gateway,
      results: {
        for (final chunk in chunks)
          if (chunk.toolCallId.isNotEmpty) chunk.toolCallId: chunk.toolResult,
      },
    );
  }

  test('没有有效索引时保留原工作区和普通工具', () async {
    await service.createConversation(
      _spaceId,
      id: _projectRoom,
      nowMs: 2,
      workspaceDirectory: ordinaryWorkspace.path,
      projectId: _projectId,
    );
    final turn = await run(_projectRoom, const [
      AssistantToolCall(
        id: 'notes',
        name: 'read_library_items',
        argumentsJson: '{}',
      ),
    ]);
    final tools = turn.gateway.request.tools.map((tool) => tool.name).toSet();
    expect(tools, contains('read_library_items'));
    expect(
      tools.intersection({..._officialNames, 'aoci_cli'}),
      isEmpty,
      reason:
          'AOCI 按会话当前工作目录启用：项目绑定的仓库根与会话工作目录不同时，'
          '本轮静默当作没有 AOCI，也不抛「仓库路径已变更」。',
    );
    expect(turn.gateway.request.systemPrompt, isNot(contains(repo.path)));
    expect(turn.gateway.cwd, ordinaryWorkspace.path);
    expect(_object(turn.results['notes']!)['ok'], isTrue);
    final saved = await service.findConversation(_spaceId, _projectRoom);
    expect(saved?.workspaceDirectory, ordinaryWorkspace.path);
    expect(saved?.projectId, _projectId);
  });

  test(
    '项目入口仍拒绝非 Volumes v1 的现有索引，会话静默忽略该索引',
    () async {
      final project = await AssistantAociProject.resolve(
        repo.path,
        _releaseExe,
      );
      const oldIndex =
          '#Project: Demo\n===/<repository>/===\n'
          'example.dart[CG5T]: F:Example | R:- | A:- | S:-\n';
      final manifest = File(p.join(repo.path, 'aoci.txt'))
        ..writeAsStringSync(oldIndex);
      final unsupported = throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('Volumes v1'),
        ),
      );
      await expectLater(service.aoci.validateProject(project), unsupported);
      await expectLater(service.aoci.inspect(project), unsupported);

      await service.createConversation(
        _spaceId,
        id: _projectRoom,
        nowMs: 2,
        workspaceDirectory: project.root,
        projectId: _projectId,
      );
      final turn = await run(_projectRoom, const <AssistantToolCall>[]);
      final tools = turn.gateway.request.tools.map((tool) => tool.name).toSet();
      expect(
        tools.intersection({..._officialNames, 'aoci_cli'}),
        isEmpty,
        reason: '根清单首行不是 AOCI 根标记时静默当作没有 AOCI：不抛错、不注入工具。',
      );
      expect(turn.gateway.request.systemPrompt, isNot(contains('AOCI')));
      expect(manifest.readAsStringSync(), oldIndex);
    },
    skip: !Platform.isWindows || _releaseExe.isEmpty,
  );

  test(
    '项目会话通过真实 Windows rc2 验证权限、CLI、MCP 和仓库绑定',
    () async {
      final project = await AssistantAociProject.resolve(
        repo.path,
        _releaseExe,
      );
      final capability = await service.aoci.command(project, ['capabilities']);
      expect(capability.exitCode, 0, reason: capability.stderr);
      expect(capability.json?['aoci_version'], '0.2.0-rc2');
      service.aoci.authorizeBootstrap(project);
      await service.createConversation(
        _spaceId,
        id: _projectRoom,
        nowMs: 2,
        title: '运行 AOCI',
        workspaceDirectory: project.root,
        projectId: _projectId,
        initialDraft: '初始化仓库认知',
      );
      final saved = await service.findConversation(_spaceId, _projectRoom);
      expect(saved?.projectId, _projectId);
      expect(saved?.workspaceDirectory, project.root);
      expect(saved?.initialDraft, '初始化仓库认知');

      final source = File(p.join(repo.path, 'example.dart'));
      await source.writeAsString('int one() => 1;\n');
      final manifest = File(p.join(repo.path, 'aoci.txt'));
      final baseline = File(p.join(repo.path, '.aoci', 'baseline.json'));
      final approvals = <String>[];
      service.confirmationPrompter = (call) async {
        approvals.add(call.id);
        return call.id != 'declined';
      };

      final readonly = await run(_projectRoom, [
        _cli('readonly', ['init', '--locale', 'en-US']),
        const AssistantToolCall(
          id: 'readonly-mcp',
          name: 'aoci_update_entry',
          argumentsJson: '{}',
        ),
      ], mode: AssistantPermissionMode.readonly);
      expect(readonly.results['readonly'], contains('未授权'));
      expect(readonly.results['readonly-mcp'], contains('未授权'));
      expect(approvals, isEmpty);
      expect(await manifest.exists(), isFalse);

      final declined = await run(_projectRoom, [
        _cli('declined', ['init', '--locale', 'en-US']),
      ]);
      expect(declined.results['declined'], contains('授权'));
      expect(approvals, ['declined']);
      expect(await manifest.exists(), isFalse);

      final turn = await run(_projectRoom, [
        _cli('init', ['init', '--locale', 'en-US']),
        _cli('plan', ['scan', '--dry-run']),
        _cli('before-scan', ['status']),
        _cli('scan', ['scan']),
        _cli('status', ['status']),
        _cli('guide', ['index', 'agent', 'guide', '--agent', 'notemark']),
        _cli('redirect', ['status', '--repo=${ordinaryWorkspace.path}']),
        const AssistantToolCall(
          id: 'rules',
          name: 'aoci_rules',
          argumentsJson: '{}',
        ),
      ]);
      final tools = {
        for (final tool in turn.gateway.request.tools) tool.name: tool,
      };
      expect(
        tools.keys.where((name) => name.startsWith('aoci_')),
        unorderedEquals({..._officialNames, 'aoci_cli'}),
      );
      expect(tools['aoci_update_entry']?.parameters['properties'], isA<Map>());
      expect(tools['aoci_cli']?.parameters['required'], ['args']);
      expect(turn.gateway.cwd, project.root);
      // AOCI 规则由仓库 AGENTS.md 与工具说明承担，系统提示词不追加仓库声明。
      expect(
        turn.gateway.request.systemPrompt,
        isNot(contains(jsonEncode(project.root))),
      );
      expect(turn.gateway.request.systemPrompt, isNot(contains('AOCI')));
      expect(approvals, containsAll(['init', 'scan', 'rules']));
      for (final id in [
        'init',
        'plan',
        'before-scan',
        'scan',
        'status',
        'guide',
      ]) {
        expect(
          _object(turn.results[id]!)['exit_code'],
          0,
          reason: turn.results[id],
        );
      }
      expect(await manifest.readAsLines(), contains('#AOCI-ROOT-MANIFEST: 1'));
      expect(await source.readAsString(), 'int one() => 1;\n');
      expect(await baseline.exists(), isTrue);
      final beforeScan = _object(turn.results['before-scan']!)['stdout'] as Map;
      expect(beforeScan['baseline_exists'], isFalse);
      final status = _object(turn.results['status']!)['stdout'] as Map;
      expect(status['root'], project.root);
      expect(status['baseline_exists'], isTrue);
      final guide = _object(turn.results['guide']!)['stdout'] as Map;
      expect(guide['stage'], 'authoring_required');
      expect(guide['agent'], 'notemark');
      expect(_object(turn.results['redirect']!), contains('error'));
      expect(
        await File(p.join(ordinaryWorkspace.path, 'aoci.txt')).exists(),
        isFalse,
      );
      final rules = _object(turn.results['rules']!);
      expect(rules['isError'], isNot(true));
      expect(rules['content'], isNotEmpty);

      final snapshot = await service.aoci.command(project, [
        'cognition',
        'system',
        'snapshot',
      ]);
      expect(snapshot.exitCode, 0);
      final evolution = await run(_projectRoom, [
        AssistantToolCall(
          id: 'evolution',
          name: 'aoci_cli',
          argumentsJson: jsonEncode({
            'args': ['cognition', 'system', 'evolution'],
            'json_inputs': {'--snapshot-file': snapshot.stdout},
          }),
        ),
      ]);
      final report = _object(evolution.results['evolution']!);
      expect(report['exit_code'], 0, reason: report.toString());
      expect((report['stdout'] as Map)['system_changed'], isFalse);
    },
    skip: !Platform.isWindows || _releaseExe.isEmpty
        ? '在 Windows 上使用 --dart-define=AOCI_TEST_EXE=<rc2 的绝对路径> 启用。'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
