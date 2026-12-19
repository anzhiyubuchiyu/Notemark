import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 被测结构：应用根挂上指针会话域，内部是拖拽源与被划过的悬停反馈区。
Widget _app({
  required ValueNotifier<int> enters,
  required ValueNotifier<int> exits,
  required ValueNotifier<double> resized,
  required ValueNotifier<bool> inkHovering,
}) {
  return MaterialApp(
    home: NotemarkDragScope(
      child: Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              height: 120,
              child: NotemarkResizeHandle(
                axis: Axis.horizontal,
                onStart: () {},
                onUpdate: (double delta) => resized.value = delta,
                onEnd: () {},
                onCancel: () {},
                child: const ColoredBox(
                  color: Colors.blue,
                  child: SizedBox(width: 120, height: 120),
                ),
              ),
            ),
            Expanded(
              child: NotemarkHoverRegion(
                onEnter: (_) => enters.value++,
                onExit: (_) => exits.value++,
                child: Material(
                  child: InkWell(
                    onTap: () {},
                    onHover: (bool value) => inkHovering.value = value,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('按住拖动期间悬停反馈被抑制，拖动本身正常', (WidgetTester tester) async {
    final ValueNotifier<int> enters = ValueNotifier<int>(0);
    final ValueNotifier<int> exits = ValueNotifier<int>(0);
    final ValueNotifier<double> resized = ValueNotifier<double>(0);
    final ValueNotifier<bool> inkHovering = ValueNotifier<bool>(false);
    addTearDown(enters.dispose);
    addTearDown(exits.dispose);
    addTearDown(resized.dispose);
    addTearDown(inkHovering.dispose);

    await tester.pumpWidget(
      _app(
        enters: enters,
        exits: exits,
        resized: resized,
        inkHovering: inkHovering,
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(60, 60));
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isFalse, reason: '未按下的悬停不算会话');

    await mouse.down(const Offset(60, 60));
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isTrue, reason: '按下即进入会话');

    for (int i = 1; i <= 6; i++) {
      await mouse.moveTo(Offset(60 + i * 10.0, 60 + i * 30.0));
      await tester.pump();
    }

    expect(resized.value, isNot(0), reason: '拖动仍然正常生效');
    expect(enters.value, 0, reason: '拖动期间不应触发目标区 onEnter');

    await mouse.up();
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isDragging, isFalse, reason: '抬起后会话结束');

    // 会话结束后正常悬停恢复
    await mouse.moveTo(const Offset(50, 50));
    await tester.pump();
    await mouse.moveTo(const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(enters.value, greaterThan(0), reason: '拖动结束后悬停恢复正常');
  });

  testWidgets('按下不算离开：悬停中的目标在按住期间保持高亮', (WidgetTester tester) async {
    final ValueNotifier<int> enters = ValueNotifier<int>(0);
    final ValueNotifier<int> exits = ValueNotifier<int>(0);
    final ValueNotifier<double> resized = ValueNotifier<double>(0);
    final ValueNotifier<bool> inkHovering = ValueNotifier<bool>(false);
    addTearDown(enters.dispose);
    addTearDown(exits.dispose);
    addTearDown(resized.dispose);
    addTearDown(inkHovering.dispose);

    await tester.pumpWidget(
      _app(
        enters: enters,
        exits: exits,
        resized: resized,
        inkHovering: inkHovering,
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    // 先把指针停在目标区上，让它进入悬停态
    await mouse.addPointer(location: const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(enters.value, 1, reason: '先正常进入一次');

    // 按住不放：会话开始，但指针并没有离开本区域
    await mouse.down(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 250));
    expect(NotemarkDragSession.isDragging, isTrue);
    expect(NotemarkDragSession.isSuppressing, isTrue, reason: '按下即进入悬停抑制');
    expect(exits.value, 0, reason: '按下不是离开：悬停中出现的操作入口不能被收起');

    await mouse.up();
    await tester.pumpAndSettle();
    expect(exits.value, 0, reason: '指针仍在本区域内，抬起后悬停继续');
  });

  testWidgets('按下即抑制悬停，松手恢复', (WidgetTester tester) async {
    final ValueNotifier<int> enters = ValueNotifier<int>(0);
    final ValueNotifier<int> exits = ValueNotifier<int>(0);
    final ValueNotifier<double> resized = ValueNotifier<double>(0);
    final ValueNotifier<bool> inkHovering = ValueNotifier<bool>(false);
    addTearDown(enters.dispose);
    addTearDown(exits.dispose);
    addTearDown(resized.dispose);
    addTearDown(inkHovering.dispose);

    await tester.pumpWidget(
      _app(
        enters: enters,
        exits: exits,
        resized: resized,
        inkHovering: inkHovering,
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(enters.value, 1, reason: '先正常进入一次');

    // 按下后不移动：立即进入抑制态，悬停反馈被压掉。
    await mouse.down(const Offset(200, 400));
    await tester.pump();
    expect(NotemarkDragSession.isSuppressing, isTrue, reason: '按下即抑制');

    // 拖动途中进入另一个区域：onEnter 不应触发。
    await mouse.moveTo(const Offset(30, 30));
    await tester.pump();
    expect(enters.value, 1, reason: '按下拖动期间划过区域不应触发 onEnter');

    await mouse.up();
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isSuppressing, isFalse, reason: '松手恢复悬停');
  });

  testWidgets('拖拽中进入的悬停区在松手后补发进入', (WidgetTester tester) async {
    final ValueNotifier<int> enters = ValueNotifier<int>(0);
    final ValueNotifier<int> exits = ValueNotifier<int>(0);
    final ValueNotifier<double> resized = ValueNotifier<double>(0);
    final ValueNotifier<bool> inkHovering = ValueNotifier<bool>(false);
    addTearDown(enters.dispose);
    addTearDown(exits.dispose);
    addTearDown(resized.dispose);
    addTearDown(inkHovering.dispose);

    await tester.pumpWidget(
      _app(
        enters: enters,
        exits: exits,
        resized: resized,
        inkHovering: inkHovering,
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(20, 20));
    await tester.pump();
    await mouse.down(const Offset(20, 20));
    await tester.pump();

    // 拖动期间划入目标区：进入事件被抑制，目标区不应高亮。
    await mouse.moveTo(const Offset(200, 400));
    await tester.pump();
    expect(enters.value, 0, reason: '拖动期间进入不派发');

    // 松手时指针还停在目标区：应当补发进入，而不是等用户移出再移回。
    await mouse.up();
    await tester.pumpAndSettle();
    expect(enters.value, 1, reason: '松手后补发一次进入，悬停状态恢复');
    expect(exits.value, 0);
  });

  testWidgets('拖动中离开目标区会收起高亮，不会重复补发离开', (WidgetTester tester) async {
    final ValueNotifier<int> enters = ValueNotifier<int>(0);
    final ValueNotifier<int> exits = ValueNotifier<int>(0);
    final ValueNotifier<double> resized = ValueNotifier<double>(0);
    final ValueNotifier<bool> inkHovering = ValueNotifier<bool>(false);
    addTearDown(enters.dispose);
    addTearDown(exits.dispose);
    addTearDown(resized.dispose);
    addTearDown(inkHovering.dispose);

    await tester.pumpWidget(
      _app(
        enters: enters,
        exits: exits,
        resized: resized,
        inkHovering: inkHovering,
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(enters.value, 1, reason: '先正常进入一次');

    await mouse.down(const Offset(200, 400));
    await tester.pump();

    // 按下拖动中把指针移出本区域：按下前的高亮收起，松手后补发一次离开。
    await mouse.moveTo(const Offset(30, 30));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(exits.value, 1, reason: '松手后补发一次离开，收起按下前的高亮');
  });

  testWidgets('漏写 endDrag 时指针抬起也会清掉会话', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: NotemarkDragScope(
          child: Scaffold(
            body: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => NotemarkDragSession.beginDrag(),
              // 故意不写 endDrag：模拟拖拽源漏掉结束回调
              child: const SizedBox.expand(
                child: ColoredBox(color: Colors.red),
              ),
            ),
          ),
        ),
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(100, 100));
    await mouse.down(const Offset(100, 100));
    await tester.pump();
    await mouse.moveTo(const Offset(160, 160));
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isTrue);

    await mouse.up();
    await tester.pumpAndSettle();
    expect(
      NotemarkDragSession.isDragging,
      isFalse,
      reason: '漏写 endDrag 时也必须在抬起后清掉，不能让悬停永久失效',
    );
  });

  testWidgets('会话按按住与拖拽计数，任一未归零都算拖拽中', (WidgetTester tester) async {
    expect(NotemarkDragSession.isDragging, isFalse);

    NotemarkDragSession.beginPress();
    expect(NotemarkDragSession.isDragging, isTrue, reason: '按下即进入会话');
    NotemarkDragSession.beginDrag();
    NotemarkDragSession.endDrag();
    expect(NotemarkDragSession.isDragging, isTrue, reason: '指针还按着，会话应继续');
    NotemarkDragSession.endPress();
    expect(NotemarkDragSession.isDragging, isFalse);

    // 多余的 end 不会把计数减成负值
    NotemarkDragSession.endDrag();
    NotemarkDragSession.endPress();
    expect(NotemarkDragSession.isDragging, isFalse);

    // 最后一个指针抬起时连带清掉残留的拖拽计数：没有指针按着，拖动不可能继续
    NotemarkDragSession.beginPress();
    NotemarkDragSession.beginDrag();
    NotemarkDragSession.endPress();
    expect(
      NotemarkDragSession.isDragging,
      isFalse,
      reason: '残留的拖拽计数必须在最后一个指针抬起时一起清掉',
    );
  });

  testWidgets('拖动期间主题悬停色被覆盖为透明，松手后恢复', (WidgetTester tester) async {
    Color readHoverColor() =>
        Theme.of(tester.element(find.byType(Scaffold))).hoverColor;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(hoverColor: const Color(0x22000000)),
        home: NotemarkDragScope(
          child: Scaffold(
            body: SizedBox.expand(
              child: InkWell(
                onTap: () {},
                child: const ColoredBox(color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
    expect(readHoverColor(), const Color(0x22000000), reason: '未按下时保留主题悬停色');

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(100, 100));
    await mouse.down(const Offset(100, 100));
    await tester.pump();
    expect(
      readHoverColor(),
      Colors.transparent,
      reason: '按下即进入悬停抑制：拖动中划过控件不应闪出悬停底色',
    );

    await mouse.moveTo(const Offset(130, 100));
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isSuppressing, isTrue);
    expect(
      readHoverColor(),
      Colors.transparent,
      reason: '拖动期间悬停色必须透明，InkWell 才不会闪高亮',
    );

    await mouse.up();
    await tester.pumpAndSettle();
    expect(readHoverColor(), const Color(0x22000000), reason: '松手后恢复正常悬停色');
  });

  testWidgets('拖动期间 M3 按钮悬停底色被压掉，松手后恢复', (
    WidgetTester tester,
  ) async {
    // Material 3 下按钮的悬停反馈走 ButtonStyle 的 overlayColor / backgroundColor
    // 中 hovered 分支，不读 ThemeData.hoverColor，必须单独覆盖。
    const Set<WidgetState> hovered = <WidgetState>{WidgetState.hovered};
    ({Color? icon, Color? text, Color? filled}) buttonHover() {
      final ThemeData theme = Theme.of(tester.element(find.byType(Scaffold)));
      return (
        icon: theme.iconButtonTheme.style?.overlayColor?.resolve(hovered),
        text: theme.textButtonTheme.style?.backgroundColor?.resolve(hovered),
        filled: theme.filledButtonTheme.style?.overlayColor?.resolve(hovered),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: NotemarkDragScope(
          child: const Scaffold(body: SizedBox.expand()),
        ),
      ),
    );

    final ({Color? icon, Color? text, Color? filled}) idle = buttonHover();
    expect(
      idle.icon,
      isNot(Colors.transparent),
      reason: '未拖拽时 IconButton 有悬停底色',
    );
    expect(idle.text, isNot(Colors.transparent));
    expect(idle.filled, isNot(Colors.transparent));

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.down(const Offset(10, 10));
    await tester.pump();
    await mouse.moveTo(const Offset(40, 10));
    await tester.pumpAndSettle();

    // 先抬起再断言：即使断言失败也不把会话泄漏给后续测试。
    final ({Color? icon, Color? text, Color? filled}) dragging = buttonHover();
    await mouse.up();
    await tester.pumpAndSettle();

    // 摘掉 hovered 后解析回静止态：没有底色即返回 null，或回落成透明。
    bool noVisibleHover(Color? color) =>
        color == null || color == Colors.transparent || color.a == 0;
    expect(
      noVisibleHover(dragging.icon),
      isTrue,
      reason: '拖动期间 IconButton 不应有悬停底色',
    );
    expect(
      noVisibleHover(dragging.text),
      isTrue,
      reason: '拖动期间 TextButton 不应有悬停底色',
    );
    expect(noVisibleHover(dragging.filled), isTrue);

    expect(buttonHover().icon, idle.icon, reason: '松手后恢复按钮悬停底色');
    expect(buttonHover().text, idle.text);
    expect(buttonHover().filled, idle.filled);
  });

  testWidgets('拖动期间的悬停抑制不截断正在进行的拖选', (WidgetTester tester) async {
    SelectedContent? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: NotemarkDragScope(
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 500,
                height: 160,
                child: NotemarkSelectionArea(
                  onSelectionChanged: (SelectedContent? content) =>
                      selected = content,
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Drag selectable text across this surface.'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Offset start = tester.getTopLeft(find.textContaining('Drag selectable'));
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(110, 6));
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isSuppressing, isTrue, reason: '拖选进入悬停抑制');
    await gesture.moveTo(start + const Offset(220, 6));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();

    // 抑制只换主题数据，拖选手势仍由所在选区识别器跟踪。
    expect(
      selected?.plainText.trim() ?? '',
      isNotEmpty,
      reason: '拖动期间的悬停抑制不能截断选区',
    );
  });

  testWidgets('滚动区域按下后移动计入显式拖拽，纯悬停不计', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: NotemarkDragScope(
          child: Scaffold(
            body: NotemarkScrollbar(
              controller: controller,
              thumbVisibility: true,
              child: ListView(
                controller: controller,
                children: <Widget>[
                  for (int i = 0; i < 50; i++)
                    SizedBox(height: 40, child: Text('行 $i')),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(300, 200));
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isFalse, reason: '只是悬停不算会话');

    await mouse.down(const Offset(300, 200));
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isTrue, reason: '按下即进入会话');

    await mouse.up();
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isDragging, isFalse);
  });

  testWidgets('拖拽期间悬停提示不弹出，松手后恢复', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: NotemarkDragScope(
          child: Scaffold(
            body: Center(
              child: Tooltip(
                message: '提示内容',
                child: const SizedBox(width: 120, height: 40),
              ),
            ),
          ),
        ),
      ),
    );
    final Offset center = tester.getCenter(find.byType(Tooltip));
    const Offset outside = Offset(10, 10);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: outside);
    await mouse.down(outside);
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isTrue, reason: '按下即进入会话');

    // 按住拖动划到提示目标上：提示不能弹出。
    await mouse.moveTo(center);
    await tester.pumpAndSettle();
    expect(
      find.text('提示内容'),
      findsNothing,
      reason: '拖拽期间划过的 Tooltip 不应弹出',
    );

    await mouse.up();
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isDragging, isFalse);

    // 松手后正常悬停会重新给出提示：先移出再移入，框架才会重新发进入事件。
    await mouse.moveTo(outside);
    await tester.pump();
    await mouse.moveTo(center);
    await tester.pumpAndSettle();
    expect(find.text('提示内容'), findsOneWidget, reason: '松手后悬停提示恢复');
  });

  test('显式悬停色在拖动期间退化为透明', () {
    const Color tint = Color(0x11000000);
    expect(notemarkHoverColor(tint), tint);
    NotemarkDragSession.beginDrag();
    expect(notemarkHoverColor(tint), Colors.transparent);
    NotemarkDragSession.endDrag();
    expect(notemarkHoverColor(tint), tint);
  });
}
