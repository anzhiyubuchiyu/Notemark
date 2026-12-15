import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 选区几何口径的回归测试。
///
/// 同一行里混排行内代码（等宽、更小字号）、上标（更小字号）与正文时，
/// 只读视图与编辑器都必须给出等高的整行矩形，否则选中后看起来一行高一行低。
void main() {
  const TextStyle body = TextStyle(fontSize: 14, height: 1.45);

  TextSpan mixedSpan() {
    final TextStyle code = body.copyWith(
      fontFamily: 'Consolas',
      fontSize: body.fontSize! * 0.875,
      backgroundColor: const Color(0x11000000),
    );
    return TextSpan(
      style: body,
      children: <InlineSpan>[
        const TextSpan(text: '普通文字混排 '),
        TextSpan(text: 'inline_code()', style: code),
        const TextSpan(text: ' 上标'),
        TextSpan(
          text: 'x2',
          style: body.copyWith(fontSize: body.fontSize! * 0.78),
        ),
        const TextSpan(text: ' 结束这一行，再补一些文字让段落折行。'),
      ],
    );
  }

  testWidgets('混排段落按整行取框：行内所有字体元素等高', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(width: 360, child: Text.rich(mixedSpan())),
        ),
      ),
    );
    final RenderParagraph paragraph = tester
        .renderObjectList<RenderParagraph>(find.byType(Text))
        .first;
    final String plain = paragraph.text.toPlainText();
    final TextSelection all = TextSelection(
      baseOffset: 0,
      extentOffset: plain.length,
    );

    // 逐 run 取框会得到多种高度，这正是需要归一的原因。
    final Set<double> tightHeights = paragraph
        .getBoxesForSelection(all, boxHeightStyle: ui.BoxHeightStyle.tight)
        .map((ui.TextBox box) => (box.bottom - box.top).roundToDouble())
        .toSet();
    expect(
      tightHeights.length,
      greaterThan(1),
      reason: '逐 run 取框本来就会给出多种高度，统一口径才有意义',
    );

    // 统一口径：同一行的所有框高度相同。
    final List<Rect> rects = AppSelectionGeometry.lineRects(
      paragraph.getBoxesForSelection(
        all,
        boxHeightStyle: AppSelectionGeometry.heightStyle,
        boxWidthStyle: AppSelectionGeometry.widthStyle,
      ),
    );
    expect(rects.length, greaterThan(1), reason: '这一段至少折成两行');
    final Set<double> heights = rects
        .map((Rect rect) => rect.height.roundToDouble())
        .toSet();
    expect(heights.length, 1, reason: '每行高度必须一致（实际 $heights）');

    // 相邻行上下相接：上一行底边不高于下一行顶边，且缝隙小于半个像素。
    for (int i = 0; i + 1 < rects.length; i++) {
      expect(
        rects[i].bottom,
        lessThanOrEqualTo(rects[i + 1].top + 0.5),
        reason: '相邻行不能重叠',
      );
      expect(
        rects[i + 1].top - rects[i].bottom,
        lessThan(0.5),
        reason: '相邻行之间不能留缝',
      );
    }
  });

  testWidgets('选区高亮层贴在文字上：容器底色在它外侧，不会遮住选区', (WidgetTester tester) async {
    const Color bubble = Color(0xFFE8F0FE);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: NotemarkSelectionArea(
            child: Container(
              color: bubble,
              padding: const EdgeInsets.all(12),
              child: const NotemarkSelectionBackdrop(
                child: Text(
                  '这一段文字位于不透明气泡之上。',
                  style: TextStyle(fontSize: 16, height: 1.6),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 高亮层必须包在文字这一层（容器底色之内），而不是包住整个容器：
    // 包住容器时 painter 先画选区、容器再把不透明底色盖上去，选区就消失了。
    final Finder backdrop = find.byType(NotemarkSelectionBackdrop);
    expect(backdrop, findsOneWidget);
    expect(
      find.descendant(of: backdrop, matching: find.byType(Text)),
      findsOneWidget,
      reason: '高亮层必须包住文字本身',
    );
    expect(
      find.descendant(of: find.byType(Container), matching: backdrop),
      findsOneWidget,
      reason: '高亮层必须在容器底色之内',
    );
  });

  testWidgets('只读视图选中后由统一高亮层绘制，原生选区透明', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: NotemarkSelectionArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: SizedBox(width: 360, child: Text.rich(mixedSpan())),
            ),
          ),
        ),
      ),
    );
    // 选区容器把原生字形选区压成透明，屏幕上只剩各文字自己的统一高亮层。
    final DefaultSelectionStyle style = tester.widget<DefaultSelectionStyle>(
      find
          .descendant(
            of: find.byType(NotemarkSelectionArea),
            matching: find.byType(DefaultSelectionStyle),
          )
          .first,
    );
    expect(style.selectionColor?.a, 0, reason: '原生字形选区必须透明，屏幕上只剩统一高亮这一层');
    expect(
      SelectionHighlightScope.of(tester.element(find.byType(Text))),
      isNotNull,
      reason: '选区变化信号通过作用域下发给各文字层',
    );
  });

  testWidgets('AppSelectableText 与正文共用取框口径', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(body: AppSelectableText('一行可选文本', style: body)),
      ),
    );
    final SelectableText text = tester.widget<SelectableText>(
      find.byType(SelectableText),
    );
    expect(text.selectionHeightStyle, AppSelectionGeometry.heightStyle);
    expect(text.selectionWidthStyle, AppSelectionGeometry.widthStyle);
  });

  testWidgets('没有选中内容时不画任何选区矩形', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: NotemarkSelectionArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: SizedBox(width: 360, child: Text.rich(mixedSpan())),
            ),
          ),
        ),
      ),
    );
    // 未选中时没有绘制异常（历史问题：未排版的段落会给出 NaN 矩形）。
    expect(tester.takeException(), isNull);
    final Rect rect = tester.getRect(find.byType(Text));
    final TestGesture gesture = await tester.startGesture(
      Offset(rect.left + 2, rect.top + 4),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + rect.width * 0.5, rect.top + 6));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
