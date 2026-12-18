import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// [NotemarkSelectionArea]：拖到视口边缘继续滚动，跨段复制按段分行。
void main() {
  String? clipboard;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboard =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Widget build({required int count}) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 400,
        height: 300,
        child: NotemarkSelectionArea(
          child: ListView(
            children: <Widget>[
              for (int index = 0; index < count; index++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text('第$index段文字内容，用于拖选滚动测试'),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Future<void> copy(WidgetTester tester) async {
    clipboard = null;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('拖到视口底部会继续滚动并延伸选区', (WidgetTester tester) async {
    await tester.pumpWidget(build(count: 40));
    await tester.pumpAndSettle();

    final Finder first = find.text('第0段文字内容，用于拖选滚动测试');
    final Rect start = tester.getRect(first);
    final ScrollPosition position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.pixels, 0);

    final TestGesture gesture = await tester.startGesture(
      Offset(start.left + 2, start.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    // 快速拖到视口底部并停住，不再移动指针。
    for (int i = 1; i <= 5; i++) {
      await gesture.moveTo(Offset(start.left + 2, start.center.dy + i * 50));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.moveTo(const Offset(120, 288));
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, greaterThan(0), reason: '停在底部边缘时继续滚动');

    await gesture.up();
    await tester.pumpAndSettle();
    await copy(tester);
    // 滚动后的内容进入选区：末尾几段都在复制结果里。
    expect(clipboard, contains('第0段文字内容'));
    expect(clipboard, contains('第12段文字内容'), reason: '自动滚动把视口外的内容也纳入选区');
  });

  /// 当前选区容器里是否存在选中文字。
  bool hasSelection(WidgetTester tester) {
    final SelectionAreaState area = tester.state<SelectionAreaState>(
      find.byType(SelectionArea),
    );
    return area.selectableRegion.contextMenuButtonItems.any(
      (ContextMenuButtonItem item) =>
          item.type == ContextMenuButtonType.copy,
    );
  }

  /// 拖选前两行文字，形成一个非折叠选区。
  Future<void> selectFirstTwoLines(WidgetTester tester) async {
    final Rect first = tester.getRect(find.text('第0段文字内容，用于拖选滚动测试'));
    final Rect second = tester.getRect(find.text('第1段文字内容，用于拖选滚动测试'));
    final TestGesture gesture = await tester.startGesture(
      Offset(first.left + 2, first.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset(second.left + 150, second.center.dy));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('指针在选区之外按下时收起选区', (WidgetTester tester) async {
    await tester.pumpWidget(build(count: 6));
    await tester.pumpAndSettle();
    await selectFirstTwoLines(tester);
    expect(hasSelection(tester), isTrue, reason: '先要有选区才谈得上收起');

    // 选区只覆盖前两行文字；下方空白仍在容器内，但不在任何选区框上。
    final Rect first = tester.getRect(find.text('第0段文字内容，用于拖选滚动测试'));
    NotemarkPointerSignal.instance.dispatchDown(
      PointerDownEvent(position: Offset(first.left + 2, first.bottom + 120)),
    );
    await tester.pumpAndSettle();
    expect(hasSelection(tester), isFalse, reason: '选区外的按下要收起选区');
  });

  testWidgets('右键（次级按键）按下不收起选区', (WidgetTester tester) async {
    await tester.pumpWidget(build(count: 6));
    await tester.pumpAndSettle();
    await selectFirstTwoLines(tester);
    expect(hasSelection(tester), isTrue);

    // 右键只用来弹「复制 / 全选」菜单，菜单作用于当前选区：即使落点在紧贴字形框
    // 之外（行距、行尾这些视觉上仍算选中的位置），也不能把选区收起，否则右键后
    // 的复制只能拿到空内容。
    final Rect first = tester.getRect(find.text('第0段文字内容，用于拖选滚动测试'));
    NotemarkPointerSignal.instance.dispatchDown(
      PointerDownEvent(
        position: Offset(first.left + 2, first.bottom + 120),
        buttons: kSecondaryButton,
      ),
    );
    await tester.pumpAndSettle();
    expect(hasSelection(tester), isTrue, reason: '右键在任何落点都不应收起选区');
  });

  testWidgets('指针按在选中文字上不收选区', (WidgetTester tester) async {
    await tester.pumpWidget(build(count: 6));
    await tester.pumpAndSettle();
    await selectFirstTwoLines(tester);
    expect(hasSelection(tester), isTrue);

    final Rect second = tester.getRect(find.text('第1段文字内容，用于拖选滚动测试'));
    NotemarkPointerSignal.instance.dispatchDown(
      PointerDownEvent(position: Offset(second.left + 8, second.center.dy)),
    );
    await tester.pumpAndSettle();
    expect(hasSelection(tester), isTrue, reason: '按在选中文字上不能打断当前选区');
  });

  testWidgets('抬起后停止滚动', (WidgetTester tester) async {
    await tester.pumpWidget(build(count: 40));
    await tester.pumpAndSettle();
    final Finder first = find.text('第0段文字内容，用于拖选滚动测试');
    final Rect start = tester.getRect(first);
    final ScrollPosition position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;

    final TestGesture gesture = await tester.startGesture(
      Offset(start.left + 2, start.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(const Offset(120, 288));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final double stopped = position.pixels;
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, stopped);
  });
}
