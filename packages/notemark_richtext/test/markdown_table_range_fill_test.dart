import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 回归：多行多列表格从第一列向下拖选，覆盖到的格都整格铺色，范围外的格不铺。
void main() {
  const String table =
      '| 止损距离 | 数量 | 名义价值 |\n'
      '|---|---|---|\n'
      '| 15 点 | 0.161 | 248.6 |\n'
      '| 20 点 | 0.162 | 248.7 |\n'
      '| 30 点 | 0.100 | 154.4 |\n'
      '| 40 点 | 0.075 | 115.8 |\n'
      '| 60 点 | 0.050 | 77.2 |';

  testWidgets('第一列向下拖选：覆盖到的格整格铺色，右侧列不铺', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(markdown: table),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Color? fill(String text) {
      for (final Container c in tester.widgetList<Container>(
        find.ancestor(of: find.text(text), matching: find.byType(Container)),
      )) {
        final BoxDecoration? d = c.decoration as BoxDecoration?;
        if (d?.color != null) return d!.color;
      }
      return null;
    }

    bool selected(String text) {
      final BuildContext context = tester.element(find.text(text));
      return fill(text)?.toARGB32() ==
          AppSelectionStyle.cellBackground(context).toARGB32();
    }

    final Rect from = tester.getRect(find.text('15 点'));
    final Rect to = tester.getRect(find.text('60 点'));
    final TestGesture gesture = await tester.startGesture(
      from.centerLeft + const Offset(6, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    final Offset target = to.centerLeft + const Offset(6, 0);
    for (int i = 1; i <= 16; i++) {
      await gesture.moveTo(
        Offset.lerp(from.centerLeft + const Offset(6, 0), target, i / 16)!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    // 拖选覆盖的整列都铺色，右侧列不铺。
    for (final String cell in <String>['15 点', '20 点', '30 点', '40 点', '60 点']) {
      expect(selected(cell), isTrue, reason: '$cell 在拖选范围内应整格铺色');
    }
    for (final String cell in <String>[
      '0.161',
      '0.162',
      '0.100',
      '0.075',
      '0.050',
    ]) {
      expect(selected(cell), isFalse, reason: '$cell 不在拖选范围内，不铺色');
    }
    expect(selected('止损距离'), isFalse, reason: '起点上方的表头行不在范围内');
  });

  testWidgets('反向拖选（从下往上）铺色范围同样按行列矩形算', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(markdown: table),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    bool selected(String text) {
      final BuildContext context = tester.element(find.text(text));
      for (final Container c in tester.widgetList<Container>(
        find.ancestor(of: find.text(text), matching: find.byType(Container)),
      )) {
        final BoxDecoration? d = c.decoration as BoxDecoration?;
        if (d?.color?.toARGB32() ==
            AppSelectionStyle.cellBackground(context).toARGB32()) {
          return true;
        }
      }
      return false;
    }

    // 从末行往第一行列拖选：反向同样只覆盖第一列。
    final Rect from = tester.getRect(find.text('60 点'));
    final Rect to = tester.getRect(find.text('15 点'));
    final Offset startPoint = from.centerLeft + const Offset(6, 0);
    final Offset endPoint = to.centerLeft + const Offset(6, 0);
    final TestGesture gesture = await tester.startGesture(
      startPoint,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 16; i++) {
      await gesture.moveTo(Offset.lerp(startPoint, endPoint, i / 16)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    for (final String cell in <String>['15 点', '20 点', '30 点', '40 点', '60 点']) {
      expect(selected(cell), isTrue, reason: '反向拖选 $cell 仍在范围内');
    }
    for (final String cell in <String>['0.161', '0.075', '248.6']) {
      expect(selected(cell), isFalse, reason: '反向拖选 $cell 不在范围内');
    }
  });

  testWidgets('横跨多列拖选：整行范围内都铺色', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(markdown: table),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    bool selected(String text) {
      final BuildContext context = tester.element(find.text(text));
      for (final Container c in tester.widgetList<Container>(
        find.ancestor(of: find.text(text), matching: find.byType(Container)),
      )) {
        final BoxDecoration? d = c.decoration as BoxDecoration?;
        if (d?.color?.toARGB32() ==
            AppSelectionStyle.cellBackground(context).toARGB32()) {
          return true;
        }
      }
      return false;
    }

    // 从「15 点」拖到「30 点」所在行的第三列：两行三列范围内都该铺色。
    final Rect from = tester.getRect(find.text('15 点'));
    final Rect to = tester.getRect(find.text('154.4'));
    final Offset startPoint = from.centerLeft + const Offset(6, 0);
    final Offset endPoint = to.centerLeft + const Offset(6, 0);
    final TestGesture gesture = await tester.startGesture(
      startPoint,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 16; i++) {
      await gesture.moveTo(Offset.lerp(startPoint, endPoint, i / 16)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    for (final String cell in <String>[
      '15 点',
      '0.161',
      '248.6',
      '20 点',
      '0.162',
      '248.7',
      '30 点',
      '0.100',
      '154.4',
    ]) {
      expect(selected(cell), isTrue, reason: '两行三列范围内 $cell 应铺色');
    }
    expect(selected('40 点'), isFalse, reason: '范围外的行不铺色');
  });
}
