import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 在正文第一行上点一次右键，打开编辑器的上下文菜单。
Future<void> _openContextMenu(WidgetTester tester) async {
  final Offset origin = tester.getTopLeft(find.byType(EditableText).first);
  await tester.tapAt(
    origin + const Offset(6, 6),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pumpAndSettle();
}

/// 打开右键菜单并展开「文字格式」子菜单。
Future<void> _openFormatMenu(WidgetTester tester) async {
  await _openContextMenu(tester);
  await tester.tap(find.text('文字格式'));
  await tester.pumpAndSettle();
}

/// 打开工具栏上的「插入」下拉。
Future<void> _openInsertMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('插入'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('编辑器渲染并接收输入', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkRichTextEditor(controller: controller, autofocus: true),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(NotemarkRichTextEditor), findsOneWidget);
    expect(find.byType(TextField), findsWidgets);

    await tester.enterText(find.byType(TextField).first, '你好，Notemark');
    await tester.pump();

    expect(controller.document.plainText, '你好，Notemark');
  });

  testWidgets('右键菜单的加粗作用于完整选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '文本')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    await _openFormatMenu(tester);
    await tester.tap(find.text('加粗'));
    await tester.pumpAndSettle();

    final TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.any((InlineNode n) => n.marks.contains(InlineMark.bold)),
      isTrue,
    );
  });

  testWidgets('右键菜单对 TextField 真实选区完整生效', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: 'abcdef')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final TextField field = tester.widget<TextField>(
      find.byType(TextField).first,
    );
    field.controller!.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 3,
    );
    await tester.pump();
    expect(controller.selection.start.offset, 0);
    expect(controller.selection.end.offset, 3);

    await _openFormatMenu(tester);
    await tester.tap(find.text('加粗'));
    await tester.pumpAndSettle();

    final TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    final String boldText = InlineNodes.plainText(
      block.inlines
          .where((InlineNode node) => node.marks.contains(InlineMark.bold))
          .toList(),
    );
    expect(boldText, 'abc');
  });

  testWidgets('块悬停不改变布局且不显示操作手柄', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'b2',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final Size before = tester.getSize(find.byType(TextField).first);
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(
      location: tester.getCenter(find.byType(TextField).first),
    );
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byType(TextField).first));
    await tester.pump();
    await gesture.removePointer();

    final Size after = tester.getSize(find.byType(TextField).first);
    expect(after, before);
    expect(find.byTooltip('删除块'), findsNothing);
  });

  testWidgets('Mermaid 代码块显示原生预览', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const CodeBlockNode(
          id: 'mm',
          type: BlockType.mermaid,
          code: 'pie title 比例\n  "A" : 1\n  "B" : 2',
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 800));
    expect(find.byType(MermaidDiagram), findsOneWidget);
  });

  testWidgets('合并后的表格按跨度渲染并保留文本', (WidgetTester tester) async {
    final TableModel merged = TableModel.empty(
      rowCount: 2,
      columnCount: 2,
    ).mergeCells(startRow: 0, startColumn: 0, endRow: 0, endColumn: 1).table!;
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 't1', table: merged),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    // 2×2 合并左上两个单元格后，只剩三个可编辑单元格。
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.text('合并'), findsOneWidget);
    expect(find.text('拆分'), findsOneWidget);
  });

  testWidgets('拖拽选择两个单元格后可合并，单击只定位输入光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 't1',
          table: TableModel.empty(rowCount: 2, columnCount: 2),
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final Finder fields = find.byType(TextField);
    expect(fields, findsNWidgets(4));
    // 单击两个单元格只移动输入光标，不产生合并范围：此时点「合并」不生效。
    await tester.tap(fields.at(0));
    await tester.pump();
    await tester.tap(fields.at(3));
    await tester.pump();
    await tester.tap(find.text('合并'));
    await tester.pump();
    TableBlockNode table =
        controller.document.blockById('t1')! as TableBlockNode;
    expect(table.table.cellAt(0, 0).colSpan, 1, reason: '点击不应选中合并范围');

    // 从左上格拖到右下格：按经过的矩形范围选中四个单元格，再合并。
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(fields.at(0)),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(8, 8));
    await drag.moveTo(tester.getCenter(fields.at(3)));
    await tester.pump();
    await drag.up();
    await tester.pump();
    await tester.tap(find.text('合并'));
    await tester.pump();

    table = controller.document.blockById('t1')! as TableBlockNode;
    expect(table.table.cellAt(0, 0).colSpan, 2);
    expect(table.table.cellAt(0, 0).rowSpan, 2);
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拆分'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(4));
  });

  testWidgets('重新装载文档时收起旧菜单，不向新文档派发操作', (tester) async {
    final controller = NotemarkRichTextController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await _openInsertMenu(tester);
    expect(find.text('图片…'), findsOneWidget);
    controller.loadDocument(const MarkdownCodec().decode('另一份正文'));
    await tester.pumpAndSettle();
    expect(find.text('图片…'), findsNothing);
    expect(controller.canUndo, isFalse);
  });

  testWidgets('媒体块渲染占位并支持打开文件', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const ImageBlockNode(id: 'img', source: '/local/path.png', alt: '本地图'),
        const FileBlockNode(
          id: 'file',
          name: '报告.pdf',
          path: '/tmp/报告.pdf',
          byteSize: 2048,
        ),
      ]),
    );
    addTearDown(controller.dispose);
    final List<String> opened = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkRichTextEditor(
            controller: controller,
            onOpenFile: opened.add,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('本地图'), findsOneWidget);
    expect(find.text('报告.pdf'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);

    await tester.tap(find.text('打开'));
    await tester.pump();
    expect(opened, <String>['/tmp/报告.pdf']);
  });

  testWidgets('富文本编辑图片使用解析后的图片来源', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const ImageBlockNode(id: 'img-resolved', source: 'images/pic.png'),
      ]),
    );
    addTearDown(controller.dispose);
    final List<String> resolverCalls = <String>[];
    const String resolvedSource = 'https://example.com/resolved.png';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkRichTextEditor(
            controller: controller,
            imageSourceResolver: (String source) {
              resolverCalls.add(source);
              return resolvedSource;
            },
          ),
        ),
      ),
    );

    expect(resolverCalls, <String>['images/pic.png']);
    final Image image = tester.widget<Image>(find.byType(Image).first);
    final ResizeImage resized = image.image as ResizeImage;
    expect(resized.imageProvider, isA<NetworkImage>());
    expect((resized.imageProvider as NetworkImage).url, resolvedSource);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨块拖选选中中间块', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'a',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'b',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
        TextBlockNode(
          id: 'c',
          inlines: const <InlineNode>[InlineNode(text: '第三段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final Finder fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    final Offset start = tester.getTopLeft(fields.at(0)) + const Offset(8, 4);
    final Offset end = tester.getTopLeft(fields.at(2)) + const Offset(20, 4);

    final TestGesture gesture = await tester.startGesture(start);
    await tester.pump();
    await gesture.moveTo(end, timeStamp: const Duration(milliseconds: 30));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    final DocumentSelection selection = controller.selection;
    expect(selection.anchor.blockIndex, 0);
    expect(selection.extent.blockIndex, 2);
  });

  testWidgets('输入法组合期间不重置输入框且只写入一次文本', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'yaya',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump();

    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    expect(editable.controller.text, 'yaya');
    expect(
      editable.controller.value.composing,
      const TextRange(start: 0, end: 4),
    );
    expect(controller.document.blockAt(0).plainText, 'yaya');

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '呀呀',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();

    expect(controller.document.blockAt(0).plainText, '呀呀');
    expect(editable.controller.text, '呀呀');
    expect(editable.controller.value.composing.isCollapsed, isTrue);
  });

  testWidgets('内联转换后光标保留在文本末尾', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '**粗体**');
    await tester.pumpAndSettle();

    final TextField field = tester.widget<TextField>(
      find.byType(TextField).first,
    );
    expect(field.controller!.text, '粗体');
    expect(field.controller!.selection.isCollapsed, isTrue);
    expect(field.controller!.selection.baseOffset, 2);
  });

  testWidgets('工具栏插入本地图片', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              onPickImage: () async => const MediaSelection(
                source: '/tmp/cover.png',
                name: 'cover.png',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openInsertMenu(tester);
    await tester.tap(find.text('图片…'));
    await tester.pumpAndSettle();
    final ImageBlockNode image = controller.document.blocks.items
        .whereType<ImageBlockNode>()
        .single;
    expect(image.source, '/tmp/cover.png');
    expect(image.alt, 'cover.png');
  });

  testWidgets('取消图片选择时不再弹出地址表单', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              onPickImage: () async => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openInsertMenu(tester);
    await tester.tap(find.text('图片…'));
    await tester.pumpAndSettle();
    expect(
      controller.document.blocks.items.whereType<ImageBlockNode>(),
      isEmpty,
    );
    expect(find.text('图片地址（URL）'), findsNothing);
    expect(find.text('未选择图片。'), findsOneWidget);
  });

  testWidgets('粘贴本地文件先经宿主落盘再按类型插入', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);
    final List<List<String>> imported = <List<String>>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              autofocus: true,
              onReadRichClipboard: () async => const RichClipboardData(
                filePaths: <String>['C:/raw/图.png', 'C:/raw/报告.pdf'],
              ),
              onImportMediaPaths: (List<String> paths) async {
                imported.add(paths);
                return const <MediaSelection>[
                  MediaSelection(
                    source: 'C:/space/attachments/图.png',
                    name: '图.png',
                    mimeType: 'image/png',
                  ),
                  MediaSelection(
                    source: 'C:/space/attachments/报告.pdf',
                    name: '报告.pdf',
                    mimeType: 'application/pdf',
                  ),
                ];
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(imported.single, <String>['C:/raw/图.png', 'C:/raw/报告.pdf']);
    final ImageBlockNode image = controller.document.blocks.items
        .whereType<ImageBlockNode>()
        .single;
    expect(image.source, 'C:/space/attachments/图.png');
    expect(image.alt, '图.png');
    final FileBlockNode file = controller.document.blocks.items
        .whereType<FileBlockNode>()
        .single;
    expect(file.path, 'C:/space/attachments/报告.pdf');
    expect(file.name, '报告.pdf');
  });

  testWidgets('粘贴外部富剪贴板的 HTML 表格落成表格块', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              autofocus: true,
              onReadRichClipboard: () async => const RichClipboardData(
                html:
                    '<table><thead><tr><th>文件</th><th>行数</th></tr></thead>'
                    '<tbody><tr><td>a.parquet</td><td>200,000</td></tr></tbody></table>',
                text: '文件\t行数\na.parquet\t200,000',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final TableBlockNode table = controller.document.blocks.items
        .whereType<TableBlockNode>()
        .single;
    expect(table.table.columnCount, 2);
    expect(table.table.cellAt(0, 0).text, '文件');
    expect(table.table.cellAt(1, 1).text, '200,000');
  });
  testWidgets('同一控制器重新载入后不接受上一份文档的图片', (tester) async {
    final controller = NotemarkRichTextController();
    addTearDown(controller.dispose);
    final picked = Completer<MediaSelection?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkRichTextEditor(
            controller: controller,
            onPickImage: () => picked.future,
          ),
        ),
      ),
    );
    await _openInsertMenu(tester);
    await tester.tap(find.text('图片…'));
    await tester.pump();
    controller.loadDocument(const MarkdownCodec().decode('新文档'));
    picked.complete(const MediaSelection(source: '/attachments/late.png'));
    await tester.pumpAndSettle();
    expect(
      controller.document.blocks.items.whereType<ImageBlockNode>(),
      isEmpty,
    );
    expect(controller.canUndo, isFalse);
  });

  for (final swap in [true, false]) {
    testWidgets('${swap ? '更换控制器' : '重新载入'}时不沿用同名块的组字或跨段选区', (tester) async {
      RichTextDocument document(String text) => RichTextDocument.of([
        TextBlockNode(
          id: 'a',
          inlines: [InlineNode(text: text)],
        ),
        TextBlockNode(
          id: 'b',
          inlines: const [InlineNode(text: '第二段')],
        ),
      ]);
      final first = NotemarkRichTextController(document: document('原正文'));
      final second = NotemarkRichTextController(document: document('新正文'));
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      Widget editor(NotemarkRichTextController target) => MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: target)),
      );
      await tester.pumpWidget(editor(first));
      final field = find.byType(EditableText).first;
      await tester.tap(field);
      await tester.pump();
      final local = tester.widget<EditableText>(field).controller;
      local.value = local.value.copyWith(
        composing: const TextRange(start: 0, end: 2),
      );
      first.setSelection(
        const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(1, 2)),
      );
      await tester.pump();
      if (swap) {
        await tester.pumpWidget(editor(second));
      } else {
        first.loadDocument(second.document);
        await tester.pump();
      }
      final updated = tester.widget<EditableText>(field).controller;
      expect(updated.text, '新正文');
      expect(updated.value.composing.isCollapsed, isTrue);
      await tester.enterText(field, '改动');
      await tester.pump();
      expect(
        (swap ? second : first).document.blocks.items.map((b) => b.plainText),
        ['改动', '第二段'],
      );
    });
  }

  for (final readOnly in [false, true]) {
    testWidgets('图片选择等待期间${readOnly ? '进入只读' : '切换文档'}不会插入旧结果', (tester) async {
      final first = NotemarkRichTextController(
        document: RichTextDocument.of([TextBlockNode(id: 'first')]),
      );
      final second = NotemarkRichTextController(
        document: RichTextDocument.of([TextBlockNode(id: 'second')]),
      );
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final picked = Completer<MediaSelection?>();
      Widget editor(
        NotemarkRichTextController controller, {
        bool locked = false,
      }) => MaterialApp(
        home: Scaffold(
          body: NotemarkRichTextEditor(
            controller: controller,
            readOnly: locked,
            onPickImage: () => picked.future,
          ),
        ),
      );
      await tester.pumpWidget(editor(first));
      await _openInsertMenu(tester);
      await tester.tap(find.text('图片…'));
      await tester.pump();
      await tester.pumpWidget(
        editor(readOnly ? first : second, locked: readOnly),
      );
      picked.complete(
        const MediaSelection(source: '/attachments/late.png', name: 'late.png'),
      );
      await tester.pumpAndSettle();
      expect(first.document.blocks.items.whereType<ImageBlockNode>(), isEmpty);
      expect(second.document.blocks.items.whereType<ImageBlockNode>(), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('工具栏留不依赖选区的动作，需要选区的进右键', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 420,
            height: 600,
            child: NotemarkRichTextEditor(
              controller: controller,
              toolbarMenuBuilder: (_) => const <PopupMenuEntry<String>>[
                PopupMenuItem<String>(value: 'host', child: Text('宿主动作')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 工具栏留：块类型、列表、段落排版、链接、插入、Frontmatter、撤销、重做、查找、大纲。
    for (final String label in <String>[
      '块类型',
      '列表',
      '段落排版',
      '链接',
      '插入',
      'Frontmatter',
      '撤销',
      '重做',
      '查找与替换',
      '大纲',
    ]) {
      expect(
        find.byWidgetPredicate(
          (Widget widget) =>
              widget is Tooltip && (widget.message?.startsWith(label) ?? false),
        ),
        findsOneWidget,
        reason: '$label 留在工具栏',
      );
    }
    // 必须先选中文字才能发挥的动作全部离开工具栏。
    for (final String moved in <String>[
      '加粗',
      '斜体',
      '下划线',
      '删除线',
      '文字颜色',
      '上下标与行内代码',
      '清除格式',
      '添加批注',
    ]) {
      expect(
        find.byWidgetPredicate(
          (Widget widget) =>
              widget is Tooltip && (widget.message?.startsWith(moved) ?? false),
        ),
        findsNothing,
        reason: '$moved 已移入右键菜单',
      );
    }

    // 「更多操作」只承载宿主注入的页面级动作。
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('宿主动作'), findsOneWidget);
    for (final String label in <String>['插入', '大纲', '撤销', '添加批注']) {
      expect(find.text(label), findsNothing, reason: '$label 不进入更多操作菜单');
    }
  });

  testWidgets('右键菜单只收需要选区或原地动作，块级与插入留在工具栏', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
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

    await _openContextMenu(tester);
    for (final String label in <String>[
      '剪切',
      '复制',
      '粘贴',
      '全选',
      '文字格式',
      '添加批注…',
      '复制本段 Markdown',
      '删除本段',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '$label 在右键菜单里');
    }
    // 块级与插入类动作不需要选区，不进右键。
    for (final String label in <String>[
      '段落与块',
      '插入',
      '链接…',
      '无序列表',
      '表格',
      '左对齐',
    ]) {
      expect(find.text(label), findsNothing, reason: '$label 留在工具栏，不进右键');
    }

    // 带子菜单的条目右侧必须有展开箭头。
    expect(
      find.descendant(
        of: find
            .ancestor(of: find.text('文字格式'), matching: find.byType(Row))
            .first,
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is LucideIcon && widget.name == 'chevron-right',
        ),
      ),
      findsOneWidget,
      reason: '文字格式右侧应显示子菜单箭头',
    );

    // 点空白处关闭菜单，光标不动。
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text('文字格式'), findsNothing, reason: '点空白处菜单关闭');

    await _openFormatMenu(tester);
    for (final String label in <String>[
      '加粗',
      '斜体',
      '下划线',
      '删除线',
      '行内代码',
      '高亮',
      '下标',
      '上标',
      '文字颜色…',
      '背景颜色…',
      '清除格式',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '$label 在文字格式子菜单里');
    }

    // 工具栏的插入下拉承载块级与媒体动作。
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await _openInsertMenu(tester);
    for (final String label in <String>[
      '图片…',
      '文件…',
      '表格',
      '代码块',
      '公式…',
      'Mermaid 图',
      '分割线',
      '引用',
      '提示框',
      '折叠列表',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '$label 在工具栏插入下拉里');
    }
  });

  testWidgets('工具栏块级动作作用在光标所在行，右键不移动光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'a',
          inlines: const <InlineNode>[InlineNode(text: '第一行文本')],
        ),
        TextBlockNode(
          id: 'b',
          inlines: const <InlineNode>[InlineNode(text: '第二行文本')],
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
            child: NotemarkRichTextEditor(
              controller: controller,
              autofocus: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tapAt(
      tester.getTopLeft(find.text('第一行文本', findRichText: true)) +
          const Offset(10, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final DocumentSelection before = controller.selection;

    // 在第二行上右键：只定菜单位置。
    await tester.tapAt(
      tester.getTopLeft(find.text('第二行文本', findRichText: true)) +
          const Offset(30, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(controller.selection, before, reason: '右键不得移动光标');

    // 菜单打开期间用工具栏的块级动作：作用在光标所在的行，而不是右键落点。
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('插入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('引用'));
    await tester.pumpAndSettle();

    expect(
      controller.document.blockAt(0).type,
      BlockType.quote,
      reason: '块级动作作用在光标所在的行，而不是右键落点',
    );
    expect(
      controller.document.blockAt(1).type,
      BlockType.paragraph,
      reason: '被右键点到的行不受影响',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('工具栏高度为 32 逻辑像素且正文顶部留白 64', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final Finder editor = find.byType(NotemarkRichTextEditor);
    final Rect editorRect = tester.getRect(editor);
    final Rect toolbarRect = tester.getRect(
      find.byKey(const ValueKey<String>('rich-editor-toolbar')),
    );
    expect(toolbarRect.height, 32);
    expect(toolbarRect.top, editorRect.top);

    // 正文起点 = 工具栏 + 列表顶部留白；水平方向 = 列表留白 14 + 行首槽位 18 = 32。
    final Finder input = find.byType(EditableText).first;
    expect(tester.getTopLeft(input).dy - editorRect.top, greaterThan(64));
    expect(tester.getTopLeft(input).dx, 32);
  });

  testWidgets('滚动条贴在编辑区最右并保持可见', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final Finder scrollbar = find.byType(Scrollbar);
    expect(scrollbar, findsOneWidget);
    expect(tester.widget<Scrollbar>(scrollbar).thumbVisibility, isTrue);
    expect(
      tester.getRect(scrollbar).right,
      closeTo(tester.getRect(find.byType(NotemarkRichTextEditor)).right, 0.5),
    );
  });

  testWidgets('鼠标悬停块时只高亮，不显示行号', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();

    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    await gesture.moveTo(tester.getCenter(find.byType(TextField).first));
    await tester.pump();
    expect(find.byTooltip('第 1 块 · 正文'), findsNothing);
    expect(find.text('1'), findsNothing);

    await gesture.moveTo(const Offset(2, 2));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('底部状态栏显示当前行列位置', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '第一行')],
        ),
        TextBlockNode(
          id: 'b2',
          inlines: const <InlineNode>[InlineNode(text: '第二行')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.pump();
    expect(find.text('行 1 / 列 1'), findsOneWidget);
    controller.setCaret(1, 2);
    await tester.pump();
    expect(find.text('行 2 / 列 3'), findsOneWidget);
  });

  testWidgets('编辑器接管右键菜单，粘贴项走同一条富剪贴板管道', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              autofocus: true,
              onReadRichClipboard: () async => RichClipboardData(
                html: '<h2>粘贴进来的标题</h2><p>正文段落</p>',
                text: <String>[
                  '## 粘贴进来的标题',
                  '',
                  '正文段落',
                ].join(String.fromCharCode(10)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认菜单的「粘贴」调用 EditableText.pasteText，只把纯文本塞进当前输入框，
    // 剪贴板里的 HTML 与 Markdown 都不会解析。编辑器必须接管菜单，并且两侧
    // （文本框与表格单元格）都要接管。
    final List<TextField> fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields, isNotEmpty);
    for (final TextField field in fields) {
      expect(field.contextMenuBuilder, isNotNull, reason: '每个输入框的右键菜单都必须接管粘贴');
    }

    // 管道本身：HTML 打成标题 + 段落，而不是一行纯文本。
    controller.pasteHtml('<h2>粘贴进来的标题</h2><p>正文段落</p>');
    await tester.pumpAndSettle();
    expect(
      controller.document.blocks.items.any(
        (BlockNode block) => block.type == BlockType.heading2,
      ),
      isTrue,
      reason: 'HTML 标题应被识别成标题块',
    );
  });

  testWidgets('右键菜单「全选」一次选中整篇', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'x0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'x1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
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
    await tester.pumpAndSettle();

    await _openContextMenu(tester);
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();

    expect(controller.selection.start.blockIndex, 0);
    expect(controller.selection.start.offset, 0);
    expect(controller.selection.end.blockIndex, 1);
    expect(
      controller.selectedText().replaceAll(String.fromCharCode(10), ''),
      '第一段第二段',
    );
  });

  testWidgets('两次 Ctrl+A 复制的纯文本与「复制整篇」Markdown 一致', (WidgetTester tester) async {
    String? copiedText;
    String? copiedHtml;
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: const MarkdownCodec().decode(
        '# 标题一\n\n正文里有**加粗**与`代码`。\n\n| 列A | 列B |\n| --- | --- |\n| 1 | 2 |\n',
      ),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              onWriteRichClipboard: (String html, String text) async {
                copiedHtml = html;
                copiedText = text;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    tester
        .widgetList<TextField>(find.byType(TextField))
        .first
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    controller.setCaret(0, 0);
    await tester.pump();

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.keyA);
    await press(LogicalKeyboardKey.keyA);
    await press(LogicalKeyboardKey.keyC);

    // 纯文本槽是整篇 Markdown 源码，与宿主「复制整篇」一致。
    expect(copiedText, controller.toMarkdown());
    expect(copiedText, contains('# 标题一'));
    expect(copiedText, contains('| 列A |'));
    // HTML 槽仍是富文本，供支持 HTML 的软件识别格式。
    expect(copiedHtml, isNotNull);
    expect(copiedHtml, contains('<table'));
  });
}
