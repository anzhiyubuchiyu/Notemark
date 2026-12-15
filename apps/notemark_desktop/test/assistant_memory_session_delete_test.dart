import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_team_service.dart';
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

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late AssistantService service;
  late AssistantTeamService teamService;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_memory_delete_');
    paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    service = AssistantService(paths: paths, secureStorage: _StubStorage());
    teamService = AssistantTeamService(paths: paths);
  });

  tearDown(() {
    teamService.dispose();
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  Future<void> writeMemory(
    String id, {
    required String conversationId,
    required String projectId,
    String text = '会话记忆',
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      await SqliteAssistantMemoryStore(database).write(
        AssistantMemoryRecord(
          id: id,
          conversationId: conversationId,
          kind: AssistantMemoryKind.fact,
          module: '',
          text: text,
          createdMs: 1,
          projectId: projectId,
          turnId: 'turn-$id',
        ),
      );
    } finally {
      database.close();
    }
  }

  Future<Set<String>> memoryIds(
    AssistantService service,
    String projectId,
  ) async {
    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1', projectId: projectId);
    return <String>{
      for (final AssistantMemoryGraphNode node in graph.nodes)
        if (node.record != null) node.record!.id,
    };
  }

  test('删除主会话只保留其它会话的记忆，子代理与团队记忆一并清除', () async {
    final AssistantConversation a = await service.createConversation(
      's1',
      id: 'c-a',
      nowMs: 1,
      title: '会话 A',
      workspaceDirectory: p.join(root.path, 'alpha'),
    );
    final AssistantConversation b = await service.createConversation(
      's1',
      id: 'c-b',
      nowMs: 2,
      title: '会话 B',
      workspaceDirectory: p.join(root.path, 'beta'),
    );
    expect(a.projectId, isNot(b.projectId));
    final AssistantTeam team = await teamService.createTeam(
      spaceId: 's1',
      leadConversationId: a.id,
      projectId: a.projectId,
      name: '协作团队',
      goalTitle: '完成本次任务',
      leadMemberId: 'lead-${a.id}',
      nowMs: 3,
    );
    final AssistantTeamMember member = await teamService.addMember(
      spaceId: 's1',
      teamId: team.id,
      name: '成员',
      nowMs: 4,
    );

    await writeMemory('m-a', conversationId: a.id, projectId: a.projectId);
    await writeMemory(
      'm-a-sub',
      conversationId: AssistantService.subAgentSessionId(a.id, 'sub-1'),
      projectId: a.projectId,
    );
    await writeMemory(
      'm-team',
      conversationId: member.conversationId,
      projectId: a.projectId,
    );
    await writeMemory('m-b', conversationId: b.id, projectId: b.projectId);
    expect(
      await memoryIds(service, a.projectId),
      containsAll(<String>['m-a', 'm-a-sub', 'm-team']),
    );

    final List<String> notified = <String>[];
    final subscription = service.memoryChanges.listen(notified.add);
    await service.delete('s1', a.id);
    // 通知是同步加入广播流的，等待一轮事件循环即可收到。
    await Future<void>.delayed(Duration.zero);
    await subscription.cancel();

    expect(notified, <String>['s1']);
    expect(await service.findConversation('s1', a.id), isNull);
    expect(await service.findConversation('s1', b.id), isNotNull);
    expect(await memoryIds(service, a.projectId), isEmpty);
    expect(await memoryIds(service, b.projectId), <String>{'m-b'});
    // store 侧确认物理删除：读了不再出现在检索里。
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      final List<AssistantMemoryRecord> left = await SqliteAssistantMemoryStore(
        database,
      ).search(query: '', limit: -1);
      expect(left.map((AssistantMemoryRecord record) => record.id), <String>[
        'm-b',
      ]);
    } finally {
      database.close();
    }
  });
}
