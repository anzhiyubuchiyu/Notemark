import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AssistantMemoryRecord _record(
  String id, {
  String conversation = 'c1',
  String project = 'p1',
  String turn = 't1',
  String module = '研发/编辑器',
  String text = '编辑器快照',
  List<String> entities = const <String>[],
}) => AssistantMemoryRecord(
  id: id,
  conversationId: conversation,
  kind: AssistantMemoryKind.preference,
  module: module,
  text: text,
  createdMs: 1,
  entities: entities,
  turnId: turn,
  projectId: project,
);

Future<void> _drain() => Future<void>.delayed(Duration.zero);

void main() {
  test('同模块按创建时间 FIFO，不同模块和项目并发', () async {
    final AssistantModuleQueue queue = AssistantModuleQueue();
    final List<String> acquired = <String>[];
    final Future<AssistantModuleLease?> later = queue.acquire(
      projectId: 'p',
      modulePath: 'a',
      createdMs: 20,
    );
    unawaited(later.then((_) => acquired.add('later')));
    final Future<AssistantModuleLease?> earlier = queue.acquire(
      projectId: 'p',
      modulePath: '/a/',
      createdMs: 10,
    );
    unawaited(earlier.then((_) => acquired.add('earlier')));
    final AssistantModuleLease? other = await queue.acquire(
      projectId: 'p',
      modulePath: 'b',
      createdMs: 30,
    );
    final AssistantModuleLease? differentProject = await queue.acquire(
      projectId: 'q',
      modulePath: 'a',
      createdMs: 30,
    );
    final AssistantModuleLease? first = await earlier;
    expect(acquired, <String>['earlier']);
    first!.release();
    first.release();
    final AssistantModuleLease? second = await later;
    expect(acquired, <String>['earlier', 'later']);
    second!.release();
    other!.release();
    differentProject!.release();
  });

  test('未知模块作为项目屏障，取消排队者不阻塞后续', () async {
    final AssistantModuleQueue queue = AssistantModuleQueue();
    final AssistantModuleLease first = (await queue.acquire(
      projectId: 'p',
      modulePath: 'a',
      createdMs: 1,
    ))!;
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final Future<AssistantModuleLease?> barrier = queue.acquire(
      projectId: 'p',
      createdMs: 2,
      cancellation: cancellation,
    );
    var started = false;
    final Future<AssistantModuleLease?> next = queue.acquire(
      projectId: 'p',
      modulePath: 'b',
      createdMs: 3,
    );
    unawaited(next.then((_) => started = true));
    await _drain();
    expect(started, isFalse);
    cancellation.cancel();
    expect(await barrier, isNull);
    final AssistantModuleLease second = (await next)!;
    expect(started, isTrue);
    second.release();
    first.release();
  });

  test('真实图谱按项目分层：项目根、模块祖先与连线端点全部存在', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            // 模块行按项目归属；两个项目各自的空模块各自成节点。
            AssistantMemoryModule(
              id: 'empty-p1',
              name: '空模块',
              updatedMs: 0,
              projectId: 'p1',
            ),
            AssistantMemoryModule(
              id: 'empty-p2',
              name: '空模块',
              updatedMs: 0,
              projectId: 'p2',
            ),
          ],
          records: <AssistantMemoryRecord>[
            _record(
              'a',
              module: '/研发//编辑器/',
              entities: const <String>['编辑器', '研发'],
            ),
            // 模块记录定义 p1 的模块树；记忆里的模块路径靠它落到对应模块。
            const AssistantMemoryRecord(
              id: 'editor-module',
              conversationId: 'c1',
              kind: AssistantMemoryKind.module,
              module: '研发/编辑器',
              text: '编辑器模块',
              createdMs: 1,
              projectId: 'p1',
            ),
            _record(
              'b',
              conversation: 'c2',
              project: 'p2',
              turn: 't2',
              module: '其他',
            ),
          ],
        );
    final Set<String> ids = graph.nodes
        .map((AssistantMemoryGraphNode node) => node.id)
        .toSet();
    expect(
      ids,
      containsAll(<String>[
        'project:p1',
        'project:p2',
        'module:p1/未分类',
        'module:p1/研发',
        'module:p1/研发/编辑器',
        'module:p2/未分类',
        // 两个项目各自的模块行都挂在各自项目根下。
        'module:p1/空模块',
        'module:p2/空模块',
        'memory:a',
        'memory:b',
        'entity:编辑器',
        'entity:研发',
      ]),
    );
    expect(
      ids.contains('module:研发/编辑器'),
      isFalse,
      reason: '模块路径不再跨项目共享，节点带项目前缀',
    );
    expect(
      ids.any(
        (String id) =>
            id.startsWith('conversation:') || id.startsWith('turn:'),
      ),
      isFalse,
      reason: '图谱只包含项目、模块、记忆与实体',
    );
    expect(
      graph.edges.every(
        (AssistantMemoryGraphEdge edge) =>
            ids.contains(edge.from) && ids.contains(edge.to),
      ),
      isTrue,
    );
    expect(
      graph.edges.map(
        (AssistantMemoryGraphEdge edge) =>
            (edge.from, edge.to, edge.relation),
      ),
      containsAll(<(String, String, String)>[
        ('project:p1', 'module:p1/未分类', '项目归属'),
        ('project:p1', 'module:p1/研发', '项目归属'),
        ('module:p1/研发', 'module:p1/研发/编辑器', '模块层级'),
        ('module:p1/研发/编辑器', 'memory:a', '记忆归属'),
        ('module:p2/未分类', 'memory:b', '记忆归属'),
        ('project:p2', 'module:p2/空模块', '项目归属'),
      ]),
    );
    expect(
      graph.edges.any(
        (AssistantMemoryGraphEdge edge) =>
            edge.from == 'module:p2/空模块' || edge.to == 'module:p2/空模块',
      ),
      isTrue,
      reason: '空模块挂在项目根下，不再是孤立节点',
    );
    final AssistantMemoryGraphSnapshot scoped = graph.scope(
      conversationId: 'c1',
      projectId: 'p1',
    );
    expect(
      scoped.nodes.any(
        (AssistantMemoryGraphNode node) => node.id.startsWith('project:p2'),
      ),
      isFalse,
    );
    expect(
      scoped.nodes.map((AssistantMemoryGraphNode node) => node.id),
      containsAll(<String>['project:p1', 'module:p1/未分类']),
      reason: '按项目筛选后仍保留该项目的项目根与未分类模块',
    );
    expect(scoped.projects, <String>{'p1', 'p2'});
    expect(
      scoped.nodes.map((AssistantMemoryGraphNode node) => node.id),
      contains('module:p1/研发/编辑器'),
    );
  });

  test('同名执行模块按项目和会话过滤，尚无记忆的执行也能显示', () {
    const AssistantActiveTurn other = AssistantActiveTurn(
      id: 'other-run',
      conversationId: 'c2',
      projectId: 'p2',
      module: '研发/编辑器',
    );
    const AssistantActiveTurn current = AssistantActiveTurn(
      id: 'new-run',
      conversationId: 'c3',
      projectId: 'p1',
      module: '研发/导出',
    );
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[_record('existing')],
          activeTurns: const <AssistantActiveTurn>[other, current],
        );
    expect(
      graph.scope(conversationId: 'c1', projectId: 'p1').executingOnly().nodes,
      isEmpty,
    );
    final AssistantMemoryGraphSnapshot executing = graph
        .scope(conversationId: 'c3', projectId: 'p1')
        .executingOnly();
    expect(
      executing.nodes.map((node) => node.id),
      unorderedEquals(<String>['module:p1/研发', 'module:p1/研发/导出']),
      reason: '执行中的模块路径按项目隔离',
    );
    expect(executing.edges.single.relation, '模块层级');
  });

  test('执行中筛选只标记执行中的模块', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[
            _record('a'),
            _record('old', turn: 'old'),
          ],
          activeTurns: const <AssistantActiveTurn>[
            AssistantActiveTurn(
              id: 't1',
              conversationId: 'c1',
              projectId: 'p1',
              module: '研发/编辑器',
            ),
          ],
        );
    final AssistantMemoryGraphSnapshot active = graph.executingOnly();
    expect(
      active.nodes.map((AssistantMemoryGraphNode node) => node.id),
      containsAll(<String>['module:p1/研发', 'module:p1/研发/编辑器']),
    );
    expect(
      active.nodes.any(
        (AssistantMemoryGraphNode node) => node.id.startsWith('memory:'),
      ),
      isFalse,
    );
  });

  test('图谱标题不会切断 Unicode 代理对', () {
    final String text = '${List<String>.filled(49, '字').join()}😀尾';
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[_record('emoji', text: text)],
        );
    expect(
      graph.nodes
          .firstWhere(
            (AssistantMemoryGraphNode node) => node.id == 'memory:emoji',
          )
          .title,
      '${List<String>.filled(49, '字').join()}😀…',
    );
  });

  test('清空上下文标记保留原始记录并可往返', () {
    final List<AssistantMessage> messages = <AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.user,
        content: '旧请求',
        createdMs: 1,
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '重置',
        createdMs: 2,
        isContextReset: true,
      ),
      const AssistantMessage(
        role: AssistantRole.user,
        content: '新请求',
        createdMs: 3,
      ),
    ];
    // 运行上下文由 Pi 会话持有；Dart 只记录重置标记并保留全部聊天记录。
    expect(messages, hasLength(3));
    expect(
      AssistantMessage.fromJson(messages[1].toJson()).isContextReset,
      isTrue,
    );
    expect(messages.last.content, '新请求');
  });

  test('小上下文不伪造最小预算，配置切换保留能力开关', () {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'http://local',
      model: 'm',
      contextBudget: 3,
      maxTurns: 2048,
      runtimeMemoryEnabled: false,
      disabledToolNames: <String>{'write_memory_graph'},
      disabledSkillPaths: <String>{'a'},
    );
    expect(config.effectiveContextBudget, 3);
    expect(config.effectiveMaxTokens, 0);
    expect(config.effectiveMaxTurns, 1024);
    final AiProviderConfig saved = AiProviderConfig.fromJson(
      config.copyWith(model: 'next').toJson(),
    );
    expect(saved.runtimeMemoryEnabled, isFalse);
    expect(saved.disabledToolNames, config.disabledToolNames);
    expect(
      config.copyWith(contextBudget: 100, maxTokens: 100).effectiveMaxTokens,
      25,
    );
    expect(
      AssistantPermissionMode.fromWire('DEFAULT'),
      AssistantPermissionMode.defaultMode,
    );
  });

  test('检索证据不展开完整正文，手动归属元数据可往返', () {
    final AssistantMemoryRecord record = _record(
      'id',
    ).copyWith(manualAssignment: true);
    final Map<String, dynamic> evidence = AssistantMemorySearchMatch(
      record: record,
      score: 11,
      matchedFields: <String>['text'],
      matchedTerms: <String>['快照'],
      snippetField: 'text',
      snippet: '快照',
    ).toJson();
    expect(evidence.containsKey('text'), isFalse);
    expect(evidence['snippet'], '快照');
    expect(
      AssistantMemoryRecord.fromJson(record.toJson()).manualAssignment,
      isTrue,
    );
    expect(record.copyWith(module: '新模块').turnId, 't1');
  });

  test('原始报文旁路保持响应字节并移除认证头和 URL 凭据', () async {
    final List<AssistantWireRecord> records = <AssistantWireRecord>[];
    final String payload = 'data: {"text":"你好"}\n\ndata: [DONE]\n';
    final AssistantWireRecordingClient client = AssistantWireRecordingClient(
      onRecord: (AssistantWireRecord record) async => records.add(record),
      inner: MockClient((http.Request request) async {
        expect(request.headers['authorization'], 'Bearer secret-bearer');
        return http.Response(
          payload,
          200,
          headers: <String, String>{
            'set-cookie': 'private',
            'content-type': 'text/event-stream; charset=utf-8',
          },
        );
      }),
    );
    addTearDown(client.close);
    final http.Response response = await client.post(
      Uri.parse('https://user:password@local/chat?key=secret-query&model=m'),
      headers: <String, String>{'authorization': 'Bearer secret-bearer'},
      body: '{"message":"你好"}',
    );
    expect(response.body, payload);
    expect(records.single.responseBody, payload);
    final String saved = jsonEncode(records.single.toJson());
    expect(saved, isNot(contains('secret-bearer')));
    expect(saved, isNot(contains('secret-query')));
    expect(saved, isNot(contains('password')));
    expect(records.single.responseHeaders.containsKey('set-cookie'), isFalse);
  });

  test('请求异常留存不会重新泄漏 URL 和头部凭据', () async {
    final List<AssistantWireRecord> records = <AssistantWireRecord>[];
    final Uri uri = Uri.parse('https://local/chat?api_key=private-query');
    final AssistantWireRecordingClient client = AssistantWireRecordingClient(
      onRecord: (AssistantWireRecord record) async => records.add(record),
      inner: MockClient(
        (http.Request request) async => throw http.ClientException(
          'failed $uri Bearer private-header',
          uri,
        ),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client.get(
        uri,
        headers: <String, String>{'authorization': 'Bearer private-header'},
      ),
      throwsA(isA<http.ClientException>()),
    );
    expect(records.single.error, isNot(contains('private-query')));
    expect(records.single.error, isNot(contains('private-header')));
  });
}
