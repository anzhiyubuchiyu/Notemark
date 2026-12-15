import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 模拟一次主对话：若 remember_memory 可用则主动调用它保存一条记忆，
/// 然后结束。记录每轮看到的 systemPrompt 与执行结果，供后续断言。
class _RememberAgentGateway implements AssistantAgentGateway {
  final List<String> prompts = <String>[];
  final List<String> toolResults = <String>[];
  int streamCalls = 0;
  int errorRounds = 0;
  int cancelRounds = 0;
  bool suppressToolCall = false;
  String? toolReference;
  final Map<String, dynamic> memoryArgs;

  _RememberAgentGateway(this.memoryArgs);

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
    prompts.add(request.systemPrompt);
    final bool hasRemember = request.tools.any(
      (AssistantTool tool) => tool.name == 'remember_memory',
    );
    if (errorRounds > 0) {
      errorRounds -= 1;
      yield const AssistantRunEvent(error: '模拟模型错误', done: true);
      return;
    }
    if (cancelRounds > 0) {
      cancelRounds -= 1;
      yield const AssistantRunEvent(cancelled: true, done: true);
      return;
    }
    final List<AssistantMessage> extra =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    for (final AssistantMessage message in extra) {
      prompts.add('补充注入:${message.content}');
    }
    // 首个模型响应已到达；工具轮之前的注入批次至此确认接收。
    onModelReceived?.call();
    if (hasRemember && !suppressToolCall) {
      final String result = await executor.execute(
        AssistantToolCall(
          id: 'call-save-1',
          name: 'remember_memory',
          argumentsJson: jsonEncode(memoryArgs),
        ),
      );
      toolResults.add(result);
      await onMessage?.call(
        AssistantMessage(
          role: AssistantRole.tool,
          content: toolReference ?? memoryArgs['text'] as String,
          toolName: 'read_note',
        ),
      );
      final List<AssistantMessage> afterWrite =
          await prepareInject?.call() ?? const <AssistantMessage>[];
      for (final AssistantMessage message in afterWrite) {
        prompts.add('写入后补充:${message.content}');
      }
    }
    yield const AssistantRunEvent(text: '完成', done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _Storage storage;
  late AssistantService service;

  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test',
  );

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_service_memory_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _Storage();
    service = AssistantService(paths: paths, secureStorage: storage);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final SqliteAssistantRepository conversations = SqliteAssistantRepository(
      database,
    );
    await conversations.createConversation(id: 'c1', title: '会话1', nowMs: 1);
    await conversations.createConversation(id: 'c2', title: '会话2', nowMs: 2);
    database.close();
  });

  tearDown(() {
    service.dispose();
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  Future<void> runTurn({
    required String projectId,
    required _RememberAgentGateway gateway,
    String request = '帮我整理项目笔记',
    String conversationId = 'c1',
  }) async {
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: conversationId,
          config: config,
          history: <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: request),
          ],
          projectId: projectId,
        )
        .toList();
  }

  Future<List<AssistantMemoryRecord>> searchMemory(
    String query, {
    String? projectId,
    String? excludeTurnId,
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      return await SqliteAssistantMemoryStore(database).search(
        query: query,
        projectId: projectId,
        excludeTurnId: excludeTurnId,
        limit: -1,
      );
    } finally {
      database.close();
    }
  }

  Future<void> seedModule({
    required String name,
    String projectId = 'p1',
    String summary = '',
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      await SqliteAssistantMemoryModuleStore(
        database,
      ).create(name: name, nowMs: 1, projectId: projectId, summary: summary);
    } finally {
      database.close();
    }
  }

  test('主模型主动保存后：同项目后续轮次可检索、跨项目隔离、本轮新记忆不补充注入', () async {
    final _RememberAgentGateway first = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '项目笔记统一放在 docs 目录',
    });
    await runTurn(projectId: 'p1', gateway: first);
    expect(first.toolResults, hasLength(1));
    final Map<String, dynamic> saved =
        jsonDecode(first.toolResults.single) as Map<String, dynamic>;
    expect(saved['module'], '', reason: '本项目没有初始化模块节点，记忆只能归入未分类');
    expect(saved['moduleNote'], contains('尚未初始化模块节点'));

    // 工具引用内容与新记忆正文一致：若不做本轮排除，补充注入必然命中它。
    // 断言写入后补充注入为空，证明 excludeTurnId 生效而不是“没命中所以通过”。
    expect(first.prompts.where((String s) => s.startsWith('写入后补充:')), isEmpty);

    final List<AssistantMemoryRecord> sameProject = await searchMemory(
      'docs 目录',
      projectId: 'p1',
    );
    expect(
      sameProject.map((AssistantMemoryRecord m) => m.id),
      contains(saved['id']),
    );

    final List<AssistantMemoryRecord> otherProject = await searchMemory(
      'docs 目录',
      projectId: 'p2',
    );
    expect(otherProject, isEmpty);

    // 新一轮在另一会话 c2、同项目：历史记忆作为证据注入（系统提示词包含正文）。
    final _RememberAgentGateway second = _RememberAgentGateway(
      <String, dynamic>{'kind': 'fact', 'text': '无意义的第二轮写入'},
    );
    await runTurn(projectId: 'p1', gateway: second, conversationId: 'c2');
    expect(second.prompts.first, contains('项目笔记统一放在 docs 目录'));
  });

  test('另一项目后续轮次无法看到 p1 的记忆', () async {
    final _RememberAgentGateway seed = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '项目笔记统一放在 docs 目录',
    });
    await runTurn(projectId: 'p1', gateway: seed);

    final _RememberAgentGateway other = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '另一个项目写入',
    });
    await runTurn(projectId: 'p2', gateway: other);
    expect(other.prompts.first, isNot(contains('项目笔记统一放在 docs 目录')));
  });

  test('错误轮与取消轮都不触发 remember_memory，也没有隐式写入', () async {
    final _RememberAgentGateway error = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '错误轮不应保存',
    })..errorRounds = 1;
    await expectLater(
      runTurn(projectId: 'p1', gateway: error),
      throwsA(isA<AssistantChatException>()),
    );
    expect(error.toolResults, isEmpty);
    expect(error.streamCalls, 0);

    final _RememberAgentGateway cancel = _RememberAgentGateway(
      <String, dynamic>{'kind': 'fact', 'text': '取消轮不应保存'},
    )..cancelRounds = 1;
    await runTurn(projectId: 'p1', gateway: cancel);
    expect(cancel.toolResults, isEmpty);
    expect(cancel.streamCalls, 0);

    expect(await searchMemory('不应保存'), isEmpty);
    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1', conversationId: 'c1', projectId: 'p1');
    expect(
      graph.nodes.where((AssistantMemoryGraphNode node) => node.record != null),
      isEmpty,
    );
  });

  test('普通轮次不触发额外 stream，图谱无记忆', () async {
    final _RememberAgentGateway normal = _RememberAgentGateway(
      <String, dynamic>{'kind': 'fact', 'text': '普通轮不应保存'},
    )..suppressToolCall = true;
    await runTurn(projectId: 'p1', gateway: normal);
    expect(normal.streamCalls, 0);
    expect(normal.toolResults, isEmpty);
    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1', conversationId: 'c1', projectId: 'p1');
    expect(
      graph.nodes.where((AssistantMemoryGraphNode node) => node.record != null),
      isEmpty,
    );
  });

  test('写记忆的模块归属：命中已初始化模块、未命中与未传都归入未分类', () async {
    await seedModule(name: '研发/编辑器', summary: '编辑器与文档渲染');

    final _RememberAgentGateway hit = _RememberAgentGateway(<String, dynamic>{
      'kind': 'preference',
      'text': '编辑器默认使用源码模式',
      'module': '研发/编辑器',
    });
    await runTurn(projectId: 'p1', gateway: hit);
    final Map<String, dynamic> hitSaved =
        jsonDecode(hit.toolResults.single) as Map<String, dynamic>;
    expect(hitSaved['module'], '研发/编辑器');
    expect(hitSaved['moduleNote'], contains('已归入模块'));

    final _RememberAgentGateway miss = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '模型编了一个不存在的模块',
      'module': '研发/不存在的模块',
    });
    await runTurn(projectId: 'p1', gateway: miss, conversationId: 'c2');
    final Map<String, dynamic> missSaved =
        jsonDecode(miss.toolResults.single) as Map<String, dynamic>;
    expect(missSaved['module'], '');
    expect(missSaved['moduleNote'], contains('不在本项目模块清单中'));

    final _RememberAgentGateway none = _RememberAgentGateway(<String, dynamic>{
      'kind': 'decision',
      'text': '决定先不归模块',
    });
    await runTurn(projectId: 'p2', gateway: none, conversationId: 'c2');
    final Map<String, dynamic> noneSaved =
        jsonDecode(none.toolResults.single) as Map<String, dynamic>;
    expect(noneSaved['module'], '');
    expect(noneSaved['moduleNote'], contains('尚未初始化模块节点'));

    final _RememberAgentGateway empty = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '已初始化模块但没指定归属',
    });
    await runTurn(projectId: 'p1', gateway: empty);
    final Map<String, dynamic> emptySaved =
        jsonDecode(empty.toolResults.single) as Map<String, dynamic>;
    expect(emptySaved['module'], '');
    expect(emptySaved['moduleNote'], contains('未指定模块'));

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      final AssistantMemoryRecord? record = await SqliteAssistantMemoryStore(
        database,
      ).read(hitSaved['id'] as String);
      expect(record!.module, '研发/编辑器');
    } finally {
      database.close();
    }
  });

  test('系统提示词注入本项目可用模块清单与 module 选择规则', () async {
    await seedModule(name: '研发/编辑器');
    await seedModule(name: '研发/索引');
    final _RememberAgentGateway gateway = _RememberAgentGateway(
      <String, dynamic>{'kind': 'fact', 'text': '随意一条'},
    )..suppressToolCall = true;
    await runTurn(projectId: 'p1', gateway: gateway);

    final String prompt = gateway.prompts.first;
    expect(prompt, contains('本项目可用模块'));
    expect(prompt, contains('- 研发/编辑器'));
    expect(prompt, contains('- 研发/索引'));
    expect(prompt, contains('module 必须从上面列表中选择完整路径'));

    final _RememberAgentGateway empty = _RememberAgentGateway(<String, dynamic>{
      'kind': 'fact',
      'text': '随意一条',
    })..suppressToolCall = true;
    await runTurn(projectId: 'p2', gateway: empty, conversationId: 'c2');
    expect(empty.prompts.first, contains('记忆模块只是导航路标'));
    expect(empty.prompts.first, isNot(contains('研发/编辑器')));
  });
}
