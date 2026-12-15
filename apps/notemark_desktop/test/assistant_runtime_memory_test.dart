import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:path/path.dart' as p;

class _StubStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

Future<Map<String, dynamic>> callTool(
  DesktopToolExecutor executor, {
  required String name,
  required Map<String, dynamic> args,
  String callId = 'call-1',
}) async =>
    jsonDecode(
          await executor.execute(
            AssistantToolCall(
              id: callId,
              name: name,
              argumentsJson: jsonEncode(args),
            ),
          ),
        )
        as Map<String, dynamic>;

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_runtime_memory_');
    paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
  });

  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  DesktopToolExecutor executor({
    required bool allowRuntimeMemory,
    bool allowWrites = false,
    AssistantPermissionMode mode = AssistantPermissionMode.readonly,
    Set<String> disabledToolNames = const <String>{},
    void Function()? onMemoryChanged,
    String? memoryConversationId,
  }) => DesktopToolExecutor(
    paths: paths,
    spaceId: 's1',
    conversationId: 'c1',
    memoryConversationId: memoryConversationId,
    turnId: 'turn-1',
    projectId: 'p1',
    allowWrites: allowWrites,
    allowRuntimeMemory: allowRuntimeMemory,
    mode: mode,
    disabledToolNames: disabledToolNames,
    onMemoryChanged: onMemoryChanged,
    clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
  );

  Future<List<AssistantMemoryRecord>> allMemories() async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      return await SqliteAssistantMemoryStore(
        database,
      ).search(query: '', limit: -1);
    } finally {
      database.close();
    }
  }

  Future<AssistantMemoryRecord?> readMemory(String id) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      return await SqliteAssistantMemoryStore(database).read(id);
    } finally {
      database.close();
    }
  }

  test('工具元数据：remember_memory 为变更类且不可交给只读子代理', () {
    final AssistantToolSpec spec = desktopToolSpecsByName['remember_memory']!;
    expect(spec.mutating, isTrue);
    expect(spec.readOnlyForSubAgent, isFalse);
    expect(desktopReadOnlyToolNames, isNot(contains('remember_memory')));
  });

  test('主模型主动保存：写入 SQLite、可回查、出现在图谱，且不创建项目记忆文档', () async {
    var changed = 0;
    final DesktopToolExecutor tools = executor(
      allowRuntimeMemory: true,
      onMemoryChanged: () => changed++,
    );
    final Map<String, dynamic> result = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{
        'kind': 'preference',
        'text': '用户偏好使用中文交流',
        'entities': <String>['中文'],
      },
    );
    expect(result['kind'], 'preference');
    expect(result['text'], '用户偏好使用中文交流');
    expect(result['projectId'], 'p1');
    expect(result['turnId'], 'turn-1');
    // 记忆绑定发起写入的会话：主对话就是当前会话 id。
    expect(result['conversationId'], 'c1');
    expect(changed, 1);

    final AssistantMemoryRecord? saved = await readMemory(
      result['id'] as String,
    );
    expect(saved, isNotNull);
    expect(saved!.entities, <String>['中文']);

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final List<AssistantMemorySearchMatch> matches =
        await SqliteAssistantMemoryStore(
          database,
        ).searchMatches(query: '中文', projectId: 'p1');
    database.close();
    expect(
      matches.map((AssistantMemorySearchMatch m) => m.record.id),
      contains(saved.id),
    );

    final File memoryMirror = File(
      p.join(paths.projectTeamDir('s1', 'p1'), 'memory.jsonl'),
    );
    final File modulesMirror = File(
      p.join(paths.projectTeamDir('s1', 'p1'), 'modules.json'),
    );
    expect(memoryMirror.existsSync(), isFalse);
    expect(modulesMirror.existsSync(), isFalse);
  });

  test('同 call 重试不重复写入，也不覆盖已有的人工归属', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final Map<String, dynamic> first = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '第一次写入'},
      callId: 'call/retry:1',
    );
    final Map<String, dynamic> retry = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'decision', 'text': '重试覆盖内容'},
      callId: 'call/retry:1',
    );
    expect(retry['id'], first['id']);
    expect(retry['text'], '第一次写入');

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryStore(database).write(
      AssistantMemoryRecord(
        id: first['id'] as String,
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '人工/目录',
        text: '第一次写入',
        createdMs: 1000,
        manualAssignment: true,
        projectId: 'p1',
        turnId: 'turn-1',
      ),
    );
    database.close();
    await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '再次重试'},
      callId: 'call/retry:1',
    );
    final AssistantMemoryRecord? after = await readMemory(
      first['id'] as String,
    );
    expect(after!.module, '人工/目录');
    expect(after.manualAssignment, isTrue);
  });

  test('子代理写入绑定自己的子会话，人工归属不改写绑定', () async {
    // 子代理执行器沿用父会话但把记忆绑定到 `<父会话>--sub--<子代理>`。
    final DesktopToolExecutor tools = executor(
      allowRuntimeMemory: true,
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      memoryConversationId: 'c1--sub--sub-1',
    );
    final Map<String, dynamic> saved = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '子代理写入的记忆'},
      callId: 'sub-write',
    );
    expect(saved['conversationId'], 'c1--sub--sub-1');

    // 人工归属要求先在本轮读回记忆；写回只改模块，不改会话绑定。
    final String read = await tools.execute(
      AssistantToolCall(
        id: 'read',
        name: 'read_memory_graph',
        argumentsJson: jsonEncode(<String, dynamic>{'id': saved['id']}),
      ),
    );
    expect(jsonDecode(read) as List<dynamic>, hasLength(1));
    final Map<String, dynamic> moved = await callTool(
      tools,
      name: 'write_memory_graph',
      args: <String, dynamic>{'id': saved['id'], 'module': '研发/新模块'},
    );
    expect(moved['module'], '研发/新模块');
    expect(moved['conversationId'], 'c1--sub--sub-1');

    final AssistantMemoryRecord? persisted = await readMemory(
      saved['id'] as String,
    );
    expect(persisted!.module, '研发/新模块');
    expect(persisted.conversationId, 'c1--sub--sub-1');
  });

  test('会话所属模块在未传 module 时沿用，且必须存在于本项目模块', () async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryModuleStore(
      database,
    ).create(name: '研发', nowMs: 1, projectId: 'p1');
    database.close();

    DesktopToolExecutor withSessionModule = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: 'turn-1',
      projectId: 'p1',
      memoryModule: '研发',
      allowRuntimeMemory: true,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final Map<String, dynamic> inherited = await callTool(
      withSessionModule,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '没有显式 module'},
    );
    expect(inherited['module'], '研发');
    expect(inherited['moduleNote'], contains('会话所属模块'));

    DesktopToolExecutor withStaleModule = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: 'turn-2',
      projectId: 'p1',
      memoryModule: '研发/不存在',
      allowRuntimeMemory: true,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final Map<String, dynamic> stale = await callTool(
      withStaleModule,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '会话模块已失效'},
      callId: 'call-2',
    );
    expect(stale['module'], '');
    expect(stale['moduleNote'], contains('不在本项目模块清单中'));
  });

  test('关闭或禁用时拒绝写入', () async {
    final DesktopToolExecutor off = executor(allowRuntimeMemory: false);
    final String denied = await off.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'remember_memory',
        argumentsJson: '{"kind":"fact","text":"不应写入"}',
      ),
    );
    expect(denied, contains('未授权'));

    final DesktopToolExecutor disabled = executor(
      allowRuntimeMemory: true,
      disabledToolNames: <String>{'remember_memory'},
    );
    final String disabledResult = await disabled.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'remember_memory',
        argumentsJson: '{"kind":"fact","text":"不应写入"}',
      ),
    );
    expect(disabledResult, contains('禁用'));
    expect(await allMemories(), isEmpty);
  });

  test('文档写权限只读时仍可保存运行时记忆，但文档写入仍被拒绝', () async {
    final DesktopToolExecutor tools = executor(
      allowRuntimeMemory: true,
      allowWrites: false,
      mode: AssistantPermissionMode.readonly,
    );
    final Map<String, dynamic> memory = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '只读模式下的运行时记忆'},
    );
    expect(memory['text'], '只读模式下的运行时记忆');

    final String docWrite = await tools.execute(
      const AssistantToolCall(
        id: 'doc',
        name: 'create_note',
        argumentsJson: '{"title":"不应创建","body":"x"}',
      ),
    );
    expect(docWrite, contains('未授权'));
  });

  test('只读子代理执行器即使直接调用也拒绝运行时记忆写入', () async {
    // 子代理执行器走默认 allowRuntimeMemory=false，且工具不在只读白名单内。
    final DesktopToolExecutor subAgentExecutor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: 'turn-1',
      projectId: 'p1',
      allowWrites: false,
      mode: AssistantPermissionMode.readonly,
    );
    final String denied = await subAgentExecutor.execute(
      const AssistantToolCall(
        id: 'sub',
        name: 'remember_memory',
        argumentsJson: '{"kind":"fact","text":"子代理不应写入"}',
      ),
    );
    expect(denied, contains('未授权'));
    expect(await allMemories(), isEmpty);
  });

  test('写入的记忆出现在 AssistantService 图谱快照', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final Map<String, dynamic> saved = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{
        'kind': 'decision',
        'text': '决定使用本地 SQLite 作为记忆存储',
        'entities': <String>['SQLite'],
      },
      callId: 'graph-visible',
    );
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _StubStorage(),
    );
    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1', conversationId: 'c1', projectId: 'p1');
    expect(
      graph.nodes
          .where((AssistantMemoryGraphNode node) => node.record != null)
          .map((AssistantMemoryGraphNode node) => node.id),
      contains('memory:${saved['id']}'),
    );
  });

  test('本轮新记忆不作为历史证据重新注入，且按项目隔离', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final Map<String, dynamic> mine = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{'kind': 'fact', 'text': '本轮新写入的部署偏好'},
      callId: 'current-turn',
    );
    expect(mine['turnId'], 'turn-1');

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final SqliteAssistantMemoryStore store = SqliteAssistantMemoryStore(
      database,
    );
    // 历史证据检索始终排除当前执行轮次：本轮新写入不会回灌进提示词。
    final List<AssistantMemorySearchMatch> injected = await store.searchMatches(
      query: '部署偏好',
      excludeTurnId: 'turn-1',
      projectId: 'p1',
    );
    expect(injected, isEmpty);
    // 同项目检索可见；跨项目检索不可见。
    final List<AssistantMemorySearchMatch> sameProject = await store
        .searchMatches(query: '部署偏好', projectId: 'p1');
    expect(
      sameProject.map((AssistantMemorySearchMatch m) => m.record.id),
      contains(mine['id']),
    );
    final List<AssistantMemorySearchMatch> otherProject = await store
        .searchMatches(query: '部署偏好', projectId: 'p2');
    expect(otherProject, isEmpty);
    database.close();
  });

  test('输入校验：kind/text 非法与超长实体被拒绝或裁剪', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final String badKind = await tools.execute(
      const AssistantToolCall(
        id: 'bad-kind',
        name: 'remember_memory',
        argumentsJson: '{"kind":"module","text":"x"}',
      ),
    );
    expect(badKind, contains('kind'));
    final String emptyText = await tools.execute(
      const AssistantToolCall(
        id: 'empty',
        name: 'remember_memory',
        argumentsJson: '{"kind":"fact","text":"  "}',
      ),
    );
    expect(emptyText, contains('text'));

    final String stringEntities = await tools.execute(
      const AssistantToolCall(
        id: 'string-entities',
        name: 'remember_memory',
        argumentsJson: '{"kind":"fact","text":"x","entities":"不是数组"}',
      ),
    );
    expect(stringEntities, contains('entities'));
    final String mixedEntities = await tools.execute(
      const AssistantToolCall(
        id: 'mixed-entities',
        name: 'remember_memory',
        argumentsJson: '{"kind":"fact","text":"x","entities":["ok",123]}',
      ),
    );
    expect(mixedEntities, contains('entities'));
    final String stringObjectRefs = await tools.execute(
      const AssistantToolCall(
        id: 'string-object-refs',
        name: 'remember_memory',
        argumentsJson: '{"kind":"decision","text":"x","objectRefs":"不是数组"}',
      ),
    );
    expect(stringObjectRefs, contains('objectRefs'));
    final String mixedObjectRefs = await tools.execute(
      const AssistantToolCall(
        id: 'mixed-object-refs',
        name: 'remember_memory',
        argumentsJson: '{"kind":"decision","text":"x","objectRefs":[123]}',
      ),
    );
    expect(mixedObjectRefs, contains('objectRefs'));
    final String implicitObjectRef = await tools.execute(
      const AssistantToolCall(
        id: 'implicit-object-ref',
        name: 'remember_memory',
        argumentsJson:
            '{"kind":"decision","text":"x","entities":["code:lib/a.dart"]}',
      ),
    );
    expect(implicitObjectRef, contains('objectRefs'));

    final Map<String, dynamic> saved = await callTool(
      tools,
      name: 'remember_memory',
      args: <String, dynamic>{
        'kind': 'fact',
        'text': '合法文本',
        'entities': <String>['a' * 100, 'b' * 3],
      },
      callId: 'long-entity',
    );
    final AssistantMemoryRecord? record = await readMemory(
      saved['id'] as String,
    );
    expect(record!.entities.length, 2);
    expect(record.entities.first.runes.length, 64);
  });
}
