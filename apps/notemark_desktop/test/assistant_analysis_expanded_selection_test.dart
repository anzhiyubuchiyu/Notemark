import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

/// 展开多个分析块与多个步骤详情后的拖选：只选中拖选路径真正经过的文本，
/// 不把没拖到的其它分析块/详情整块并入；拖到详情可见边界时详情本身继续
/// 滚动，选区端点跟着鼠标走。

AssistantTimelineEntry _thinking(String text) =>
    AssistantTimelineEntry.thinking(text);

AssistantTimelineEntry _tool({
  String id = 'call-read',
  String name = 'read',
  String argumentsJson = '{"path":"a.txt"}',
  String result = '',
}) => AssistantTimelineEntry.tool(
  AssistantActivity(
    toolName: name,
    toolCallId: id,
    argumentsJson: argumentsJson,
    result: result,
    status: '已完成',
  ),
);

/// 测试宿主：同应用根一样，在指针按下时广播落点，选区单元据此判断是否让位。
///
/// 广播层包在 Scaffold 外层并铺满整个窗口：应用里根层覆盖全部界面，点正文
/// 之外的侧栏、空白也都会经过它。
Widget _host(Widget child) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: NotemarkPointerSignal.instance.dispatchDown,
    child: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

/// 当前选区容器里是否存在选中文字。
bool _hasSelection(WidgetTester tester) {
  final SelectionAreaState area = tester.state<SelectionAreaState>(
    find.byType(SelectionArea).first,
  );
  return area.selectableRegion.contextMenuButtonItems.any(
    (ContextMenuButtonItem item) =>
        item.type == ContextMenuButtonType.copy,
  );
}

/// 在一行文字里拖选出一段非折叠选区。
Future<void> _selectInside(WidgetTester tester, String text) async {
  final Rect rect = tester.getRect(_exact(text));
  final TestGesture gesture = await tester.startGesture(
    Offset(rect.left + 2, rect.center.dy),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveTo(Offset(rect.left + 40, rect.center.dy));
  await tester.pump();
  await gesture.moveTo(Offset(rect.left + 90, rect.center.dy));
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

/// 精确匹配一段普通 Text（Markdown 正文是 RichText，得用 textContaining）。
Finder _exact(String text) => find.byWidgetPredicate(
  (Widget widget) => widget is Text && widget.data == text,
);

String? _captured;

void _mockClipboard(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        _captured = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  _captured = null;
}

/// 按真实鼠标手势拖选，结束后把选区复制到剪贴板并返回内容。
Future<String?> _dragAndCopy(
  WidgetTester tester,
  Offset start,
  Offset end, {
  Duration hold = Duration.zero,
}) async {
  _captured = null;
  final TestGesture gesture = await tester.startGesture(
    start,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveTo(Offset.lerp(start, end, 0.3)!);
  await tester.pump();
  await gesture.moveTo(Offset.lerp(start, end, 0.7)!);
  await tester.pump();
  await gesture.moveTo(end);
  await tester.pump();
  if (hold > Duration.zero) await tester.pump(hold);
  await gesture.up();
  await tester.pumpAndSettle();

  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
  return _captured;
}

/// 点开折叠头 / 步骤行后推进展开过渡；过渡有起播延迟，分两次推进。
Future<void> _tapAndSettle(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pump(const Duration(milliseconds: 320));
}

/// 一条时间线：正文、分析块一（思考详情）、正文、分析块二（思考 + 工具详情）、正文。
///
/// 两个分析块都展开，并展开三个步骤详情（2 个思考正文 + 1 个工具参数/结果），
/// 这样多个独立滚动视口叠在正文流里。
Future<void> _pumpExpandedTimeline(WidgetTester tester) async {
  await tester.pumpWidget(
    _host(
      AssistantTimelineView(
        entries: <AssistantTimelineEntry>[
          AssistantTimelineEntry.text('第一段正文。'),
          _thinking('分析块一的思考正文。'),
          AssistantTimelineEntry.text('第二段正文。'),
          _thinking('分析块二的思考正文。'),
          _tool(result: '工具结果正文'),
          AssistantTimelineEntry.text('第三段正文。'),
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
  for (int index = 0; index < 2; index++) {
    await _tapAndSettle(
      tester,
      find
          .descendant(
            of: find.byType(AssistantAnalysisBlock).at(index),
            matching: find.byType(InkWell),
          )
          .first,
    );
  }
  for (final String row in <String>[
    '思考 · 分析块一的思考正文',
    '思考 · 分析块二的思考正文',
    '读取 · a.txt',
  ]) {
    await _tapAndSettle(tester, find.textContaining(row));
  }
}

/// [count] 行长正文，行数要足以让展开详情的内部滚动范围真正溢出限高。
String _longThinking(int count) => List<String>.generate(
  count,
  (int index) =>
      '思考第${(index + 1).toString().padLeft(2, '0')}行正文，内容写得足够长以便让详情区域出现内部滚动范围。',
).join('\n');

/// 找一段文字最近的祖先滚动视口。
ScrollableState? _enclosingScrollable(WidgetTester tester, Finder of) {
  ScrollableState? found;
  of.evaluate().first.visitAncestorElements((Element element) {
    if (element is StatefulElement && element.state is ScrollableState) {
      found = element.state as ScrollableState;
      return false;
    }
    return true;
  });
  return found;
}

/// 滚动视口的全局矩形。
Rect _viewportRect(WidgetTester tester, ScrollableState scrollable) {
  final RenderBox box =
      scrollable.context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// 选集里最靠下那条选区框的全局底边：与高亮层取同一个口径。
double? _selectionBottom(WidgetTester tester) {
  double? bottom;
  for (final RenderObject object in tester.allRenderObjects) {
    if (object is! RenderParagraph) continue;
    if (!object.hasSize || !object.size.isFinite) continue;
    // ignore: invalid_use_of_visible_for_testing_member
    for (final TextSelection selection in object.selections) {
      if (selection.isCollapsed) continue;
      for (final ui.TextBox box in object.getBoxesForSelection(selection)) {
        final double dy =
            object.localToGlobal(Offset(box.left, box.top)).dy +
            (box.bottom - box.top);
        if (bottom == null || dy > bottom) bottom = dy;
      }
    }
  }
  return bottom;
}

/// 只展开一个分析块里的长思考详情，前后各留一段正文。

/// 只展开一个分析块里的长思考详情，前后各留一段正文。
Future<void> _pumpLongDetail(WidgetTester tester, String longText) async {
  await tester.pumpWidget(
    _host(
      AssistantTimelineView(
        entries: <AssistantTimelineEntry>[
          AssistantTimelineEntry.text('前置正文。'),
          _thinking(longText),
          AssistantTimelineEntry.text('后续正文。'),
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tapAndSettle(
    tester,
    find
        .descendant(
          of: find.byType(AssistantAnalysisBlock).first,
          matching: find.byType(InkWell),
        )
        .first,
  );
  await _tapAndSettle(tester, find.textContaining('思考 · 思考第01行'));
}

typedef _ReadDetails = ({
  RenderParagraph upper,
  RenderParagraph lower,
  ScrollableState first,
  ScrollableState second,
});

Future<_ReadDetails> _pumpReadDetails(
  WidgetTester tester, {
  double lowerOffset = 120,
}) async {
  _mockClipboard(tester);
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  String output(String name) => List.generate(
    80,
    (i) => '${name}_${i.toString().padLeft(2, '0')} = value',
  ).join('\n');
  final upper = output('upper');
  final lower = output('lower');
  await tester.pumpWidget(
    _host(
      AssistantTimelineView(
        entries: [
          _tool(id: 'a', result: upper),
          _tool(id: 'b', argumentsJson: '{"path":"b.txt"}', result: lower),
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tapAndSettle(
    tester,
    find
        .descendant(
          of: find.byType(AssistantAnalysisBlock),
          matching: find.byType(InkWell),
        )
        .first,
  );
  await _tapAndSettle(tester, find.textContaining('读取 · a.txt'));
  await _tapAndSettle(tester, find.textContaining('读取 · b.txt'));
  final first = _enclosingScrollable(tester, _exact(upper))!;
  final second = _enclosingScrollable(tester, _exact(lower))!;
  first.position.jumpTo(320);
  second.position.jumpTo(lowerOffset);
  await tester.pumpAndSettle();
  RenderParagraph paragraph(String text) => tester.renderObject<RenderParagraph>(
    find.descendant(of: _exact(text), matching: find.byType(RichText)),
  );
  return (
    upper: paragraph(upper),
    lower: paragraph(lower),
    first: first,
    second: second,
  );
}

Rect _wordRect(RenderParagraph paragraph, String word) {
  final start = paragraph.text.toPlainText().indexOf(word);
  final box = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + word.length),
      )
      .single
      .toRect();
  return box.shift(paragraph.localToGlobal(Offset.zero));
}

void main() {
  for (final reverse in [false, true]) {
    testWidgets('两个读取详情都滚动时只选中下方可见文本（反向：$reverse）', (tester) async {
      final details = await _pumpReadDetails(tester);
      final box = _wordRect(details.lower, 'lower_07');
      final a = box.centerLeft + const Offset(1, 0);
      final b = box.centerRight - const Offset(1, 0);
      expect(_viewportRect(tester, details.second).contains(a), isTrue);
      expect(
        details.upper.paintBounds.contains(details.upper.globalToLocal(a)),
        isTrue,
        reason: '上方长文本的未裁剪范围越过下方视口',
      );
      final copied = await _dragAndCopy(
        tester,
        reverse ? b : a,
        reverse ? a : b,
        hold: const Duration(milliseconds: 48),
      );
      expect(details.first.position.pixels, 320, reason: '下方选字不能带动上方详情滚动');
      expect(details.second.position.pixels, 120);
      expect(details.upper.selections.where((s) => !s.isCollapsed), isEmpty);
      final selected = details.lower.selections.single;
      expect(selected.textInside(details.lower.text.toPlainText()), 'lower_07');
      expect(copied, 'lower_07');
      final field = find.semantics
          .byPredicate(
            (n) =>
                n.flagsCollection.isTextField &&
                n.flagsCollection.isFocused == ui.Tristate.isTrue,
          )
          .evaluate()
          .single;
      expect(field.textSelection!.textInside(field.value), 'lower_07');
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('跨两个已滚动的读取详情拖选只经过可见行（反向：$reverse）', (tester) async {
      final details = await _pumpReadDetails(tester);
      final from = _wordRect(details.upper, 'upper_18');
      final to = _wordRect(details.lower, 'lower_07 = value');
      final a = from.centerLeft + const Offset(1, 0);
      final b = to.centerRight - const Offset(1, 0);
      final copied = await _dragAndCopy(tester, reverse ? b : a, reverse ? a : b);

      // 以实际排版得到的可见行做对照，不依赖固定行高或滚动偏移换算行号。
      String visibleLines(RenderParagraph paragraph, ScrollableState scrollable) {
        final viewport = _viewportRect(tester, scrollable);
        final lines = paragraph.text.toPlainText().split('\n');
        return lines
            .where((line) {
              final rect = _wordRect(paragraph, line);
              return rect.overlaps(viewport) &&
                  rect.center.dy >= a.dy &&
                  rect.center.dy <= b.dy;
            })
            .join('\n');
      }

      final upper = visibleLines(details.upper, details.first);
      final lower = visibleLines(details.lower, details.second);
      expect(upper, startsWith('upper_18'));
      expect(lower, endsWith('lower_07 = value'));
      expect(copied, '$upper\n$lower');
      expect(details.first.position.pixels, 320);
      expect(details.second.position.pixels, 120);
    });
  }

  testWidgets('拖选从上方详情下沿移到下方详情下沿时，自动滚动随指针切换', (tester) async {
    final details = await _pumpReadDetails(tester);
    final start = _wordRect(details.upper, 'upper_18').center;
    final mouse = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump();
    Future<void> dragToEdge(ScrollableState target) async {
      final viewport = _viewportRect(tester, target);
      await mouse.moveTo(Offset(start.dx, viewport.bottom - 6));
      for (int frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await dragToEdge(details.first);
    final upperOffset = details.first.position.pixels;
    expect(upperOffset, greaterThan(320));
    expect(details.second.position.pixels, 120);
    await mouse.moveTo(_wordRect(details.lower, 'lower_07').center);
    await tester.pump(const Duration(milliseconds: 48));
    expect(details.first.position.pixels, upperOffset);
    expect(details.second.position.pixels, 120);
    await dragToEdge(details.second);
    expect(details.first.position.pixels, upperOffset);
    expect(details.second.position.pixels, greaterThan(120));
    expect(
      _selectionBottom(tester),
      closeTo(_viewportRect(tester, details.second).bottom, 20),
    );
    await mouse.up();
    await tester.pumpAndSettle();
  });

  testWidgets('拖过分段排版的长思考时，短行右侧不会选到视口之外', (tester) async {
    _mockClipboard(tester);
    await _pumpLongDetail(tester, _longThinking(80));
    final copied = await _dragAndCopy(
      tester,
      tester.getTopLeft(find.text('前置正文。')) + const Offset(1, 6),
      tester.getBottomRight(find.text('后续正文。')) - const Offset(1, 6),
    );
    expect(copied, contains('思考第01行'));
    expect(copied, contains('后续正文'));
    expect(copied, isNot(contains('思考第30行')));
  });

  testWidgets('下方详情的内容滚到上方之后，上方仍可独立拖选', (tester) async {
    final details = await _pumpReadDetails(tester, lowerOffset: 820);
    final box = _wordRect(details.upper, 'upper_18');
    expect(_viewportRect(tester, details.first).contains(box.center), isTrue);
    expect(
      details.lower.paintBounds.contains(
        details.lower.globalToLocal(box.center),
      ),
      isTrue,
    );
    final copied = await _dragAndCopy(
      tester,
      box.centerLeft + const Offset(1, 0),
      box.centerRight - const Offset(1, 0),
      hold: const Duration(milliseconds: 48),
    );
    expect(details.second.position.pixels, 820);
    expect(copied, 'upper_18');
  });

  testWidgets('从外侧拖到一个展开详情，不把上层其它分析块整块并入', (WidgetTester tester) async {
    _mockClipboard(tester);
    await _pumpExpandedTimeline(tester);

    final Rect secondBody = tester.getRect(find.textContaining('第二段正文'));
    final Offset detailAbove = tester.getRect(_exact('分析块一的思考正文。')).center;
    final Offset detailBelow = tester.getRect(_exact('分析块二的思考正文。')).center;

    // 起点落在「第二段正文」下沿、第二个详情上方的空白里：真正经过的只有下方
    // 那个详情，上方的分析块详情完全不在拖选路径上。
    expect(
      detailAbove.dy < secondBody.bottom && detailBelow.dy > secondBody.bottom,
      isTrue,
      reason: '两个详情应分列在第二段正文上下',
    );

    final String? copied = await _dragAndCopy(
      tester,
      Offset(4, secondBody.bottom + 20),
      detailBelow,
    );

    expect(copied, isNotNull);
    expect(copied, contains('分析块二的'));
    expect(
      copied,
      isNot(contains('分析块一的思考正文')),
      reason: '拖选路径没经过上面的分析块，它不能被整块并入',
    );
  });

  testWidgets('跨多个展开详情拖选正文仍连续，且只含路径上的详情', (WidgetTester tester) async {
    _mockClipboard(tester);
    await _pumpExpandedTimeline(tester);

    final String? copied = await _dragAndCopy(
      tester,
      tester.getTopLeft(find.textContaining('第一段正文')) + const Offset(4, 8),
      tester.getBottomRight(find.textContaining('第三段正文')) -
          const Offset(4, 4),
    );

    expect(copied, isNotNull);
    // 路径上的三段正文与两个分析块的展开思考正文都在。
    expect(copied, contains('第一段正文'));
    expect(copied, contains('第二段正文'));
    expect(copied, contains('第三段正文'));
    expect(copied, contains('分析块一的思考正文'));
    expect(copied, contains('分析块二的思考正文'));
    // 折叠头与步骤摘要行仍是导航控件，不进复制结果。
    expect(copied, isNot(contains('已思考')));
    expect(copied, isNot(contains('已搜索代码并读取文件')));
    expect(copied, isNot(contains('思考 · ')));
  });

  testWidgets('详情里选中文字后，点另一个分析块的折叠头取消选区', (WidgetTester tester) async {
    await _pumpExpandedTimeline(tester);

    await _selectInside(tester, '分析块一的思考正文。');
    expect(_hasSelection(tester), isTrue, reason: '先要有选区才谈得上取消');

    // 点第二个分析块的折叠头：它被 SelectionContainer.disabled 包着，选区容器
    // 收不到这次点击；而且折叠的是另一块，不会连带移除选区所在的段落。
    await tester.tapAt(
      tester.getCenter(
        find
            .descendant(
              of: find.byType(AssistantAnalysisBlock).at(1),
              matching: find.byType(InkWell),
            )
            .first,
      ),
    );
    await tester.pumpAndSettle();

    expect(_hasSelection(tester), isFalse, reason: '点不可选的折叠头要取消选区');
  });

  testWidgets('详情里选中文字后，点另一个分析块的步骤行取消选区', (WidgetTester tester) async {
    await _pumpExpandedTimeline(tester);

    await _selectInside(tester, '分析块一的思考正文。');
    expect(_hasSelection(tester), isTrue);

    await tester.tapAt(tester.getCenter(find.textContaining('读取 · a.txt')));
    await tester.pumpAndSettle();

    expect(_hasSelection(tester), isFalse, reason: '点不可选的步骤行要取消选区');
  });

  testWidgets('详情里选中文字后，点应用别处取消选区', (WidgetTester tester) async {
    await _pumpExpandedTimeline(tester);

    await _selectInside(tester, '分析块一的思考正文。');
    expect(_hasSelection(tester), isTrue);

    final Size screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.tapAt(Offset(screen.width - 20, screen.height - 20));
    await tester.pumpAndSettle();

    expect(_hasSelection(tester), isFalse, reason: '点正文之外的任何地方都要取消选区');
  });

  testWidgets('单个展开详情内的拖选只覆盖它自己的内容', (WidgetTester tester) async {
    _mockClipboard(tester);
    await _pumpExpandedTimeline(tester);

    final Rect detail = tester.getRect(_exact('分析块二的思考正文。'));
    final String? copied = await _dragAndCopy(
      tester,
      detail.topLeft + const Offset(2, 6),
      detail.bottomRight - const Offset(2, 4),
    );

    expect(copied, isNotNull);
    expect(copied, contains('分析块二的思考正文'));
    expect(copied, isNot(contains('第一段正文')));
    expect(copied, isNot(contains('第二段正文')));
    expect(copied, isNot(contains('分析块一的思考正文')));
    expect(copied, isNot(contains('第三段正文')));
  });

  testWidgets('工具「参数/结果」展开后仍可选可复制', (WidgetTester tester) async {
    _mockClipboard(tester);
    await _pumpExpandedTimeline(tester);

    final Offset arguments =
        tester.getTopLeft(_exact('{\n  "path": "a.txt"\n}')) +
        const Offset(2, 4);
    final Offset result = tester.getCenter(_exact('工具结果正文'));

    final String? copied = await _dragAndCopy(tester, arguments, result);

    expect(copied, isNotNull);
    expect(copied, contains('"path": "a.txt"'));
    expect(copied, contains('结果'));
    // 拖选路径从工具详情起，不应牵扯别的分析块。
    expect(copied, isNot(contains('分析块一的思考正文')));
  });

  testWidgets('拖到展开详情内部的下沿，详情继续滚动且选区跟着鼠标延伸', (
    WidgetTester tester,
  ) async {
    _mockClipboard(tester);
    final String longText = _longThinking(30);
    await _pumpLongDetail(tester, longText);

    final Finder detail = _exact(longText);
    final ScrollableState? inner = _enclosingScrollable(tester, detail);
    expect(inner, isNotNull, reason: '展开详情是一个独立滚动视口');
    expect(
      inner!.position.maxScrollExtent,
      greaterThan(0),
      reason: '详情内容必须真的溢出限高，才谈得上「拖到边界继续滚」',
    );
    expect(inner.position.pixels, 0);

    final Rect viewport = _viewportRect(tester, inner);
    expect(
      tester.getRect(detail).height,
      greaterThan(viewport.height),
      reason: '详情全文高于可视区，才有被截断的部分',
    );

    final Offset from = tester.getCenter(find.text('前置正文。'));
    final TouchGestureAndDetail gesture = await _dragIntoBottomEdge(
      tester,
      from,
      viewport.bottom - 6,
    );
    final double pointerY = gesture.pointerY;

    expect(
      inner.position.pixels,
      greaterThan(0),
      reason: '指针停在详情下沿时，滚动的是详情自己，而不是外层列表',
    );
    final double? selectionBottom = _selectionBottom(tester);
    expect(selectionBottom, isNotNull);
    expect(
      selectionBottom!,
      greaterThanOrEqualTo(pointerY - 24),
      reason: '选区端点要跟着鼠标走到详情可见区的下沿',
    );
    expect(
      _captured == null || !_captured!.contains('后续正文'),
      isTrue,
      reason: '选区不应越过详情边界拖到详情之外的正文',
    );

    await gesture.gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('指针停在详情内部时，滚的是详情而不是外层消息列表', (
    WidgetTester tester,
  ) async {
    _mockClipboard(tester);
    final String longText = _longThinking(30);
    // 详情排在列表前部、下面还有内容：详情下沿远高于外层视口下沿，指针停在这里
    // 不会同时落在外层视口的边缘区，两层不会因为位置重叠互相干扰。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            height: 640,
            child: ListView(
              children: <Widget>[
                AssistantTimelineView(
                  identity: 'long',
                  entries: <AssistantTimelineEntry>[
                    AssistantTimelineEntry.text('长消息正文。'),
                    _thinking(longText),
                  ],
                ),
                for (int index = 0; index < 8; index++)
                  AssistantTimelineView(
                    identity: 'row$index',
                    entries: <AssistantTimelineEntry>[
                      AssistantTimelineEntry.text('消息$index 的正文。'),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tapAndSettle(
      tester,
      find
          .descendant(
            of: find.byType(AssistantAnalysisBlock).first,
            matching: find.byType(InkWell),
          )
          .first,
    );
    await _tapAndSettle(tester, find.textContaining('思考 · 思考第01行'));

    final Finder detail = _exact(longText);
    final ScrollableState? inner = _enclosingScrollable(tester, detail);
    final ScrollableState outer = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(inner, isNotNull);
    expect(inner!.position.maxScrollExtent, greaterThan(0));
    final Rect innerViewport = _viewportRect(tester, inner);
    final Rect outerViewport = _viewportRect(tester, outer);
    expect(
      innerViewport.bottom,
      lessThan(outerViewport.bottom - 80),
      reason: '详情下沿必须远离外层视口下沿，两层边缘区才不重叠',
    );

    final double outerBefore = outer.position.pixels;
    final TouchGestureAndDetail gesture = await _dragIntoBottomEdge(
      tester,
      tester.getCenter(find.text('长消息正文。')),
      innerViewport.bottom - 6,
    );

    expect(
      inner.position.pixels,
      greaterThan(0),
      reason: '指针在详情内部，滚动应由详情接管',
    );
    expect(
      outer.position.pixels,
      outerBefore,
      reason: '指针在详情内部时外层消息列表不应被拖选带滚',
    );
    await gesture.gesture.up();
    await tester.pumpAndSettle();
  });

}

/// 一次拖选：从 [from] 逐点拖到 [to]，并在 [to] 停住若干帧让自动滚动生效。
class TouchGestureAndDetail {
  const TouchGestureAndDetail(this.gesture, this.pointerY);

  final TestGesture gesture;

  /// 停住时指针的全局 y。
  final double pointerY;
}

Future<TouchGestureAndDetail> _dragIntoBottomEdge(
  WidgetTester tester,
  Offset from,
  double toY,
) async {
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  const int steps = 16;
  for (int step = 1; step <= steps; step++) {
    final double y = from.dy + (toY - from.dy) * step / steps;
    await gesture.moveTo(Offset(from.dx, y));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.moveTo(Offset(from.dx, toY));
  await tester.pump();
  for (int frame = 0; frame < 30; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  return TouchGestureAndDetail(gesture, toY);
}
