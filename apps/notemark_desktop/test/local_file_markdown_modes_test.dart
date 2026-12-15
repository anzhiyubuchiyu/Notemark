import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/app/app_text_scale.dart';
import 'package:notemark_desktop/features/files/local_file_editor.dart';
import 'package:notemark_desktop/features/files/local_file_providers.dart';
import 'package:notemark_desktop/features/files/markdown_rich_content_codec.dart';
import 'package:notemark_desktop/infrastructure/local_file_workspace.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

/// 本地文件编辑器的 Markdown 三态、纯文本单态与工具栏构成。
///
/// 全部走内存文件系统：不读磁盘、不等待真实 IO，因此不需要
/// [WidgetTester.runAsync]，草稿定时器交给测试时钟推进即可。
void main() {
  test('编辑器模式只有源码/预览/编辑三档，没有分屏', () {
    expect(LocalFileEditorMode.values.map((mode) => mode.name), [
      'source',
      'preview',
      'edit',
    ]);
  });

  test('默认边界解码与编码直接委托 MarkdownCodec', () {
    const codec = DirectMarkdownRichContentCodec();
    final document = codec.decodeMarkdown('# 标题\n\n- 第一项');
    expect(document.blocks.isEmpty, isFalse);
    expect(codec.encodeMarkdown(document), contains('标题'));
    // 往返再往返结果稳定：边界本身不改写 Markdown 语义。
    final again = codec.decodeMarkdown(codec.encodeMarkdown(document));
    expect(codec.encodeMarkdown(again), codec.encodeMarkdown(document));
  });

  testWidgets('Markdown 默认进预览：渲染 NotemarkMarkdownView，相对图片按文件目录解析', (
    WidgetTester tester,
  ) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(
      tester,
      '预览.md',
      '# 标题\n\n![图](images/pic.png)',
    );
    await harness.pumpEditor(tester);

    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    expect(find.byKey(ValueKey('source:$path')), findsNothing);
    expect(find.byType(NotemarkRichTextEditor), findsNothing);
    expect(find.text('分屏'), findsNothing);
    expect(find.byTooltip('行内公式 (Ctrl+Alt+M)'), findsNothing);
    expect(find.byKey(ValueKey('mode-edit:$path')), findsOneWidget);

    final view = tester.widget<NotemarkMarkdownView>(
      find.byType(NotemarkMarkdownView),
    );
    expect(view.markdown, '# 标题\n\n![图](images/pic.png)');
    expect(view.placeholder, '文件为空');
    expect(view.ownSelectionArea, isTrue);
    final resolver = view.imageSourceResolver;
    expect(resolver, isNotNull);
    expect(
      resolver!('images/pic.png'),
      p.normalize(p.join(p.dirname(path), 'images', 'pic.png')),
    );
    // 绝对路径、远端地址与内嵌数据保持原样。
    expect(resolver('C:/pics/a.png'), 'C:/pics/a.png');
    expect(resolver('https://example.com/a.png'), 'https://example.com/a.png');
    expect(resolver('HTTPS://example.com/a.png'), 'HTTPS://example.com/a.png');
    expect(resolver('data:image/png;base64,AA'), 'data:image/png;base64,AA');
    expect(resolver('DATA:image/png;base64,AA'), 'DATA:image/png;base64,AA');
    expect(resolver(''), '');
    expect(resolver('file:///tmp/bad.png?query=1'), '');
    expect(
      resolver('pics/%FF.png'),
      p.normalize(p.join(p.dirname(path), 'pics', '%FF.png')),
    );
    // 预览面没有编辑光标：状态条给字节数，不给行/列。
    expect(find.textContaining('字节'), findsOneWidget);
    expect(find.textContaining('行 '), findsNothing);
    expect(tester.takeException(), isNull);
    await harness.settleDraft(tester);
  });

  testWidgets('预览右上角的编辑按钮进入富文本编辑，内容回写缓冲区并可回到预览', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(
      tester,
      '编辑.md',
      '# 原正文\n\n![图](images/pic.png)',
    );
    await harness.pumpEditor(tester);

    await tester.tap(find.byKey(ValueKey('preview-edit:$path')));
    await harness.settle(tester);
    expect(find.byType(NotemarkRichTextEditor), findsOneWidget);
    expect(find.byType(NotemarkMarkdownView), findsNothing);
    final editor = tester.widget<NotemarkRichTextEditor>(
      find.byType(NotemarkRichTextEditor),
    );
    expect(editor.readOnly, isFalse);
    expect(editor.imageSourceResolver, isNotNull);
    expect(
      editor.imageSourceResolver!('images/pic.png'),
      p.normalize(p.join(p.dirname(path), 'images', 'pic.png')),
    );
    // 编辑态显示编辑器工具栏，页面自己那条模式条仍在上方。
    expect(editor.showToolbar, isTrue);
    expect(find.byKey(ValueKey('mode-edit:$path')), findsOneWidget);
    expect(editor.controller.document.plainText, contains('原正文'));
    // 状态条位置在编辑态取自富文本控制器的选区与文档。
    expect(find.textContaining('行 1，列 1'), findsOneWidget);

    expect(editor.controller.insertText('追加内容'), isTrue);
    await tester.pump();
    expect(harness.state.active!.text, contains('追加内容'));
    expect(harness.state.active!.dirty, isTrue);

    await tester.tap(find.byKey(ValueKey('mode-preview:$path')));
    await harness.settle(tester);
    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    expect(find.byType(NotemarkRichTextEditor), findsNothing);
    await harness.settleDraft(tester);
  });

  testWidgets('源码与编辑互切都以 buffer.text 为准，往返不丢改动', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(tester, '往返.md', '# 磁盘正文');
    await harness.pumpEditor(tester);

    await tester.tap(find.byKey(ValueKey('mode-source:$path')));
    await harness.settle(tester);
    await tester.enterText(
      find.byKey(ValueKey('source:$path')),
      '# 源码新增\n\n第二段',
    );
    await tester.pump();
    expect(harness.state.active!.text, '# 源码新增\n\n第二段');
    // 源码态仍报裸文本的行/列。
    expect(find.textContaining('行 '), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('mode-edit:$path')));
    await harness.settle(tester);
    final editor = tester.widget<NotemarkRichTextEditor>(
      find.byType(NotemarkRichTextEditor),
    );
    expect(editor.controller.document.plainText, contains('源码新增'));

    expect(editor.controller.insertText('编辑新增'), isTrue);
    await tester.pump();
    expect(harness.state.active!.text, contains('编辑新增'));
    expect(harness.state.active!.text, contains('源码新增'));

    await tester.tap(find.byKey(ValueKey('mode-source:$path')));
    await harness.settle(tester);
    final area = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey('source:$path')),
        matching: find.byType(TextField),
      ),
    );
    expect(area.controller!.text, contains('编辑新增'));
    expect(area.controller!.text, contains('源码新增'));
    await harness.settleDraft(tester);
  });

  testWidgets('预览期间旧富文本控制器不能改写文件，返回编辑可继续输入', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(tester, '隔离.md', '原文');
    harness.controller.setMode(path, LocalFileEditorMode.edit);
    await harness.pumpEditor(tester);
    final rich = tester
        .widget<NotemarkRichTextEditor>(find.byType(NotemarkRichTextEditor))
        .controller;
    harness.controller.setMode(path, LocalFileEditorMode.preview);
    await harness.settle(tester);
    expect(rich.insertText('过期内容'), isFalse);
    expect(harness.state.active!.text, '原文');
    harness.controller.setMode(path, LocalFileEditorMode.edit);
    await harness.settle(tester);
    expect(rich.document.plainText, '原文');
    expect(rich.insertText('新'), isTrue);
    await harness.settle(tester);
    expect(harness.state.active!.text, contains('新原文'));
    await harness.settleDraft(tester);
  });

  testWidgets('富文本持焦时重新载入磁盘正文，下一次输入不会覆盖外部变更', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(tester, '重新载入.md', '原正文');
    harness.controller.setMode(path, LocalFileEditorMode.edit);
    await harness.pumpEditor(tester);
    await tester.tap(find.byType(EditableText).first);
    await harness.settle(tester);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .focusNode
          .hasFocus,
      isTrue,
    );

    harness.workspace.put(path, '磁盘新正文');
    await harness.controller.reload(path, discardDraft: true);
    await harness.settle(tester);
    expect(harness.state.active!.dirty, isFalse);
    final rich = tester
        .widget<NotemarkRichTextEditor>(find.byType(NotemarkRichTextEditor))
        .controller;
    expect(rich.document.plainText, '磁盘新正文');
    rich.insertText('追加');
    await harness.settle(tester);
    expect(harness.state.active!.text, contains('磁盘新正文'));
    await harness.settleDraft(tester);
  });

  testWidgets('同帧内编辑再撤销，缓冲区与富文本仍保持一致', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(tester, '连续编辑.md', '第一段');
    harness.controller.setMode(path, LocalFileEditorMode.edit);
    await harness.pumpEditor(tester);
    final rich = tester
        .widget<NotemarkRichTextEditor>(find.byType(NotemarkRichTextEditor))
        .controller;
    expect(rich.insertText('临时输入'), isTrue);
    expect(rich.undo(), isTrue);
    await harness.settle(tester);
    expect(harness.state.active!.text, '第一段');
    expect(harness.state.active!.dirty, isFalse);
    expect(rich.canRedo, isTrue);
    await harness.settleDraft(tester);
  });

  testWidgets('富文本编辑只经转换边界取内容与回写', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final codec = _RecordingCodec();
    final path = await harness.open(tester, '边界.md', '# 边界正文');
    await harness.pumpEditor(tester, codec: codec);

    await tester.tap(find.byKey(ValueKey('mode-edit:$path')));
    await harness.settle(tester);
    expect(codec.decodeCount, greaterThan(0));

    final editor = tester.widget<NotemarkRichTextEditor>(
      find.byType(NotemarkRichTextEditor),
    );
    expect(editor.controller.insertText('回写'), isTrue);
    await tester.pump();
    expect(codec.encodeCount, greaterThan(0));
    expect(harness.state.active!.text, contains('回写'));
    await harness.settleDraft(tester);
  });

  testWidgets('纯文本文件保持裸文本编辑，不提供预览与富文本编辑', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(tester, 'note.txt', '# 保留文字');
    await harness.pumpEditor(tester);

    expect(find.byType(NotemarkMarkdownView), findsNothing);
    expect(find.byType(NotemarkRichTextEditor), findsNothing);
    expect(find.byKey(ValueKey('source:$path')), findsOneWidget);
    expect(find.byKey(ValueKey('mode-preview:$path')), findsNothing);
    expect(find.byKey(ValueKey('mode-edit:$path')), findsNothing);
    expect(find.text('源码'), findsNothing);
    expect(find.text('分屏'), findsNothing);
    expect(find.byTooltip('行内公式 (Ctrl+Alt+M)'), findsNothing);

    await tester.enterText(find.byKey(ValueKey('source:$path')), '# 直接改文字');
    await tester.pump();
    expect(harness.state.active!.text, '# 直接改文字');
    await harness.settleDraft(tester);
  });

  testWidgets('合并表格保存关闭后，预览、源码和编辑从同一文件恢复并可拆分', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = await harness.open(
      tester,
      '合并表格.md',
      '|甲|乙|丙|\n|---|---|---|\n|**一**|二|三|\n|四|五|六|',
    );
    await harness.pumpEditor(tester);
    Future<void> mode(LocalFileEditorMode value) async {
      harness.controller.setMode(path, value);
      await harness.settle(tester);
    }

    NotemarkRichTextController editor() => tester
        .widget<NotemarkRichTextEditor>(find.byType(NotemarkRichTextEditor))
        .controller;
    TableBlockNode block() =>
        editor().document.blocks.items.whereType<TableBlockNode>().single;

    await mode(LocalFileEditorMode.edit);
    final original = editor();
    expect(
      original.mergeTableCells(
        block().id,
        startRow: 1,
        startColumn: 0,
        endRow: 2,
        endColumn: 1,
      ),
      isNull,
    );
    await harness.settle(tester);
    expect(await harness.controller.save(path), isTrue);
    await harness.controller.close(path);
    await harness.settle(tester);
    expect(find.byType(NotemarkRichTextEditor), findsNothing);
    await harness.controller.open(path);
    await harness.settle(tester);
    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    expect(find.text('一\n二\n四\n五'), findsOneWidget);
    expect(find.text('六'), findsOneWidget);
    await mode(LocalFileEditorMode.source);
    final area = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey('source:$path')),
        matching: find.byType(TextField),
      ),
    );
    expect(area.controller!.text, contains('rowspan="2"'));
    expect(area.controller!.text, contains('colspan="2"'));
    await mode(LocalFileEditorMode.edit);
    expect(editor(), isNot(same(original)));
    expect(block().table.cellAt(2, 1).hidden, isTrue);
    expect(
      block().table.cellAt(1, 0).inlines.first.marks,
      contains(InlineMark.bold),
    );
    await tester.tap(
      find.byKey(ValueKey('table-cell-field-1-0-${block().id}')),
    );
    await harness.settle(tester);
    await tester.tap(find.text('拆分'));
    await harness.settle(tester);
    expect(block().table.cellAt(2, 1).hidden, isFalse);
    expect(harness.state.active!.text, isNot(contains('rowspan=')));
    await mode(LocalFileEditorMode.preview);
    expect(find.text('一\n二\n四\n五'), findsOneWidget);
    await harness.settleDraft(tester);
  });

  testWidgets('Markdown 预览与编辑态共用表格横向溢出规则，源码态保持裸文本', (
    WidgetTester tester,
  ) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final String cells = List<String>.filled(12, 'abcdefghij').join(' | ');
    final String separator = List<String>.filled(12, '---').join(' | ');
    final String path = await harness.open(
      tester,
      '宽表.md',
      '| $cells |\n| $separator |\n| $cells |',
    );
    await harness.pumpEditor(tester);

    Finder horizontalThumb(String prefix) => find.byWidgetPredicate(
      (Widget widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(prefix),
    );

    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    expect(horizontalThumb('markdown-table-thumb-'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('mode-edit:$path')));
    await harness.settle(tester);
    expect(find.byType(NotemarkRichTextEditor), findsOneWidget);
    expect(horizontalThumb('editor-table-thumb-'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('mode-source:$path')));
    await harness.settle(tester);
    expect(find.byType(NotemarkMarkdownView), findsNothing);
    expect(find.byType(NotemarkRichTextEditor), findsNothing);
    expect(find.byKey(ValueKey('source:$path')), findsOneWidget);
    expect(horizontalThumb('markdown-table-thumb-'), findsNothing);
    expect(horizontalThumb('editor-table-thumb-'), findsNothing);
    await harness.settleDraft(tester);
  });

  testWidgets('预览正文按「正文字体大小」渲染，不随非正文字号', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.open(tester, '预览字号.md', '# 标题\n\n正文内容');
    await harness.pumpEditor(tester, bodyFontSize: 22);

    final view = tester.widget<NotemarkMarkdownView>(
      find.byType(NotemarkMarkdownView),
    );
    expect(view.baseStyle?.fontSize, 22, reason: '预览正文取「正文字体大小」');
    expect(
      find.ancestor(
        of: find.byType(NotemarkMarkdownView),
        matching: find.byType(AppBodyTextScale),
      ),
      findsWidgets,
      reason: '预览正文要复位文字缩放，避免非正文字号二次放大',
    );
    await harness.settleDraft(tester);
  });

  testWidgets('编辑态正文按「正文字体大小」渲染，不随非正文字号', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final String path = await harness.open(tester, '编辑字号.md', '# 标题');
    await harness.pumpEditor(tester, bodyFontSize: 22);

    await tester.tap(find.byKey(ValueKey('preview-edit:$path')));
    await harness.settle(tester);

    final editor = tester.widget<NotemarkRichTextEditor>(
      find.byType(NotemarkRichTextEditor),
    );
    expect(editor.textStyle?.fontSize, 22, reason: '编辑态正文取「正文字体大小」');
    expect(
      find.ancestor(
        of: find.byType(NotemarkRichTextEditor),
        matching: find.byType(AppBodyTextScale),
      ),
      findsWidgets,
      reason: '编辑态正文要复位文字缩放，避免非正文字号二次放大',
    );
    await harness.settleDraft(tester);
  });

  testWidgets('源码态正文按「正文字体大小」渲染，保留等宽字体', (WidgetTester tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final String path = await harness.open(tester, 'note.txt', '第一行\n第二行');
    await harness.pumpEditor(tester, bodyFontSize: 20);

    final TextField field = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey('source:$path')),
        matching: find.byType(TextField),
      ),
    );
    expect(field.style?.fontSize, 20, reason: '源码态取「正文字体大小」');
    expect(field.style?.fontFamily, 'Consolas', reason: '源码态保留等宽字体');
    expect(
      find.ancestor(
        of: find.byKey(ValueKey('source:$path')),
        matching: find.byType(AppBodyTextScale),
      ),
      findsWidgets,
      reason: '源码态要复位文字缩放，不随非正文字号',
    );
    await harness.settleDraft(tester);
  });
}

/// 内存中的本地文件工作区：读写、草稿都留在内存里。
///
/// 编辑器只依赖 [LocalFileWorkspace] 的读文件与草稿接口，测试用内存实现替换，
/// 就不再需要真实磁盘与真实异步事件循环。
class _MemoryWorkspace extends LocalFileWorkspace {
  _MemoryWorkspace({required super.stateFile});

  final Map<String, String> _texts = <String, String>{};

  void put(String path, String text) => _texts[p.normalize(path)] = text;

  LocalFileDocument _documentFor(String path) {
    final String text = _texts[path] ?? '';
    return LocalFileDocument(
      path: path,
      kind: LocalFileWorkspace.kindFor(path),
      text: text,
      fingerprint: 'fp:${text.hashCode}',
      byteSize: utf8.encode(text).length,
    );
  }

  @override
  Future<LocalFileDocument> readFile(
    String path, {
    bool recoverDraft = true,
  }) async => _documentFor(normalize(path));

  @override
  Future<LocalFileDocument> saveFile(
    LocalFileDocument original,
    String text, {
    bool overwrite = false,
  }) async {
    final String path = normalize(original.path);
    _texts[path] = text;
    return _documentFor(path);
  }

  @override
  Future<void> preserveDraft(LocalFileDocument document, String text) async {
    _texts[normalize(document.path)] = text;
  }

  @override
  Future<void> discardDraft(String path) async {}

  @override
  Future<void> dispose() async {}
}

class _Harness {
  _Harness(this.workspace, this.container);
  final _MemoryWorkspace workspace;
  final ProviderContainer container;

  static const String root = 'C:/local-file-modes';

  LocalFilesController get controller =>
      container.read(localFilesControllerProvider.notifier);
  LocalFilesState get state => container.read(localFilesControllerProvider);

  static Future<_Harness> create() async {
    final workspace = _MemoryWorkspace(stateFile: p.join(root, 'state.json'));
    final container = ProviderContainer(
      overrides: [
        localFileWorkspaceProvider.overrideWith((ref) async => workspace),
      ],
    );
    await container.read(localFileWorkspaceProvider.future);
    container.read(localFilesControllerProvider);
    return _Harness(workspace, container);
  }

  /// 宿主与真实页面一致：缓冲区变化时重建编辑器。
  Future<void> pumpEditor(
    WidgetTester tester, {
    MarkdownRichContentCodec codec = const DirectMarkdownRichContentCodec(),
    double bodyFontSize = 15,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: AppBodyFontSize(
          bodyFontSize: bodyFontSize,
          child: MaterialApp(
            home: Scaffold(body: _EditorHost(codec: codec)),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// 打开内存文件并切为活动文件，返回其绝对路径。
  Future<String> open(WidgetTester tester, String name, String text) async {
    final String path = p.normalize(p.join(root, name));
    workspace.put(path, text);
    await controller.open(path);
    await tester.pump();
    return path;
  }

  /// 推进若干帧：富文本编辑器的光标闪烁会持续排帧，不能等待「完全静止」。
  Future<void> settle(WidgetTester tester) async {
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 让 500ms 草稿定时器在测试时钟里走完；写盘走内存，随即完成。
  Future<void> settleDraft(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
  }

  void dispose() {
    container.dispose();
  }
}

class _EditorHost extends ConsumerWidget {
  const _EditorHost({required this.codec});
  final MarkdownRichContentCodec codec;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final file = ref.watch(localFilesControllerProvider).active;
    if (file == null) return const SizedBox.shrink();
    return LocalFileEditor(
      file: file,
      onOpenSystem: (_) async {},
      codec: codec,
    );
  }
}

/// 记录调用次数的边界实现，用来确认富文本编辑只经转换边界取内容。
class _RecordingCodec extends MarkdownRichContentCodec {
  static const MarkdownRichContentCodec _delegate =
      DirectMarkdownRichContentCodec();
  int decodeCount = 0;
  int encodeCount = 0;

  @override
  RichTextDocument decodeMarkdown(String markdown) {
    decodeCount++;
    return _delegate.decodeMarkdown(markdown);
  }

  @override
  String encodeMarkdown(RichTextDocument document) {
    encodeCount++;
    return _delegate.encodeMarkdown(document);
  }
}
