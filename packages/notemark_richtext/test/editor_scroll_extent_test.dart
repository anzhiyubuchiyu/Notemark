import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 富文本编辑器表格与滚动条的回归测试。
///
/// 1. 单元格行高按可编辑单元格的实际排版撑开，文字不被上下裁切（宽度卡线处
///    TextField 会比 TextPainter 多折一行，行高必须把这行算进去）；
/// 2. 惰性块列表的内容总高按实测值稳定，滚动条拇指长度不随滚动位置反复变化。
void main() {
  List<String> header() =>
      <String>['能力', 'Claude Code API 调用', '引擎支不支持', '我们的视图'];
  List<List<String>> rows() => <List<String>>[
    <String>['鼠标上报（?1000/?1006）', '用', '支持', '完全没接——拖动全被本地选区吃掉，TUI 里点击和滚轮全废'],
    <String>['同步刷新（?2026）', '用', '不支持（静默忽略）', '没处理，TUI 重绘会闪'],
    <String>['本地 CMD 的 GBK 代码页', '—', '—', '我们一律按 UTF-8 解，非 UTF-8 输出会变乱码（待实测）'],
  ];

  TableModel sampleTable() => TableModel(
    rows: <List<TableCell>>[
      <TableCell>[
        for (final String h in header())
          TableCell(inlines: <InlineNode>[InlineNode(text: h)]),
      ],
      for (final List<String> row in rows())
        <TableCell>[
          for (final String c in row)
            TableCell(inlines: <InlineNode>[InlineNode(text: c)]),
        ],
    ],
    headerRows: 1,
  );

  Widget page(NotemarkRichTextController controller, {double width = 640}) =>
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 700,
              child: NotemarkRichTextEditor(
                controller: controller,
                readOnly: false,
                showToolbar: false,
              ),
            ),
          ),
        ),
      );

  testWidgets('单元格行高按实际排版撑开，文字不被上下裁切', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 'tb', table: sampleTable()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(page(controller));
    await tester.pumpAndSettle();

    int checked = 0;
    for (int r = 0; r <= rows().length; r++) {
      for (int c = 0; c < 4; c++) {
        final Finder cellFinder = find.byKey(
          ValueKey<String>('table-cell-tb-$r-$c'),
        );
        final Finder fieldFinder = find.byKey(
          ValueKey<String>('table-cell-field-$r-$c-tb'),
        );
        if (cellFinder.evaluate().isEmpty || fieldFinder.evaluate().isEmpty) {
          continue;
        }
        checked++;
        final Rect cellRect = tester.getRect(cellFinder);
        final RenderBox editable = tester.renderObject<RenderBox>(
          find.descendant(
            of: fieldFinder,
            matching: find.byType(EditableText),
          ),
        );
        // 单元格上下内边距各 8，输入框高度必须落在这之内，否则文字被裁。
        expect(
          editable.size.height,
          lessThanOrEqualTo(cellRect.height - 16 + 0.5),
          reason: 'r$r c$c 输入框高度超过单元格内容区，文字会被上下裁切',
        );
      }
    }
    expect(checked, greaterThan(0));

    // 表头 “Claude Code API 调用” 在窄列会折成多行，行高必须随之撑开。
    final Rect headerCell = tester.getRect(
      find.byKey(const ValueKey<String>('table-cell-tb-0-1')),
    );
    expect(
      headerCell.height,
      greaterThan(40),
      reason: '表头折行后行高应明显高于单行',
    );
  });

  testWidgets('惰性块列表的总高稳定，滚动时拇指长度不跳变', (WidgetTester tester) async {
    final List<BlockNode> blocks = <BlockNode>[
      for (int i = 0; i < 60; i++)
        TextBlockNode(
          id: 'b$i',
          inlines: <InlineNode>[
            InlineNode(
              text: i % 3 == 0
                  ? ('这是一段比较长的正文内容，用来制造不同的块高度。' * 3)
                  : (i % 3 == 1 ? '短行 $i' : '中等长度的一行文字内容 $i'),
            ),
          ],
        ),
    ];
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(blocks),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(page(controller, width: 700));
    await tester.pumpAndSettle();

    final ScrollController scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final double initial = scroll.position.maxScrollExtent;
    expect(initial, greaterThan(0));

    // 逐步向下、向上滚动，总高必须保持恒定：变化会让滚动条拇指长度在滚动中
    // 反复伸缩（用户看到的「乱跳、闪烁」）。
    for (final double offset in <double>[
      0,
      initial * 0.2,
      initial * 0.5,
      initial * 0.8,
      initial * 0.35,
      0,
    ]) {
      scroll.jumpTo(offset.clamp(0, scroll.position.maxScrollExtent));
      await tester.pumpAndSettle();
      expect(
        scroll.position.maxScrollExtent,
        closeTo(initial, 0.5),
        reason: '滚动到 $offset 时总高不应变化',
      );
    }
  });

  testWidgets('含超高块时滚到底停在最后一行，尾部不留大片空白', (WidgetTester tester) async {
    // 顶部一个超高块（模拟整页图片/大表格）会把冻结基线的均值抬高，若继续用估算
    // 总高就会把滚动范围撑到内容之外。滚到底后必须收回到真实内容底部。
    final List<BlockNode> blocks = <BlockNode>[
      TextBlockNode(
        id: 'tall',
        inlines: <InlineNode>[
          InlineNode(
            text: '这是一段很长的正文内容，用来模拟一张整页图片那样的超高块。' * 200,
          ),
        ],
      ),
      for (int i = 0; i < 24; i++)
        TextBlockNode(
          id: 'a$i',
          inlines: <InlineNode>[InlineNode(text: '短行 $i')],
        ),
      for (int i = 0; i < 30; i++)
        TextBlockNode(
          id: 'b$i',
          inlines: <InlineNode>[InlineNode(text: '短行 $i')],
        ),
    ];
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(blocks),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(page(controller));
    await tester.pumpAndSettle();

    final ScrollController scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    for (int i = 0; i < 5; i++) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }

    final BlockNode last = controller.document.blocks.items.last;
    final Rect lastRect = tester.getRect(
      find.byKey(ValueKey<String>('rich-editor-item-${last.id}')),
    );
    final double viewportBottom = tester
        .getRect(find.byType(CustomScrollView))
        .bottom;
    expect(
      viewportBottom - lastRect.bottom,
      lessThan(80),
      reason: '最后一行下方不应留出超过末尾空行的空白滚动区',
    );
  });
}
