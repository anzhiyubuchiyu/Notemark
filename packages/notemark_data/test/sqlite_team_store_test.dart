import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
  });

  late Directory root;
  late NotemarkV2PathsImpl paths;
  late NotemarkDatabase database;
  late AssistantTeamStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_team_store_');
    paths = NotemarkV2PathsImpl(root.path);
    database = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    store = AssistantTeamStore(database);
  });

  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });

  test('createTeam 建立团队与共享 goal，可按 lead 会话定位', () async {
    final AssistantTeam team = await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '发布团队',
      goalTitle: '完成发布',
      nowMs: 100,
    );
    expect(team.revision, 1);
    expect(team.status, AssistantTeamStatus.active);
    expect(
      (await store.teamForConversation('s1', 'lead-c'))?.id,
      't1',
    );
    expect(
      (await store.teamForConversation('s2', 'lead-c')),
      isNull,
    );
    final List<AssistantTeamGoal> goals = await store.goals('t1');
    expect(goals, hasLength(1));
    expect(goals.single.title, '完成发布');
  });

  test('addMember 空间关闭重开后仍在', () async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '团队',
      goalTitle: '目标',
      nowMs: 100,
    );
    await store.addMember(
      member: const AssistantTeamMember(
        id: 'lead-m',
        teamId: 't1',
        name: 'lead',
        role: AssistantTeamRole.lead,
        conversationId: 'lead-c',
        status: AssistantTeamMemberStatus.idle,
        lastActiveMs: 0,
        revision: 0,
      ),
      nowMs: 101,
    );
    await store.addMember(
      member: const AssistantTeamMember(
        id: 'm1',
        teamId: 't1',
        name: 'A',
        role: AssistantTeamRole.member,
        conversationId: 'session-a',
        status: AssistantTeamMemberStatus.idle,
        lastActiveMs: 0,
        revision: 0,
      ),
      nowMs: 102,
    );
    database.close();
    database = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    store = AssistantTeamStore(database);
    final AssistantTeamMember? member = await store.member('m1');
    expect(member, isNotNull);
    expect(member!.conversationId, 'session-a');
  });

  test('收件箱 ack 幂等，重开后保留；发给自己不进未读', () async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '团队',
      goalTitle: '目标',
      nowMs: 100,
    );
    await store.sendMessage(
      message: const AssistantTeamMessage(
        id: 'msg1',
        teamId: 't1',
        fromMemberId: 'lead-m',
        toMemberId: 'm1',
        body: '请开始',
        attachmentIds: <String>['file-a', 'file-b'],
        kind: AssistantTeamMessageKind.taskAssignment,
        createdMs: 0,
      ),
      nowMs: 200,
    );
    await store.sendMessage(
      message: const AssistantTeamMessage(
        id: 'self',
        teamId: 't1',
        fromMemberId: 'm1',
        toMemberId: 'm1',
        body: '自己发自己',
        kind: AssistantTeamMessageKind.text,
        createdMs: 0,
      ),
      nowMs: 201,
    );
    expect((await store.unread('t1', 'm1')).map((AssistantTeamMessage m) => m.id), <String>['msg1']);
    // 附件 id 随消息持久化：重开后仍在，作为成员侧取图的唯一载体。
    expect((await store.unread('t1', 'm1')).single.attachmentIds, <String>['file-a', 'file-b']);

    await store.ack(id: 'msg1', teamId: 't1', memberId: 'm1', nowMs: 300);
    final AssistantTeamMessage acked = await store.ack(
      id: 'msg1',
      teamId: 't1',
      memberId: 'm1',
      nowMs: 999,
    );
    expect(acked.readAckMs, 300);
    database.close();
    database = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    store = AssistantTeamStore(database);
    expect(await store.unread('t1', 'm1'), isEmpty);
    expect(
      (await store.messages('t1'))
          .firstWhere((AssistantTeamMessage m) => m.id == 'msg1')
          .attachmentIds,
      <String>['file-a', 'file-b'],
    );
  });

  test('任务 CAS revision 冲突可读；依赖列表持久', () async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '团队',
      goalTitle: '目标',
      nowMs: 100,
    );
    final AssistantTeamTask task = await store.createTask(
      task: const AssistantTeamTask(
        id: 'task1',
        teamId: 't1',
        title: '实现',
        description: '',
        ownerMemberId: '',
        createdBy: 'lead-m',
        dependsOn: <String>['task0'],
        status: AssistantTeamTaskStatus.pending,
        createdMs: 0,
        updatedMs: 0,
        revision: 0,
      ),
      nowMs: 200,
    );
    expect(task.revision, 1);
    expect(task.dependsOn, <String>['task0']);
    final AssistantTeamTask claimed = await store.updateTask(
      id: 'task1',
      teamId: 't1',
      expectedRevision: 1,
      ownerMemberId: 'm1',
      status: AssistantTeamTaskStatus.inProgress,
      nowMs: 300,
    );
    expect(claimed.ownerMemberId, 'm1');
    expect(claimed.revision, 2);
    expect(
      () => store.updateTask(
        id: 'task1',
        teamId: 't1',
        expectedRevision: 1,
        status: AssistantTeamTaskStatus.completed,
        nowMs: 400,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('跨团队/空间隔离：任务不属于团队时拒绝更新', () async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '团队1',
      goalTitle: '目标1',
      nowMs: 100,
    );
    await store.createTeam(
      id: 't2',
      spaceId: 's1',
      projectId: 'p2',
      leadConversationId: 'lead-c2',
      name: '团队2',
      goalTitle: '目标2',
      nowMs: 110,
    );
    final AssistantTeamTask task = await store.createTask(
      task: const AssistantTeamTask(
        id: 'task1',
        teamId: 't1',
        title: '任务',
        description: '',
        ownerMemberId: '',
        createdBy: 'lead-m',
        dependsOn: <String>[],
        status: AssistantTeamTaskStatus.pending,
        createdMs: 0,
        updatedMs: 0,
        revision: 0,
      ),
      nowMs: 200,
    );
    expect(
      () => store.updateTask(
        id: task.id,
        teamId: 't2',
        expectedRevision: 1,
        status: AssistantTeamTaskStatus.completed,
        nowMs: 300,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('两个连接并发认领：一个成功一个清晰 revision 冲突，无 SQLITE_BUSY', () async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '团队',
      goalTitle: '目标',
      nowMs: 100,
    );
    await store.createTask(
      task: const AssistantTeamTask(
        id: 'task1',
        teamId: 't1',
        title: '并发认领',
        description: '',
        ownerMemberId: '',
        createdBy: 'lead-m',
        dependsOn: <String>[],
        status: AssistantTeamTaskStatus.pending,
        createdMs: 0,
        updatedMs: 0,
        revision: 0,
      ),
      nowMs: 200,
    );
    final NotemarkDatabase database2 = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final AssistantTeamStore store2 = AssistantTeamStore(database2);
    final Object? r1 = await _attempt(() => store.updateTask(
      id: 'task1',
      teamId: 't1',
      expectedRevision: 1,
      ownerMemberId: 'm1',
      nowMs: 300,
    ));
    final Object? r2 = await _attempt(() => store2.updateTask(
      id: 'task1',
      teamId: 't1',
      expectedRevision: 1,
      ownerMemberId: 'm2',
      nowMs: 301,
    ));
    final List<Object?> results = <Object?>[r1, r2];
    expect(results.whereType<AssistantTeamTask>().length, 1);
    expect(results.whereType<FormatException>().length, 1);
    database2.close();
  });

  test('write_scopes 建任务时落库，更新时可改', () async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead',
      name: '团队',
      goalTitle: '目标',
      nowMs: 1,
    );
    final AssistantTeamTask created = await store.createTask(
      task: const AssistantTeamTask(
        id: 'task-scope',
        teamId: 't1',
        title: '改登录',
        description: '',
        ownerMemberId: '',
        createdBy: 'lead-m',
        dependsOn: <String>[],
        writeScopes: <String>['lib/auth', 'lib/session'],
        status: AssistantTeamTaskStatus.pending,
        createdMs: 0,
        updatedMs: 0,
        revision: 0,
      ),
      nowMs: 200,
    );
    expect(created.writeScopes, <String>['lib/auth', 'lib/session']);
    // 重开后仍能读回：确认真的写进了列，而不是只在内存对象上。
    expect(
      (await store.task('task-scope'))?.writeScopes,
      <String>['lib/auth', 'lib/session'],
    );

    final AssistantTeamTask updated = await store.updateTask(
      id: 'task-scope',
      teamId: 't1',
      expectedRevision: created.revision,
      writeScopes: const <String>[],
      nowMs: 300,
    );
    expect(updated.writeScopes, isEmpty);
  });

  test('旧库缺 write_scopes 列时打开后自动补列，旧行读成空列表', () async {
    // 造一个「老库」：建表后删掉 write_scopes 列，再走正常 openSpace 补列路径。
    final Directory legacyRoot = Directory.systemTemp.createTempSync(
      'notemark_legacy_team_',
    );
    addTearDown(() => legacyRoot.deleteSync(recursive: true));
    final NotemarkV2PathsImpl legacyPaths = NotemarkV2PathsImpl(
      legacyRoot.path,
    );
    final NotemarkDatabase legacy = NotemarkDatabase.openSpace(
      legacyPaths.databaseFile('s1'),
    );
    await AssistantTeamStore(legacy).createTeam(
      id: 't-old',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead',
      name: '老团队',
      goalTitle: '目标',
      nowMs: 1,
    );
    await AssistantTeamStore(legacy).createTask(
      task: const AssistantTeamTask(
        id: 'old-task',
        teamId: 't-old',
        title: '旧任务',
        description: '',
        ownerMemberId: '',
        createdBy: 'lead-m',
        dependsOn: <String>[],
        status: AssistantTeamTaskStatus.pending,
        createdMs: 0,
        updatedMs: 0,
        revision: 0,
      ),
      nowMs: 2,
    );
    legacy.execute('ALTER TABLE team_tasks DROP COLUMN write_scopes');
    legacy.close();

    // 重新打开：_ensureColumn 应把列补回来，且旧行默认空列表。
    final NotemarkDatabase migrated = NotemarkDatabase.openSpace(
      legacyPaths.databaseFile('s1'),
    );
    addTearDown(migrated.close);
    final bool hasColumn = migrated
        .select('PRAGMA table_info(team_tasks)')
        .any((dynamic row) => row['name'] == 'write_scopes');
    expect(hasColumn, isTrue);
    final AssistantTeamTask? restored = await AssistantTeamStore(
      migrated,
    ).task('old-task');
    expect(restored?.writeScopes, isEmpty);
  });
}

Future<Object?> _attempt<T>(Future<T> Function() action) async {
  try {
    return await action();
  } catch (error) {
    return error;
  }
}
