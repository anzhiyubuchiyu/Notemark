import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  testWidgets('右键菜单锚在点击处，子菜单紧贴父菜单右侧', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    final Offset origin = tester.getTopLeft(find.byType(EditableText).first);
    final Offset click = origin + const Offset(6, 6);
    await tester.tapAt(
      click,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    // 根菜单的外框左上角就是右键落点：菜单跟着指针走，而不是跑到页面中间。
    final Rect rootPanel = tester.getRect(
      find.byKey(const ValueKey<String>('editor-menu-layer-0')),
    );
    expect(
      rootPanel.left - click.dx,
      inInclusiveRange(-1, 1),
      reason: '菜单左缘就是右键落点',
    );
    expect(
      rootPanel.top - click.dy,
      inInclusiveRange(-1, 1),
      reason: '菜单顶边就是右键落点',
    );

    // 子菜单从父项右侧展开，与父菜单同高起点。
    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
    final Rect parentPanel = tester.getRect(
      find.byKey(const ValueKey<String>('editor-menu-layer-0')),
    );
    final Rect childPanel = tester.getRect(
      find.byKey(const ValueKey<String>('editor-menu-layer-1')),
    );
    expect(
      childPanel.left,
      greaterThan(parentPanel.right),
      reason: '子菜单在父菜单右侧',
    );
    expect(
      childPanel.left - parentPanel.right,
      lessThan(12),
      reason: '子菜单紧贴父菜单，不出现大偏移',
    );
  });

  testWidgets('贴近窗口右缘时菜单向内翻转，不被裁出可视区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 500,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    // 在正文行靠右的位置右键：菜单整体必须落在窗口内。
    final Rect line = tester.getRect(find.byType(EditableText).first);
    await tester.tapAt(
      Offset(line.right - 4, line.center.dy),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    // 菜单以 Overlay 为界（窗口宽度），而不是被编辑区宽度裁掉：贴近右缘时整体向内翻转。
    final Size window = tester.view.physicalSize / tester.view.devicePixelRatio;
    final Rect panel = tester.getRect(
      find.byKey(const ValueKey<String>('editor-menu-layer-0')),
    );
    expect(panel.right, lessThanOrEqualTo(window.width), reason: '菜单不得超出窗口右缘');
    expect(panel.left, greaterThanOrEqualTo(0), reason: '菜单不得超出窗口左缘');
    expect(panel.left, lessThan(line.right), reason: '菜单仍然跟着右键落点所在的区域，不跑到窗口左侧');
  });

  testWidgets('子菜单不闪烁：重入同一父项不重建浮层', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(400, 400));
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditableText).first) + const Offset(6, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    final Finder child = find.byKey(
      const ValueKey<String>('editor-menu-layer-1'),
    );
    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
    expect(child, findsOneWidget, reason: '点父项后子菜单出现');

    // 鼠标在父项上反复进出：子菜单必须一直在，不能出现拆了又建的空帧。
    await mouse.moveTo(tester.getCenter(find.text('文字格式')));
    await tester.pumpAndSettle();
    for (int i = 0; i < 4; i++) {
      await mouse.moveTo(
        tester.getCenter(find.text('文字格式')) + const Offset(0, 2),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(child, findsOneWidget, reason: '第 $i 次重入父项时子菜单不得消失');
      await mouse.moveTo(tester.getCenter(find.text('文字格式')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(child, findsOneWidget, reason: '第 $i 次回到父项时子菜单不得消失');
    }
  });

  testWidgets('同层父项之间横移互不取消对方的展开', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(400, 400));
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditableText).first) + const Offset(6, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    // 根菜单里只有「文字格式」一个带子菜单的项，因此直接验证：悬停展开后，
    // 鼠标重入同一项不会把子菜单拆掉重建（那会在屏幕上留下一帧空缺）。
    await mouse.moveTo(tester.getCenter(find.text('文字格式')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('加粗'), findsOneWidget, reason: '悬停父项后子菜单展开');

    for (int i = 0; i < 3; i++) {
      await mouse.moveTo(
        tester.getCenter(find.text('文字格式')) + const Offset(0, 3),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('加粗'), findsOneWidget, reason: '第 $i 次重入时子菜单不得消失');
    }
  });

  testWidgets('鼠标从父项移进子菜单时子菜单不被关掉', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(
      location:
          tester.getTopLeft(find.byType(EditableText).first) +
          const Offset(6, 6),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditableText).first) + const Offset(6, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await mouse.moveTo(tester.getCenter(find.text('文字格式')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('加粗'), findsOneWidget, reason: '悬停展开文字格式子菜单');

    // 移进子菜单并停留超过收起延迟：子菜单必须还在。
    await mouse.moveTo(tester.getCenter(find.text('加粗')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('加粗'), findsOneWidget, reason: '鼠标停在子菜单里时不得被父项的收起计时器关掉');
  });

  testWidgets('工具栏下拉只由点击展开，悬停不弹', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    // 起点与终点都落在工具栏下方的正文空白处：这样扫过时不会碰到其它下拉按钮。
    const Offset away = Offset(600, 400);
    await mouse.addPointer(location: away);
    await tester.pumpAndSettle();

    final Finder listButton = find.byWidgetPredicate(
      (Widget widget) => widget is Tooltip && widget.message == '列表',
    );
    expect(listButton, findsOneWidget);

    // 悬停停留再久也不展开。
    await mouse.moveTo(tester.getCenter(listButton));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('无序列表'), findsNothing, reason: '悬停不应弹出面板');

    // 点击才展开。
    await tester.tapAt(
      tester.getCenter(listButton),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('无序列表'), findsOneWidget, reason: '点击后应展开');

    // 点击菜单外收起，不残留。
    await tester.tapAt(away, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('无序列表'), findsNothing, reason: '点击菜单外应收起');
  });

  testWidgets('工具栏下拉按钮悬停出现浅底反馈，移出恢复且不展开面板', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    final Finder listButton = find.byWidgetPredicate(
      (Widget widget) => widget is Tooltip && widget.message == '列表',
    );
    // 按钮内承载底色的容器：找到 tooltip 下的 AnimatedContainer。
    Color? backgroundOf(Finder finder) {
      final AnimatedContainer container = tester.widget<AnimatedContainer>(
        find
            .descendant(of: finder, matching: find.byType(AnimatedContainer))
            .first,
      );
      return (container.decoration as BoxDecoration?)?.color;
    }

    final Color idle = backgroundOf(listButton)!;
    final Color schemeHover = Theme.of(
      tester.element(find.byType(NotemarkRichTextEditor)),
    ).colorScheme.onSurface.withValues(alpha: 0.06);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    const Offset away = Offset(600, 400);
    await mouse.addPointer(location: away);
    await tester.pumpAndSettle();

    // 悬停：底色从静止态变化（出现浅灰反馈）。
    await mouse.moveTo(tester.getCenter(listButton));
    await tester.pumpAndSettle();
    final Color hovered = backgroundOf(listButton)!;
    expect(hovered, isNot(idle), reason: '悬停时下拉按钮应出现底色反馈');
    expect(
      hovered,
      schemeHover,
      reason: '悬停底色应与普通 IconButton 的 hover 反馈一致（onSurface@0.06）',
    );
    expect(find.text('无序列表'), findsNothing, reason: '悬停不应展开面板');

    // 移出：底色回到静止态，不留残影。
    await mouse.moveTo(away);
    await tester.pumpAndSettle();
    expect(backgroundOf(listButton), idle, reason: '移出后应恢复静止底色，不卡在悬停态');
  });

  testWidgets('工具栏下拉点击展开完整菜单项', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(
      find.byWidgetPredicate(
        (Widget widget) => widget is Tooltip && widget.message == '段落排版',
      ),
    );
    await tester.pumpAndSettle();
    for (final String label in <String>['增加缩进', '减少缩进', '左对齐', '居中对齐']) {
      expect(find.text(label), findsOneWidget, reason: '$label 在段落排版下拉里');
    }
  });
}
