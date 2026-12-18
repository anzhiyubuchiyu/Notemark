import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_conversation_list.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript_view.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_turn_runner.dart';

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

/// 按脚本产出运行事件的网关；脚本里的 Completer 让测试停在运行中途检查界面状态。
class _ScriptedGateway implements AssistantAgentGateway {
  _ScriptedGateway(this._script);

  final Stream<AssistantRunEvent> Function() _script;

  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      const Stream<ChatChunk>.empty();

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
  }) => _script();

  @override
  Future<void> close() async {}
}

/// 等一个异步条件成立；超时直接失败，避免测试挂住。
Future<void> _waitForAsync(
  Future<bool> Function() ready, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final int start = DateTime.now().millisecondsSinceEpoch;
  while (!await ready()) {
    if (DateTime.now().millisecondsSinceEpoch - start >
        timeout.inMilliseconds) {
      fail('等待运行中的会话提示落库超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _MemorySecureStorage storage;

  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test-model',
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('assistant_compaction_live_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _MemorySecureStorage();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    SqliteAssistantRepository(
      database,
    ).createConversation(id: 'c1', title: '会话', nowMs: 1);
    database.close();
  });

  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上句柄释放偶有滞后。
    }
  });

  test('运行中自动压缩的回执插在当前时刻，不等到停止后才回到正确位置', () async {
    final Completer<void> hold = Completer<void>();
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    final _ScriptedGateway gateway = _ScriptedGateway(() async* {
      yield const AssistantRunEvent(text: '前半段输出。');
      yield const AssistantRunEvent(
        autoCompacted: true,
        tokensBefore: 289100,
        tokensAfter: 57600,
      );
      await hold.future;
      yield const AssistantRunEvent(text: '后半段输出。', done: true);
    });
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    final AssistantMessage question = const AssistantMessage(
      role: AssistantRole.user,
      content: '问题',
      createdMs: 2,
    );
    await service.append('s1', 'c1', question, nowMs: 2);

    final AssistantTurnRunner runner = service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: config,
      history: await service.messages('s1', 'c1'),
    );

    await _waitForAsync(() async {
      final List<AssistantMessage> current = await service.messages('s1', 'c1');
      return current.any((AssistantMessage m) => m.isCompactionNotice);
    });

    expect(identical(service.activeTurn('s1', 'c1'), runner), isTrue);
    final List<AssistantTimelineEntry> entries = runner.stream.value.entries;
    expect(
      entries.where((AssistantTimelineEntry e) => e.text.isNotEmpty).first.text,
      '前半段输出。',
    );
    final List<AssistantTimelineEntry> inserts = entries
        .where((AssistantTimelineEntry e) => e.isInsert)
        .toList();
    expect(
      inserts,
      hasLength(1),
      reason: '运行中的压缩回执必须作为时间线条目插在到达时刻，不能只落库',
    );
    expect(inserts.single.message!.isCompactionNotice, isTrue);
    expect(
      entries.last.isInsert,
      isTrue,
      reason: '回执应排在本轮已生成内容之后，而不是被推到整轮结束',
    );

    hold.complete();
    await runner.done;
  });

  test('运行中的能力变更提示也插在当前时刻', () async {
    final Completer<void> hold = Completer<void>();
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    final _ScriptedGateway gateway = _ScriptedGateway(() async* {
      yield const AssistantRunEvent(text: '先输出一段。');
      yield const AssistantRunEvent(
        capabilityChange: AssistantCapabilityChange(addedTools: <String>['bash']),
      );
      await hold.future;
      yield const AssistantRunEvent(text: '再输出一段。', done: true);
    });
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    await service.append(
      's1',
      'c1',
      const AssistantMessage(role: AssistantRole.user, content: '问题', createdMs: 2),
      nowMs: 2,
    );

    final AssistantTurnRunner runner = service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: config,
      history: await service.messages('s1', 'c1'),
    );

    await _waitForAsync(() async {
      final List<AssistantMessage> current = await service.messages('s1', 'c1');
      return current.any((AssistantMessage m) => m.isCapabilityNotice);
    });
    final List<AssistantTimelineEntry> inserts = runner.stream.value.entries
        .where((AssistantTimelineEntry e) => e.isInsert)
        .toList();
    expect(inserts, hasLength(1));
    expect(inserts.single.message!.isCapabilityNotice, isTrue);

    hold.complete();
    await runner.done;
  });

  testWidgets('运行中的压缩回执渲染成居中提示行，落在前后两段输出之间', (WidgetTester tester) async {
    const AssistantMessage notice = AssistantMessage(
      role: AssistantRole.system,
      content: '上下文已自动压缩：289.1k → 57.6k Token。聊天记录仍保留在本会话中，可随时回看；后续回复基于压缩后的上下文继续。',
      createdMs: 30,
      isCompactionNotice: true,
    );
    final ValueNotifier<AssistantStreamSnapshot> stream =
        ValueNotifier<AssistantStreamSnapshot>(
          AssistantStreamSnapshot(
            entries: <AssistantTimelineEntry>[
              AssistantTimelineEntry.text('前半段输出。'),
              AssistantTimelineEntry.insert(notice),
              AssistantTimelineEntry.text('后半段输出。'),
            ],
          ),
        );
    addTearDown(stream.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantTranscriptView(
            scroll: AssistantConversationScroll(),
            messages: const <AssistantMessage>[
              AssistantMessage(
                role: AssistantRole.user,
                content: '问题',
                createdMs: 10,
              ),
              AssistantMessage(
                role: AssistantRole.assistant,
                content: '',
                model: 'test',
                createdMs: 0,
              ),
            ],
            stream: stream,
            sending: true,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(AssistantSessionNoticeLine), findsOneWidget);
    final double beforeY = tester.getTopLeft(find.text('前半段输出。')).dy;
    final double noticeY = tester.getTopLeft(find.byType(AssistantSessionNoticeLine)).dy;
    final double afterY = tester.getTopLeft(find.text('后半段输出。')).dy;
    expect(beforeY, lessThan(noticeY), reason: '回执必须排在已生成的前半段输出之后');
    expect(noticeY, lessThan(afterY), reason: '回执必须排在后半段输出之前，而不是堆到末尾');
  });
}
