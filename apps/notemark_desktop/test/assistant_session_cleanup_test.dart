import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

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

class _NoopChatGateway implements AssistantChatGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      const Stream<ChatChunk>.empty();

  @override
  Future<void> close() async {}
}

class _CancellableHeldGateway implements AssistantAgentGateway {
  final Completer<void> started = Completer<void>();
  final Completer<void> cancellationObserved = Completer<void>();
  final Completer<void> release = Completer<void>();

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
    if (!cancellationObserved.isCompleted) cancellationObserved.complete();
    await release.future;
    yield const AssistantRunEvent(cancelled: true, done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  test('删除会话同时清掉绑定团队与该会话的 wire 记录', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_cleanup_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);
    // 跳过 Pi worker 拉起：删除逻辑的兜底清理已由单元测试覆盖其余部分。
    service.gatewayFactory = (AiProviderConfig _) => _NoopChatGateway();

    final AssistantTeam team = await service.createTeam(
      spaceId: 's1',
      conversationId: 'c1',
      projectId: 'p1',
      name: '清理团队',
      goal: '目标',
    );
    final AssistantTeamMember member = await service.addTeamMember(
      spaceId: 's1',
      teamId: team.id,
      name: '成员',
    );

    Directory wireOf(String conversationId) => Directory(
      p.join(
        paths.spaceRoot('s1'),
        'assistant',
        'wire',
        sha256.convert(utf8.encode(conversationId)).toString(),
      ),
    );

    final Directory leadWire = wireOf('c1');
    final Directory memberWire = wireOf(member.conversationId);
    for (final Directory directory in <Directory>[leadWire, memberWire]) {
      await directory.create(recursive: true);
      await File(p.join(directory.path, '1.json')).writeAsString('{}');
    }

    await service.delete('s1', 'c1');

    expect((await service.teamSnapshot('s1', 'c1')).team, isNull);
    expect((await service.teamSnapshot('s1', 'c1')).members, isEmpty);
    expect(leadWire.existsSync(), isFalse, reason: '会话 wire 记录应被删除');
    expect(memberWire.existsSync(), isFalse, reason: '团队成员会话的 wire 记录也应删除');
    expect(
      service.subAgentRegistryFor('s1').idsFor(conversationId: 'c1'),
      isEmpty,
      reason: '内存中的运行记录应被移除',
    );
  });

  test('删除会话同时清掉 Pi 会话文件、wire 记录与未引用附件', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_session_cleanup_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);
    // 跳过 Pi worker 拉起，验证宿主自己按会话标识删除会话文件。
    service.gatewayFactory = (AiProviderConfig _) => _NoopChatGateway();
    await service.createConversation('s1', id: 'c1', title: '待删会话', nowMs: 1);

    final Directory sessionDir = Directory(
      p.join(paths.spaceRoot('s1'), 'assistant', 'pi', 'sessions', 'notemark'),
    );
    await sessionDir.create(recursive: true);
    final digest = sha256.convert(utf8.encode('c1'));
    final File sessionFile = File(p.join(sessionDir.path, '$digest.jsonl'));
    await sessionFile.writeAsString('{"type":"session"}\n');
    final Directory wire = Directory(
      p.join(
        paths.spaceRoot('s1'),
        'assistant',
        'wire',
        sha256.convert(utf8.encode('c1')).toString(),
      ),
    );
    await wire.create(recursive: true);
    await File(p.join(wire.path, '1.json')).writeAsString('{}');

    final File source = File(p.join(root.path, 'source.png'))
      ..writeAsBytesSync(<int>[137, 80, 78, 71]);
    final AssistantAttachmentReference attachment = await service
        .importAttachment('s1', source.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final SqliteAssistantRepository repository = SqliteAssistantRepository(
      database,
    );
    final String attachmentPath =
        database.select(
              'SELECT local_path FROM file_objects WHERE id=?',
              <Object?>[attachment.id],
            ).first['local_path']
            as String;
    await repository.appendMessage(
      'c1',
      AssistantMessage(
        role: AssistantRole.user,
        content: '带附件',
        createdMs: 2,
        attachments: <AssistantAttachmentReference>[attachment],
      ),
      nowMs: 2,
    );
    database.close();

    await service.delete('s1', 'c1');

    expect(sessionFile.existsSync(), isFalse, reason: 'Pi 会话文件应被删除');
    expect(wire.existsSync(), isFalse, reason: 'wire 记录应被删除');
    expect(File(attachmentPath).existsSync(), isFalse, reason: '附件文件应被删除');
    final NotemarkDatabase check = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    addTearDown(check.close);
    final Map<String, Object?> row = check.select(
      'SELECT deleted_at FROM file_objects WHERE id=?',
      <Object?>[attachment.id],
    ).first;
    expect(row['deleted_at'], isNotNull, reason: '附件记录应标记删除');
    expect(
      check.select('PRAGMA freelist_count').first.columnAt(0),
      0,
      reason: '删除后应 VACUUM 收缩空闲页',
    );
  });

  test('删除会话前统一停止：运行态归零，重复删除保持安静', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_session_stop_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final List<(String, bool)> running = <(String, bool)>[];
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
      onRunningChanged: (String conversationId, bool value) {
        running.add((conversationId, value));
      },
    );
    addTearDown(service.dispose);
    service.gatewayFactory = (AiProviderConfig _) => _NoopChatGateway();
    await service.createConversation('s1', id: 'c1', title: '待删会话', nowMs: 1);

    await service.delete('s1', 'c1');

    expect(running, contains(('c1', false)), reason: '删除前统一停止，运行态集合里不残留已删会话');
    expect(service.activeTurn('s1', 'c1'), isNull);
    expect(service.pendingItems('s1', 'c1'), isEmpty);

    // 重复删除：已不存在的会话不应抛错，也不留空队列。
    await service.delete('s1', 'c1');
    expect(service.pendingItems('s1', 'c1'), isEmpty);
    expect(
      await service.listConversations('s1', limit: -1),
      isEmpty,
      reason: '不留任何会话信息',
    );
  });

  test('删除会话会等待在途运行收尾后再清理数据库', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_delete_inflight_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);
    final _CancellableHeldGateway gateway = _CancellableHeldGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await service.createConversation('s1', id: 'c1', title: '运行中删除', nowMs: 1);

    service.startTurn(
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

    bool deleted = false;
    final Future<void> delete = service.delete('s1', 'c1').then((_) {
      deleted = true;
    });
    await gateway.cancellationObserved.future;
    await Future<void>.delayed(Duration.zero);
    expect(deleted, isFalse, reason: '运行器还没完成取消收尾时不能删除数据库行');

    gateway.release.complete();
    await delete.timeout(const Duration(seconds: 5));
    expect(deleted, isTrue);
    expect(await service.findConversation('s1', 'c1'), isNull);
  });
}
