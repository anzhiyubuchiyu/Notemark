import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_capsule.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_input.dart';
import 'package:notemark_desktop/features/assistant/assistant_model_menu.dart';

/// 可运行时改宽度的输入区夹具。
class _ResizableComposer extends StatefulWidget {
  const _ResizableComposer({
    required this.controller,
    required this.menu,
    required this.width,
  });

  final TextEditingController controller;
  final AssistantModelMenuController menu;
  final ValueNotifier<double> width;

  @override
  State<_ResizableComposer> createState() => _ResizableComposerState();
}

class _ResizableComposerState extends State<_ResizableComposer> {
  @override
  void initState() {
    super.initState();
    widget.width.addListener(_onWidth);
  }

  @override
  void dispose() {
    widget.width.removeListener(_onWidth);
    super.dispose();
  }

  void _onWidth() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: NotemarkTheme.dark(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: widget.width.value,
          child: AssistantModelMenuAnchor(
            controller: widget.menu,
            menuBuilder: (BuildContext context) => AssistantModelMenu(
              config: AiProviderConfig(
                providerId: 'custom',
                protocol: AiProtocol.chatCompletions,
                baseUrl: 'https://example.test/v1',
                model: 'deepseek-v4.1-flash',
                reasoningEffort: 'high',
              ),
              profiles: const <AiProviderProfile>[],
              activeProfileId: '',
              loadingProfiles: false,
              onProfileSelected: (_) {},
              onReasoningLevelSelected: (_) {},
              onOpenSettings: () {},
              onRefresh: () {},
            ),
            child: AssistantComposerCapsule(
              controller: widget.controller,
              hintText: '随心输入，/ 唤起命令',
              onSubmit: () {},
              onAlternateSubmit: () {},
              onPickAttachments: () {},
              model: AssistantModelPill(
                controller: widget.menu,
                modelLabel: 'deepseek-v4.1-flash',
                reasoningLabel: assistantReasoningLevelLabel('high'),
              ),
              send: AssistantComposerPrimaryButton(
                tooltip: '发送',
                icon: 'arrow-up',
                onPressed: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 输入胶囊与模型入口的组合夹具：模型入口、发送按钮与输入框都按真实接线摆放。
Widget _composerHarness({
  required TextEditingController controller,
  required AssistantModelMenuController menu,
  String model = 'deepseek-v4.1-flash',
  String effort = 'high',
  VoidCallback? onPickAttachments,
  Future<void> Function()? onPasteClipboard,
  bool sending = false,
  double width = 640,
  double textScale = 1,
}) {
  final Widget app = MaterialApp(
    theme: NotemarkTheme.dark(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: width,
          child: AssistantModelMenuAnchor(
            controller: menu,
            menuBuilder: (BuildContext context) => AssistantModelMenu(
              config: AiProviderConfig(
                providerId: 'custom',
                protocol: AiProtocol.chatCompletions,
                baseUrl: 'https://example.test/v1',
                model: model,
                reasoningEffort: effort,
              ),
              profiles: const <AiProviderProfile>[],
              activeProfileId: '',
              loadingProfiles: false,
              onProfileSelected: (_) {},
              onReasoningLevelSelected: (_) {},
              onOpenSettings: () {},
              onRefresh: () {},
            ),
            child: AssistantComposerCapsule(
              controller: controller,
              hintText: '随心输入，/ 唤起命令',
              onSubmit: () {},
              onAlternateSubmit: () {},
              onPickAttachments: onPickAttachments,
              onPasteClipboard: onPasteClipboard,
              model: AssistantModelPill(
                controller: menu,
                modelLabel: model,
                reasoningLabel: assistantReasoningLevelLabel(effort),
              ),
              send: AssistantComposerPrimaryButton(
                tooltip: sending ? '停止生成' : '发送',
                icon: sending ? 'square' : 'arrow-up',
                danger: sending,
                filled: false,
                onPressed: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  if (textScale == 1) return app;
  return MediaQuery(
    data: MediaQueryData.fromView(
      WidgetsBinding.instance.platformDispatcher.views.first,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: app,
  );
}

void main() {
  testWidgets('粘贴附件后输入框不被重建，保持焦点可直接继续输入', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    bool showAttachment = false;
    StateSetter? setter;
    Widget capsule(Widget? attachment) => AssistantComposerCapsule(
          controller: controller,
          hintText: '输入消息…',
          onSubmit: () {},
          onAlternateSubmit: () {},
          onPickAttachments: () {},
          onPasteClipboard: () async => setter!(() => showAttachment = true),
          model: AssistantModelPill(
            controller: menu,
            modelLabel: 'hy4flash-free',
            reasoningLabel: 'max',
          ),
          send: AssistantComposerPrimaryButton(
            tooltip: '发送',
            icon: 'arrow-up',
            onPressed: () {},
          ),
          attachments: attachment,
        );

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.dark(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 640,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setS) {
                  setter = setS;
                  return capsule(
                    showAttachment
                        ? const SizedBox(key: ValueKey<String>('att'), height: 50)
                        : null,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byType(TextField);
    await tester.tap(field);
    await tester.pumpAndSettle();
    final Element before = tester.element(find.byType(AssistantComposerInput));
    final FocusNode node = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    ).focusNode;
    expect(node.hasFocus, isTrue);

    // Ctrl+V 走真实 setState 路径插入附件：输入框 Element 必须保持稳定。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(
      identical(before, tester.element(find.byType(AssistantComposerInput))),
      isTrue,
      reason: '粘贴附件后输入框 Element 不被重建，保住焦点与输入法组字状态',
    );
    expect(node.hasFocus, isTrue, reason: '粘贴附件后仍保持聚焦');
    await tester.enterText(field, '继续输入');
    await tester.pumpAndSettle();
    expect(controller.text, '继续输入', reason: '粘贴附件后无需再点一次即可继续输入');
  });

  testWidgets('点击输入框后可立即键入，加载外层不抢焦点', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);
    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );

    final Finder field = find.byType(TextField);
    await tester.tap(field);
    await tester.pump();
    final EditableText editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.focusNode.hasFocus, isTrue);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '可输入',
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    await tester.pump();
    expect(controller.text, '可输入');
  });

  testWidgets('已有会话加载完成后点击输入框可立即键入', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);
    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byType(TextField);
    await tester.tap(field);
    await tester.pump();
    final EditableText editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.focusNode.hasFocus, isTrue);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '已有会话输入',
        selection: TextSelection.collapsed(offset: 6),
      ),
    );
    await tester.pump();
    expect(controller.text, '已有会话输入');
  });

  testWidgets('焦点在别处时单击一次正文即聚焦并把光标放到落点', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController(
      text: 'abcdefghijklmnopqrstuvwxyz',
    )..selection = const TextSelection.collapsed(offset: 26);
    final AssistantModelMenuController menu = AssistantModelMenuController();
    final TextEditingController other = TextEditingController();
    addTearDown(controller.dispose);
    addTearDown(other.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.dark(),
        home: Scaffold(
          body: Column(
            children: <Widget>[
              TextField(controller: other),
              const Spacer(),
              SizedBox(
                width: 640,
                child: AssistantModelMenuAnchor(
                  controller: menu,
                  menuBuilder: (BuildContext context) =>
                      const SizedBox.shrink(),
                  child: AssistantComposerCapsule(
                    controller: controller,
                    hintText: '输入消息…',
                    onSubmit: () {},
                    onAlternateSubmit: () {},
                    onPickAttachments: () {},
                    model: const SizedBox(width: 80, height: 30),
                    send: AssistantComposerPrimaryButton(
                      tooltip: '发送',
                      icon: 'arrow-up',
                      onPressed: () {},
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 先把焦点放到胶囊之外的输入框：真实的「光标不在对话输入框」状态。
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();

    final Finder field = find.byType(TextField).last;
    final Rect rect = tester.getRect(field);
    await tester.tapAt(Offset(rect.left + 22, rect.center.dy));
    await tester.pumpAndSettle();
    final EditableText editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.focusNode.hasFocus, isTrue, reason: '一次点击即拿到焦点');
    expect(
      controller.selection.baseOffset,
      lessThan(10),
      reason: '焦点与光标位置在同一次点击里落地，不需要再点一次',
    );
  });

  testWidgets('鼠标单击跨过聚焦动画帧后仍能直接输入，失焦再点也生效', (tester) async {
    final controller = TextEditingController();
    final menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);
    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );
    await tester.pumpAndSettle();
    final field = find.byType(EditableText);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    final point = tester.getCenter(field);
    await mouse.addPointer(location: point);
    await tester.pumpAndSettle();
    for (final draft in ['一', '一次']) {
      final before = tester.state<EditableTextState>(field);
      await mouse.down(point);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(field).focusNode.hasPrimaryFocus,
        isTrue,
      );
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(tester.state<EditableTextState>(field), same(before));
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: draft,
          selection: TextSelection.collapsed(offset: draft.length),
        ),
      );
      await tester.pump();
      expect(controller.text, draft);
      await mouse.down(const Offset(10, 10));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isFalse);
    }
  });

  testWidgets('点击输入胶囊留白后 Ctrl+V 交给附件粘贴，单行和多行均生效', (WidgetTester tester) async {
    final controller = TextEditingController();
    final menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);
    int pastes = 0;
    await tester.pumpWidget(
      _composerHarness(
        controller: controller,
        menu: menu,
        onPasteClipboard: () async {
          pastes++;
        },
      ),
    );
    final Finder capsule = find.byKey(
      const ValueKey<String>('assistant-composer-capsule'),
    );
    for (int i = 0; i < 2; i++) {
      controller.text = i == 0 ? '' : '第一行\n第二行';
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getTopLeft(capsule) + const Offset(100, 4));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(pastes, i + 1);
    }
  });

  testWidgets('模型入口显示模型与档位，展开时箭头翻转并展开弹层', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );

    // 入口文案把模型与档位连成一条，档位直接用档位值（high）。
    expect(find.text('deepseek-v4.1-flash · high'), findsOneWidget);
    expect(menu.isOpen, isFalse);
    final Finder chevron = find.descendant(
      of: find.byKey(const ValueKey<String>('assistant-model-menu-trigger')),
      matching: find.byWidgetPredicate(
        (Widget widget) =>
            widget is LucideIcon && widget.name == 'chevron-down',
      ),
    );
    expect(chevron, findsOneWidget);

    // 展开：入口箭头翻到朝上，弹层出现在胶囊上方。
    await tester.tap(find.byTooltip('模型与推理档位'));
    await tester.pump();
    expect(menu.isOpen, isTrue);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsOneWidget,
    );
    final Finder trigger = find.byKey(
      const ValueKey<String>('assistant-model-menu-trigger'),
    );
    final double turns = tester
        .widget<AnimatedRotation>(
          find.ancestor(of: chevron, matching: find.byType(AnimatedRotation)),
        )
        .turns;
    expect(turns, 0.5, reason: '展开后箭头朝上');
    final Rect menuRect = tester.getRect(find.byType(AssistantModelMenu));
    final Rect capsuleRect = tester.getRect(
      find.byKey(const ValueKey<String>('assistant-composer-capsule')),
    );
    expect(menuRect.bottom, lessThan(capsuleRect.top + 1), reason: '弹层在胶囊上方展开');
    expect(tester.getSize(trigger).height, AppControlHeight.iconButton);

    // 再点一次收起：弹层移除。
    await tester.tap(find.byTooltip('模型与推理档位'));
    await tester.pumpAndSettle();
    expect(menu.isOpen, isFalse);
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsNothing,
    );
  });

  testWidgets('输入框获得焦点时胶囊浮出聚焦描边，失焦后回落', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );

    final Finder capsule = find.byKey(
      const ValueKey<String>('assistant-composer-capsule'),
    );
    Color surfaceColor() {
      final Container box = tester.widget<Container>(capsule);
      return (box.decoration! as BoxDecoration).color!;
    }

    Border? focusRing() {
      final Container box = tester.widget<Container>(capsule);
      return (box.foregroundDecoration as BoxDecoration?)?.border as Border?;
    }

    final Color idle = surfaceColor();
    expect(focusRing(), isNull, reason: '未聚焦时不画聚焦描边');

    // 点进输入框：底色向强调色偏移，并浮出一圈极淡的聚焦内描边。
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(focusRing(), isNotNull, reason: '聚焦时浮出聚焦描边');
    expect(surfaceColor(), isNot(idle), reason: '聚焦时底色与未聚焦时不同，正在输入一眼可见');

    // 失焦：描边收起，底色回到未聚焦状态。
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(focusRing(), isNull);
    expect(surfaceColor(), idle);
  });

  testWidgets('附件入口在生成中置灰，空闲时可点', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    int picked = 0;
    await tester.pumpWidget(
      _composerHarness(
        controller: controller,
        menu: menu,
        onPickAttachments: () => picked += 1,
      ),
    );
    await tester.tap(find.byTooltip('添加附件'));
    await tester.pump();
    expect(picked, 1);

    // 置灰后点击不再回调。
    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加附件'));
    await tester.pump();
    expect(picked, 1, reason: '未接回调时「+」不可点');
  });

  testWidgets('发送按钮在空输入时无底色，有内容时填实心主色', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.dark(),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                return ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder:
                      (
                        BuildContext context,
                        TextEditingValue value,
                        Widget? _,
                      ) {
                        return AssistantComposerPrimaryButton(
                          tooltip: '发送',
                          icon: 'arrow-up',
                          filled: value.text.trim().isNotEmpty,
                          onPressed: () {},
                        );
                      },
                );
              },
            ),
          ),
        ),
      ),
    );

    Color background() {
      final AnimatedContainer box = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byTooltip('发送'),
          matching: find.byType(AnimatedContainer),
        ),
      );
      return (box.decoration! as BoxDecoration).color!;
    }

    expect(background(), Colors.transparent, reason: '空输入时不填底色');
    controller.text = '有内容';
    await tester.pumpAndSettle();
    expect(background(), isNot(Colors.transparent), reason: '有内容时填实心主色');
  });

  testWidgets('窄宽度下模型入口省略显示而不是撑破胶囊', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(420, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      _composerHarness(
        controller: controller,
        menu: menu,
        model: 'deepseek-v4.1-flash-preview-extended-context',
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final Rect capsule = tester.getRect(
      find.byKey(const ValueKey<String>('assistant-composer-capsule')),
    );
    final Rect pill = tester.getRect(
      find.byKey(const ValueKey<String>('assistant-model-menu-trigger')),
    );
    expect(pill.right, lessThanOrEqualTo(capsule.right));
    expect(
      pill.width,
      lessThanOrEqualTo(assistantModelPillMaxWidth + 1),
      reason: '模型入口宽度受上限约束',
    );
  });

  testWidgets('正文折行时工具栏始终保持在输入框下方', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byType(TextField);
    final Finder plus = find.byTooltip('添加附件');
    final Finder model = find.byKey(
      const ValueKey<String>('assistant-model-menu-trigger'),
    );
    final Finder send = find.byTooltip('发送');

    // 空输入时量出单行基准高度。
    await tester.enterText(field, '');
    await tester.pump(const Duration(milliseconds: 40));
    final double singleLineHeight = tester.getRect(field).height;

    // 逐字加长：正文折行后工具栏必须仍位于输入框下方。
    for (int length = 1; length <= 120; length++) {
      await tester.enterText(field, 'a' * length);
      await tester.pump(const Duration(milliseconds: 40));

      final Rect text = tester.getRect(field);
      final Rect plusRect = tester.getRect(plus);
      final Rect modelRect = tester.getRect(model);
      final Rect sendRect = tester.getRect(send);
      final bool textWrapped = text.height > singleLineHeight + 2;
      final bool toolBelow = <Rect>[
        plusRect,
        modelRect,
        sendRect,
      ].every((Rect tool) => tool.top >= text.bottom - 0.5);
      expect(
        !textWrapped || toolBelow,
        isTrue,
        reason: '长度 $length：正文已折行但工具栏未整行下沉，说明换行判定与真实排版不一致',
      );
    }
  });

  testWidgets('放大字号后正文折行时工具栏仍在输入框下方', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    // 与真实页面一致：胶囊最大宽 768，正文字号被放大。
    await tester.pumpWidget(
      _composerHarness(
        controller: controller,
        menu: menu,
        width: 768,
        textScale: 1.6,
        model: 'hy4flash-free',
        effort: 'high',
      ),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byType(TextField);
    final Finder plus = find.byTooltip('添加附件');
    final Finder model = find.byKey(
      const ValueKey<String>('assistant-model-menu-trigger'),
    );
    final Finder send = find.byTooltip('发送');

    // 空输入时量出单行基准高度：正文一旦高于它，就是真的折成多行。
    await tester.enterText(field, '');
    await tester.pump(const Duration(milliseconds: 40));
    final double singleLineHeight = tester.getRect(field).height;

    // 逐字符加长：正文折行后工具栏必须仍位于输入框下方。
    for (int length = 1; length <= 140; length++) {
      await tester.enterText(field, 'a' * length);
      await tester.pump(const Duration(milliseconds: 30));

      final Rect text = tester.getRect(field);
      final Rect plusRect = tester.getRect(plus);
      final Rect modelRect = tester.getRect(model);
      final Rect sendRect = tester.getRect(send);
      final bool textWrapped = text.height > singleLineHeight + 2;
      final bool toolBelow = <Rect>[
        plusRect,
        modelRect,
        sendRect,
      ].every((Rect tool) => tool.top >= text.bottom - 0.5);
      expect(
        !textWrapped || toolBelow,
        isTrue,
        reason:
            '放大字号长度 $length：正文折成 ${text.height / singleLineHeight} 行，'
            '但工具栏未整行下沉，出现了第三态',
      );
    }
  });

  testWidgets('正文首字对齐「+」图标左缘、末字对齐右内缘', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      _composerHarness(controller: controller, menu: menu),
    );
    await tester.pumpAndSettle();

    // 足够长：确定正文已经折行。
    await tester.enterText(find.byType(TextField), 'a' * 110);
    await tester.pumpAndSettle();

    // 量 EditableText 而不是 TextField：内边距落在前者上，后者是含内边距的外框。
    final Rect text = tester.getRect(find.byType(EditableText));
    final Rect plus = tester.getRect(find.byTooltip('添加附件'));
    final Rect send = tester.getRect(find.byTooltip('发送'));

    // 首字与「+」的视觉左缘对齐：热区比图标宽，图标居中后左缘内缩 6。
    final double iconInset = (AppControlHeight.iconButton - 18) / 2;
    expect(
      text.left - plus.left,
      closeTo(iconInset, 0.5),
      reason: '首字落在「+」图标的左边线上，而不是热区边缘',
    );
    // 末字与发送按钮右缘对齐：正文不再被滚动条余量压进去。
    expect(text.right, closeTo(send.right, 0.5), reason: '末字与工具行右缘对齐');
  });

  testWidgets('拖动窗口改变正文宽度时工具栏锚定底部，输入焦点保持不变', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final TextEditingController controller = TextEditingController();
    final AssistantModelMenuController menu = AssistantModelMenuController();
    final ValueNotifier<double> width = ValueNotifier<double>(760);
    addTearDown(controller.dispose);
    addTearDown(menu.dispose);
    addTearDown(width.dispose);

    await tester.pumpWidget(
      _ResizableComposer(controller: controller, menu: menu, width: width),
    );
    await tester.enterText(find.byType(TextField), 'a' * 30);
    await tester.pumpAndSettle();
    final Finder plus = find.byTooltip('添加附件');
    final Finder field = find.byType(TextField);
    bool stacked() =>
        tester.getRect(plus).top >= tester.getRect(field).bottom - 0.5;
    expect(stacked(), isTrue);
    final y = tester.getCenter(plus).dy;
    final focus = tester
        .widget<EditableText>(find.byType(EditableText))
        .focusNode;

    NotemarkDragSession.beginDrag();
    width.value = 420;
    await tester.pumpAndSettle();
    expect(stacked(), isTrue);
    expect(tester.getCenter(plus).dy, y);

    NotemarkDragSession.endDrag();
    await tester.pumpAndSettle();
    expect(stacked(), isTrue);
    expect(focus.hasFocus, isTrue);
    expect(tester.getCenter(plus).dy, y);
  });
}
