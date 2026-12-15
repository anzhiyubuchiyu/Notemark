import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_runtime.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

const String _spaceId = 'aoci-session-space';
const String _rootMarker = '#AOCI-ROOT-MANIFEST: 1';
const AiProviderConfig _config = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: 'scripted-model',
  allowWrites: true,
  mode: AssistantPermissionMode.acceptEdits,
  runtimeMemoryEnabled: false,
);

/// 随应用发布或工作区内的 AOCI 程序；缺失时跳过需要真实引擎的用例。
final String? _bundledCandidate = () {
  for (final String path in AssistantAociProject.bundledCandidates()) {
    if (File(path).existsSync()) return path;
  }
  return null;
}();

String? _skipWithoutBundled(String reason) =>
    _bundledCandidate == null ? reason : null;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> _values = <String, String>{};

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
    for (final AssistantToolCall call in calls) {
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

/// AOCI MCP 桩：只声明协议身份与一个官方工具，不启动真实进程。
class _AociMcpTransport implements AssistantMcpTransport {
  _AociMcpTransport({this.instructions = ''});

  /// initialize 里返回的服务使用说明；空表示服务没有提供。
  final String instructions;

  @override
  Future<void> connect() async {}

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'initialize':
        return <String, dynamic>{
          'protocolVersion': '2025-06-18',
          'capabilities': <String, dynamic>{'tools': <String, dynamic>{}},
          'serverInfo': <String, dynamic>{
            'name': 'aoci-code',
            'version': '0.2.0-rc2',
          },
          if (instructions.isNotEmpty) 'instructions': instructions,
        };
      case 'tools/list':
        return <String, dynamic>{
          'tools': <dynamic>[
            <String, dynamic>{
              'name': 'aoci_rules',
              'description': '读取 AOCI 规则',
              'inputSchema': <String, dynamic>{'type': 'object'},
            },
            <String, dynamic>{
              'name': 'other_tool',
              'description': '非 AOCI 工具',
              'inputSchema': <String, dynamic>{'type': 'object'},
            },
          ],
        };
      case 'tools/call':
        return <String, dynamic>{
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': 'mcp ok'},
          ],
        };
    }
    return <String, dynamic>{};
  }

  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {}

  @override
  Future<void> close() async {}
}

AssistantToolCall _cli(String id, List<String> args) => AssistantToolCall(
  id: id,
  name: 'aoci_cli',
  argumentsJson: jsonEncode(<String, dynamic>{'args': args}),
);

Map<String, dynamic> _object(String text) =>
    jsonDecode(text) as Map<String, dynamic>;

void main() {
  late Directory workspace;
  late Directory scratch;
  late AssistantService service;
  late String? bundled;

  setUpAll(() async {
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
    bundled = await AssistantAociProject.locateBundled();
  });

  setUp(() {
    // 夹具放在工作区的 dshtmp/ 下：内置 AOCI 程序的路径校验以工作区为基准，
    // 换到系统临时目录会让人工构造的仓库与程序路径不匹配。
    final Directory fixtures = Directory(p.join(workspace.path, 'dshtmp'))
      ..createSync(recursive: true);
    scratch = fixtures.createTempSync('notemark_aoci_session_');
    addTearDown(() {
      try {
        if (scratch.existsSync()) scratch.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    service = AssistantService(
      paths: NotemarkV2PathsImpl(p.join(scratch.path, 'notemark')),
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);
  });

  Directory writeRepository(String name, {String? manifest}) {
    final Directory directory = Directory(p.join(scratch.path, name))
      ..createSync(recursive: true);
    if (manifest != null) {
      File(p.join(directory.path, 'aoci.txt')).writeAsStringSync(manifest);
    }
    return directory;
  }

  Future<
    ({_ScriptedGateway gateway, Map<String, String> results, String prompt})
  >
  run(
    String conversationId,
    List<AssistantToolCall> calls, {
    AiProviderConfig config = _config,
    AssistantMcpTransport? transport,
  }) async {
    final _ScriptedGateway gateway = _ScriptedGateway(calls);
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    service.mcpTransportFactory = (AssistantMcpServer _) =>
        transport ?? _AociMcpTransport();
    service.confirmationPrompter = (AssistantToolCall call) async => true;
    final List<ChatChunk> chunks = await service
        .streamReply(
          spaceId: _spaceId,
          conversationId: conversationId,
          config: config,
          history: const <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: '检查项目状态'),
          ],
        )
        .toList();
    expect(
      chunks.where((ChatChunk chunk) => chunk.error != null),
      isEmpty,
      reason: 'AOCI 识别失败不应表现为本轮错误',
    );
    expect(
      chunks.map((ChatChunk chunk) => chunk.text).join(),
      contains('完成验证'),
    );
    return (
      gateway: gateway,
      results: <String, String>{
        for (final ChatChunk chunk in chunks)
          if (chunk.toolCallId.isNotEmpty) chunk.toolCallId: chunk.toolResult,
      },
      prompt: gateway.request.systemPrompt,
    );
  }

  test('AOCI 项目操作只有初始化索引与重建索引两项', () {
    expect(
      AssistantAociTask.values.map((AssistantAociTask task) => task.label),
      <String>['初始化索引', '重建索引'],
    );
    final String initialize = AssistantAociTask.initialize.prompt;
    expect(initialize, contains('init --locale zh-CN'));
    expect(initialize, contains('scan'));
    expect(initialize, contains('aoci_maintain'));
    final String rebuild = AssistantAociTask.rebuild.prompt;
    expect(rebuild, contains('verify'));
    expect(rebuild, contains('check'));
    expect(rebuild, contains('aoci_maintain'));
    expect(rebuild, contains('aoci_update_entry'));
    expect(rebuild, contains('不得删除任何卷'));
    expect(rebuild, contains('不得清空或重建索引'));
    expect(rebuild, contains('不得丢弃既有条目'));
  });

  test('MCP 服务自带的使用说明由宿主直连路径下发到提示词', () async {
    final Directory repo = writeRepository('instr-repo', manifest: _rootMarker);
    await service.createConversation(
      _spaceId,
      id: 'instr-room',
      nowMs: 1,
      workspaceDirectory: repo.path,
    );
    // 宿主直连路径（AOCI 项目服务）不经 Pi 的 MCP 扩展，说明必须自己下发。
    final turn = await run(
      'instr-room',
      const <AssistantToolCall>[],
      config: _config.copyWith(workspaceDirectory: scratch.path),
      transport: _AociMcpTransport(instructions: '先调用 aoci_rules 再读索引。'),
    );
    expect(
      <String>{
        for (final AssistantTool tool in turn.gateway.request.tools) tool.name,
      },
      contains('aoci_rules'),
      reason: '宿主直连路径必须真的连上了项目服务，否则说明无从下发',
    );
    expect(turn.prompt, contains('优先用相关 MCP'));
    expect(turn.prompt, isNot(contains('按服务指引检索')));
    expect(turn.prompt, contains('的使用说明'));
    expect(turn.prompt, contains('先调用 aoci_rules 再读索引。'));
    expect(turn.prompt, contains('以下为 MCP 服务「AOCI 项目认知」的使用说明，请按其指引使用该服务：'));
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test('仅保留本地 CLI 时不引导调用已禁用的直连 MCP', () async {
    final repo = writeRepository('cli-repo', manifest: _rootMarker);
    await service.createConversation(
      _spaceId,
      id: 'cli-room',
      nowMs: 1,
      workspaceDirectory: repo.path,
    );
    final turn = await run(
      'cli-room',
      const [],
      config: _config.copyWith(
        workspaceDirectory: scratch.path,
        disabledToolNames: const {'aoci_rules'},
      ),
      transport: _AociMcpTransport(instructions: '先调用 aoci_rules 再读索引。'),
    );
    final names = turn.gateway.request.tools.map((tool) => tool.name);
    expect(names, contains('aoci_cli'));
    expect(names, isNot(contains('aoci_rules')));
    expect(turn.prompt, isNot(contains('优先用相关 MCP')));
    expect(turn.prompt, isNot(contains('先调用 aoci_rules 再读索引。')));
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test('有效 AOCI 根清单自动挂载工具，不写旧仓库清单', () async {
    final Directory repo = writeRepository('repo', manifest: _rootMarker);
    final AssistantConversation conversation = await service.createConversation(
      _spaceId,
      id: 'valid-room',
      nowMs: 1,
      workspaceDirectory: repo.path,
    );
    expect(conversation.projectId, isNotEmpty);
    final turn = await run(
      'valid-room',
      const <AssistantToolCall>[],
      config: _config.copyWith(workspaceDirectory: scratch.path),
    );
    final Set<String> tools = <String>{
      for (final AssistantTool tool in turn.gateway.request.tools) tool.name,
    };
    expect(tools, contains('aoci_cli'));
    expect(tools, contains('aoci_rules'));
    expect(tools, isNot(contains('other_tool')));
    // AOCI 会话与普通会话一样保留完整宿主工具：写入、命令与文档能力都不裁剪。
    expect(tools, contains('read_library_items'));
    expect(tools, contains('create_note'));
    expect(tools, contains('edit_note'));
    // 模块节点初始化会话本身就是 AOCI 会话，这两个记忆模块工具必须可用。
    expect(tools, contains('initialize_memory_modules'));
    expect(tools, contains('list_memory_modules'));
    expect(turn.gateway.cwd, repo.path);
    // AOCI 规则由仓库 AGENTS.md 与工具说明承担，系统提示词不追加任何声明。
    expect(turn.prompt, isNot(contains('AOCI 项目认知')));
    expect(turn.prompt, isNot(contains(jsonEncode(repo.path))));

    final AssistantAociProject? binding = await service.aoci.matchWorkspace(
      repo.path,
    );
    expect(binding, isNotNull);
    expect(binding!.root, p.normalize(p.absolute(repo.path)));
    expect(binding.executable, bundled);
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test(
    '项目根自动识别有效根清单，并使用目录内的自定义 index_path',
    () async {
      final Directory repo = writeRepository('custom-index-repo');
      final Directory metadata = Directory(p.join(repo.path, '.aoci'))
        ..createSync();
      final File index = File(p.join(repo.path, 'docs', 'cognition.txt'));
      index.parent.createSync(recursive: true);
      index.writeAsStringSync('$_rootMarker\n');
      File(p.join(metadata.path, 'config.json')).writeAsStringSync(
        jsonEncode(<String, Object>{'index_path': 'docs/cognition.txt'}),
      );
      await service.createConversation(
        _spaceId,
        id: 'custom-index-room',
        nowMs: 1,
        workspaceDirectory: repo.path,
      );
      final AssistantAociProject? binding = await service.aoci.matchWorkspace(
        repo.path,
      );
      expect(binding, isNotNull);
      expect(binding!.root, p.normalize(p.absolute(repo.path)));
      expect(binding.executable, bundled);
      expect(await service.aoci.hasValidIndex(repo.path), isTrue);
      final turn = await run('custom-index-room', const <AssistantToolCall>[]);
      expect(
        turn.gateway.request.tools.map((AssistantTool tool) => tool.name),
        contains('aoci_cli'),
      );
      },
    skip: _skipWithoutBundled('需要内置 AOCI 程序。'),
  );

  test('修改会话工作目录后自动重新识别 AOCI', () async {
    final Directory initial = writeRepository('initial-dir');
    final AssistantConversation conversation = await service.createConversation(
      _spaceId,
      id: 'moved-room',
      nowMs: 1,
      workspaceDirectory: initial.path,
    );
    expect(await service.aoci.matchWorkspace(initial.path), isNull);

    final Directory repo = writeRepository('moved-repo', manifest: _rootMarker);
    await service.setConversationWorkspace(
      _spaceId,
      conversation.id,
      repo.path,
      nowMs: 2,
    );
    final AssistantConversation updated = (await service.findConversation(
      _spaceId,
      conversation.id,
    ))!;
    expect(updated.workspaceDirectory, repo.path);
    expect(updated.projectId, isNot(conversation.projectId));
    expect(
      await service.aoci.matchWorkspace(repo.path),
      isNotNull,
      reason: '目录写入有效根清单后应立即自动匹配',
    );
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test('旧格式索引不会被自动识别，不报错也不写存储', () async {
    const String legacy = '#Project: Demo\n';
    final Directory repo = writeRepository('legacy-repo', manifest: legacy);
    await service.createConversation(
      _spaceId,
      id: 'legacy-room',
      nowMs: 1,
      workspaceDirectory: repo.path,
    );
    final turn = await run('legacy-room', const <AssistantToolCall>[]);
    expect(
      turn.gateway.request.tools.map((AssistantTool tool) => tool.name),
      isNot(contains('aoci_cli')),
    );
    expect(turn.prompt, isNot(contains('AOCI 项目认知')));
    expect(await service.aoci.matchWorkspace(repo.path), isNull);
    expect(File(p.join(repo.path, 'aoci.txt')).readAsStringSync(), legacy);
  });

  test('未登记且目录里没有 aoci.txt 时没有 AOCI', () async {
    final Directory plain = writeRepository('no-index-repo');
    await service.createConversation(
      _spaceId,
      id: 'no-index-room',
      nowMs: 1,
      workspaceDirectory: plain.path,
    );
    final turn = await run('no-index-room', const <AssistantToolCall>[]);
    final Set<String> tools = <String>{
      for (final AssistantTool tool in turn.gateway.request.tools) tool.name,
    };
    expect(tools, contains('read_library_items'));
    expect(tools, isNot(contains('aoci_cli')));
    expect(turn.prompt, isNot(contains('AOCI 项目认知')));
    expect(await service.aoci.matchWorkspace(plain.path), isNull);
  });

  test('会话工作目录没有索引时，自动回退到项目根', () async {
    const String projectId = 'auto-root-project';
    final Directory ordinary = writeRepository('ordinary-workspace');
    final Directory projectRoot = writeRepository(
      'auto-project-root',
      manifest: _rootMarker,
    );
    await service.saveProject(
      _spaceId,
      ProjectDescriptor(
        id: projectId,
        name: '自动项目',
        spaceId: _spaceId,
        rootPath: projectRoot.path,
      ),
    );
    await service.createConversation(
      _spaceId,
      id: 'root-fallback-room',
      nowMs: 1,
      workspaceDirectory: ordinary.path,
      projectId: projectId,
    );
    final turn = await run('root-fallback-room', const <AssistantToolCall>[]);
    expect(
      turn.gateway.request.tools.map((AssistantTool tool) => tool.name),
      contains('aoci_cli'),
    );
    expect(turn.gateway.cwd, projectRoot.path);
    expect(await service.aoci.matchWorkspace(projectRoot.path), isNotNull);
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test('工作目录与项目根都有索引时优先使用工作目录', () async {
    const String projectId = 'priority-project';
    final Directory workspaceRepo = writeRepository(
      'priority-workspace',
      manifest: _rootMarker,
    );
    final Directory projectRoot = writeRepository(
      'priority-root',
      manifest: _rootMarker,
    );
    await service.saveProject(
      _spaceId,
      ProjectDescriptor(
        id: projectId,
        name: '优先项目',
        spaceId: _spaceId,
        rootPath: projectRoot.path,
      ),
    );
    await service.createConversation(
      _spaceId,
      id: 'priority-room',
      nowMs: 1,
      workspaceDirectory: workspaceRepo.path,
      projectId: projectId,
    );
    final turn = await run('priority-room', const <AssistantToolCall>[]);
    expect(turn.gateway.cwd, workspaceRepo.path);
    final AssistantAociProject? binding = await service.aoci.matchWorkspace(
      workspaceRepo.path,
    );
    expect(binding, isNotNull);
    expect(binding!.root, workspaceRepo.path);
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test(
    '显式绑定尚未初始化的空仓库仍挂载 AOCI，可运行 init 建立索引',
    () async {
      const String projectId = 'init-project';
      final Directory repo = writeRepository('init-repo');
      service.aoci.authorizeBootstrap(
        AssistantAociProject(root: repo.path, executable: bundled!),
      );
      await service.createConversation(
        _spaceId,
        id: 'init-room',
        nowMs: 1,
        workspaceDirectory: repo.path,
        projectId: projectId,
      );
      final File manifest = File(p.join(repo.path, 'aoci.txt'));
      final init = await run('init-room', <AssistantToolCall>[
        _cli('init', <String>['init', '--locale', 'zh-CN']),
      ]);
      expect(
        init.gateway.request.tools.map((AssistantTool tool) => tool.name),
        contains('aoci_cli'),
      );
      expect(init.prompt, isNot(contains('AOCI 项目认知')));
      expect(_object(init.results['init']!)['exit_code'], 0);
      expect(await manifest.exists(), isTrue);
      expect(manifest.readAsLinesSync().first, _rootMarker);

      // 索引生成后下一轮改由有效根清单自动匹配。
      final second = await run('init-room', const <AssistantToolCall>[]);
      expect(
        second.gateway.request.tools.map((AssistantTool tool) => tool.name),
        contains('aoci_cli'),
      );
      expect(
        second.prompt,
        contains('<!-- aoci:begin -->'),
        reason:
            '规则来自 AOCI init 写入仓库根的 AGENTS.md，随项目规则进入系统提示词；'
            '宿主自身不追加 AOCI 说明。',
      );
      final AssistantAociProject? saved = await service.aoci.matchWorkspace(
        repo.path,
      );
      expect(saved, isNotNull);
      expect(saved!.root, p.normalize(p.absolute(repo.path)));
      expect(saved.executable, bundled);
      },
    skip: _skipWithoutBundled('需要内置 AOCI 程序。'),
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test('AOCI 会话的运行时记忆跟随用户配置', () async {
    final Directory repo = writeRepository(
      'memory-repo',
      manifest: _rootMarker,
    );
    final AssistantConversation conversation = await service.createConversation(
      _spaceId,
      id: 'memory-room',
      nowMs: 1,
      workspaceDirectory: repo.path,
    );
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      service.paths.databaseFile(_spaceId),
    );
    try {
      await SqliteAssistantMemoryStore(database).write(
        AssistantMemoryRecord(
          id: 'memory-1',
          conversationId: 'memory-room',
          kind: AssistantMemoryKind.preference,
          module: '',
          text: '检查项目状态时先读 AOCI 规则',
          createdMs: 2,
          projectId: conversation.projectId,
          turnId: 'old-turn',
        ),
      );
    } finally {
      database.close();
    }

    final disabled = await run('memory-room', const <AssistantToolCall>[]);
    expect(disabled.prompt, isNot(contains('只保存具有长期价值')));
    expect(disabled.prompt, isNot(contains('检查项目状态时先读 AOCI 规则')));
    expect(
      disabled.gateway.request.tools.map((AssistantTool tool) => tool.name),
      isNot(contains('remember_memory')),
    );

    final enabled = await run(
      'memory-room',
      const <AssistantToolCall>[],
      config: _config.copyWith(runtimeMemoryEnabled: true),
    );
    expect(enabled.prompt, contains('只保存具有长期价值'));
    expect(enabled.prompt, contains('记忆模块只是导航路标'));
    expect(enabled.prompt, contains('检查项目状态时先读 AOCI 规则'));
    expect(
      enabled.gateway.request.tools.map((AssistantTool tool) => tool.name),
      contains('remember_memory'),
    );
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));

  test('子代理继承 AOCI MCP 与 CLI，并真正执行官方工具', () async {
    final Directory repo = writeRepository(
      'subagent-aoci-repo',
      manifest: _rootMarker,
    );
    await service.createConversation(
      _spaceId,
      id: 'subagent-aoci-room',
      nowMs: 1,
      workspaceDirectory: repo.path,
    );
    final _ScriptedGateway gateway = _ScriptedGateway(<AssistantToolCall>[
      const AssistantToolCall(
        id: 'rules',
        name: 'aoci_rules',
        argumentsJson: '{}',
      ),
    ]);
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    service.mcpTransportFactory = (AssistantMcpServer _) => _AociMcpTransport();
    service.confirmationPrompter = (AssistantToolCall _) async => true;

    final AssistantSubAgentResult result = await service.runSubAgent(
      spaceId: _spaceId,
      conversationId: 'subagent-aoci-room',
      config: _config.copyWith(workspaceDirectory: repo.path),
      task: '读取 AOCI 规则',
      allowedTools: const <String>{'read', 'aoci_rules', 'aoci_cli'},
    );

    expect(result.error, isNull);
    expect(result.text, contains('完成验证'));
    final Set<String> tools = <String>{
      for (final AssistantTool tool in gateway.request.tools) tool.name,
    };
    // read 是 Pi 内置工具，不进宿主 request.tools；这里验证 AOCI 直连工具已继承。
    expect(tools, containsAll(<String>{'aoci_rules', 'aoci_cli'}));
    expect(gateway.cwd, repo.path);
    expect(
      gateway.request.systemPrompt,
      contains(AssistantSubAgentSpec.defaultSystemPrompt),
    );
  }, skip: _skipWithoutBundled('需要内置 AOCI 程序。'));
}
