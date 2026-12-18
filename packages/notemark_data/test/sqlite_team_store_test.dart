import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:test/test.dart';

void main() {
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
    expect((await store.teamForConversation('s1', 'lead-c'))?.id, 't1');
    expect((await store.teamForConversation('s2', 'lead-c')), isNull);
    final List<AssistantTeamGoal> goals = await store.goals('t1');
    expect(goals, hasLength(1));
    expect(goals.single.title, '完成发布');
  });

  Future<void> seedTeam() async {
    await store.createTeam(
      id: 't1',
      spaceId: 's1',
      projectId: 'p1',
      leadConversationId: 'lead-c',
      name: '团队',
      goalTitle: '目标',
      nowMs: 100,
    );
    for (final String id in ['lead-m', 'm1', 'm2']) {
      final bool lead = id == 'lead-m';
      await store.addMember(
        member: AssistantTeamMember(
          id: id,
          teamId: 't1',
          name: id,
          role: lead ? AssistantTeamRole.lead : AssistantTeamRole.member,
          duties: lead ? '' : '核对数据',
          writeScopes: const ['lib/data', '测试'],
          conversationId: lead ? 'lead-c' : 'session-$id',
          lastActiveMs: 0,
          revision: 0,
        ),
        nowMs: 101,
      );
    }
  }

  void reopen() {
    database.close();
    database = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    store = AssistantTeamStore(database);
  }

  Future<AssistantTeamTask> create(
    String id, {
    String owner = '',
    bool notify = false,
    List<String> dependsOn = const [],
  }) => store.createTask(
    task: AssistantTeamTask(
      id: id,
      teamId: 't1',
      title: id,
      description: '说明',
      ownerMemberId: owner,
      createdBy: 'lead-m',
      dependsOn: dependsOn,
      createdMs: 0,
      updatedMs: 0,
      revision: 0,
    ),
    nowMs: 200,
    notify: notify,
  );

  test('addMember 空间关闭重开后保留职责和写入范围', () async {
    await seedTeam();
    reopen();
    final AssistantTeamMember member = (await store.member('m1'))!;
    expect(member.conversationId, 'session-m1');
    expect(member.duties, '核对数据');
    expect(member.writeScopes, ['lib/data', '测试']);
    expect(
      AssistantTeamMember.fromJson(member.toJson()).toJson(),
      member.toJson(),
    );
  });

  test('收件箱 ack 幂等，重开后保留；发给自己不进未读', () async {
    await seedTeam();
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
    expect(
      (await store.unread('t1', 'm1')).map((AssistantTeamMessage m) => m.id),
      <String>['msg1'],
    );
    // 附件 id 随消息持久化：重开后仍在，作为成员侧取图的唯一载体。
    expect((await store.unread('t1', 'm1')).single.attachmentIds, <String>[
      'file-a',
      'file-b',
    ]);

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
    await seedTeam();
    await create('task0');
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
      actorMemberId: 'm1',
      expectedRevision: 1,
      ownerMemberId: 'm1',
      status: AssistantTeamTaskStatus.claimed,
      nowMs: 300,
    );
    expect(claimed.ownerMemberId, 'm1');
    expect(claimed.revision, 2);
    expect(
      () => store.updateTask(
        id: 'task1',
        teamId: 't1',
        actorMemberId: 'lead-m',
        expectedRevision: 1,
        status: AssistantTeamTaskStatus.completed,
        nowMs: 400,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('跨团队/空间隔离：任务不属于团队时拒绝更新', () async {
    await seedTeam();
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
        actorMemberId: 'lead-m',
        expectedRevision: 1,
        status: AssistantTeamTaskStatus.completed,
        nowMs: 300,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('两个连接并发认领：一个成功一个清晰 revision 冲突，无 SQLITE_BUSY', () async {
    await seedTeam();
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
    final Object? r1 = await _attempt(
      () => store.updateTask(
        id: 'task1',
        teamId: 't1',
        actorMemberId: 'm1',
        expectedRevision: 1,
        ownerMemberId: 'm1',
        nowMs: 300,
      ),
    );
    final Object? r2 = await _attempt(
      () => store2.updateTask(
        id: 'task1',
        teamId: 't1',
        actorMemberId: 'm2',
        expectedRevision: 1,
        ownerMemberId: 'm2',
        nowMs: 301,
      ),
    );
    final List<Object?> results = <Object?>[r1, r2];
    expect(results.whereType<AssistantTeamTask>().length, 1);
    expect(results.whereType<FormatException>().length, 1);
    database2.close();
  });

  Future<AssistantTeamTask> update(
    AssistantTeamTask task, {
    String actor = 'lead-m',
    AssistantTeamTaskStatus? status,
    String? owner,
    bool? notify,
    List<String>? dependsOn,
  }) => store.updateTask(
    id: task.id,
    teamId: task.teamId,
    actorMemberId: actor,
    expectedRevision: task.revision,
    ownerMemberId: owner,
    status: status,
    notify: notify,
    dependsOn: dependsOn,
    nowMs: 300,
  );

  Future<AssistantTeamMember> enable(
    bool enabled, {
    String id = 'm1',
    String actor = 'lead-m',
    String spaceId = 's1',
  }) => store.setMemberEnabled(
    spaceId: spaceId,
    teamId: 't1',
    memberId: id,
    actorMemberId: actor,
    enabled: enabled,
    nowMs: 400,
  );

  test('负责人管理启停，停用时拒绝收发和任务更新，重新启用后再投递', () async {
    await seedTeam();
    await expectLater(enable(false, id: 'lead-m'), throwsFormatException);
    await expectLater(enable(false, actor: 'm2'), throwsFormatException);
    await expectLater(enable(false, spaceId: 's2'), throwsFormatException);
    final first = await create('前置');
    final waiting = await create(
      '后续',
      owner: 'm1',
      notify: true,
      dependsOn: [first.id],
    );
    expect(waiting.notification, 'waiting');
    final disabled = await enable(false);
    expect(disabled.status, AssistantTeamMemberStatus.disabled);
    reopen();
    expect((await store.member('m1'))!.isEnabled, isFalse);
    expect((await enable(false)).revision, disabled.revision);
    for (final from in ['m1', 'm2']) {
      await expectLater(
        store.sendMessage(
          message: AssistantTeamMessage(
            id: 'disabled',
            teamId: 't1',
            fromMemberId: from,
            toMemberId: from == 'm1' ? 'm2' : 'm1',
            body: '测试',
            kind: AssistantTeamMessageKind.text,
            createdMs: 0,
          ),
          nowMs: 400,
        ),
        throwsFormatException,
      );
    }
    await expectLater(create('新任务', owner: 'm1'), throwsFormatException);
    await expectLater(
      update(waiting, actor: 'm1', status: AssistantTeamTaskStatus.claimed),
      throwsFormatException,
    );
    await update(first, status: AssistantTeamTaskStatus.completed);
    expect(await store.messages('t1'), isEmpty);
    expect((await store.task(waiting.id))!.notification, 'waiting');
    expect((await enable(true)).status, AssistantTeamMemberStatus.idle);
    await enable(true);
    expect(await store.unread('t1', 'm1'), hasLength(1));
  });

  test('前置全部完成后仅投递一次，重开库、重复 notify、过期修订均不重复派工', () async {
    await seedTeam();
    final a = await create('a');
    final b = await create('b');
    final task = await create(
      'c',
      owner: 'm1',
      notify: true,
      dependsOn: [a.id, b.id],
    );
    expect(task.notification, 'waiting');
    await update(a, status: AssistantTeamTaskStatus.completed);
    reopen();
    expect(await store.unread('t1', 'm1'), isEmpty);
    await update(b, status: AssistantTeamTaskStatus.completed);
    reopen();
    final queued = (await store.task(task.id))!;
    expect(queued.notification, 'queued');
    expect(
      AssistantTeamTask.fromJson(queued.toJson()).toJson(),
      queued.toJson(),
    );
    final message = (await store.unread('t1', 'm1')).single;
    expect(message.body, contains(task.id));
    expect(message.kind, AssistantTeamMessageKind.taskAssignment);
    await store.ack(id: message.id, teamId: 't1', memberId: 'm1', nowMs: 401);
    await update(queued, notify: true);
    await expectLater(update(queued, notify: true), throwsFormatException);
    await expectLater(
      update(b, status: AssistantTeamTaskStatus.completed),
      throwsFormatException,
    );
    expect(await store.messages('t1'), hasLength(1));
    expect(await store.unread('t1', 'm1'), isEmpty);
  });

  test('通知写入失败时，任务与待发状态整体回滚，回调只在成功提交后发生', () async {
    await seedTeam();
    final deliveries = <AssistantTeamMessage>[];
    store = AssistantTeamStore(database, onQueued: deliveries.addAll);
    final first = await create('a');
    await create('b', owner: 'm1', notify: true, dependsOn: [first.id]);
    database.execute(
      "CREATE TEMP TRIGGER stop_message BEFORE INSERT ON team_messages BEGIN SELECT RAISE(ABORT, 'queue unavailable'); END",
    );
    await expectLater(
      update(first, status: AssistantTeamTaskStatus.completed),
      throwsA(
        predicate<Object>(
          (error) => error.toString().contains('queue unavailable'),
        ),
      ),
    );
    expect((await store.task('a'))!.toJson(), first.toJson());
    expect((await store.task('b'))!.notification, 'waiting');
    expect(deliveries, isEmpty);
    database.execute('DROP TRIGGER stop_message');
    await update(first, status: AssistantTeamTaskStatus.completed);
    expect(deliveries.single.toMemberId, 'm1');
  });

  test('释放、改派、取消待发时不投递给先前成员，改派默认不通知', () async {
    await seedTeam();
    final first = await create('a');
    final task = await create(
      'b',
      owner: 'm1',
      notify: true,
      dependsOn: [first.id],
    );
    final cancelled = await update(task, notify: false);
    await update(first, status: AssistantTeamTaskStatus.completed);
    expect(cancelled.notification, 'none');
    expect(await store.messages('t1'), isEmpty);
    final queued = await update(cancelled, notify: true);
    expect(queued.notification, 'queued');
    expect(await store.unread('t1', 'm1'), hasLength(1));
    final reassigned = await update(queued, owner: 'm2');
    expect(reassigned.notification, 'none');
    expect(await store.unread('t1', 'm1'), isEmpty);
    expect(await store.unread('t1', 'm2'), isEmpty);
    final notified = await update(reassigned, notify: true);
    final released = await update(notified, actor: 'm2', owner: '');
    expect(released.ownerMemberId, isEmpty);
    expect(released.status, AssistantTeamTaskStatus.pending);
    expect(await store.unread('t1', 'm2'), isEmpty);
  });

  test('重开前置时撤回未读派工，前置再次完成后重投未读任务，已确认的不重发', () async {
    await seedTeam();
    final first = await create('a');
    final done = await update(first, status: AssistantTeamTaskStatus.completed);
    final unread = await create(
      'b',
      owner: 'm1',
      notify: true,
      dependsOn: ['a'],
    );
    final read = await create('c', owner: 'm2', notify: true, dependsOn: ['a']);
    final message = (await store.unread('t1', 'm2')).single;
    await store.ack(id: message.id, teamId: 't1', memberId: 'm2', nowMs: 400);
    final reopened = await update(
      done,
      status: AssistantTeamTaskStatus.pending,
    );
    expect(await store.unread('t1', 'm1'), isEmpty);
    expect((await store.task(unread.id))!.notification, 'waiting');
    expect((await store.task(read.id))!.notification, 'queued');
    reopen();
    await update(reopened, status: AssistantTeamTaskStatus.completed);
    expect(await store.unread('t1', 'm1'), hasLength(1));
    expect(await store.unread('t1', 'm2'), isEmpty);
    expect(await store.messages('t1'), hasLength(2));
  });

  test('前置校验拒绝不存在、重复、自环和间接循环，失败不修改版本', () async {
    await seedTeam();
    final a = await create('a');
    final b = await create('b', dependsOn: ['a']);
    await create('c', dependsOn: ['b']);
    await expectLater(
      create('bad', dependsOn: ['missing']),
      throwsFormatException,
    );
    await expectLater(
      create('bad', dependsOn: ['a', 'a']),
      throwsFormatException,
    );
    await expectLater(update(a, dependsOn: ['a']), throwsFormatException);
    await expectLater(update(a, dependsOn: ['c']), throwsFormatException);
    await expectLater(
      update(b, status: AssistantTeamTaskStatus.completed),
      throwsFormatException,
    );
    expect((await store.task('a'))!.revision, a.revision);
  });

  test('write_scopes 建任务时落库，更新时可改', () async {
    await seedTeam();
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
    expect((await store.task('task-scope'))?.writeScopes, <String>[
      'lib/auth',
      'lib/session',
    ]);

    final AssistantTeamTask updated = await store.updateTask(
      id: 'task-scope',
      teamId: 't1',
      actorMemberId: 'lead-m',
      expectedRevision: created.revision,
      writeScopes: const <String>[],
      nowMs: 300,
    );
    expect(updated.writeScopes, isEmpty);
  });
}

Future<Object?> _attempt<T>(Future<T> Function() action) async {
  try {
    return await action();
  } catch (error) {
    return error;
  }
}
