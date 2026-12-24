import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _CaptureGateway implements AssistantAgentGateway {
  _CaptureGateway({this.toolOutput = ''});

  final String toolOutput;
  int streamCalls = 0;
  ChatRequest? request;
  final List<AssistantMessage> injected = <AssistantMessage>[];
  Future<void> Function()? beforeRetry;
  final List<AssistantMessage> retried = [];

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    streamCalls += 1;
    yield const ChatChunk(text: '好的', done: true);
  }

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
    if (toolOutput.isNotEmpty) {
      await onMessage?.call(
        const AssistantMessage(
          role: AssistantRole.tool,
          content: '部署脚本的路径是什么？',
          toolName: 'read_file',
        ),
      );
    }
    injected.addAll(await prepareInject?.call() ?? const <AssistantMessage>[]);
    if (beforeRetry != null) {
      await beforeRetry!();
      retried.addAll(await prepareInject!());
    }
    yield const AssistantRunEvent(text: '完成', done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _MemorySecureStorage storage;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_memory_injection_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _MemorySecureStorage();
  });

  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  Future<void> seed(
    List<({String id, String text, String project, String turn})> records, {
    String? moduleName,
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantRepository(
      database,
    ).createConversation(id: 'c1', title: '会话', nowMs: 1);
    final SqliteAssistantMemoryStore memory = SqliteAssistantMemoryStore(
      database,
    );
    for (final record in records) {
      await memory.write(
        AssistantMemoryRecord(
          id: record.id,
          conversationId: 'c1',
          kind: AssistantMemoryKind.fact,
          module: '',
          text: record.text,
          createdMs: 2,
          projectId: record.project,
          turnId: record.turn,
        ),
      );
    }
    if (moduleName != null) {
      await SqliteAssistantMemoryModuleStore(
        database,
      ).create(name: moduleName, nowMs: 3);
    }
    database.close();
  }

  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test',
  );

  test('注入使用当前请求检索、按项目过滤并排除模块目录', () async {
    await seed(<({String id, String text, String project, String turn})>[
      (id: 'm1', text: '深色模式配置：使用深色主题和柔和对比', project: 'p1', turn: 'old-1'),
      (id: 'm2', text: '完全无关的部署日志', project: 'p1', turn: 'old-2'),
      (id: 'm3', text: '深色模式配置（另一个项目）', project: 'p2', turn: 'old-3'),
    ], moduleName: '深色模块');
    final _CaptureGateway gateway = _CaptureGateway();
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(
              role: AssistantRole.user,
              content: '深色模式怎么配置',
            ),
          ],
          projectId: 'p1',
        )
        .toList();

    final String prompt = gateway.request!.systemPrompt;
    expect(prompt, contains('深色模式配置'));
    expect(prompt, isNot(contains('完全无关的部署日志')));
    expect(prompt, isNot(contains('另一个项目')));
    expect(prompt, isNot(contains('深色模块')));
  });

  test('关闭记忆读取后首轮和工具轮都不注入历史，记忆写入独立授权', () async {
    await seed([
      (id: 'private', text: '部署脚本位于 tools/agent', project: 'p1', turn: 'old-1'),
    ]);
    final gateway = _CaptureGateway(toolOutput: 'deploy');
    final service = AssistantService(paths: paths, secureStorage: storage);
    addTearDown(service.dispose);
    service.gatewayFactory = (_) => gateway;
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          projectId: 'p1',
          config: config.copyWith(
            dataPermissions: const AssistantDataPermissions(read: {}),
          ),
          history: const [
            AssistantMessage(role: AssistantRole.user, content: '部署脚本在哪里？'),
          ],
        )
        .toList();
    expect(gateway.request!.systemPrompt, isNot(contains('tools/agent')));
    expect(
      gateway.injected.map((item) => item.content).join(),
      isNot(contains('tools/agent')),
    );
    final names = gateway.request!.tools.map((tool) => tool.name);
    expect(names, contains('remember_memory'));
    expect(names, isNot(contains('read_memory_graph')));
  });

  test('首包前撤销记忆读取，重试保留其他注入但不再发送补充记忆', () async {
    await seed([
      (id: 'private', text: '部署脚本位于 tools/agent', project: 'p1', turn: 'old-1'),
    ]);
    final gateway = _CaptureGateway(toolOutput: 'deploy');
    final service = AssistantService(paths: paths, secureStorage: storage);
    addTearDown(service.dispose);
    service.gatewayFactory = (_) => gateway;
    gateway.beforeRetry = () async {
      await service.saveConfig(
        config.copyWith(
          dataPermissions: const AssistantDataPermissions(read: {}),
        ),
      );
      await service.saveConfig(config);
    };
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          projectId: 'p1',
          config: config,
          history: const [
            AssistantMessage(role: AssistantRole.user, content: '初始问题'),
          ],
        )
        .toList();
    expect(gateway.injected.last.content, contains('tools/agent'));
    expect(
      gateway.retried,
      gateway.injected.take(gateway.injected.length - 1).toList(),
    );
  });

  test('工具轮输出触发补充检索，只注入同项目历史记忆', () async {
    await seed(<({String id, String text, String project, String turn})>[
      (id: 'm1', text: '部署脚本位于 tools/agent', project: 'p1', turn: 'old-1'),
      (id: 'm2', text: '部署脚本位于其他项目', project: 'p2', turn: 'old-2'),
    ]);
    final _CaptureGateway gateway = _CaptureGateway(toolOutput: 'deploy');
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '初始问题'),
          ],
          projectId: 'p1',
        )
        .toList();

    final List<AssistantMessage> memoryInjections = gateway.injected
        .where(
          (AssistantMessage message) => !message.content.startsWith('[Time Context]'),
        )
        .toList();
    expect(memoryInjections, hasLength(1));
    final String inject = memoryInjections.single.content;
    expect(inject, contains('tools/agent'));
    expect(inject, isNot(contains('其他项目')));

    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1');
    expect(
      graph.nodes
          .where((AssistantMemoryGraphNode node) => node.record != null)
          .map((AssistantMemoryGraphNode node) => node.kind)
          .toSet(),
      <String>{'fact'},
    );
    expect(
      graph.nodes.any(
        (AssistantMemoryGraphNode node) => node.id == 'memory:m1',
      ),
      isTrue,
    );
  });

  test('普通轮次不触发额外提炼模型请求，且无历史命中也提供自主记忆能力说明', () async {
    await seed(
      const <({String id, String text, String project, String turn})>[],
    );
    final _CaptureGateway gateway = _CaptureGateway();
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '你好'),
          ],
          projectId: 'p1',
        )
        .toList();

    // 轮后不再发起提炼；这里只有主对话模型请求本身。
    expect(gateway.streamCalls, 0);
    expect(gateway.request, isNotNull);
    expect(gateway.request!.systemPrompt, contains('只保存具有长期价值'));
    expect(gateway.request!.systemPrompt, isNot(contains('当前轮记忆节点 ID')));

    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1');
    expect(
      graph.nodes.where((AssistantMemoryGraphNode node) => node.record != null),
      isEmpty,
    );
  });

  for (final ({String name, AiProviderConfig config}) scenario
      in <({String name, AiProviderConfig config})>[
        (
          name: '关闭运行时记忆',
          config: const AiProviderConfig(
            providerId: 'custom',
            protocol: AiProtocol.chatCompletions,
            baseUrl: 'https://example.test/v1',
            model: 'test',
            runtimeMemoryEnabled: false,
          ),
        ),
        (
          name: '工具被禁用',
          config: const AiProviderConfig(
            providerId: 'custom',
            protocol: AiProtocol.chatCompletions,
            baseUrl: 'https://example.test/v1',
            model: 'test',
            disabledToolNames: <String>{'remember_memory'},
          ),
        ),
      ]) {
    test('${scenario.name}时不注入自主记忆能力说明', () async {
      await seed(
        const <({String id, String text, String project, String turn})>[],
      );
      final _CaptureGateway gateway = _CaptureGateway();
      final AssistantService service = AssistantService(
        paths: paths,
        secureStorage: storage,
      );
      service.gatewayFactory = (AiProviderConfig config) => gateway;

      await service
          .streamReply(
            spaceId: 's1',
            conversationId: 'c1',
            config: scenario.config,
            history: <AssistantMessage>[
              const AssistantMessage(role: AssistantRole.user, content: '你好'),
            ],
            projectId: 'p1',
          )
          .toList();

      expect(gateway.request!.systemPrompt, isNot(contains('只保存具有长期价值')));
    });
  }
}
