import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 粘贴的统一断言素材：一次粘贴插入的两个字符，便于核对落点。
const String _pasted = '粘贴';

TextBlockNode _text(
  String id,
  String text, {
  BlockType type = BlockType.paragraph,
}) => TextBlockNode(
  id: id,
  type: type,
  inlines: <InlineNode>[InlineNode(text: text)],
);

TableModel _table() => TableModel(
  rows: <List<TableCell>>[
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'abcdef')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'ghijkl')]),
    ],
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'mnopqr')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'stuvwx')]),
    ],
  ],
  headerRows: 1,
);

NotemarkRichTextController _controller(List<BlockNode> blocks) {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(blocks),
  );
  addTearDown(controller.dispose);
  return controller;
}

Widget _page(
  NotemarkRichTextController controller, {
  bool readOnly = false,
  Future<RichClipboardData?> Function()? onReadRichClipboard,
}) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 720,
        height: 520,
        child: NotemarkRichTextEditor(
          controller: controller,
          readOnly: readOnly,
          showToolbar: false,
          onReadRichClipboard: onReadRichClipboard,
        ),
      ),
    ),
  ),
);

/// 模拟系统剪贴板：纯文本读取与 hasStrings 探测都按 [text] 作答。
void _mockClipboard(String? text) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        switch (call.method) {
          case 'Clipboard.getData':
            return text == null ? null : <String, dynamic>{'text': text};
          case 'Clipboard.hasStrings':
            return <String, dynamic>{'value': text != null};
          case 'Clipboard.setData':
            return null;
        }
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

Finder _fieldWithText(String text) => find.byWidgetPredicate(
  (Widget widget) => widget is TextField && widget.controller?.text == text,
);

Finder _cellField(int row, int column) =>
    find.byKey(ValueKey<String>('table-cell-field-$row-$column-tb'));

TextEditingController _localController(WidgetTester tester, Finder field) =>
    tester.widget<TextField>(field).controller!;

/// 聚焦某个输入框并把它的本地光标放到 [offset]。
Future<void> _focusLocal(WidgetTester tester, Finder field, int offset) async {
  final TextField widget = tester.widget<TextField>(field);
  widget.focusNode!.requestFocus();
  await tester.pump();
  widget.controller!.selection = TextSelection.collapsed(offset: offset);
  await tester.pump();
}

Future<void> _ctrlV(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

/// 指针右键 → 编辑器统一菜单 → 「粘贴」。
Future<void> _menuPaste(WidgetTester tester, Finder field) async {
  await tester.tapAt(
    tester.getCenter(field),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pumpAndSettle();
  expect(find.text('粘贴'), findsOneWidget, reason: '右键菜单应给出粘贴项');
  await tester.tap(find.text('粘贴'));
  await tester.pumpAndSettle();
}

/// 文本框自己的菜单（键盘唤出）→ 「粘贴」。
///
/// 这条路由输入框的 contextMenuBuilder 提供，项名取框架本地化文案。
/// 菜单要等输入框自己建好选区悬浮层才能展开，因此先落一次点击把焦点与
/// 光标交给它，再把本地光标放到 [caret]。
Future<void> _frameworkMenuPaste(
  WidgetTester tester,
  Finder field, {
  required int caret,
}) async {
  await tester.tap(field);
  await tester.pumpAndSettle();
  tester.widget<TextField>(field).controller!.selection =
      TextSelection.collapsed(offset: caret);
  await tester.pump();
  final EditableTextState state = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  expect(state.showToolbar(), isTrue, reason: '文本框菜单应能展开');
  await tester.pumpAndSettle();
  final String label = MaterialLocalizations.of(
    tester.element(field),
  ).pasteButtonLabel;
  final Finder button = find.text(label);
  expect(button, findsOneWidget, reason: '文本框菜单应给出粘贴项');
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  group('文本块（段落、标题、列表、待办、引用、提示框、折叠）', () {
    for (final BlockType type in <BlockType>[
      BlockType.paragraph,
      BlockType.heading1,
      BlockType.heading2,
      BlockType.heading3,
      BlockType.bulletedList,
      BlockType.numberedList,
      BlockType.todoList,
      BlockType.quote,
      BlockType.callout,
      BlockType.toggle,
    ]) {
      testWidgets('${type.name}：Ctrl+V 落在本地光标处', (WidgetTester tester) async {
        _mockClipboard(_pasted);
        final NotemarkRichTextController controller = _controller(<BlockNode>[
          _text('t', '正文', type: type),
          _text('tail', '尾行'),
        ]);
        await tester.pumpWidget(_page(controller));
        await tester.pumpAndSettle();

        final Finder field = _fieldWithText('正文');
        await _focusLocal(tester, field, 1);
        await _ctrlV(tester);

        expect(_localController(tester, _fieldWithText('正粘贴文')).text, '正粘贴文');
        expect(controller.document.blockAt(0).plainText, '正粘贴文');
        expect(controller.selection.caret.blockIndex, 0, reason: '粘贴后文档光标留在本块');
        expect(controller.selection.caret.offset, 3, reason: '光标落在插入文本之后');
      });
    }

    testWidgets('段落：右键菜单粘贴落在本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        _text('t', '正文'),
        _text('tail', '尾行'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('正文');
      await _focusLocal(tester, field, 1);
      await _menuPaste(tester, field);

      expect(controller.document.blockAt(0).plainText, '正粘贴文');
      expect(_localController(tester, _fieldWithText('正粘贴文')).text, '正粘贴文');
    });
  });

  group('代码块与公式块', () {
    for (final ({BlockType type, String source}) block
        in <({BlockType type, String source})>[
          (type: BlockType.codeBlock, source: 'code'),
          (type: BlockType.formula, source: 'x+y'),
        ]) {
      testWidgets('${block.type.name}：Ctrl+V 落在本地光标处', (
        WidgetTester tester,
      ) async {
        _mockClipboard(_pasted);
        final NotemarkRichTextController controller = _controller(<BlockNode>[
          CodeBlockNode(id: 'cb', type: block.type, code: block.source),
          _text('tail', '尾行'),
        ]);
        await tester.pumpWidget(_page(controller));
        await tester.pumpAndSettle();

        if (block.type == BlockType.formula) {
          // 公式块的源码输入框只在激活编辑之后才挂载。
          await tester.tap(find.text('编辑源码'));
          await tester.pumpAndSettle();
        }

        final Finder field = _fieldWithText(block.source);
        await _focusLocal(tester, field, 2);
        await _ctrlV(tester);

        final String wanted = block.source == 'code' ? 'co粘贴de' : 'x+粘贴y';
        expect(
          controller.document.blocks.items.first.plainText,
          wanted,
          reason: '代码/公式块内的粘贴必须留在本块',
        );
        final TextEditingController local = _localController(
          tester,
          _fieldWithText(wanted),
        );
        expect(local.text, wanted);
        expect(
          local.selection,
          const TextSelection.collapsed(offset: 4),
          reason: '本地光标落在插入文本之后',
        );
        expect(controller.document.blocks.length, 2, reason: '不额外长出块');
      });

      testWidgets('${block.type.name}：右键菜单粘贴落在本地光标处', (
        WidgetTester tester,
      ) async {
        _mockClipboard(_pasted);
        final NotemarkRichTextController controller = _controller(<BlockNode>[
          CodeBlockNode(id: 'cb', type: block.type, code: block.source),
          _text('tail', '尾行'),
        ]);
        await tester.pumpWidget(_page(controller));
        await tester.pumpAndSettle();

        if (block.type == BlockType.formula) {
          await tester.tap(find.text('编辑源码'));
          await tester.pumpAndSettle();
        }

        final Finder field = _fieldWithText(block.source);
        await _focusLocal(tester, field, 2);
        await _menuPaste(tester, field);

        final String wanted = block.source == 'code' ? 'co粘贴de' : 'x+粘贴y';
        expect(controller.document.blocks.items.first.plainText, wanted);
        expect(_localController(tester, _fieldWithText(wanted)).text, wanted);
      });
    }
  });

  group('表格单元格', () {
    testWidgets('Ctrl+V 落在单元格本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        TableBlockNode(id: 'tb', table: _table()),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _cellField(0, 0);
      await _focusLocal(tester, field, 3);
      await _ctrlV(tester);

      final TableBlockNode table = controller.document.blocks.items
          .whereType<TableBlockNode>()
          .single;
      expect(table.table.cellAt(0, 0).text, 'abc粘贴def');
      expect(table.table.cellAt(1, 1).text, 'stuvwx', reason: '只改光标所在的那一格');
      final TextEditingController local = _localController(
        tester,
        _fieldWithText('abc粘贴def'),
      );
      expect(
        local.selection,
        const TextSelection.collapsed(offset: 5),
        reason: '单元格光标落在插入文本之后',
      );
      expect(controller.document.blocks.length, 1, reason: '粘贴不额外长出段落块');
    });

    testWidgets('右键菜单粘贴落在单元格本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        TableBlockNode(id: 'tb', table: _table()),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _cellField(0, 0);
      await _focusLocal(tester, field, 3);
      await _menuPaste(tester, field);

      final TableBlockNode table = controller.document.blocks.items
          .whereType<TableBlockNode>()
          .single;
      expect(table.table.cellAt(0, 0).text, 'abc粘贴def');
    });
  });

  group('跨块选区', () {
    testWidgets('Ctrl+V 整段替换跨块选区', (WidgetTester tester) async {
      _mockClipboard('ZZZ');
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        _text('p0', 'alpha'),
        _text('p1', 'beta'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('beta');
      await _focusLocal(tester, field, 4);
      controller.setSelection(
        const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(1, 2)),
      );
      await tester.pumpAndSettle();
      await _ctrlV(tester);

      expect(controller.document.blocks.length, 1);
      expect(controller.document.blockAt(0).plainText, 'alZZZta');
    });

    testWidgets('右键菜单粘贴同样整段替换跨块选区', (WidgetTester tester) async {
      _mockClipboard('ZZZ');
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        _text('p0', 'alpha'),
        _text('p1', 'beta'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('beta');
      await _focusLocal(tester, field, 4);
      controller.setSelection(
        const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(1, 2)),
      );
      await tester.pumpAndSettle();
      await _menuPaste(tester, field);

      expect(controller.document.blocks.length, 1);
      expect(controller.document.blockAt(0).plainText, 'alZZZta');
    });
  });

  group('只读', () {
    testWidgets('只读态 Ctrl+V 与右键粘贴都不写入', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        CodeBlockNode(id: 'cb', code: 'code'),
        TableBlockNode(id: 'tb', table: _table()),
      ]);
      await tester.pumpWidget(_page(controller, readOnly: true));
      await tester.pumpAndSettle();

      final Finder code = _fieldWithText('code');
      await _focusLocal(tester, code, 2);
      await _ctrlV(tester);
      expect(controller.document.blocks.items.first.plainText, 'code');

      await tester.tapAt(
        tester.getCenter(_cellField(0, 0)),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('粘贴'), findsNothing, reason: '只读菜单不提供粘贴');
      expect(
        controller.document.blocks.items
            .whereType<TableBlockNode>()
            .single
            .table
            .cellAt(0, 0)
            .text,
        'abcdef',
      );
    });
  });

  group('富剪贴板分流', () {
    testWidgets('代码块内的 HTML 粘贴按纯文本落在本地光标处', (WidgetTester tester) async {
      _mockClipboard(null);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        CodeBlockNode(id: 'cb', code: 'code'),
        _text('tail', '尾行'),
      ]);
      await tester.pumpWidget(
        _page(
          controller,
          onReadRichClipboard: () async =>
              const RichClipboardData(html: '<p>富文本</p>', text: '富文本'),
        ),
      );
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('code');
      await _focusLocal(tester, field, 4);
      await _ctrlV(tester);

      expect(controller.document.blocks.items.first.plainText, 'code富文本');
      expect(controller.document.blocks.length, 2, reason: 'HTML 不在代码块里长出块结构');
    });

    testWidgets('表格单元格内的 HTML 粘贴按纯文本落在本地光标处', (WidgetTester tester) async {
      _mockClipboard(null);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        TableBlockNode(id: 'tb', table: _table()),
      ]);
      await tester.pumpWidget(
        _page(
          controller,
          onReadRichClipboard: () async =>
              const RichClipboardData(html: '<p>富文本</p>', text: '富文本'),
        ),
      );
      await tester.pumpAndSettle();

      final Finder field = _cellField(0, 0);
      await _focusLocal(tester, field, 6);
      await _ctrlV(tester);

      final TableBlockNode table = controller.document.blocks.items
          .whereType<TableBlockNode>()
          .single;
      expect(table.table.cellAt(0, 0).text, 'abcdef富文本');
    });

    testWidgets('代码块内粘贴文件仍按块插入，不进代码正文', (WidgetTester tester) async {
      _mockClipboard(null);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        CodeBlockNode(id: 'cb', code: 'code'),
        _text('tail', '尾行'),
      ]);
      await tester.pumpWidget(
        _page(
          controller,
          onReadRichClipboard: () async =>
              const RichClipboardData(filePaths: <String>['C:/raw/报告.pdf']),
        ),
      );
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('code');
      await _focusLocal(tester, field, 4);
      await _ctrlV(tester);

      expect(controller.document.blocks.items.first.plainText, 'code');
      final FileBlockNode file = controller.document.blocks.items
          .whereType<FileBlockNode>()
          .single;
      expect(file.name, '报告.pdf');
    });
  });

  group('文本框菜单（contextMenuBuilder）粘贴', () {
    testWidgets('段落：菜单粘贴落在本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        _text('t', '正文'),
        _text('tail', '尾行'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('正文');
      await _frameworkMenuPaste(tester, field, caret: 1);

      expect(controller.document.blockAt(0).plainText, '正粘贴文');
      expect(_localController(tester, _fieldWithText('正粘贴文')).text, '正粘贴文');
    });

    testWidgets('代码块：菜单粘贴落在本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        CodeBlockNode(id: 'cb', code: 'code'),
        _text('tail', '尾行'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('code');
      await _frameworkMenuPaste(tester, field, caret: 2);

      expect(controller.document.blocks.items.first.plainText, 'co粘贴de');
      expect(_localController(tester, _fieldWithText('co粘贴de')).text, 'co粘贴de');
    });

    testWidgets('公式块：菜单粘贴落在本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        CodeBlockNode(id: 'cb', type: BlockType.formula, code: 'x+y'),
        _text('tail', '尾行'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑源码'));
      await tester.pumpAndSettle();

      final Finder field = _fieldWithText('x+y');
      await _frameworkMenuPaste(tester, field, caret: 2);

      expect(controller.document.blocks.items.first.plainText, 'x+粘贴y');
    });

    testWidgets('表格单元格：菜单粘贴落在单元格本地光标处', (WidgetTester tester) async {
      _mockClipboard(_pasted);
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        TableBlockNode(id: 'tb', table: _table()),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      final Finder field = _cellField(0, 0);
      await _frameworkMenuPaste(tester, field, caret: 3);

      final TableBlockNode table = controller.document.blocks.items
          .whereType<TableBlockNode>()
          .single;
      expect(table.table.cellAt(0, 0).text, 'abc粘贴def');
      expect(
        _localController(tester, _fieldWithText('abc粘贴def')).selection,
        const TextSelection.collapsed(offset: 5),
      );
    });
  });

  testWidgets('跨段选区后进入单元格，粘贴只影响该格', (tester) async {
    _mockClipboard('新');
    final controller = _controller([
      _text('head', '头部'),
      _text('mid', '中间'),
      TableBlockNode(id: 'tb', table: _table()),
    ]);
    await tester.pumpWidget(_page(controller));
    await _focusLocal(tester, _fieldWithText('头部'), 0);
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(1, 2)),
    );
    await tester.pump();
    await tester.tap(_cellField(0, 0));
    await tester.pump();
    await _focusLocal(tester, _cellField(0, 0), 2);
    await _ctrlV(tester);
    expect(controller.document.blockAt(0).plainText, '头部');
    expect(controller.document.blockAt(1).plainText, '中间');
    expect(_localController(tester, _cellField(0, 0)).text, 'ab新cdef');
  });

  testWidgets('剪贴板返回前切到另一格，粘贴不跟着焦点移动', (tester) async {
    final pending = Completer<RichClipboardData?>();
    final controller = _controller([TableBlockNode(id: 'tb', table: _table())]);
    await tester.pumpWidget(
      _page(controller, onReadRichClipboard: () => pending.future),
    );
    await _focusLocal(tester, _cellField(0, 0), 2);
    await _ctrlV(tester);
    await _focusLocal(tester, _cellField(0, 1), 3);
    pending.complete(const RichClipboardData(text: '迟到的文本'));
    await tester.pumpAndSettle();
    expect(_localController(tester, _cellField(0, 1)).text, 'ghijkl');
    expect(controller.canUndo, isFalse);
  });

  testWidgets('查找框内撤销不会回退正文或激活正文格式', (tester) async {
    final controller = _controller([_text('t', '正文')]);
    await tester.pumpWidget(_page(controller));
    await _focusLocal(tester, _fieldWithText('正文'), 0);
    controller.insertText('更新');
    await tester.pump();
    Future<void> ctrl(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await ctrl(LogicalKeyboardKey.keyF);
    await tester.enterText(find.widgetWithText(TextField, '查找'), '查找词');
    await tester.pump();
    await ctrl(LogicalKeyboardKey.keyZ);
    await ctrl(LogicalKeyboardKey.keyB);
    expect(controller.document.plainText, '更新正文');
    expect(controller.pendingMarks, isEmpty);
    expect(controller.canUndo, isTrue);
  });

  group('查找栏', () {
    testWidgets('Ctrl+V 落在查找框，不改正文', (WidgetTester tester) async {
      _mockClipboard('查找词');
      final NotemarkRichTextController controller = _controller(<BlockNode>[
        _text('t', '正文内容'),
      ]);
      await tester.pumpWidget(_page(controller));
      await tester.pumpAndSettle();

      await _focusLocal(tester, _fieldWithText('正文内容'), 2);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      final Finder findField = find.byWidgetPredicate(
        (Widget widget) =>
            widget is TextField && widget.decoration?.hintText == '查找',
      );
      expect(findField, findsOneWidget, reason: 'Ctrl+F 应展开查找栏');
      await tester.tap(findField);
      await tester.pumpAndSettle();
      await _ctrlV(tester);

      final EditableTextState state = tester.state<EditableTextState>(
        find.descendant(of: findField, matching: find.byType(EditableText)),
      );
      expect(state.textEditingValue.text, '查找词', reason: '粘贴落在查找框自己的光标处');
      expect(controller.document.plainText, '正文内容', reason: '正文不能被查找框里的粘贴改动');
    });
  });
}
