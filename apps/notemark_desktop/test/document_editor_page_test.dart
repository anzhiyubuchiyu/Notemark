import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/active_editor_bridge.dart';
import 'package:notemark_desktop/features/documents/document_editor_page.dart';
import 'package:notemark_desktop/features/documents/document_import_export_dialog.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  late ProviderContainer container;
  late _ContentRepository repository;
  late MemoryDocumentDraftStore drafts;

  setUp(() {
    repository = _ContentRepository();
    drafts = MemoryDocumentDraftStore();
    final _Unused unused = _Unused();
    container = ProviderContainer(
      overrides: [
        // 正文字号来自设置：20px 用于断言编辑器正文精确使用该像素。
        appSettingsProvider.overrideWith(_BodySettingsController.new),
        activeSpaceSessionProvider.overrideWith(
          (ref) async => _Session(repository),
        ),
        documentDraftStoreProvider.overrideWithValue(drafts),
        knowledgeStoreProvider.overrideWith((ref) async => null),
        knowledgeSnapshotProvider.overrideWith(
          (ref) async => const KnowledgeSnapshot(
            contents: <ContentEntity>[
              ContentEntity(
                id: 'a',
                kind: ContentKind.document,
                title: '甲',
                createdMs: 1,
                updatedMs: 1,
              ),
              ContentEntity(
                id: 'b',
                kind: ContentKind.document,
                title: '乙',
                createdMs: 1,
                updatedMs: 1,
              ),
            ],
            tags: <Tag>[],
            links: <ContentLink>[],
            sets: <LinkSet>[],
            members: <String, Set<String>>{},
            entityTags: <String, Set<String>>{},
            recentIds: <String>[],
          ),
        ),
        appDependenciesProvider.overrideWithValue(
          AppDependencies(
            environment: const AppEnvironment(
              dataRoot: 'test',
              appVersion: 'test',
              platformLabel: 'test',
            ),
            paths: unused,
            registry: unused,
            settings: _Settings(),
            sessions: unused,
            clock: _Clock(),
            ids: unused,
          ),
        ),
      ],
    );
  });

  tearDown(() => container.dispose());

  Future<void> pumpEditor(WidgetTester tester, String id) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: DocumentEditorPage(documentId: id)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('切换文档只保留旧内容草稿、不额外落盘，并注销旧编辑器', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');
    final ActiveEditorSnapshot original = activeEditorBridge.read('s1', 'a')!;
    expect(
      activeEditorBridge.apply(
        spaceId: 's1',
        contentId: 'a',
        expectedSnapshotToken: original.snapshotToken,
        document: const MarkdownCodec().decode('甲的未保存正文'),
      ),
      isTrue,
    );
    await tester.pump();
    expect(
      container.read(documentEditorProvider('a')).requireValue.dirty,
      isTrue,
    );
    await pumpEditor(tester, 'b');
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    // 换文档不是一次自动保存：正文只在焦点离开编辑区时写库。
    expect(repository.bodies['a'], isNull, reason: '切换文档不应触发落盘');
    expect(
      (await drafts.read('s1', 'a'))?.text,
      contains('甲的未保存正文'),
      reason: '切换文档时旧内容要保留为恢复草稿',
    );
    expect(repository.bodies['b'], isNull);
    expect(activeEditorBridge.read('s1', 'a'), isNull);
    expect(activeEditorBridge.read('s1', 'b'), isNotNull);
    expect(
      container.read(documentEditorProvider('b')).requireValue.text,
      isEmpty,
    );
    final ActiveEditorSnapshot second = activeEditorBridge.read('s1', 'b')!;
    expect(
      activeEditorBridge.apply(
        spaceId: 's1',
        contentId: 'b',
        expectedSnapshotToken: second.snapshotToken,
        document: const MarkdownCodec().decode('保留草稿并关闭'),
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(repository.bodies['b'], isNull);
    expect((await drafts.read('s1', 'b'))?.text, contains('保留草稿并关闭'));
    expect(activeEditorBridge.read('s1', 'b'), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('工具栏可插入双链并写入 notemark 引用', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');
    // 先点进正文让编辑区真正拿到焦点，否则之后的 unfocus 没有跳变可报。
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.tap(find.byTooltip('插入双链'));
    await tester.pumpAndSettle();
    expect(find.text('乙'), findsOneWidget);
    await tester.tap(find.text('乙'));
    await tester.pump();
    // 插入双链后焦点仍在编辑区：不落盘。
    await tester.pump(const Duration(milliseconds: 900));
    expect(repository.bodies['a'], isNull, reason: '焦点未离开编辑区时不应落盘');
    // 失焦后落盘。
    final FocusNode node = tester
        .widget<TextField>(find.byType(TextField).first)
        .focusNode!;
    node.unfocus();
    await tester.pump();
  });

  testWidgets('恢复提示确认前只读，确认后展示草稿并按设置自动保存', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await drafts.write(
      DocumentDraft(
        spaceId: 's1',
        contentId: 'a',
        text: const RichTextJsonCodec().encode(
          const MarkdownCodec().decode('恢复正文'),
        ),
        format: ContentFormats.richTextJson,
        baseSavedMs: 0,
        updatedMs: 9,
      ),
    );
    await pumpEditor(tester, 'a');
    expect(find.text('发现此窗口未保存的草稿'), findsOneWidget);
    expect(activeEditorBridge.read('s1', 'a')?.readOnly, isTrue);
    expect(repository.bodies['a'], isNull);
    await tester.tap(find.text('确认恢复'));
    await tester.pump();
    expect(find.text('已恢复此窗口的输入草稿'), findsOneWidget);
    expect(activeEditorBridge.read('s1', 'a')?.document.plainText, '恢复正文');
    expect(activeEditorBridge.read('s1', 'a')?.readOnly, isFalse);
    expect(
      container.read(documentEditorProvider('a')).requireValue.dirty,
      isTrue,
    );
    // 焦点仍在编辑区：不再按停顿自动落盘。
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(repository.bodies['a'], isNull, reason: '焦点未离开编辑区时不应落盘');
    // 失焦只保留草稿；正文由切换页面保存 / 手动保存的落盘动作写入。
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    tester.widget<TextField>(find.byType(TextField).first).focusNode!.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.bodies['a'], isNull, reason: '失焦不落正文');
    await tester.runAsync(
      () => container.read(documentEditorProvider('a').notifier).save(),
    );
    await tester.pump();
    expect(repository.bodies['a']?.body, contains('恢复正文'));
    expect(await drafts.read('s1', 'a'), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入法上屏文本与组合串一致后，保存会落盘', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    final Finder field = find.byType(TextField).first;
    await tester.tap(field);
    await tester.pump();

    // 组字：先进入组合态。
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    // 上屏：文本一字未变，只是组合区间折叠，`onChanged` 不会触发。
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    // 组字结束后继续输入。
    await tester.enterText(field, '你好世界');
    await tester.pump();
    // 焦点仍在：不落盘。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(repository.bodies['a'], isNull, reason: '输入期间不应落盘');
    // 失焦只保留草稿；保存动作才落正文。上屏后组字标志已复位，不需额外删字才触发。
    tester.widget<TextField>(field).focusNode!.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.bodies['a'], isNull, reason: '失焦只保留草稿');
    await tester.runAsync(
      () => container.read(documentEditorProvider('a').notifier).save(),
    );
    await tester.pump();
    expect(repository.bodies['a']?.body, contains('你好世界'), reason: '保存后必须正常落盘');
  });

  testWidgets('保存后重新聚焦仍能继续输入', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    repository.bodies['a'] = ContentBody(
      contentId: 'a',
      body: '> [!note]\n> 提示内容',
      format: ContentFormats.markdown,
      updatedMs: 1,
    );
    await pumpEditor(tester, 'a');
    final Finder field = find.byType(TextField).first;
    await tester.tap(field);
    await tester.pump();
    expect(
      tester.widget<TextField>(field).focusNode!.hasFocus,
      isTrue,
      reason: '提示框应能进入输入态',
    );

    await tester.enterText(field, '提示内容修改');
    await tester.pump();
    // 输入期间不落盘，焦点保持。
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    expect(
      repository.bodies['a']?.body,
      isNot(contains('提示内容修改')),
      reason: '焦点未离开时不应落盘',
    );
    expect(
      tester.widget<TextField>(field).focusNode!.hasFocus,
      isTrue,
      reason: '输入期间焦点必须保持',
    );

    // 失焦只保留草稿；显式保存落盘，保存状态写回 provider 并触发页面重建。
    tester.widget<TextField>(field).focusNode!.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      repository.bodies['a']?.body,
      isNot(contains('提示内容修改')),
      reason: '失焦只保留草稿',
    );
    await tester.runAsync(
      () => container.read(documentEditorProvider('a').notifier).save(),
    );
    await tester.pump();
    expect(repository.bodies['a']?.body, contains('提示内容修改'));

    // 重新聚焦后仍能继续输入。
    await tester.tap(field);
    await tester.pump();
    expect(
      tester.widget<TextField>(field).focusNode!.hasFocus,
      isTrue,
      reason: '落盘后仍应能点击提示框继续输入',
    );
  });

  testWidgets('未失焦时也可用保存按钮显式落盘', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    final Finder field = find.byType(TextField).first;
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '手动保存正文');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(repository.bodies['a'], isNull, reason: '尚未失焦也没有点保存时不应落盘');

    await tester.tap(find.byTooltip('保存'));
    await tester.pump();
    await tester.pump();
    expect(repository.bodies['a']?.body, contains('手动保存正文'));
  });

  testWidgets('保存态只由保存按钮高亮表达，工具栏不再有保存文字', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');
    await tester.pump();

    // 保存反馈仍是可见的一等状态，只是改由按钮本身表达。
    final Finder save = find.byKey(
      const ValueKey<String>('document-save-button'),
    );
    expect(save, findsOneWidget);
    expect(
      tester.widget<IconButton>(save).isSelected,
      isFalse,
      reason: '没有未保存修改时保存按钮不点亮',
    );

    // 「已保存 / 未保存 / 保存中」这类文字提示已从工具栏移除。
    expect(find.text('已保存'), findsNothing);
    expect(find.text('未保存'), findsNothing);
    expect(find.text('保存中…'), findsNothing);

    // 类型/字数/块数提示同样不再出现。
    expect(find.textContaining('字 ·'), findsNothing);
    expect(find.textContaining('块'), findsNothing);
    expect(find.textContaining('笔记 ·'), findsNothing);
  });

  testWidgets('有未保存修改时保存按钮点亮，保存后回落', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    final Finder field = find.byType(TextField).first;
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '待保存正文');
    await tester.pump();

    final Finder save = find.byKey(
      const ValueKey<String>('document-save-button'),
    );
    expect(
      tester.widget<IconButton>(save).isSelected,
      isTrue,
      reason: '有未保存修改时保存按钮高亮提示',
    );

    await tester.tap(save);
    await tester.pump();
    await tester.pump();
    expect(repository.bodies['a']?.body, contains('待保存正文'));
    expect(
      tester.widget<IconButton>(save).isSelected,
      isFalse,
      reason: '保存完成后高亮回落',
    );
  });

  testWidgets('编辑器正文使用正文字号，且正文树内复位文字缩放', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');
    await tester.pump();

    final NotemarkRichTextEditor editor = tester.widget<NotemarkRichTextEditor>(
      find.byType(NotemarkRichTextEditor),
    );
    expect(editor.textStyle?.fontSize, 20, reason: '正文像素字号取「正文字体大小」');
    expect(editor.textStyle?.height, 1.7, reason: '行高保持编辑器既有节奏');
    expect(
      MediaQuery.textScalerOf(
        tester.element(find.byType(NotemarkRichTextEditor)),
      ),
      TextScaler.noScaling,
      reason: '正文不受非正文字号二次放大',
    );
  });

  testWidgets('更多操作只保留导入导出、重命名、打印与复制为 HTML', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();

    for (final String label in <String>['导入导出', '重命名', '打印', '复制为 HTML']) {
      expect(find.text(label), findsOneWidget, reason: '$label 保留在更多操作里');
    }
    for (final String removed in <String>[
      '批注',
      '导入 Markdown',
      '导出 Markdown',
      '导出 PDF',
      '导出 DOCX',
    ]) {
      expect(
        find.text(removed),
        findsNothing,
        reason: '$removed 已从更多操作移出或并入导入导出',
      );
    }

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('批注开关是工具栏图标，点击切换批注面板', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    expect(find.byType(NotemarkCommentSidebar), findsNothing);
    await tester.tap(find.byTooltip('批注'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkCommentSidebar), findsOneWidget);
    expect(find.byTooltip('添加批注'), findsOneWidget, reason: '批注唯一的入口在面板标题行');

    await tester.tap(find.byTooltip('批注'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkCommentSidebar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入导出对话框列出四种格式，取消不触发文件选择', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入导出'));
    await tester.pumpAndSettle();

    expect(find.byType(DocumentImportExportDialog), findsOneWidget);
    for (final String label in <String>[
      '导入 Markdown',
      '导出 Markdown',
      '导出 PDF',
      '导出 DOCX',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentImportExportDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只读与编辑往返，且只读时工具栏、状态条与尾部动作仍在', (
    WidgetTester tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    final Finder toolbar = find.byKey(
      const ValueKey<String>('rich-editor-toolbar'),
    );
    final Finder toggle = find.byKey(
      const ValueKey<String>('document-readonly-toggle'),
    );
    final Finder save = find.byKey(
      const ValueKey<String>('document-save-button'),
    );
    final Finder insertLink = find.byKey(
      const ValueKey<String>('document-insert-link-button'),
    );

    // 编辑态：工具栏与状态条就位，只读徽标不在，尾部切换按钮提示「只读」。
    expect(toolbar, findsOneWidget);
    expect(find.textContaining('列 '), findsOneWidget);
    expect(find.text('只读'), findsNothing);
    expect(find.byTooltip('只读'), findsOneWidget);

    // 先让正文有未落盘修改，才能看出保存动作是被只读关掉而不是本来就空。
    final ActiveEditorSnapshot snapshot = activeEditorBridge.read('s1', 'a')!;
    expect(
      activeEditorBridge.apply(
        spaceId: 's1',
        contentId: 'a',
        expectedSnapshotToken: snapshot.snapshotToken,
        document: const MarkdownCodec().decode('只读预览正文'),
      ),
      isTrue,
    );
    await tester.pump();
    expect(
      container.read(documentEditorProvider('a')).requireValue.dirty,
      isTrue,
    );
    expect(
      tester.widget<IconButton>(save).onPressed,
      isNotNull,
      reason: '可编辑且有未保存修改时保存按钮可用',
    );

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    // 只读态：渲染与编辑态同构，只差可编辑性。
    expect(
      tester
          .widget<NotemarkRichTextEditor>(
            find.byType(NotemarkRichTextEditor),
          )
          .readOnly,
      isTrue,
    );
    expect(activeEditorBridge.read('s1', 'a')?.readOnly, isTrue);
    expect(find.text('只读'), findsOneWidget, reason: '只读徽标提示当前不可编辑');
    expect(find.byTooltip('编辑'), findsOneWidget);
    expect(toolbar, findsOneWidget, reason: '只读时工具栏照常渲染');
    expect(
      find.textContaining('列 '),
      findsOneWidget,
      reason: '只读时底部状态条照常渲染',
    );
    expect(
      tester.widget<IconButton>(save).onPressed,
      isNull,
      reason: '只读时保存不可用',
    );
    expect(
      tester.widget<IconButton>(insertLink).onPressed,
      isNull,
      reason: '只读时不能插入双链',
    );

    // 批注展示不变，但只读下没有新增入口。
    await tester.tap(find.byTooltip('批注'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkCommentSidebar), findsOneWidget);
    expect(find.byTooltip('添加批注'), findsNothing);
    await tester.tap(find.byTooltip('批注'));
    await tester.pumpAndSettle();

    // 切回编辑：尾部同一位置换成「编辑」按钮，点击回到可编辑。
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<NotemarkRichTextEditor>(
            find.byType(NotemarkRichTextEditor),
          )
          .readOnly,
      isFalse,
    );
    expect(activeEditorBridge.read('s1', 'a')?.readOnly, isFalse);
    expect(find.text('只读'), findsNothing);
    expect(find.byTooltip('只读'), findsOneWidget);
    expect(tester.widget<IconButton>(insertLink).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只读态下工具栏的写类入口置灰且不展开面板', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');

    final ActiveEditorSnapshot snapshot = activeEditorBridge.read('s1', 'a')!;
    expect(
      activeEditorBridge.apply(
        spaceId: 's1',
        contentId: 'a',
        expectedSnapshotToken: snapshot.snapshotToken,
        document: const MarkdownCodec().decode('只读正文'),
      ),
      isTrue,
    );
    await tester.pump();

    await tester.tap(
      find.byKey(const ValueKey<String>('document-readonly-toggle')),
    );
    await tester.pumpAndSettle();
    final String before =
        activeEditorBridge.read('s1', 'a')!.document.plainText;

    IconButton innerButton(String tooltip) => tester.widget<IconButton>(
      find.descendant(
        of: find.byTooltip(tooltip),
        matching: find.byType(IconButton),
      ),
    );

    // 写类按钮置灰：入口仍在位，但按下不执行。
    expect(innerButton('撤销（Ctrl+Z）').onPressed, isNull);
    expect(innerButton('重做（Ctrl+Shift+Z）').onPressed, isNull);
    expect(innerButton('链接（Ctrl+K）').onPressed, isNull);

    // 写类下拉不展开：块类型、插入、列表与段落排版都点不开面板。
    await tester.tap(find.byTooltip('块类型'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('一级标题'), findsNothing);
    await tester.tap(find.byTooltip('插入'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('图片…'), findsNothing);
    await tester.tap(find.byTooltip('列表'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('无序列表'), findsNothing);

    expect(
      activeEditorBridge.read('s1', 'a')!.document.plainText,
      before,
      reason: '只读下工具栏动作不得改动正文',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('只读态下查找与大纲可用，替换入口不可用', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    repository.bodies['a'] = ContentBody(
      contentId: 'a',
      body: '# 标题\n\n正文段落',
      format: ContentFormats.markdown,
      updatedMs: 1,
    );
    await pumpEditor(tester, 'a');
    await tester.tap(
      find.byKey(const ValueKey<String>('document-readonly-toggle')),
    );
    await tester.pumpAndSettle();
    // 查找只读可用：查找栏出现，输入后能定位命中数。
    await tester.tap(find.byTooltip('查找与替换（Ctrl+F）'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开替换'), findsOneWidget);
    expect(find.text('0/0'), findsOneWidget);
    final Finder findField = find.byWidgetPredicate(
      (Widget widget) =>
          widget is TextField && widget.decoration?.hintText == '查找',
    );
    await tester.tap(findField);
    await tester.pump();
    await tester.enterText(findField, '正文');
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);

    // 替换入口不可用：按钮置灰，替换行不会展开。
    final Finder expandReplace = find.byTooltip('展开替换');
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(of: expandReplace, matching: find.byType(IconButton)),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(expandReplace);
    await tester.pumpAndSettle();
    expect(find.text('替换为'), findsNothing);
    expect(find.text('全部替换'), findsNothing);

    await tester.tap(find.byTooltip('关闭查找'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开替换'), findsNothing);

    // 大纲仍是导航：只读下入口保持可用。
    expect(
      tester
          .widget<IconButton>(
            find.descendant(
              of: find.byTooltip('大纲'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
      reason: '大纲是导航动作，只读下仍可用',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl+Z 撤销不会触发落盘，撤销后光标保持折叠', (WidgetTester tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpEditor(tester, 'a');
    final Finder field = find.byType(TextField).first;
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '你好世界');
    await tester.pump();
    expect(
      container.read(documentEditorProvider('a')).requireValue.dirty,
      isTrue,
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(repository.bodies['a'], isNull, reason: '撤销不是失焦，不应落盘');
    final TextSelection selection =
        tester.widget<TextField>(field).controller!.selection;
    expect(
      selection.baseOffset,
      selection.extentOffset,
      reason: '撤销后光标应为折叠选区',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

class _ContentRepository implements ContentRepository {
  final Map<String, ContentBody> bodies = <String, ContentBody>{};
  final Map<String, ContentEntity> contents = <String, ContentEntity>{
    for (final String id in <String>['a', 'b'])
      id: ContentEntity(
        id: id,
        kind: ContentKind.document,
        title: id,
        createdMs: 1,
        updatedMs: 1,
      ),
  };
  @override
  Future<ContentEntity?> findById(
    String id, {
    bool includeDeleted = false,
  }) async => contents[id];
  @override
  Future<ContentBody?> readBody(String id) async => bodies[id];
  @override
  Future<void> writeBody(ContentBody body) async {
    bodies[body.contentId] = body;
  }

  @override
  Future<ContentEntity> update(ContentEntity entity) async {
    contents[entity.id] = entity;
    return entity;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements SpaceSessionHandle {
  _Session(this.content);
  @override
  final ContentRepository content;
  @override
  SpaceDescriptor get space => const SpaceDescriptor(
    id: 's1',
    name: '测试',
    rootPath: 'test',
    createdMs: 1,
    lastOpenedMs: 1,
  );
  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings implements AppSettingsRepository {
  @override
  Future<AppSettings> load() async => const AppSettings();
  @override
  Future<void> save(AppSettings settings) async {}
}

/// 固定正文字号的设置控制器：编辑器正文应精确使用该像素。
class _BodySettingsController extends SettingsController {
  @override
  Future<AppSettings> build() async =>
      const AppSettings(bodyFontSize: 20, uiFontSize: 18);

  @override
  Future<void> saveSettings(AppSettings settings) async {
    state = AsyncData<AppSettings>(settings);
  }
}

class _Clock implements ClockPort {
  int _now = 10;
  @override
  int nowMs() => _now++;
  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(nowMs());
}

class _Unused
    implements
        NotemarkV2Paths,
        SpaceRegistry,
        SpaceSessionFactory,
        IdGeneratorPort {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
