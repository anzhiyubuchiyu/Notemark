import 'dart:async';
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

class _NoopGateway implements AssistantAgentGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: '', done: true);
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
    onModelStarted?.call();
    await prepareInject?.call();
    onModelReceived?.call();
    yield const AssistantRunEvent(done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _Storage storage;
  late AssistantService service;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_team_service_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _Storage();
    service = AssistantService(paths: paths, secureStorage: storage);
    // 纯状态测试：注入立即完成的 fake gateway，派工触发的 auto run 可无副作用结束。
    service.gatewayFactory = (AiProviderConfig config) => _NoopGateway();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final SqliteAssistantRepository conversations = SqliteAssistantRepository(
      database,
    );
    await conversations.createConversation(
      id: 'lead-c',
      title: 'lead',
      nowMs: 1,
    );
    database.close();
  });

  tearDown(() {
    service.dispose();
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄滞后。
    }
  });

  Future<AssistantTeam> seedTeam() => service.createTeam(
    spaceId: 's1',
    conversationId: 'lead-c',
    projectId: 'p1',
    name: '发布团队',
    goal: '完成发布',
  );

  test('createTeam 保存 name/goal 并建 lead 成员与共享目标', () async {
    await seedTeam();
    final AssistantTeamSnapshot snapshot = await service.teamSnapshot(
      's1',
      'lead-c',
    );
    expect(snapshot.team?.name, '发布团队');
    expect(snapshot.team?.status, AssistantTeamStatus.active);
    expect(snapshot.members, hasLength(1));
    expect(snapshot.members.single.isLead, isTrue);
    expect(snapshot.goals.single.title, '完成发布');
    expect(service.currentTeamMemberFor('s1', 'lead-c')?.isLead, isTrue);
  });

  test('addMember 持久化并出现在快照', () async {
    final AssistantTeam team = await seedTeam();
    await service.addTeamMember(spaceId: 's1', teamId: team.id, name: 'A');
    final AssistantTeamSnapshot snapshot = await service.teamSnapshot(
      's1',
      'lead-c',
    );
    final AssistantTeamMember a = snapshot.members.firstWhere(
      (AssistantTeamMember m) => m.name == 'A',
    );
    expect(a.isLead, isFalse);
    expect(a.conversationId, contains(team.id));
  });

  test('共享目标所有成员可更新，revision 冲突可读', () async {
    await seedTeam();
    final AssistantTeamSnapshot snapshot = await service.teamSnapshot(
      's1',
      'lead-c',
    );
    final AssistantTeamGoal goal = snapshot.goals.single;
    final AssistantTeamGoal updated = await service.updateTeamGoal(
      spaceId: 's1',
      teamId: goal.teamId,
      goalId: goal.id,
      expectedRevision: goal.revision,
      title: '新目标',
    );
    expect(updated.title, '新目标');
    expect(updated.revision, goal.revision + 1);
    expect(
      () => service.updateTeamGoal(
        spaceId: 's1',
        teamId: goal.teamId,
        goalId: goal.id,
        expectedRevision: goal.revision,
        title: '冲突',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('任务认领与依赖：成员可认领无主任务，前置未完成时不能开始', () async {
    final AssistantTeam team = await seedTeam();
    final AssistantTeamMember a = await service.addTeamMember(
      spaceId: 's1',
      teamId: team.id,
      name: 'A',
    );
    // 前置任务（已完成）
    final AssistantTeamTask first = await service.createTeamTask(
      spaceId: 's1',
      teamId: team.id,
      title: '前置',
      actorMemberId: 'lead-lead-c',
    );
    await service.updateTeamTask(
      spaceId: 's1',
      teamId: team.id,
      taskId: first.id,
      expectedRevision: first.revision,
      status: AssistantTeamTaskStatus.completed,
      actorMemberId: 'lead-lead-c',
    );
    final AssistantTeamTask second = await service.createTeamTask(
      spaceId: 's1',
      teamId: team.id,
      title: '后续',
      dependsOn: <String>[first.id],
      actorMemberId: 'lead-lead-c',
    );
    // 成员认领无主任务
    final AssistantTeamTask claimed = await service.updateTeamTask(
      spaceId: 's1',
      teamId: team.id,
      taskId: second.id,
      expectedRevision: second.revision,
      ownerMemberId: a.id,
      actorMemberId: a.id,
    );
    expect(claimed.ownerMemberId, a.id);
    // 成员开始自己的任务（依赖已完成）
    final AssistantTeamTask started = await service.updateTeamTask(
      spaceId: 's1',
      teamId: team.id,
      taskId: second.id,
      expectedRevision: claimed.revision,
      status: AssistantTeamTaskStatus.inProgress,
      actorMemberId: a.id,
    );
    expect(started.status, AssistantTeamTaskStatus.inProgress);
  });

  test('成员不能完成别人的任务；依赖未完成开始被拒', () async {
    final AssistantTeam team = await seedTeam();
    final AssistantTeamMember a = await service.addTeamMember(
      spaceId: 's1',
      teamId: team.id,
      name: 'A',
    );
    final AssistantTeamMember b = await service.addTeamMember(
      spaceId: 's1',
      teamId: team.id,
      name: 'B',
    );
    final AssistantTeamTask task = await service.createTeamTask(
      spaceId: 's1',
      teamId: team.id,
      title: '别人的任务',
      assignedTo: b.id,
      actorMemberId: 'lead-lead-c',
    );
    expect(
      () => service.updateTeamTask(
        spaceId: 's1',
        teamId: team.id,
        taskId: task.id,
        expectedRevision: task.revision,
        status: AssistantTeamTaskStatus.completed,
        actorMemberId: a.id,
      ),
      throwsA(isA<FormatException>()),
    );

    // 不存在的依赖在创建时即被拒绝。
    expect(
      () => service.createTeamTask(
        spaceId: 's1',
        teamId: team.id,
        title: '等待',
        dependsOn: <String>['不存在的前置'],
        actorMemberId: 'lead-lead-c',
      ),
      throwsA(isA<FormatException>()),
    );

    // 存在但未完成的依赖：可创建登记，但进入执行态被拒。
    final AssistantTeamTask pending = await service.createTeamTask(
      spaceId: 's1',
      teamId: team.id,
      title: '未完前置',
      actorMemberId: 'lead-lead-c',
    );
    final AssistantTeamTask waiting = await service.createTeamTask(
      spaceId: 's1',
      teamId: team.id,
      title: '等待完成',
      dependsOn: <String>[pending.id],
      assignedTo: b.id,
      actorMemberId: 'lead-lead-c',
    );
    expect(
      () => service.updateTeamTask(
        spaceId: 's1',
        teamId: team.id,
        taskId: waiting.id,
        expectedRevision: waiting.revision,
        status: AssistantTeamTaskStatus.inProgress,
        actorMemberId: b.id,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('pause 后自动唤醒被禁用，teamChanges 可观测', () async {
    final AssistantTeam team = await seedTeam();
    final List<AssistantTeamChange> changes = <AssistantTeamChange>[];
    final StreamSubscription<AssistantTeamChange> sub = service.teamChanges
        .listen(changes.add);
    await service.pauseTeam('s1', team.id);
    await Future<void>.delayed(Duration.zero);
    expect(
      changes.any(
        (AssistantTeamChange c) =>
            c.kind == AssistantTeamChangeKind.status && c.teamId == team.id,
      ),
      isTrue,
    );
    expect(
      changes.every((AssistantTeamChange c) => c.conversationId == 'lead-c'),
      isTrue,
    );
    await sub.cancel();
  });

  test('跨空间隔离：s2 无团队快照，s1 团队不受影响', () async {
    await seedTeam();
    final AssistantTeamSnapshot other = await service.teamSnapshot(
      's2',
      'lead-c',
    );
    expect(other.team, isNull);
    expect(other.members, isEmpty);
    final AssistantTeamSnapshot mine = await service.teamSnapshot(
      's1',
      'lead-c',
    );
    expect(mine.team, isNotNull);
  });
}
