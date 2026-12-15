import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _MemoryStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _HeldGateway implements AssistantAgentGateway {
  final Completer<void> started = Completer<void>();

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(done: true);
  }

  @override
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxRepeatedCalls,
    required int maxTurns,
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
    if (!started.isCompleted) started.complete();
    while (cancellation?.isCancelled != true) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 80));
    yield const AssistantRunEvent(cancelled: true, done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  test('团队结束后不再占用 lead 会话，可在同一会话重新建团', () async {
    final Directory root = Directory.systemTemp.createTempSync('diag_team_');
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemoryStorage(),
    );
    addTearDown(() {
      service.dispose();
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 句柄释放延迟不影响结果。
      }
    });

    const String spaceId = 's1';
    const String conversationId = 'c1';
    final NotemarkDatabase db = NotemarkDatabase.openSpace(
      paths.databaseFile(spaceId),
    );
    await SqliteAssistantRepository(
      db,
    ).createConversation(id: conversationId, title: '测试', nowMs: 1);
    db.close();

    final AssistantTeam first = await service.createTeam(
      spaceId: spaceId,
      conversationId: conversationId,
      projectId: 'p1',
      name: '第一队',
      goal: '目标一',
    );
    expect(
      (await service.teamSnapshot(spaceId, conversationId)).team?.id,
      first.id,
    );

    await service.completeTeam(spaceId, first.id);
    // 结束后不再占用会话：快照应回到“无团队”，面板才能显示创建入口。
    final AssistantTeamSnapshot afterComplete = await service.teamSnapshot(
      spaceId,
      conversationId,
    );
    expect(afterComplete.team, isNull);

    final AssistantTeam second = await service.createTeam(
      spaceId: spaceId,
      conversationId: conversationId,
      projectId: 'p1',
      name: '第二队',
      goal: '目标二',
    );
    expect(second.id, isNot(first.id));
    final AssistantTeamSnapshot afterRecreate = await service.teamSnapshot(
      spaceId,
      conversationId,
    );
    expect(afterRecreate.team?.id, second.id);
    expect(afterRecreate.team?.name, '第二队');
  });

  test('服务关闭会取消并等待在途运行收尾后再释放数据库', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'diag_service_shutdown_',
    );
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemoryStorage(),
    );
    final _HeldGateway gateway = _HeldGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    addTearDown(() {
      service.dispose();
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用，临时目录交由系统清理。
      }
    });

    final runner = service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test',
      ),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '保持运行',
          createdMs: 1,
        ),
      ],
    );
    await gateway.started.future;

    bool shutdownCompleted = false;
    final Future<void> shutdown = service.shutdown().then((_) {
      shutdownCompleted = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(shutdownCompleted, isFalse, reason: '取消信号发出后仍需等待运行器完成写库与会话租约释放');

    await shutdown.timeout(const Duration(seconds: 5));
    expect(runner.isRunning, isFalse);
  });
}
