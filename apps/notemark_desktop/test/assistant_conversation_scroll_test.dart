import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_attachment_strip.dart';
import 'package:notemark_desktop/features/assistant/assistant_conversation_list.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_turn_runner.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/infrastructure/attachment_clipboard.dart';
import 'package:notemark_desktop/shared/file_drop_target.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

const ValueKey<String> _messageListKey = ValueKey<String>(
  'assistant-message-list',
);

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _ScrollTestService extends AssistantService {
  _ScrollTestService({required super.paths, required super.secureStorage});

  AssistantTurnRunner? runningTurn;

  @override
  AssistantTurnRunner? activeTurn(String spaceId, String conversationId) {
    final AssistantTurnRunner? runner = runningTurn;
    if (runner != null &&
        runner.spaceId == spaceId &&
        runner.conversationId == conversationId) {
      return runner;
    }
    return super.activeTurn(spaceId, conversationId);
  }
}

void main() {
  Future<_Harness> prepare(
    WidgetTester tester,
    String prefix, {
    bool multiTurn = false,
  }) async {
    tester.view.physicalSize = const ui.Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final Directory root = Directory.systemTemp.createTempSync(prefix);
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDiagnostics diagnostics = AppDiagnostics();
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        diagnostics,
      ),
    ))!;
    final _ScrollTestService service = _ScrollTestService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    final AssistantConversation conversation = (await tester.runAsync(
      () => service.createConversation(
        space.id,
        id: 'conversation-scroll',
        nowMs: 1,
        title: '滚动位置测试',
      ),
    ))!;
    await tester.runAsync(() async {
      // 高度一致的若干回复，让消息区可以稳定地滚动与恢复位置。
      for (int index = 0; index < 16; index++) {
        if (multiTurn) {
          await service.append(
            space.id,
            conversation.id,
            AssistantMessage(
              role: AssistantRole.user,
              content: '第 $index 轮问题。',
              createdMs: 10 + index * 2,
            ),
            nowMs: 10 + index * 2,
          );
        }
        await service.append(
          space.id,
          conversation.id,
          AssistantMessage(
            role: AssistantRole.assistant,
            content: List<String>.filled(
              multiTurn ? 4 + index % 6 : 6,
              '第 $index 条回复的正文段落，用于验证滚动位置恢复。',
            ).join('\n\n'),
          ),
          nowMs: 11 + index * 2,
        );
      }
    });
    return _Harness(
      dependencies: dependencies,
      service: service,
      space: space,
      conversation: conversation,
    );
  }

  Widget buildApp(
    _Harness harness,
    Widget page, {
    Future<AttachmentClipboardData> Function()? clipboard,
  }) => ProviderScope(
    overrides: [
      if (clipboard != null)
        assistantClipboardProvider.overrideWithValue(clipboard),
      appDependenciesProvider.overrideWithValue(harness.dependencies),
      assistantServiceProvider.overrideWithValue(harness.service),
    ],
    child: MaterialApp(
      theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(body: page),
    ),
  );

  Future<void> waitForMessages(WidgetTester tester) async {
    for (int round = 0; round < 120; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.byKey(_messageListKey).evaluate().isNotEmpty) {
        // 等滚动位置按帧收敛（跳底与恢复都在帧末回调里完成）。
        for (int frame = 0; frame < 6; frame++) {
          await tester.pump();
        }
        return;
      }
    }
    throw StateError('消息区未在预期时间内加载');
  }

  ScrollController controllerOf(WidgetTester tester) =>
      tester.widget<CustomScrollView>(find.byKey(_messageListKey)).controller!;

  Future<AssistantTurnRunner> openStreaming(
    WidgetTester tester,
    _Harness harness,
  ) async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: harness.space.id,
      conversationId: harness.conversation.id,
      model: 'scroll-test',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    );
    harness.service.runningTurn = runner;
    harness.chunks = chunks;
    runner.start();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await chunks.close();
    });
    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);
    return runner;
  }

  void publish(AssistantTurnRunner runner, int lines) {
    runner.stream.value = AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[
        AssistantTimelineEntry.text(
          List<String>.generate(lines, (int i) => '流式正文第 $i 段。').join('\n\n'),
        ),
      ],
    );
  }

  /// 等平缓过渡与列表高度回修收敛：过渡按时长推进，跳底在后一帧生效。
  Future<void> settleScroll(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    for (int frame = 0; frame < 30; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> pumpFrames(WidgetTester tester) async {
    for (int frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('流式输出时小幅上翻立即暂停跟随', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_wheel_');
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    publish(runner, 8);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -40),
      ),
    );
    await tester.pump();
    final double readingOffset = controller.offset;
    // 已离开底部，但仍在一屏之内：验证「小幅上翻也算阅读」这条判定。
    expect(controller.position.extentAfter, greaterThan(0));
    expect(controller.position.extentAfter, lessThan(96));

    publish(runner, 12);
    await pumpFrames(tester);
    expect(
      controller.offset,
      closeTo(readingOffset, 1),
      reason: '小幅上翻也代表用户正在阅读，后续流式正文不能抢回滚动位置',
    );
    expect(find.byTooltip('回到最新'), findsOneWidget);
  });

  testWidgets('回到最新的待执行滚动可被用户再次上翻打断', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_cancel_');
    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);
    final ScrollController controller = controllerOf(tester);
    controller.jumpTo(controller.position.maxScrollExtent - 300);
    await tester.pump();
    await tester.tap(find.byTooltip('回到最新'));
    await tester.pump();
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -160),
      ),
    );
    final double readingOffset = controller.offset;
    await pumpFrames(tester);
    expect(
      controller.offset,
      closeTo(readingOffset, 1),
      reason: '已安排的后续贴底回调必须让位给用户的新滚动操作',
    );
    expect(find.byTooltip('回到最新'), findsOneWidget);
  });

  testWidgets('返回最新过渡中重新定位历史不会被拉回', (WidgetTester tester) async {
    final _Harness harness = await prepare(
      tester,
      'notemark_scroll_reposition_',
    );
    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);
    final ScrollController controller = controllerOf(tester);
    controller.jumpTo(controller.position.maxScrollExtent - 600);
    await tester.pump();
    await tester.tap(find.byTooltip('回到最新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    controller.jumpTo(controller.offset - 120);
    final double readingOffset = controller.offset;
    await tester.pump(const Duration(milliseconds: 300));
    await pumpFrames(tester);
    expect(controller.offset, closeTo(readingOffset, 1));
    expect(find.byTooltip('回到最新'), findsOneWidget);
  });

  testWidgets('拖住消息滚动条时流式更新保持用户位置', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_thumb_');
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    publish(runner, 8);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    final Rect list = tester.getRect(find.byKey(_messageListKey));
    final TestGesture gesture = await tester.startGesture(
      Offset(list.right - 4, list.bottom - 20),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 12));
    await tester.pump();
    final double readingOffset = controller.offset;
    // 已离开底部，但仍在一屏之内：验证「小幅上翻也算阅读」这条判定。
    expect(controller.position.extentAfter, greaterThan(0));
    expect(controller.position.extentAfter, lessThan(96));
    publish(runner, 12);
    await pumpFrames(tester);
    expect(
      controller.offset,
      closeTo(readingOffset, 1),
      reason: '拖动滚动条时流式跟随不能取消正在进行的拖动',
    );
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(controller.offset, lessThan(readingOffset));
    await gesture.up();
  });

  testWidgets('持续流式增长和窗口尺寸改变时保持贴底', (WidgetTester tester) async {
    final _Harness harness = await prepare(
      tester,
      'notemark_scroll_follow_',
      multiTurn: true,
    );
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    final ScrollController controller = controllerOf(tester);
    for (final int lines in <int>[8, 36, 64]) {
      publish(runner, lines);
      await pumpFrames(tester);
      expect(
        controller.offset,
        closeTo(controller.position.maxScrollExtent, 1),
      );
      expect(find.byTooltip('回到最新'), findsNothing);
    }
    tester.view.physicalSize = const ui.Size(1000, 620);
    await pumpFrames(tester);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('鼠标按住消息期间暂停贴底，松开后继续跟随', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_hold_');
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    publish(runner, 8);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    final Rect list = tester.getRect(find.byKey(_messageListKey));
    final TestGesture gesture = await tester.startGesture(
      Offset(list.left + 8, list.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    final double readingOffset = controller.offset;
    publish(runner, 24);
    await pumpFrames(tester);
    expect(controller.offset, closeTo(readingOffset, 1));
    await gesture.up();
    await pumpFrames(tester);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('手动滚回实际底部后恢复流式跟随', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_resume_');
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    publish(runner, 8);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -300),
      ),
    );
    await tester.pump();
    final double readingOffset = controller.offset;
    publish(runner, 24);
    tester.view.physicalSize = const ui.Size(1000, 620);
    await pumpFrames(tester);
    expect(controller.offset, closeTo(readingOffset, 1));
    expect(find.byTooltip('回到最新'), findsOneWidget);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, 10000),
      ),
    );
    await pumpFrames(tester);
    expect(find.byTooltip('回到最新'), findsNothing);
    publish(runner, 40);
    await pumpFrames(tester);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('生成结束并重载已保存回复时保留历史阅读位置', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_finish_');
    await openStreaming(tester, harness);
    final AssistantTurnRunner runner = harness.service.runningTurn!;
    publish(runner, 24);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    controller.jumpTo(900);
    await tester.pump();
    final double readingOffset = controller.offset;
    await tester.runAsync(() async {
      final int now = harness.dependencies.clock.nowMs();
      await harness.service.append(
        harness.space.id,
        harness.conversation.id,
        AssistantMessage(
          role: AssistantRole.assistant,
          content: List<String>.filled(24, '已保存的本轮最终回复。').join('\n\n'),
          createdMs: now,
        ),
        nowMs: now,
      );
      await harness.chunks!.close();
    });
    for (int round = 0; round < 8; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byType(AssistantStreamingBubble), findsNothing);
    expect(controller.offset, closeTo(readingOffset, 1));
    expect(find.byTooltip('回到最新'), findsOneWidget);
  });

  testWidgets('进入长会话首个可见帧已贴底，输入区在读取前后保持原位', (tester) async {
    final harness = await prepare(
      tester,
      'notemark_first_frame_',
      multiTurn: true,
    );
    await tester.pumpWidget(
      buildApp(
        harness,
        AssistantPage(
          conversationId: harness.conversation.id,
          showConversationList: false,
        ),
      ),
    );
    final composer = find.byKey(const ValueKey('assistant-composer-capsule'));
    final Rect? initial = composer.evaluate().isEmpty
        ? null
        : tester.getRect(composer);
    for (
      int i = 0;
      i < 100 && find.byKey(_messageListKey).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    final ScrollPosition position = controllerOf(tester).position;
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.extentAfter, lessThan(1), reason: '不能先显示历史开头再跳到底部');
    expect(initial, tester.getRect(composer));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getRect(composer), initial);
    expect(position.extentAfter, lessThan(1));
  });

  testWidgets('Ctrl+V 与拖放共用附件行，切走标签和缩窄窗口保留草稿及滚动位置', (tester) async {
    final harness = await prepare(tester, 'notemark_input_');
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIA'
      'AAUAAen63NgAAAAASUVORK5CYII=',
    );
    int reads = 0;
    final image = Completer<AttachmentClipboardData>();
    await tester.pumpWidget(
      buildApp(
        harness,
        ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (_, value, child) => NotemarkRetainedPage(
            visible: value,
            child: NotemarkDropAcceptance(accepted: value, child: child!),
          ),
          child: AssistantPage(
            conversationId: harness.conversation.id,
            showConversationList: false,
          ),
        ),
        clipboard: () async {
          if (++reads == 1) return image.future;
          return (files: <String>[], image: null, text: '中');
        },
      ),
    );
    await waitForMessages(tester);
    final field = find.byType(TextField);
    final controller = tester.widget<TextField>(field).controller!;
    final position = controllerOf(tester).position;
    final send = find.byTooltip('发送');
    final y = tester.getCenter(send).dy;
    await tester.enterText(field, '左右');
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump();
    Future<void> paste() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    Future<void> waitFor(Finder finder) async {
      for (int i = 0; i < 80 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(finder, findsOneWidget);
    }

    await paste();
    await paste();
    expect(reads, 1);
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.getCenter(send).dy, y);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(controller.text, '左右');
    image.complete((files: <String>[], image: png, text: '图片说明'));
    await waitFor(find.byTooltip('预览 pasted.png'));
    expect(controller.text, '左右');
    final attachments = tester
        .widget<AssistantAttachmentStrip>(find.byType(AssistantAttachmentStrip))
        .items;
    final prepared = await tester.runAsync(
      () => harness.service.prepareUserMessage(
        harness.space.id,
        text: '',
        createdMs: 10,
        attachments: attachments,
      ),
    );
    expect(base64Decode(prepared!.images.single.dataBase64), png);
    expect(position.extentAfter, lessThan(1));
    expect(tester.getCenter(send).dy, y);
    await paste();
    expect(controller.text, '左中右');
    final drop = tester.widget<NotemarkFileDropTarget>(
      find.byType(NotemarkFileDropTarget),
    );
    drop.onDragEntered!(Offset.zero);
    await tester.pump();
    expect(find.text('松开以添加附件'), findsOneWidget);
    drop.onDragDone!(
      NotemarkDropDetails(
        files: [NotemarkDroppedFile(File('pubspec.yaml').absolute.path)],
      ),
    );
    await waitFor(find.byTooltip('移除 pubspec.yaml'));
    expect(find.text('松开以添加附件'), findsNothing);
    expect(tester.getCenter(send).dy, y);
    visible.value = false;
    await tester.pump();
    expect(find.text('剪贴板图片'), findsNothing);
    visible.value = true;
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller, same(controller));
    expect(controller.text, '左中右');
    expect(find.text('剪贴板图片'), findsOneWidget);
    await tester.tap(find.byTooltip('预览 pasted.png'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const ui.Size(360, 640);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('后一个附件'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除 pubspec.yaml'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除 pasted.png'));
    await tester.pumpAndSettle();
    expect(find.text('剪贴板图片'), findsNothing);
    expect(controller.text, '左中右');
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次打开停在底部，关闭后重新打开恢复上次滚动位置', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_memory_');
    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);

    final ScrollController first = controllerOf(tester);
    expect(
      first.offset,
      closeTo(first.position.maxScrollExtent, 1),
      reason: '本次进程内第一次打开会话应停在最底部',
    );
    expect(find.byTooltip('回到最新'), findsNothing);

    // 用户向上翻阅：跟随暂停，位置写回记忆。
    first.jumpTo(first.position.maxScrollExtent - 320);
    await tester.pump();
    expect(find.byTooltip('回到最新'), findsOneWidget);
    final double expected = first.offset;

    // 关闭标签：页面状态销毁。
    await tester.pumpWidget(buildApp(harness, const SizedBox.shrink()));
    await tester.pump();
    expect(find.byKey(_messageListKey), findsNothing);

    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);

    final ScrollController second = controllerOf(tester);
    expect(second.offset, closeTo(expected, 2), reason: '再次进入同一会话应恢复上次离开的偏移量');
    expect(find.byTooltip('回到最新'), findsOneWidget, reason: '恢复后不在底部');

    // 记录越界（内容变短）时收敛到 maxScrollExtent，并恢复跟随最新。
    final double maxBeforeClose = second.position.maxScrollExtent;
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(AssistantPage)),
    );
    await tester.pumpWidget(buildApp(harness, const SizedBox.shrink()));
    await tester.pump();
    container
        .read(assistantConversationScrollMemoryProvider)
        .write(
          harness.space.id,
          harness.conversation.id,
          offset: maxBeforeClose + 4096,
          followBottom: false,
        );
    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);
    final ScrollController third = controllerOf(tester);
    expect(
      third.offset,
      closeTo(third.position.maxScrollExtent, 1),
      reason: '越界的记录收敛到 maxScrollExtent',
    );
    expect(find.byTooltip('回到最新'), findsNothing);
  });

  testWidgets('减少动态效果时回到最新直接贴底', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_reduced_');
    await tester.pumpWidget(
      buildApp(
        harness,
        MediaQuery(
          data: const MediaQueryData(
            size: ui.Size(1000, 700),
            disableAnimations: true,
          ),
          child: AssistantPage(conversationId: harness.conversation.id),
        ),
      ),
    );
    await waitForMessages(tester);
    final ScrollController controller = controllerOf(tester);
    controller.jumpTo(controller.position.maxScrollExtent - 280);
    await tester.pump();
    await tester.tap(find.byTooltip('回到最新'));
    await tester.pump();
    await tester.pump();
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
    expect(find.byTooltip('回到最新'), findsNothing);
  });

  testWidgets('会话空闲时不在底部仍常驻「回到最新」，点击回到底部', (WidgetTester tester) async {
    final _Harness harness = await prepare(tester, 'notemark_scroll_button_');
    await tester.pumpWidget(
      buildApp(harness, AssistantPage(conversationId: harness.conversation.id)),
    );
    await waitForMessages(tester);

    final ScrollController controller = controllerOf(tester);
    controller.jumpTo(controller.position.maxScrollExtent - 280);
    await tester.pump();

    // 会话空闲（没有生成中）也必须显示回到最新按钮。
    expect(find.byTooltip('回到最新'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    final double start = controller.offset;
    await tester.tap(find.byTooltip('回到最新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(controller.offset, greaterThan(start));
    expect(controller.offset, lessThan(controller.position.maxScrollExtent));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(
      controller.offset,
      closeTo(controller.position.maxScrollExtent, 1),
      reason: '点击后平缓滚到底部',
    );
    expect(find.byTooltip('回到最新'), findsNothing, reason: '回到底部后恢复跟随最新');
  });

  testWidgets('点击「回到最新」后进入自动跟随，后续新内容仍贴底', (WidgetTester tester) async {
    final _Harness harness = await prepare(
      tester,
      'notemark_scroll_follow_click_',
      multiTurn: true,
    );
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    publish(runner, 8);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -420),
      ),
    );
    await pumpFrames(tester);
    expect(find.byTooltip('回到最新'), findsOneWidget);
    final double readingOffset = controller.offset;

    await tester.tap(find.byTooltip('回到最新'));
    await settleScroll(tester);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
    expect(find.byTooltip('回到最新'), findsNothing);

    // 点击之后到达的新内容（流式追加与列表高度变化）必须继续贴底。
    publish(runner, 48);
    await pumpFrames(tester);
    expect(controller.offset, greaterThan(readingOffset));
    expect(
      controller.offset,
      closeTo(controller.position.maxScrollExtent, 1),
      reason: '点击回到最新后进入自动跟随，新内容到达时保持贴底',
    );
    expect(find.byTooltip('回到最新'), findsNothing);

    // 再来一轮落库消息与工具块高度变化，同样保持贴底。
    publish(runner, 96);
    await pumpFrames(tester);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('点击「回到最新」后手动上滑超过阈值才退出跟随', (WidgetTester tester) async {
    final _Harness harness = await prepare(
      tester,
      'notemark_scroll_leave_',
      multiTurn: true,
    );
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    publish(runner, 8);
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -420),
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byTooltip('回到最新'));
    await settleScroll(tester);
    expect(find.byTooltip('回到最新'), findsNothing);

    // 阈值以内的小幅滚动仍算贴底：不打断跟随，新内容到达后回到最底部。
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -8),
      ),
    );
    await pumpFrames(tester);
    publish(runner, 32);
    await pumpFrames(tester);
    expect(
      controller.offset,
      closeTo(controller.position.maxScrollExtent, 1),
      reason: '阈值以内的小幅滚动不算离开底部',
    );
    expect(find.byTooltip('回到最新'), findsNothing);

    // 上滑超过阈值即退出跟随：按钮重新出现，后续流式内容不再抢位置。
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -260),
      ),
    );
    await pumpFrames(tester);
    expect(find.byTooltip('回到最新'), findsOneWidget);
    final double readingOffset = controller.offset;
    publish(runner, 64);
    await pumpFrames(tester);
    expect(
      controller.offset,
      closeTo(readingOffset, 1),
      reason: '退出跟随后的流式内容不能改变用户阅读位置',
    );
    expect(find.byTooltip('回到最新'), findsOneWidget);
  });

  testWidgets('Pi 自动重试回退半截正文时不拽回已上翻的阅读位置', (WidgetTester tester) async {
    final _Harness harness = await prepare(
      tester,
      'notemark_scroll_auto_retry_',
      multiTurn: true,
    );
    final AssistantTurnRunner runner = await openStreaming(tester, harness);
    final String fullText = List<String>.generate(
      12,
      (int i) => '流式正文第 $i 段，用于建立足够的滚动高度。',
    ).join('\n\n');
    // 走真实消费路径发正文，runner 内部时间线据此累积。
    harness.chunks!.add(ChatChunk(text: fullText));
    await pumpFrames(tester);
    final ScrollController controller = controllerOf(tester);

    // 上翻到距底部约 100px：已退出跟随，但落在重试回退的缩水区间内。
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(_messageListKey)),
        scrollDelta: const Offset(0, -100),
      ),
    );
    await pumpFrames(tester);
    expect(find.byTooltip('回到最新'), findsOneWidget);
    final double readingOffset = controller.offset;

    // Pi auto_retry_start：先回退半截正文（textReplacement），再报重试进度。
    harness.chunks!.add(
      ChatChunk(
        textReplacement: '',
        text: '',
        retryAttempt: 1,
        retryMaxAttempts: 5,
        retryDelayMs: 1000,
      ),
    );
    await pumpFrames(tester);
    // 自动重试回退正文不能把用户上翻后的位置拽回底部。
    expect(
      controller.offset,
      closeTo(readingOffset, 2),
      reason: 'Pi 自动重试回退半截正文时不能把已上翻的阅读位置 clamp 回底部',
    );

    // 重试窗口标记到达界面：气泡据此保持高度。
    expect(
      runner.stream.value.retrying,
      isTrue,
      reason: '自动重试进度应带 retrying 标记，气泡据此保持峰值高度',
    );
    // 重试收尾成功后标记复位，气泡恢复跟随最新正文。
    harness.chunks!.add(ChatChunk(retryFinished: true, retrySucceeded: true));
    await pumpFrames(tester);
    expect(
      runner.stream.value.retrying,
      isFalse,
      reason: '重试收尾后 retrying 必须复位，否则气泡会一直停在峰值快照',
    );
  });

  testWidgets('未测量条目不计入稳定总高，短会话不出现假留白', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = AssistantConversationScroll();
    addTearDown(scroll.dispose);
    // 一条真实内容与一条不参与实测的固定条目（如空 footer）。
    // 后者用非字符串 key：列表反推台账键时跳过它，不能按平均高度补出假总高。
    final List<Widget> items = <Widget>[
      RepaintBoundary(
        key: const ValueKey<String>('assistant-item-content'),
        child: const SizedBox(height: 350, width: 400),
      ),
      RepaintBoundary(
        key: const ValueKey<Object>('assistant-item-footer'),
        child: const SizedBox(height: 0, width: 400),
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 500,
            height: 400,
            child: AssistantConversationList(
              scroll: scroll,
              items: items,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final ScrollController controller = controllerOf(tester);
    expect(
      controller.position.maxScrollExtent,
      lessThanOrEqualTo(1),
      reason: '内容不足一屏时不能因未测量条目被补出一段可滚动留白',
    );
  });
}

class _Harness {
  _Harness({
    required this.dependencies,
    required this.service,
    required this.space,
    required this.conversation,
  });

  final AppDependencies dependencies;
  final _ScrollTestService service;
  final SpaceDescriptor space;
  final AssistantConversation conversation;
  StreamController<ChatChunk>? chunks;
}
