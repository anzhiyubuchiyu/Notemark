import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/documents/document_editor_page.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  testWidgets('编辑普通正文并失焦保存不会清除同文档表格的粗体样式', (tester) async {
    final repository = _ContentRepository();
    final unused = _Unused();
    final container = ProviderContainer(
      overrides: [
        activeSpaceSessionProvider.overrideWith(
          (ref) async => _Session(repository),
        ),
        documentDraftStoreProvider.overrideWithValue(
          MemoryDocumentDraftStore(),
        ),
        knowledgeStoreProvider.overrideWith((ref) async => null),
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
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: DocumentEditorPage(documentId: 'doc')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    final editor = tester.widget<NotemarkRichTextEditor>(
      find.byType(NotemarkRichTextEditor),
    );
    final initial = editor.controller.document;
    expect(
      (initial.blockAt(1) as TableBlockNode).table
          .cellAt(1, 0)
          .inlines
          .single
          .marks,
      contains(InlineMark.bold),
    );
    final paragraph = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.controller?.text == '正文',
    );
    expect(paragraph, findsOneWidget);
    await tester.enterText(paragraph, '正文更新');
    await tester.pump();
    // 焦点仍在编辑区：不落盘。
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(
      repository.body.body,
      isNot(contains('正文更新')),
      reason: '焦点未离开编辑区时不应落盘',
    );
    // 失焦只写草稿，不落正文：正文由“切换页面保存”或手动保存在切换/手动时
    // 显式写入。
    final FocusNode paragraphNode = tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((TextField f) => f.controller?.text == '正文更新')
        .focusNode!;
    paragraphNode.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      repository.body.body,
      isNot(contains('正文更新')),
      reason: '失焦仅保留草稿，正文等待切换页面或手动保存',
    );
    // 显式保存（切换页面保存/手动保存的落盘动作）。
    await container.read(documentEditorProvider('doc').notifier).save();
    await tester.pump();
    expect(repository.body.body, contains('正文更新'));
    final saved = const MarkdownCodec().decode(repository.body.body);
    expect(
      (saved.blockAt(1) as TableBlockNode).table
          .cellAt(1, 0)
          .inlines
          .single
          .marks,
      contains(InlineMark.bold),
    );
    expect(tester.takeException(), isNull);
  });
}

class _ContentRepository implements ContentRepository {
  ContentBody body = const ContentBody(
    contentId: 'doc',
    body: '正文\n\n| 名称 |\n| --- |\n| **重要** |',
    format: ContentFormats.markdown,
    updatedMs: 1,
  );
  ContentEntity content = const ContentEntity(
    id: 'doc',
    kind: ContentKind.document,
    title: '测试',
    createdMs: 1,
    updatedMs: 1,
  );
  @override
  Future<ContentEntity?> findById(
    String id, {
    bool includeDeleted = false,
  }) async => content;
  @override
  Future<ContentBody?> readBody(String id) async => body;
  @override
  Future<void> writeBody(ContentBody value) async {
    body = value;
  }

  @override
  Future<ContentEntity> update(ContentEntity value) async {
    content = value;
    return value;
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
