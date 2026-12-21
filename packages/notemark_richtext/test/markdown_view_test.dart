import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:notemark_richtext/src/widgets/table_layout.dart';

import 'windows_selection.dart';

/// 1×1 PNG，用于内嵌图片预览测试。
const String _pngBytes =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// [NotemarkMarkdownView] 只读渲染测试。
void main() {
  Widget wrap(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  testWidgets('标题与段落按块渲染，不显示 Markdown 标记', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '# 标题一\n\n这是正文段落。')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    // 标记字符不应残留在渲染结果中。
    expect(find.textContaining('# '), findsNothing);
    expect(find.textContaining('标题一'), findsWidgets);
    expect(find.textContaining('这是正文段落'), findsWidgets);
  });

  testWidgets('禁用选择的 Markdown 嵌入外层选区时，正文、表格与占位内容都不参与复制', (tester) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      wrap(
        const NotemarkSelectionArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('上文'),
              NotemarkMarkdownView(
                markdown: '隔离正文\n\n|表头|\n|---|\n|数据|',
                selectable: false,
              ),
              NotemarkMarkdownView(
                markdown: '',
                placeholder: '占位',
                selectable: false,
              ),
              Text('下文'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final from = tester.getRect(find.text('上文')).centerLeft;
    final to = tester.getRect(find.text('下文')).centerRight;
    final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    for (int i = 1; i <= 12; i++) {
      await drag.moveTo(Offset.lerp(from, to, i / 12)!);
      await tester.pump();
    }
    await drag.up();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(clipboard?.replaceAll('\n', ''), '上文下文');
  });

  testWidgets('表格渲染为真实表格而非竖线文本', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown: '| 类别 | 结果 |\n|---|---|\n| 文档 | 0 篇 |\n| 待办 | 0 条 |',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 表格按行列内容布局，格子的内容原样可见。
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'markdown-table-scroll-',
            ),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('|---'), findsNothing);
    expect(find.text('文档'), findsOneWidget);
    expect(find.text('0 篇'), findsOneWidget);
  });

  testWidgets('有序列表与无序列表均渲染', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(markdown: '1. 第一项\n2. 第二项\n\n- 无序甲\n- 无序乙'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('第一项'), findsWidgets);
    expect(find.textContaining('无序甲'), findsWidgets);
    // 有序列表标记被替换为序号渲染。
    expect(find.textContaining('1. 第一项'), findsNothing);
  });

  testWidgets('有序列表在每段列表内从 1 编号，不受前面块数量影响', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown:
              '# 第一节\n\n'
              '- 甲\n'
              '- 乙\n\n'
              '这一段正文不参与编号。\n\n'
              '## 第二节\n\n'
              '1. 第一项\n'
              '2. 第二项\n'
              '3. 第三项\n\n'
              '## 第三节\n\n'
              '1. 另一段第一项\n'
              '2. 另一段第二项',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 序号是列表内的相对位置，不是整篇文档的块下标。
    expect(find.text('1.'), findsNWidgets(2));
    expect(find.text('2.'), findsNWidgets(2));
    expect(find.text('3.'), findsOneWidget);
    expect(find.text('16.'), findsNothing);
    expect(find.text('17.'), findsNothing);
  });

  testWidgets('嵌套有序列表续号，同层无序项打断编号', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown:
              '1. 甲\n'
              '   1. 甲一\n'
              '   2. 甲二\n'
              '2. 乙\n\n'
              '- 无序\n\n'
              '1. 重新开始\n'
              '2. 第二项',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 甲(1)、甲一(1)、甲二(2)、乙(2)、重新开始(1)、第二项(2)。
    expect(find.text('1.'), findsNWidgets(3));
    expect(find.text('2.'), findsNWidgets(3));
  });

  testWidgets('待办列表渲染勾选框图标', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '- [x] 已完成项\n- [ ] 未完成项')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(LucideIcon), findsWidgets);
    expect(find.textContaining('已完成项'), findsWidgets);
    expect(find.textContaining('已完成项'), findsWidgets);
  });

  testWidgets('代码块渲染为等宽容器，不显示围栏', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(markdown: '```dart\nvoid main() {}\n```'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('void main()'), findsWidgets);
    expect(find.textContaining('```'), findsNothing);
  });

  testWidgets('引用块渲染左侧边框', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '> 引用内容')),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('引用内容'), findsWidgets);
    expect(find.textContaining('> '), findsNothing);
  });

  testWidgets('内联样式渲染为富文本，星号不外露', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '这是 **粗体** 和 *斜体* 以及 `代码`。')),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('**'), findsNothing);
    expect(find.textContaining('粗体'), findsWidgets);
    expect(find.textContaining('斜体'), findsWidgets);
  });

  testWidgets('空内容渲染占位符', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '', placeholder: '空内容')),
    );
    await tester.pumpAndSettle();

    expect(find.text('空内容'), findsOneWidget);
  });

  testWidgets('解析失败或纯文本时仍可见', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '普通一行文本')),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('普通一行文本'), findsWidgets);
  });

  testWidgets('分割线渲染为 Divider', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '上文\n\n---\n\n下文')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Divider), findsWidgets);
  });

  testWidgets('行内代码渲染为等宽文本，可被选中复制', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '执行 `flutter test` 检查。')),
    );
    await tester.pumpAndSettle();

    // 不再是 WidgetSpan 胶囊：作为真正文本参与选择与复制。
    expect(find.byType(InlineCodeChip), findsNothing);
    expect(find.textContaining('flutter test'), findsOneWidget);
  });

  testWidgets('行内代码里的网址与文件路径为蓝色可点击可复制文本', (WidgetTester tester) async {
    Uri? openedLink;
    String? openedFile;
    // 单独成段，便于点击命中对应文本段。
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '`https://example.com/a`',
          onOpenLink: (Uri uri) => openedLink = uri,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InlineLinkChip), findsNothing);
    expect(find.byType(InlineCodeChip), findsNothing);
    expect(find.textContaining('https://example.com/a'), findsOneWidget);
    await tester.tap(find.textContaining('https://example.com/a'));
    await tester.pump();
    expect(openedLink, Uri.parse('https://example.com/a'));

    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '`src/main.dart:12`',
          onOpenFile: (String path) => openedFile = path,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InlineLinkChip), findsNothing);
    await tester.tap(find.textContaining('src/main.dart:12'));
    await tester.pump();
    expect(openedFile, 'src/main.dart');

    // 普通行内代码仍为可复制文本。
    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '`npm install` 仍是代码。')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InlineCodeChip), findsNothing);
    expect(find.textContaining('npm install'), findsOneWidget);
  });

  testWidgets('正文裸网址渲染为蓝色可点击文本，没有回调时不可点', (WidgetTester tester) async {
    Uri? opened;
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: 'http://localhost:9527/api/health',
          onOpenLink: (Uri uri) => opened = uri,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InlineLinkChip), findsNothing);
    expect(
      find.textContaining('http://localhost:9527/api/health'),
      findsOneWidget,
    );
    await tester.tap(find.textContaining('http://localhost:9527/api/health'));
    await tester.pump();
    expect(opened, Uri.parse('http://localhost:9527/api/health'));

    await tester.pumpWidget(
      wrap(const NotemarkMarkdownView(markdown: '裸网址 http://a.dev/x 不可点')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InlineLinkChip), findsNothing);
    expect(find.textContaining('http://a.dev/x'), findsOneWidget);
  });

  testWidgets('文件标记需宿主验证：解析成功为蓝色文本，解析不到退回行内代码', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '看 `src/main.dart` 与 `/api/products`。',
          fileTargetResolver: (String path) =>
              path == 'src/main.dart' ? r'C:\work\src\main.dart' : null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 解析成功的文件为蓝色可点击文本；解析不到的接口路径退回行内代码文本。
    expect(find.byType(InlineLinkChip), findsNothing);
    expect(find.byType(InlineCodeChip), findsNothing);
    expect(find.textContaining('src/main.dart'), findsOneWidget);
    expect(find.textContaining('/api/products'), findsOneWidget);
  });

  testWidgets('文件解析器变化后，相同 Markdown 不沿用旧的可点击标记', (tester) async {
    final opened = <String>[];
    Widget page(bool found) => wrap(
      NotemarkMarkdownView(
        markdown: '`src/main.dart`',
        fileTargetResolver: (path) => found ? path : null,
        onOpenFile: opened.add,
      ),
    );
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('src/main.dart'));
    await tester.pumpAndSettle();
    expect(opened, ['src/main.dart']);
    await tester.pumpWidget(page(false));
    await tester.tap(find.text('src/main.dart'));
    await tester.pumpAndSettle();
    expect(opened, ['src/main.dart']);
  });

  testWidgets('只读文件块通过当前宿主打开，点击文件不调用网址回调', (tester) async {
    final opened = <String>[];
    Widget page(String host) => wrap(
      NotemarkMarkdownView(
        markdown: '::file[报告](docs/report.pdf)',
        onOpenFile: (path) => opened.add('$host/$path'),
        onOpenLink: (_) => fail('文件块不走网址回调'),
      ),
    );
    await tester.pumpWidget(page('a'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page('b'));
    await tester.tap(find.text('报告'));
    await tester.pumpAndSettle();
    expect(opened, ['b/docs/report.pdf']);
  });

  testWidgets('内嵌图片点开大图预览并可关闭', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('md_image_');
    addTearDown(() => root.deleteSync(recursive: true));
    final File file = File('${root.path}/a.png')
      ..writeAsBytesSync(base64Decode(_pngBytes));
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '![示例](${file.path.replaceAll(r'\', '/')})',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 图片尺寸在测试环境里尚未解析，直接触发包裹图片的点击回调。
    final InkWell well = tester.widget<InkWell>(find.byType(InkWell).first);
    expect(well.onTap, isNotNull);
    well.onTap!.call();
    await tester.pump();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('示例'), findsWidgets);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('可点击文件标记留在文本流内，点击可打开且不切断选区', (WidgetTester tester) async {
    String? openedFile;
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '看 `src/main.dart` 这个文件',
          onOpenFile: (String path) => openedFile = path,
          fileTargetResolver: (String path) =>
              path == 'src/main.dart' ? r'C:\work\src\main.dart' : null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 标记必须是文本段而不是 WidgetSpan：WidgetSpan 不进入选区，拖选时会被跳过。
    expect(find.textContaining('src/main.dart'), findsOneWidget);
    expect(find.byType(WidgetSpan), findsNothing);

    final Finder text = find.textContaining('看 ');
    expect(text, findsOneWidget);
    final Text widget = tester.widget<Text>(text);
    final List<InlineSpan> spans = <InlineSpan>[];
    widget.textSpan!.visitChildren((InlineSpan span) {
      spans.add(span);
      return true;
    });
    final TextSpan token = spans.whereType<TextSpan>().firstWhere(
      (TextSpan span) => span.text == 'src/main.dart',
    );
    expect(token.recognizer, isA<TapGestureRecognizer>());

    await tester.tap(find.textContaining('src/main.dart'));
    await tester.pumpAndSettle();
    expect(openedFile, 'src/main.dart');
  });

  testWidgets('代码块与表格在选区覆盖时给出整块高亮', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown:
              '上文\n\n```dart\nvoid main() {}\n```\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |\n\n下文',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 代码块用选区监听判断整块；表格改用整体选区容器（拖到任意行列都整表选中）。
    expect(find.byType(SelectionListener), findsOneWidget);

    // 拖选从首段跨到末段，代码块与表格都应从「未选中」变为「选中」。
    BoxDecoration codeDecoration() {
      final Container container = tester.widget<Container>(
        _blockSurfaceOf(find.textContaining('void main()')),
      );
      return container.decoration! as BoxDecoration;
    }

    final BoxDecoration before = codeDecoration();
    expect(before.border, isNotNull);
    final Border border = before.border! as Border;
    expect(border.top.color.a, 0, reason: '未选中时容器块不描边');

    final Offset start =
        tester.getTopLeft(find.textContaining('上文')) + const Offset(2, 6);
    final Offset end =
        tester.getBottomRight(find.textContaining('下文')) - const Offset(2, 2);
    final TestGesture gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(20, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.textContaining('void main()')));
    await tester.pump();
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final Border selectedBorder = codeDecoration().border! as Border;
    expect(selectedBorder.top.color.a, greaterThan(0), reason: '选区覆盖代码块时应有描边');
  });

  testWidgets('容器块选区底色与正文一致，正反拖选结果相同', (WidgetTester tester) async {
    const String markdown =
        '上文段落\n\n```\nvoid main() {}\n```\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |\n\n下文段落';

    Widget build() => MaterialApp(
      home: const Scaffold(
        body: SingleChildScrollView(
          child: NotemarkMarkdownView(markdown: markdown),
        ),
      ),
    );

    Future<void> reset() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();
    }

    Future<void> dragSelect(Offset from, Offset to) async {
      final TestGesture gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      for (int i = 1; i <= 12; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    void expectUniformSelection() {
      final BuildContext context = tester.element(find.text('甲'));
      final int expected = AppSelectionStyle.blockSurfaceFill(
        context,
      ).toARGB32();
      for (final Finder surface in <Finder>[
        _blockSurfaceOf(find.textContaining('void main()')),
        _blockSurfaceOf(find.text('甲')),
      ]) {
        final Container container = tester.widget<Container>(surface);
        final BoxDecoration decoration = container.decoration! as BoxDecoration;
        expect(decoration.color!.toARGB32(), expected, reason: '容器块与正文选区同色');
      }
      // 正文选区由选区容器的统一高亮层绘制：原生字形选区压成透明，
      // 屏幕上只有一层颜色，容器块与正文因此完全同色。
      final DefaultSelectionStyle style = tester.widget<DefaultSelectionStyle>(
        find
            .ancestor(
              of: find.text('甲'),
              matching: find.byType(DefaultSelectionStyle),
            )
            .first,
      );
      expect(style.selectionColor?.a, 0, reason: '原生字形选区必须是透明的');
      expect(
        find.byType(NotemarkSelectionBackdrop),
        findsWidgets,
        reason: '正文选区由每块自己的统一高亮层绘制',
      );
    }

    await reset();
    final Rect top = tester.getRect(find.textContaining('上文段落'));
    final Rect bottom = tester.getRect(find.textContaining('下文段落'));
    await dragSelect(
      Offset(top.left + 2, top.center.dy),
      Offset(bottom.left + 4, bottom.center.dy),
    );
    expectUniformSelection();

    await reset();
    final Rect topAgain = tester.getRect(find.textContaining('上文段落'));
    final Rect bottomAgain = tester.getRect(find.textContaining('下文段落'));
    await dragSelect(
      Offset(bottomAgain.left + 4, bottomAgain.center.dy),
      Offset(topAgain.left + 2, topAgain.center.dy),
    );
    expectUniformSelection();
  });

  testWidgets('混排正文选中后每行高度一致（行内代码与上下标同高）', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown:
              '普通文字 `inline_code()` 与 **粗体** 混排，'
              '再补一些文字让这一段折行，检查第二行的行高是否一致。',
          baseStyle: TextStyle(fontSize: 14, height: 1.45),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect rect = tester.getRect(find.byType(Text).first);
    final TestGesture gesture = await tester.startGesture(
      Offset(rect.left + 2, rect.top + 4),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + rect.width * 0.6, rect.top + 6));
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + rect.width * 0.4, rect.bottom - 2));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final List<RenderParagraph> paragraphs = <RenderParagraph>[];
    void visit(RenderObject child) {
      if (child is RenderParagraph) {
        paragraphs.add(child);
        return;
      }
      child.visitChildren(visit);
    }

    tester
        .element(find.byType(NotemarkMarkdownView))
        .renderObject!
        .visitChildren(visit);
    final Set<double> heights = <double>{};
    for (final RenderParagraph paragraph in paragraphs) {
      for (final TextSelection selection in paragraph.selections) {
        if (selection.isCollapsed) continue;
        final List<Rect> rects = AppSelectionGeometry.lineRects(
          paragraph.getBoxesForSelection(
            selection,
            boxHeightStyle: AppSelectionGeometry.heightStyle,
            boxWidthStyle: AppSelectionGeometry.widthStyle,
          ),
        );
        for (final Rect line in rects) {
          heights.add(line.height.roundToDouble());
        }
      }
    }
    expect(heights, isNotEmpty, reason: '拖选后应有选区几何');
    expect(heights.length, 1, reason: '每行高度必须一致（实际 $heights）');
  });

  testWidgets('拖选从表格外进入即整表选中，格内起拖不退回整表', (WidgetTester tester) async {
    const String markdown = '上文段落\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |\n\n下文段落';

    Future<void> reset() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: NotemarkMarkdownView(markdown: markdown),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> dragSelect(Offset from, Offset to) async {
      final TestGesture gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      for (int i = 1; i <= 12; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    Color? tableFill() {
      final Container container = tester.widget<Container>(
        _blockSurfaceOf(find.text('甲')),
      );
      return (container.decoration! as BoxDecoration).color;
    }

    /// 表格是否整块铺了选中色（单元格文字与容器同色）。
    void expectWholeTableSelected() {
      final BuildContext context = tester.element(find.text('甲'));
      expect(
        tableFill()?.toARGB32(),
        AppSelectionStyle.blockSurfaceFill(context).toARGB32(),
        reason: '选区只要碰到表格，整张表就是同一个选中色',
      );
    }

    // 向下：从首段只拖到表格第一格内部（选区没有覆盖整张表）。
    await reset();
    final Rect top = tester.getRect(find.text('上文段落'));
    final Rect firstCell = tester.getRect(find.text('甲'));
    await dragSelect(
      Offset(top.left + 2, top.center.dy),
      Offset(firstCell.left + 6, firstCell.center.dy),
    );
    expectWholeTableSelected();

    // 反向：起点落在格子文字上时按格内文字选择，拖到表格外也不会退回整表
    // 铺色——起点在哪一侧决定这次拖选是什么，两个方向互不顶替。
    await reset();
    final Rect topAgain = tester.getRect(find.text('上文段落'));
    final Rect firstCellAgain = tester.getRect(find.text('甲'));
    await dragSelect(
      Offset(firstCellAgain.left + 6, firstCellAgain.center.dy),
      Offset(topAgain.left + 2, topAgain.center.dy),
    );
    expect(tableFill(), isNull, reason: '格内起拖不是整表选中，表格不铺整块选区色');
  });

  testWidgets('表格整表选中后复制得到整张表', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown: '上文段落\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |\n\n下文段落',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect top = tester.getRect(find.text('上文段落'));
    final Rect firstCell = tester.getRect(find.text('甲'));
    final TestGesture gesture = await tester.startGesture(
      Offset(top.left + 2, top.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(
        Offset.lerp(
          Offset(top.left + 2, top.center.dy),
          Offset(firstCell.left + 6, firstCell.center.dy),
          i / 12,
        )!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(clipboard, isNotNull);
    // 整表被选中后复制内容包含全部格子，而不是只命中首格；格间用制表符，
    // 与富文本只读表格的整表复制同一口径。
    expect(clipboard, contains('甲\t乙'));
    expect(clipboard, contains('1\t2'));
  });

  testWidgets('外层统一选区容器下（对话场景）表格同样整表选中', (WidgetTester tester) async {
    // 对话里每条正文都 ownSelectionArea=false，由外层一个 SelectionArea 统管；
    // 表格作为整体选区单元在这种嵌套下也必须整表一次选中。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  NotemarkMarkdownView(
                    markdown: '上文段落',
                    ownSelectionArea: false,
                  ),
                  NotemarkMarkdownView(
                    markdown: '| 甲 | 乙 |\n|---|---|\n| 1 | 2 |',
                    ownSelectionArea: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect top = tester.getRect(find.text('上文段落'));
    final Rect firstCell = tester.getRect(find.text('甲'));
    final TestGesture gesture = await tester.startGesture(
      Offset(top.left + 2, top.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(
        Offset.lerp(
          Offset(top.left + 2, top.center.dy),
          Offset(firstCell.left + 6, firstCell.center.dy),
          i / 12,
        )!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final Container container = tester.widget<Container>(
      _blockSurfaceOf(find.text('甲')),
    );
    final BuildContext context = tester.element(find.text('甲'));
    expect(
      (container.decoration! as BoxDecoration).color!.toARGB32(),
      AppSelectionStyle.blockSurfaceFill(context).toARGB32(),
      reason: '外层统一选区容器下表格同样整表铺色',
    );
  });

  testWidgets('合并格与空格不挤占后续格的选区，双向拖选复制和高亮一致', (tester) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    const table =
        '<table><tr><td colspan="2" rowspan="2">合并</td><td>甲乙</td><td></td><td>丙丁</td></tr>'
        '<tr><td>戊己</td><td>庚辛</td><td>壬癸</td></tr></table>';
    Future<void> render(String source) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NotemarkMarkdownView(markdown: source),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Color? fill(String text) {
      final cell = tester.widget<Container>(
        find
            .ancestor(of: find.text(text), matching: find.byType(Container))
            .first,
      );
      return (cell.decoration! as BoxDecoration).color;
    }

    /// 格子里是否有可见的字符选区：端点格不铺整格底色，靠这一层显示选中范围。
    bool hasCharacterSelection(String text) {
      final RenderObject? root = tester
          .element(find.text(text))
          .findRenderObject();
      RenderParagraph? paragraph;
      void visit(RenderObject node) {
        if (paragraph != null) return;
        if (node is RenderParagraph) {
          paragraph = node;
          return;
        }
        node.visitChildren(visit);
      }

      if (root == null) return false;
      visit(root);
      // ignore: invalid_use_of_visible_for_testing_member
      return paragraph?.selections.any((TextSelection s) => !s.isCollapsed) ??
          false;
    }

    Future<void> copy(Offset from, Offset to) async {
      clipboard = null;
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      for (int i = 1; i <= 12; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await render(table);
    Offset middle(String text) =>
        tester.getRect(find.text(text)).centerLeft + const Offset(14, 0);
    for (final reverse in [false, true]) {
      final from = middle('甲乙');
      final to = middle('丙丁');
      await copy(reverse ? to : from, reverse ? from : to);
      // 跨格拖选按行列矩形整格取：两端格整格进剪贴板，空格保留占位。
      expect(clipboard, '甲乙\t\t丙丁');
      expect(fill('合并'), isNull, reason: '合并格不在拖选范围内，不铺色');
      expect(fill('甲乙'), isNotNull, reason: '端点格在拖选范围内，整格铺色');
      expect(fill('丙丁'), isNotNull, reason: '端点格在拖选范围内，整格铺色');
      expect(hasCharacterSelection('甲乙'), isTrue);
      expect(hasCharacterSelection('丙丁'), isTrue);
      expect(fill('戊己'), isNull, reason: '没拖到的格不铺色');
    }
    await copy(middle('壬癸'), middle('戊己'));
    expect(clipboard, '戊己\t庚辛\t壬癸');
    expect(fill('庚辛'), isNotNull, reason: '中间经过的格整格选中，铺整格底色');
    expect(fill('戊己'), isNotNull, reason: '端点格在拖选范围内，整格铺色');
    expect(fill('壬癸'), isNotNull, reason: '端点格在拖选范围内，整格铺色');
    expect(hasCharacterSelection('戊己'), isTrue);
    expect(hasCharacterSelection('壬癸'), isTrue);
    await render(table);
    expect(fill('戊己'), isNotNull, reason: '同样内容重新渲染时选区与铺色都保留');
    expect(hasCharacterSelection('戊己'), isTrue);
    await render(table.replaceAll('戊己', '新表'));
    expect(fill('新表'), isNull, reason: '正文换掉后旧选区不再对应新文字，铺色清空');
    expect(fill('壬癸'), isNull);
    await copy(middle('庚辛'), tester.getRect(find.text('庚辛')).centerLeft);
    expect(clipboard, '庚');
  });

  testWidgets('表头格整格选中时铺选区底色，部分选字仍保持表头灰底', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown: '| 表头甲 | 表头乙 | 表头丙 |\n|---|---|---|\n| 1 | 2 | 3 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Color? cellFill(String text) {
      final Container cell = tester.widget<Container>(
        find
            .ancestor(
              of: find.text(text),
              matching: find.byWidgetPredicate(
                (Widget widget) =>
                    widget is Container && widget.alignment == Alignment.topLeft,
              ),
            )
            .first,
      );
      return (cell.decoration! as BoxDecoration).color;
    }

    Color? innerFill(String text) {
      final ColoredBox box = tester.widget<ColoredBox>(
        find
            .ancestor(of: find.text(text), matching: find.byType(ColoredBox))
            .first,
      );
      return box.color;
    }

    final Rect first = tester.getRect(find.text('表头甲'));
    final Rect last = tester.getRect(find.text('表头丙'));
    final Offset dragFrom = Offset(first.left + 12, first.center.dy);
    final Offset dragTo = Offset(last.left + 12, last.center.dy);
    final TestGesture gesture = await tester.startGesture(
      dragFrom,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(Offset.lerp(dragFrom, dragTo, i / 12)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final BuildContext context = tester.element(find.text('表头乙'));
    expect(
      cellFill('表头乙')?.toARGB32(),
      AppSelectionStyle.cellBackground(context).toARGB32(),
      reason: '完全覆盖的表头格要铺上与正文格相同的选区实色',
    );
    expect(
      innerFill('表头乙')?.a,
      0,
      reason: '表头灰底不能再叠在选区色上，否则表头格比正文格深',
    );
    expect(
      cellFill('表头甲')?.toARGB32(),
      AppSelectionStyle.cellBackground(context).toARGB32(),
      reason: '端点格在拖选范围内同样整格铺色，与编辑器同一口径',
    );
    expect(
      innerFill('表头甲')?.a,
      0,
      reason: '端点格铺了选区色，表头灰底不能再叠在它上面',
    );
  });

  testWidgets('跨格拖选范围里的空单元格同样铺整格底色', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown:
                  '| 甲 | 乙 | 丙 |\n|---|---|---|\n| 一 |  | 三 |\n| 四 | 五 | 六 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder cells = find.byWidgetPredicate(
      (Widget widget) =>
          widget is Container && widget.alignment == Alignment.topLeft,
    );
    Rect rectOf(Element element) {
      final RenderBox box = element.renderObject! as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    // 格子在屏幕上的位置固定：先按行（顶边）再按列（左边）排序，
    // 下标 4（第 2 行第 2 列）就是空格。
    final List<Element> cellElements = cells.evaluate().toList();
    final List<Rect> ordered = <Rect>[
      for (final Element element in cellElements) rectOf(element),
    ]..sort((Rect a, Rect b) {
        if ((a.top - b.top).abs() > 1) return a.top.compareTo(b.top);
        return a.left.compareTo(b.left);
      });
    final Rect blankRect = ordered[4];
    final BuildContext blankContext = cellElements.firstWhere(
      (Element element) => (rectOf(element).center - blankRect.center).distance < 1,
    );

    Color? colorAt(Offset point) {
      for (final Element element in cellElements) {
        if (!rectOf(element).contains(point)) continue;
        final Container cell = element.widget as Container;
        return (cell.decoration! as BoxDecoration).color;
      }
      return null;
    }

    final Rect one = tester.getRect(find.text('一'));
    final Rect three = tester.getRect(find.text('三'));
    final TestGesture gesture = await tester.startGesture(
      one.centerLeft + const Offset(4, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(
        Offset.lerp(
          one.centerLeft + const Offset(4, 0),
          three.centerRight - const Offset(4, 0),
          i / 12,
        )!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      colorAt(blankRect.center)?.toARGB32(),
      AppSelectionStyle.cellBackground(blankContext).toARGB32(),
      reason: '空格在整个选区里也要铺选区底色，不能留一个洞',
    );
  });

  testWidgets('表格跨格拖选按行列矩形整格复制，与编辑器一致', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown: '| 甲乙 | 丙丁 |\n|---|---|\n| 戊己 | 庚辛 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect firstCell = tester.getRect(find.text('甲乙'));
    // 第二列的落点按第一行第二格取，纵坐标按最后一行取，跨行跨列都到位。
    final Rect secondColumn = tester.getRect(find.text('丙丁'));
    final Rect lastRow = tester.getRect(find.text('戊己'));
    // 格子里的文字从左侧开始排，按字号落到第二个字上起拖。
    final Offset from = Offset(firstCell.left + 15, firstCell.center.dy);
    final TestGesture gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    final Offset target = Offset(secondColumn.left + 12, lastRow.center.dy);

    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(Offset.lerp(from, target, i / 12)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(
      clipboard,
      '甲乙\t丙丁\n戊己\t庚辛',
      reason: '跨格拖选按行列矩形整格复制，端点格不按字符截半格',
    );
  });

  testWidgets('宽表斜向拖选：只铺行列矩形，右侧与下方的格不铺色也不进复制', (WidgetTester tester) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown: '| A1 | B1 | C1 |\n'
              '|---|---|---|\n'
              '| A2 | B2 | C2 |\n'
              '| A3 | B3 | C3 |',
        ),
      ),
    );
    await tester.pumpAndSettle();

    Color? fill(String text) {
      final Container box = tester.widget<Container>(
        find
            .ancestor(
              of: find.text(text),
              matching: find.byWidgetPredicate(
                (Widget widget) =>
                    widget is Container &&
                    widget.alignment == Alignment.topLeft,
              ),
            )
            .first,
      );
      return (box.decoration! as BoxDecoration).color;
    }

    // 从第二列首行拖到第一列末行：矩形是 A1..B3 这两列三行，第三列不在里面。
    final Offset from =
        tester.getRect(find.text('B1')).centerLeft + const Offset(4, 0);
    final Offset to =
        tester.getRect(find.text('A3')).centerLeft + const Offset(4, 0);
    final TestGesture gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    // 行优先序号从 B1 到 A3 的线性区间还包含同一行的 C1、C2：它们不在
    // 拖选矩形里，既不能铺色，也不能进复制内容。
    expect(
      clipboard,
      'A1\tB1\nA2\tB2\nA3\tB3',
      reason: '只复制行列矩形里的格：$clipboard',
    );
    for (final String cell in <String>['A1', 'B1', 'A2', 'B2', 'A3', 'B3']) {
      expect(fill(cell), isNotNull, reason: '$cell 在矩形里，整格铺色');
    }
    for (final String cell in <String>['C1', 'C2', 'C3']) {
      expect(fill(cell), isNull, reason: '$cell 不在矩形里，不铺色');
    }
  });

  testWidgets('表格内部拖选按单元格文字选择，跨格连起来复制', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown: '| 甲 | 乙 |\n|---|---|\n| 1 | 2 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 起点在单元格文字上：按字符选择，拖过右边一格把它的文字也带上。
    final Rect firstCell = tester.getRect(find.text('甲'));
    final Rect secondCell = tester.getRect(find.text('乙'));
    final TestGesture gesture = await tester.startGesture(
      firstCell.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(
        Offset.lerp(firstCell.center, secondCell.center, i / 12)!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    Color? cellFill(String text) {
      final Container container = tester.widget<Container>(
        find
            .ancestor(of: find.text(text), matching: find.byType(Container))
            .first,
      );
      return container.color ?? (container.decoration as BoxDecoration?)?.color;
    }

    // 拖选覆盖到的格铺上与文字选区同源的实色：跨格选择要能看出整格被选中。
    final Color expectedFill = AppSelectionStyle.cellBackground(
      tester.element(find.text('甲')),
    );
    expect(cellFill('甲')?.toARGB32(), expectedFill.toARGB32());
    expect(cellFill('乙')?.toARGB32(), expectedFill.toARGB32());
    expect(cellFill('1'), isNull, reason: '没拖到的行不铺色');

    expect(clipboard, isNotNull, reason: '格内选区同样要能复制');
    expect(clipboard, contains('甲'));
    expect(clipboard, contains('乙'), reason: '跨到右边一格时它的文字也被选中');
    expect(
      clipboard,
      isNot(contains('1')),
      reason: '只拖过第一行，第二行不应进入复制内容：$clipboard',
    );
    expect(
      clipboard,
      isNot(contains(' | ')),
      reason: '内部起拖是文字选区，不再是整表选中：$clipboard',
    );
  });

  for (final ownArea in [true, false]) {
    final host = ownArea ? '本地预览' : 'Agent 正文';
    testWidgets('$host：格内选完全部文字仍只高亮字符，拖回起点取消高亮', (tester) async {
      final clipboard = _mockClipboard();
      const captureKey = ValueKey('table-capture');
      final view = RepaintBoundary(
        key: captureKey,
        child: NotemarkMarkdownView(
          markdown: '| 甲 乙丙丁 | 邻格 |\n|---|---|\n| 1 | 2 |',
          baseStyle: const TextStyle(fontSize: 16, height: 1.6),
          ownSelectionArea: ownArea,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ownArea ? NotemarkTheme.light() : NotemarkTheme.dark(),
          home: Scaffold(
            body: NotemarkDragScope(
              child: SingleChildScrollView(
                child: ownArea ? view : NotemarkSelectionArea(child: view),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final text = find.text('甲 乙丙丁');
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(captureKey),
      );
      // 取字间空格的中心，避开不透明的字形；同一行再取左侧内边距作对照。
      final space = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 1, extentOffset: 2),
          )
          .single
          .toRect()
          .center;
      final origin = paragraph.localToGlobal(Offset.zero, ancestor: boundary);
      final highlight =
          AppSelectionStyle.cellBackground(tester.element(text)).toARGB32() &
          0xFFFFFF;
      Future<List<bool>?> painted() => tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final width = image.width;
        image.dispose();
        final y = (origin.dy + space.dy).floor();
        return [
          for (final x in [origin.dx + space.dx, origin.dx - 5])
            (data!.getUint32(4 * (y * width + x.floor())) >> 8) == highlight,
        ];
      });

      final rect = tester.getRect(text);
      final start = rect.centerLeft + const Offset(1, 0);
      await _dragSelect(tester, from: start, to: rect.centerRight);
      await _copySelection(tester);
      expect(clipboard(), '甲 乙丙丁');
      expect(await painted(), [true, false], reason: '高亮应覆盖所选文字，不覆盖内边距');

      final anchor = rect.centerLeft + const Offset(15, 0);
      final drag = await tester.startGesture(
        anchor,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(tester.getCenter(find.text('邻格')));
      await tester.pump();
      await drag.moveTo(anchor);
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(paragraph.selections.where((s) => !s.isCollapsed), isEmpty);
      expect(await painted(), [false, false], reason: '拖回起点时不应残留文字或整格高亮');
    });
  }

  testWidgets('表格格内拖选按字符选择，不整格整表', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown: '| 甲乙丙丁 | 戊己 |\n|---|---|\n| 1 | 2 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect cellText = tester.getRect(find.text('甲乙丙丁'));
    final TestGesture gesture = await tester.startGesture(
      Offset(cellText.left + 2, cellText.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(
        Offset(cellText.left + 2 + (i * 2.2), cellText.center.dy),
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(clipboard, isNotNull);
    expect(
      clipboard!.length,
      lessThan(4),
      reason: '格内拖选应当只拿到拖过的那几个字，而不是整格：$clipboard',
    );
    expect('甲乙丙丁'.startsWith(clipboard!), isTrue, reason: '$clipboard');
  });

  testWidgets('预览态（滚动容器 + 内边距）里表格内部同样按单元格文字选择', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    // 与本地文件预览同一套外壳：独立选区容器 + 纵向滚动 + 左右内边距。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.only(left: 16, right: 12, top: 4, bottom: 24),
            child: NotemarkMarkdownView(
              markdown: '正文段落\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect firstCell = tester.getRect(find.text('甲'));
    final Rect secondCell = tester.getRect(find.text('乙'));
    final TestGesture gesture = await tester.startGesture(
      firstCell.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await gesture.moveTo(
        Offset.lerp(firstCell.center, secondCell.center, i / 10)!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(clipboard, isNotNull, reason: '预览态格内选择同样能复制');
    expect(clipboard, contains('甲'));
    expect(clipboard, contains('乙'), reason: '预览态跨格也带上经过的格：$clipboard');
    expect(clipboard, isNot(contains('1')), reason: '$clipboard');
  });

  testWidgets('表格行被邻格长文字撞高时，短格铺色仍盖满整行', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown:
                  '| 甲 | 乙 |\n|---|---|\n'
                  '| 短 | 这一格写得很长很长很长很长很长会折成好几行 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 从表格外拖进来整表选中，看同一行里两格的铺色矩形是否等高。
    final Rect top = tester.getRect(find.text('甲'));
    final Rect last = tester.getRect(find.text('短'));
    final TestGesture gesture = await tester.startGesture(
      Offset(top.center.dx, top.center.dy - 40),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await gesture.moveTo(
        Offset.lerp(
          Offset(top.center.dx, top.center.dy - 40),
          last.center,
          i / 10,
        )!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    // 格子外层的容器（铺底色、画格线的那一层）带 Alignment.topLeft。
    Rect cellRect(String text) => tester.getRect(
      find
          .ancestor(
            of: find.text(text),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );
    expect(
      cellRect('短').height,
      cellRect('这一格写得很长很长很长很长很长会折成好几行').height,
      reason: '一行里各格等高，短格不能只铺到文字那一点高度',
    );
  });

  testWidgets('表格起点落在格子内边距上也按格内选择，不整表铺色', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(
              markdown: '| 甲乙 | 丙丁 |\n|---|---|\n| 1 | 2 |',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 格子文字上方有 8 像素内边距：从这条留白上按下仍在格子范围内。
    final Rect cellBox = tester.getRect(
      find
          .ancestor(
            of: find.text('甲乙'),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );
    final Offset from = Offset(cellBox.center.dx, cellBox.top + 3);
    final TestGesture gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(Offset.lerp(from, cellBox.center, i / 8)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final Container surface = tester.widget<Container>(
      _blockSurfaceOf(find.text('甲乙')),
    );
    expect(
      (surface.decoration! as BoxDecoration).color,
      isNull,
      reason: '按住格子内边距起拖是格内选择，表格不该整块铺色',
    );
  });

  testWidgets('对话正文里点表格外的文字会把表格内的选中收起来', (WidgetTester tester) async {
    // 与 agent 正文同一套外壳：选区容器在宿主外层，视图自己不建容器。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkSelectionArea(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: NotemarkMarkdownView(
                  markdown: '上文段落\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |',
                  ownSelectionArea: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect firstCell = tester.getRect(find.text('甲'));
    final Rect secondCell = tester.getRect(find.text('乙'));
    final TestGesture gesture = await tester.startGesture(
      firstCell.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await gesture.moveTo(
        Offset.lerp(firstCell.center, secondCell.center, i / 10)!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    Color? cellFill(String text) {
      final Container container = tester.widget<Container>(
        find
            .ancestor(of: find.text(text), matching: find.byType(Container))
            .first,
      );
      return container.color ?? (container.decoration as BoxDecoration?)?.color;
    }

    expect(cellFill('甲'), isNotNull, reason: '前提：表格里本来有选中');

    await tester.tapAt(tester.getRect(find.text('上文段落')).center);
    await tester.pumpAndSettle();

    expect(cellFill('甲'), isNull, reason: '点表格外的正文应当把表内选中一起收起，不能一直挂着');
    expect(cellFill('乙'), isNull);
  });

  testWidgets('点应用别处（表格之外的控件）也会收起表内选中', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Listener(
            // 模拟应用根：整棵树包一层指针广播。
            behavior: HitTestBehavior.translucent,
            onPointerDown: NotemarkPointerSignal.instance.dispatchDown,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed: () {},
                    child: const Text('别处按钮'),
                  ),
                ),
                const NotemarkMarkdownView(
                  markdown: '| 甲 | 乙 |\n|---|---|\n| 1 | 2 |',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect firstCell = tester.getRect(find.text('甲'));
    final Rect secondCell = tester.getRect(find.text('乙'));
    final TestGesture gesture = await tester.startGesture(
      firstCell.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await gesture.moveTo(
        Offset.lerp(firstCell.center, secondCell.center, i / 10)!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    Color? cellFill(String text) {
      final Container container = tester.widget<Container>(
        find
            .ancestor(of: find.text(text), matching: find.byType(Container))
            .first,
      );
      return container.color ?? (container.decoration as BoxDecoration?)?.color;
    }

    expect(cellFill('甲'), isNotNull, reason: '前提：表格里本来有选中');

    await tester.tap(find.text('别处按钮'));
    await tester.pumpAndSettle();

    expect(cellFill('甲'), isNull, reason: '点了应用里表格以外的地方，表内选中要收起');
  });

  testWidgets('软换行段落从中部往左越界时先停在行首，不立即跳到整段开头', (WidgetTester tester) async {
    // 一段文字软换行排成多行：从第二行中部往左拖，指针刚越过第二行行首字时
    // 只应把选区延到第二行行首，不应立即跳到整段开头（否则看起来像整行/整段
    // 被一下选中）。要退出到更外侧才允许跨到整段开头。
    const String long =
        '一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十'
        '甲乙丙丁戊己庚辛壬癸甲乙丙丁戊己庚辛壬癸甲乙丙丁戊己庚辛壬癸';
    await tester.pumpWidget(
      wrap(
        const SizedBox(
          width: 340,
          child: NotemarkMarkdownView(
            markdown: long,
            baseStyle: TextStyle(fontSize: 14, height: 1.45),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final List<RenderParagraph> paragraphs = <RenderParagraph>[];
    void visit(RenderObject child) {
      if (child is RenderParagraph) {
        paragraphs.add(child);
        return;
      }
      child.visitChildren(visit);
    }

    tester
        .element(find.byType(NotemarkMarkdownView))
        .renderObject!
        .visitChildren(visit);
    final RenderParagraph paragraph = paragraphs.first;
    final Offset topLeft = paragraph.localToGlobal(Offset.zero);

    // 第二行的纵向中线，以及第二行行首字符偏移：从行盒里取第二行顶边。
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: long.length),
    );
    final Set<double> tops = <double>{for (final TextBox box in boxes) box.top};
    final List<double> sortedTops = tops.toList()..sort();
    expect(sortedTops.length, greaterThanOrEqualTo(2), reason: '前提：段落必须折成多行');
    final double row2Top = sortedTops[1];
    final double row2Y = topLeft.dy + row2Top + 8;
    final int row2Start = paragraph
        .getPositionForOffset(Offset(0, row2Top + 8))
        .offset;
    expect(row2Start, greaterThan(0), reason: '前提：第二行不是整段开头');

    Future<int> dragLeftTo(double targetX) async {
      final Offset from = Offset(topLeft.dx + 30, row2Y);
      final TestGesture gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      for (int i = 1; i <= 10; i++) {
        await gesture.moveTo(
          Offset.lerp(from, Offset(targetX, row2Y), i / 10)!,
        );
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
      final TextSelection selection = paragraph.selections.isEmpty
          ? TextSelection.collapsed(offset: -1)
          : paragraph.selections.first;
      return math.min(selection.baseOffset, selection.extentOffset);
    }

    // 刚越过第二行行首（仍在死区内）：选区起点停在第二行行首，不是整段开头。
    final int nearStart = await dragLeftTo(topLeft.dx - 6);
    expect(nearStart, greaterThan(0), reason: '小幅越界不应跳到整段开头（实际 $nearStart）');
    expect(
      nearStart,
      greaterThanOrEqualTo(row2Start),
      reason: '小幅越界应停在第二行行首 $row2Start（实际 $nearStart）',
    );

    // 继续退到更外侧（超出死区）：允许跨到整段开头。
    final int farStart = await dragLeftTo(topLeft.dx - 80);
    expect(farStart, 0, reason: '大幅越界应能跨到整段开头（实际 $farStart）');
  });

  testWidgets('短表列宽按理想宽度比例铺满外框，边界只画内部格线', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const SizedBox(
          width: 600,
          child: NotemarkMarkdownView(
            markdown:
                '| 短 | 稍长一些再多几个字 |\n|:---:|---:|\n'
                '| 一 | 二三四五六七八九 |',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Rect cellRect(String text) => tester.getRect(
      find
          .ancestor(
            of: find.text(text),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );

    expect(cellRect('稍长一些再多几个字').width, greaterThan(cellRect('短').width));
    expect(
      tester.getSize(_blockSurfaceOf(find.text('短'))).width,
      closeTo(600, 0.01),
      reason: '内容较短时列宽按理想宽度比例放大，单元格铺满外框',
    );

    final Text center = tester.widget<Text>(find.text('短'));
    final Text right = tester.widget<Text>(find.text('稍长一些再多几个字'));
    expect(center.textAlign, TextAlign.center);
    expect(right.textAlign, TextAlign.right);

    final Container first = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('短'),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );
    final Container last = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('二三四五六七八九'),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );
    final Border firstBorder =
        (first.decoration! as BoxDecoration).border! as Border;
    final Border lastBorder =
        (last.decoration! as BoxDecoration).border! as Border;
    expect(firstBorder.right.width, greaterThan(0));
    expect(firstBorder.bottom.width, greaterThan(0));
    expect(lastBorder.right.width, 0);
    expect(lastBorder.bottom.width, 0);
  });

  testWidgets('窄视口长表出现可拖动横向拇指，内容移动而外框不动', (WidgetTester tester) async {
    const String cell = 'abcdefghij';
    const String markdown =
        '| $cell | $cell | $cell | $cell |\n|---|---|---|---|\n'
        '| $cell | $cell | $cell | $cell |';
    await tester.pumpWidget(
      wrap(
        const SizedBox(
          width: 240,
          child: NotemarkMarkdownView(markdown: markdown),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder overflow = find.byWidgetPredicate(
      (Widget widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'markdown-table-scroll-',
          ),
    );
    final NotemarkTableOverflowState state = tester
        .state<NotemarkTableOverflowState>(overflow);
    expect(state.maxOffset, greaterThan(0));
    expect(state.offset, 0);

    final Finder wheelTarget = find.text(cell).first;
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(tester.getCenter(wheelTarget)),
    );
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 20)));
    await tester.pump();
    expect(state.offset, 0, reason: '无修饰键的纵向滚轮交给外层页面滚动');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 20)));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(state.offset, greaterThan(0), reason: 'Shift+滚轮横向滚动表格');
    state.jumpTo(0);
    await tester.pump();

    final Finder thumb = find.byWidgetPredicate(
      (Widget widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'markdown-table-thumb-',
          ),
    );
    expect(thumb, findsOneWidget);
    final Finder firstCell = find.text(cell).first;
    final Rect surfaceBefore = tester.getRect(_blockSurfaceOf(firstCell));
    final double contentLeftBefore = tester.getTopLeft(firstCell).dx;

    final Rect thumbRect = tester.getRect(thumb);
    final TestGesture gesture = await tester.startGesture(
      thumbRect.center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(32, 0));
    await gesture.moveBy(const Offset(32, 0));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(state.offset, greaterThan(0));
    expect(tester.getTopLeft(firstCell).dx, lessThan(contentLeftBefore));
    expect(tester.getRect(_blockSurfaceOf(firstCell)), surfaceBefore);

    final Rect movedThumb = tester.getRect(thumb);
    final TestGesture edgeGesture = await tester.startGesture(
      movedThumb.center,
      kind: PointerDeviceKind.mouse,
    );
    await edgeGesture.moveBy(const Offset(300, 0));
    await edgeGesture.moveBy(const Offset(700, 0));
    await edgeGesture.up();
    await tester.pumpAndSettle();

    expect(state.offset, closeTo(state.maxOffset, 0.01));
  });

  testWidgets('预览态表格拖动选择时不触发悬停反馈', (WidgetTester tester) async {
    const String cell = 'abcdefghij';
    const String markdown =
        '| $cell | $cell | $cell | $cell |\n|---|---|---|---|\n'
        '| $cell | $cell | $cell | $cell |';
    await tester.pumpWidget(
      NotemarkDragScope(
        child: wrap(
          const SizedBox(
            width: 240,
            child: NotemarkMarkdownView(markdown: markdown),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder thumb = find.byWidgetPredicate(
      (Widget widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'markdown-table-thumb-',
          ),
    );
    expect(thumb, findsOneWidget);
    final TestGesture gesture = await tester.startGesture(
      tester.getRect(thumb).center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(NotemarkDragSession.isSuppressing, isTrue, reason: '按下拇指即进入拖拽会话');
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isSuppressing, isFalse, reason: '松手后结束会话');
  });

  testWidgets('表格单元格单击后可 Shift+方向键逐字选择（与富文本只读一致）', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown: '| 甲乙丙丁 | 戊 |\n|---|---|\n| 1 | 2 |',
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect cell = tester.getRect(find.text('甲乙丙丁'));
    await tester.tapAt(Offset(cell.left + 2, cell.center.dy));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(clipboard, '甲乙', reason: '单击后在格内应能逐字选择：$clipboard');

    // 只选中部分字符的格不铺整格底色：否则看起来像整格被选中，单字选区不可见。
    final Container cellBox = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('甲乙丙丁'),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );
    expect(
      (cellBox.decoration! as BoxDecoration).color,
      isNull,
      reason: '格内逐字选择应靠字符高亮显示，不铺整格底色',
    );
  });

  testWidgets('表格单元格跟随正文字号（baseStyle.fontSize）', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const NotemarkMarkdownView(
          markdown: '| 甲 | 乙 |\n|---|---|\n| 1 | 2 |',
          baseStyle: TextStyle(fontSize: 21, height: 1.6),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Text headerCell = tester.widget<Text>(find.text('甲'));
    final Text bodyCell = tester.widget<Text>(find.text('2'));
    expect(headerCell.style?.fontSize, 21, reason: '表头格字号应取正文字号');
    expect(bodyCell.style?.fontSize, 21, reason: '正文格字号应取正文字号');
  });

  testWidgets('对话正文里表格格内拖选按字符复制，端点格不铺整格底色', (WidgetTester tester) async {
    String? clipboard;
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
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    // 与 agent 正文同一套外壳：选区容器在宿主外层，视图自己不建容器。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkSelectionArea(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: NotemarkMarkdownView(
                  markdown: '| 甲乙丙丁 | 戊己 |\n|---|---|\n| 1 | 2 |',
                  ownSelectionArea: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect cell = tester.getRect(find.text('甲乙丙丁'));
    final Offset from = Offset(cell.left + 2, cell.center.dy);
    final Offset to = Offset(cell.left + 34, cell.center.dy);
    final TestGesture gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(clipboard, '甲乙', reason: '对话正文的表格里也能按字符起止复制：$clipboard');

    final Container cellBox = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('甲乙丙丁'),
            matching: find.byWidgetPredicate(
              (Widget widget) =>
                  widget is Container && widget.alignment == Alignment.topLeft,
            ),
          )
          .first,
    );
    expect(
      (cellBox.decoration! as BoxDecoration).color,
      isNull,
      reason: '部分字符选中时不铺整格底色，单字选区才看得出来',
    );
  });

  testWidgets('Windows Markdown 代码块、表格拖选和表内键盘选区与复制一致', (tester) async {
    final clipboard = _mockClipboard();
    await tester.pumpWidget(
      _preview(
        '```\nvoid main() {}\n```\n\n| 甲乙 | 丙丁 |\n|---|---|\n| 戊己 | 庚辛 |',
      ),
    );
    await tester.pumpAndSettle();
    final code = tester.getRect(find.text(_codeText));
    await _dragSelect(
      tester,
      from: code.centerLeft + const Offset(2, 0),
      to: code.centerLeft + const Offset(34, 0),
    );
    expect(clipboard(), isNull);
    final codeText = focusedSelectionText();
    expect(codeText, isNotEmpty);
    await _copySelection(tester);
    expect(clipboard(), codeText);
    final start =
        tester.getRect(find.text('甲乙')).centerLeft + const Offset(2, 0);
    final end =
        tester.getRect(find.text('庚辛')).centerLeft + const Offset(12, 0);
    await _dragSelect(tester, from: start, to: end);
    final cells = focusedSelectionText();
    expect(cells, contains('\t'));
    expect(cells, contains('\n'));
    await _copySelection(tester);
    expect(clipboard(), cells);
    await tester.tapAt(start, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(focusedSelectionText(), isNull);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(focusedSelectionText(), '甲');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.insert);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(clipboard(), '甲');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('代码块内拖选部分字符按字符复制，不复制整块', (WidgetTester tester) async {
    final String? Function() clipboard = _mockClipboard();
    await tester.pumpWidget(
      _preview(
        '上文\n\n```\nvoid main() {}\n```\n\n下文',
      ),
    );
    await tester.pumpAndSettle();

    final Finder code = find.text(_codeText);
    final Rect rect = tester.getRect(code);
    await _dragSelect(
      tester,
      from: Offset(rect.left + 2, rect.center.dy),
      to: Offset(rect.left + 34, rect.center.dy),
    );
    await _copySelection(tester);

    final String? copied = clipboard();
    expect(copied, isNotNull, reason: '代码块内的字符选区要能复制');
    expect(
      _codeText.startsWith(copied!),
      isTrue,
      reason: '复制结果应是代码块开头的一段字符：$copied',
    );
    expect(
      copied.length,
      lessThan(_codeText.length),
      reason: '从代码块内起拖是字符选区，不能复制整块：$copied',
    );
  });

  testWidgets('代码块内部分字符选中时容器保持原有灰底，字符选区可见', (WidgetTester tester) async {
    await tester.pumpWidget(_preview('上文\n\n```\nvoid main() {}\n```\n\n下文'));
    await tester.pumpAndSettle();

    final Finder code = find.text(_codeText);
    BoxDecoration codeDecoration() {
      final Container container = tester.widget<Container>(
        _blockSurfaceOf(code),
      );
      return container.decoration! as BoxDecoration;
    }

    final Container container = tester.widget<Container>(
      _blockSurfaceOf(code),
    );
    expect(
      container.padding,
      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      reason: '代码块内边距不因选区变化',
    );
    expect(
      codeDecoration().borderRadius,
      BorderRadius.circular(6),
      reason: '代码块圆角不因选区变化',
    );

    final Rect rect = tester.getRect(code);
    await _dragSelect(
      tester,
      from: Offset(rect.left + 2, rect.center.dy),
      to: Offset(rect.left + 34, rect.center.dy),
    );

    final BuildContext codeContext = tester.element(code);
    final Color grey = Theme.of(
      codeContext,
    ).colorScheme.surfaceContainerHighest;
    expect(
      codeDecoration().color!.toARGB32(),
      grey.toARGB32(),
      reason: '只有部分字符在选区里时容器保持原有灰底，不能整块铺色',
    );
    expect(
      (codeDecoration().border! as Border).top.color.a,
      0,
      reason: '部分字符选中不画整块描边',
    );

    final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: code, matching: find.byType(RichText)),
    );
    final List<TextSelection> selections = <TextSelection>[
      // ignore: invalid_use_of_visible_for_testing_member
      ...paragraph.selections,
    ];
    expect(
      selections.where((TextSelection s) => !s.isCollapsed),
      isNotEmpty,
      reason: '代码块本身要有非折叠的字符选区',
    );
    expect(
      find.byType(NotemarkSelectionBackdrop),
      findsWidgets,
      reason: '字符选区由统一的选区高亮层按字绘制',
    );
  });

  testWidgets('从正文拖过代码块时整块铺色并描边', (WidgetTester tester) async {
    final String? Function() clipboard = _mockClipboard();
    await tester.pumpWidget(
      _preview('上文段落\n\n```\nvoid main() {}\n```\n\n下文段落'),
    );
    await tester.pumpAndSettle();

    final Finder code = find.text(_codeText);
    final Rect top = tester.getRect(find.textContaining('上文段落'));
    final Rect bottom = tester.getRect(find.textContaining('下文段落'));
    await _dragSelect(
      tester,
      from: Offset(top.left + 2, top.center.dy),
      to: Offset(bottom.left + 4, bottom.center.dy),
    );
    await _copySelection(tester);

    final BuildContext codeContext = tester.element(code);
    final Container container = tester.widget<Container>(_blockSurfaceOf(code));
    final BoxDecoration decoration = container.decoration! as BoxDecoration;
    expect(
      decoration.color!.toARGB32(),
      AppSelectionStyle.blockSurfaceFill(codeContext).toARGB32(),
      reason: '整块落在选区里时容器铺整块选区底色',
    );
    expect(
      (decoration.border! as Border).top.color.a,
      greaterThan(0),
      reason: '整块选中仍画描边',
    );
    expect(
      clipboard(),
      contains(_codeText),
      reason: '跨过代码块的选区复制应包含整块代码：${clipboard()}',
    );
  });

  testWidgets('公式块与代码块同一套选区反馈：部分字符不铺整块底色', (WidgetTester tester) async {
    const String formula = 'x + y = z';
    final String? Function() clipboard = _mockClipboard();
    await tester.pumpWidget(_preview('上文\n\n\$\$\n$formula\n\$\$\n\n下文'));
    await tester.pumpAndSettle();

    final Finder block = find.text(formula);
    final Rect rect = tester.getRect(block);
    await _dragSelect(
      tester,
      from: Offset(rect.left + 2, rect.center.dy),
      to: Offset(rect.left + 34, rect.center.dy),
    );
    await _copySelection(tester);

    final BuildContext blockContext = tester.element(block);
    final BoxDecoration partial =
        tester.widget<Container>(_blockSurfaceOf(block)).decoration!
            as BoxDecoration;
    expect(
      partial.color!.toARGB32(),
      Theme.of(blockContext).colorScheme.surfaceContainerHighest.toARGB32(),
      reason: '公式块部分字符选中时同样保持灰底',
    );
    expect(
      clipboard(),
      isNotNull,
      reason: '公式块内的字符选区同样可复制',
    );
    expect(
      formula.startsWith(clipboard()!),
      isTrue,
      reason: '公式块内起拖按字符复制：${clipboard()}',
    );

    final Rect top = tester.getRect(find.textContaining('上文'));
    final Rect bottom = tester.getRect(find.textContaining('下文'));
    await _dragSelect(
      tester,
      from: Offset(top.left + 2, top.center.dy),
      to: Offset(bottom.left + 4, bottom.center.dy),
    );
    final BoxDecoration whole =
        tester.widget<Container>(_blockSurfaceOf(block)).decoration!
            as BoxDecoration;
    expect(
      whole.color!.toARGB32(),
      AppSelectionStyle.blockSurfaceFill(blockContext).toARGB32(),
      reason: '整块被覆盖时公式块与代码块一样铺整块底色',
    );
    expect(
      (whole.border! as Border).top.color.a,
      greaterThan(0),
      reason: '整块被覆盖时公式块同样画描边',
    );
  });
}

/// 代码块测试用的块内代码：既便于 [find.text] 精确定位，也便于核对复制结果。
const String _codeText = 'void main() {}';

/// 只读 Markdown 视图的最小宿主：与对话正文一样由外层滚动区包住。
Widget _preview(String markdown) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(
    body: SingleChildScrollView(child: NotemarkMarkdownView(markdown: markdown)),
  ),
);

/// 拦截平台剪贴板，返回读取「最近一次 Ctrl+C 写入内容」的函数。
String? Function() _mockClipboard() {
  String? clipboard;
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (
    MethodCall call,
  ) async {
    if (call.method == 'Clipboard.setData') {
      clipboard = (call.arguments as Map<Object?, Object?>)['text'] as String?;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return () => clipboard;
}

/// 鼠标拖选：逐帧移动，选区容器按每次移动重算端点。
Future<void> _dragSelect(
  WidgetTester tester, {
  required Offset from,
  required Offset to,
}) async {
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  for (int i = 1; i <= 12; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
    await tester.pump();
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

/// 按 Ctrl+C 复制当前选区。
Future<void> _copySelection(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

/// 定位某个块外层的容器块表面（代码块/表格），靠 [NotemarkMarkdownView]
/// 给容器块加的 key 区分，不按 widget 类型遍历。
Finder _blockSurfaceOf(Finder content) => find
    .ancestor(
      of: content,
      matching: find.byWidgetPredicate(
        (Widget widget) =>
            widget is Container &&
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'markdown-block-surface-',
            ),
      ),
    )
    .first;
