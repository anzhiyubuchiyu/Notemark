import 'dart:async';

import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:riverpod/riverpod.dart';
import 'package:test/test.dart';

void main() {
  late _ContentRepository repository;
  late _Session session;
  late _DraftStore drafts;
  late ProviderContainer container;
  late int indexBuilds;

  setUp(() {
    repository = _ContentRepository();
    session = _Session(repository);
    drafts = _DraftStore();
    indexBuilds = 0;
    final _Unused unused = _Unused();
    container = ProviderContainer(
      overrides: [
        activeSpaceSessionProvider.overrideWith((ref) async => session),
        documentDraftStoreProvider.overrideWithValue(drafts),
        // 目录索引只用来观察刷新次数，不依赖真实数据空间。
        documentIndexProvider.overrideWith((Ref ref) async {
          indexBuilds++;
          return const <ContentEntity>[];
        }),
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

  Future<DocumentEditorController> load(String id) async {
    await container.read(documentEditorProvider(id).future);
    return container.read(documentEditorProvider(id).notifier);
  }

  DocumentEditorState state(String id) =>
      container.read(documentEditorProvider(id)).requireValue;

  test('多文档的正文、dirty和保存状态按ID隔离', () async {
    final DocumentEditorController a = await load('a');
    final DocumentEditorController b = await load('b');
    a.updateContent('甲正文', format: ContentFormats.richTextJson);
    b.updateText('乙正文');
    expect(state('a').text, '甲正文');
    expect(state('b').text, '乙正文');
    expect(await a.save(), isTrue);
    expect(state('a').dirty, isFalse);
    expect(state('b').dirty, isTrue);
    expect(repository.bodies['a']?.format, ContentFormats.richTextJson);
    expect(repository.bodies['b'], isNull);
    await b.preserveDraft();
    expect((await drafts.read('s1', 'b'))?.text, '乙正文');
  });

  test('保存期间的新输入不能被旧快照覆盖或标记已保存', () async {
    final DocumentEditorController editor = await load('a');
    editor.updateText('第一次编辑');
    repository.writeGate = Completer<void>();
    final Future<bool> saving = editor.save();
    await repository.writeStarted.future;
    editor.updateText('保存期间继续编辑');
    expect(state('a').saving, isTrue);
    repository.writeGate!.complete();
    expect(await saving, isTrue);
    expect(state('a').text, '保存期间继续编辑');
    expect(repository.bodies['a']?.body, '保存期间继续编辑');
    expect(state('a').dirty, isFalse);
    expect(repository.writeCount, 2);
    expect(await drafts.read('s1', 'a'), isNull);
  });

  test('静默保存不刷新内容索引，手动保存才刷新', () async {
    final subscription = container.listen(documentIndexProvider, (_, _) {});
    addTearDown(subscription.close);
    await container.read(documentIndexProvider.future);
    expect(indexBuilds, 1);

    final DocumentEditorController editor = await load('a');
    editor.updateText('静默保存的正文');
    expect(await editor.save(refreshIndexes: false), isTrue);
    await container.read(documentIndexProvider.future);
    expect(repository.bodies['a']?.body, '静默保存的正文');
    expect(indexBuilds, 1, reason: '自动保存只落盘，不刷新列表索引');

    editor.updateText('手动保存的正文');
    expect(await editor.save(), isTrue);
    await container.read(documentIndexProvider.future);
    expect(repository.bodies['a']?.body, '手动保存的正文');
    expect(indexBuilds, 2, reason: '手动保存刷新列表索引');
  });

  test('清理已保存草稿期间的新输入仍会完成后续保存', () async {
    final DocumentEditorController editor = await load('a');
    editor.updateText('先保存');
    drafts.removeGate = Completer<void>();
    final Future<bool> saving = editor.save();
    await drafts.removeStarted.future;
    editor.updateText('清理期间的新输入');
    drafts.removeGate!.complete();
    expect(await saving, isTrue);
    expect(repository.bodies['a']?.body, '清理期间的新输入');
    expect(state('a').dirty, isFalse);
    expect(await drafts.read('s1', 'a'), isNull);
  });

  test('重复保存请求共享串行写入，不重复覆盖正文', () async {
    final DocumentEditorController editor = await load('a');
    editor.updateText('一次保存');
    repository.writeGate = Completer<void>();
    final Future<bool> first = editor.save();
    await repository.writeStarted.future;
    final Future<bool> second = editor.save();
    repository.writeGate!.complete();
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(repository.writeCount, 1);
  });

  test('保存失败保留最新输入和草稿并可重试', () async {
    final DocumentEditorController editor = await load('a');
    editor.updateText('不能丢失');
    repository.writeGate = Completer<void>();
    repository.failWrites = true;
    final Future<bool> saving = editor.save();
    await repository.writeStarted.future;
    editor.updateText('失败期间的新输入');
    repository.writeGate!.complete();
    expect(await saving, isFalse);
    expect(state('a').text, '失败期间的新输入');
    expect(state('a').dirty, isTrue);
    expect(state('a').saving, isFalse);
    expect(state('a').error, contains('写入失败'));
    expect((await drafts.read('s1', 'a'))?.text, '失败期间的新输入');
    repository.failWrites = false;
    expect(await editor.save(), isTrue);
    expect(repository.bodies['a']?.body, '失败期间的新输入');
    expect(state('a').error, isNull);
    expect(await drafts.read('s1', 'a'), isNull);
  });

  test('草稿持久化失败返回false并保留输入供关闭流程拦截', () async {
    final DocumentEditorController editor = await load('a');
    editor.updateText('需要保留的正文');
    drafts.failWrites = true;
    expect(await editor.preserveDraft(), isFalse);
    expect(state('a').dirty, isTrue);
    expect(state('a').text, '需要保留的正文');
    expect(state('a').error, contains('草稿写入失败'));
    drafts.failWrites = false;
    expect(await editor.preserveDraft(), isTrue);
    expect((await drafts.read('s1', 'a'))?.text, '需要保留的正文');
  });

  test('保存一份文档不会删除另一份未保存草稿', () async {
    final DocumentEditorController a = await load('a');
    final DocumentEditorController b = await load('b');
    a.updateText('甲');
    b.updateText('乙');
    await b.preserveDraft();
    expect(await a.save(), isTrue);
    expect(await drafts.read('s1', 'a'), isNull);
    expect((await drafts.read('s1', 'b'))?.text, '乙');
  });

  test('重新打开先确认草稿，不自动覆盖已保存正文', () async {
    repository.bodies['a'] = const ContentBody(
      contentId: 'a',
      body: '已保存',
      updatedMs: 3,
    );
    final DocumentEditorController first = await load('a');
    first.updateContent('未保存富文本', format: ContentFormats.richTextJson);
    await first.preserveDraft();
    container.invalidate(documentEditorProvider('a'));
    final DocumentEditorController reopened = await load('a');
    expect(state('a').text, '已保存');
    expect(state('a').recoveryDraft?.text, '未保存富文本');
    expect(await reopened.save(), isFalse);
    expect(repository.bodies['a']?.body, '已保存');
    reopened.restoreDraft();
    expect(state('a').text, '未保存富文本');
    expect(state('a').format, ContentFormats.richTextJson);
    expect(state('a').dirty, isTrue);
    expect(state('a').recoveryDraft, isNull);
    expect(await reopened.save(), isTrue);
    expect(await drafts.read('s1', 'a'), isNull);
  });

  test('明确放弃恢复草稿后仍保留已保存正文', () async {
    await drafts.write(
      const DocumentDraft(
        spaceId: 's1',
        contentId: 'a',
        text: '草稿',
        format: ContentFormats.markdown,
        baseSavedMs: 0,
        updatedMs: 10,
      ),
    );
    final DocumentEditorController editor = await load('a');
    await editor.discardDraft();
    expect(state('a').text, isEmpty);
    expect(state('a').recoveryDraft, isNull);
    expect(await drafts.read('s1', 'a'), isNull);
    expect(await editor.save(), isTrue);
  });

  test('同一内容ID在不同空间恢复各自草稿', () async {
    final DocumentEditorController first = await load('a');
    first.updateText('空间一草稿');
    await first.preserveDraft();
    session = _Session(_ContentRepository(), spaceId: 's2');
    container.invalidate(activeSpaceSessionProvider);
    final DocumentEditorController second = await load('a');
    expect(state('a').text, isEmpty);
    expect(state('a').recoveryDraft, isNull);
    second.updateText('空间二草稿');
    await second.preserveDraft();
    expect((await drafts.read('s1', 'a'))?.text, '空间一草稿');
    expect((await drafts.read('s2', 'a'))?.text, '空间二草稿');
  });

  test('旧空间进行中的保存不能改写新空间的编辑状态', () async {
    final DocumentEditorController first = await load('a');
    first.updateText('空间一正文');
    repository.writeGate = Completer<void>();
    final Future<bool> saving = first.save();
    await repository.writeStarted.future;
    final _ContentRepository secondRepository = _ContentRepository();
    session = _Session(secondRepository, spaceId: 's2');
    container.invalidate(activeSpaceSessionProvider);
    final DocumentEditorController second = await load('a');
    second.updateText('空间二正文');
    repository.writeGate!.complete();
    expect(await saving, isFalse);
    expect(state('a').text, '空间二正文');
    expect(state('a').dirty, isTrue);
    expect(secondRepository.bodies['a'], isNull);
    expect(await second.save(), isTrue);
    expect(secondRepository.bodies['a']?.body, '空间二正文');
  });
}

class _DraftStore extends MemoryDocumentDraftStore {
  Completer<void>? removeGate;
  final Completer<void> removeStarted = Completer<void>();
  bool failWrites = false;

  @override
  Future<void> write(DocumentDraft draft) async {
    if (failWrites) throw StateError('草稿写入失败');
    await super.write(draft);
  }

  @override
  Future<void> remove(String spaceId, String contentId) async {
    if (!removeStarted.isCompleted) removeStarted.complete();
    await removeGate?.future;
    await super.remove(spaceId, contentId);
  }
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
  Completer<void>? writeGate;
  final Completer<void> writeStarted = Completer<void>();
  bool failWrites = false;
  int writeCount = 0;

  @override
  Future<ContentEntity?> findById(
    String id, {
    bool includeDeleted = false,
  }) async => contents[id];

  @override
  Future<ContentBody?> readBody(String id) async => bodies[id];

  @override
  Future<void> writeBody(ContentBody body) async {
    ++writeCount;
    if (!writeStarted.isCompleted) writeStarted.complete();
    await writeGate?.future;
    if (failWrites) throw StateError('写入失败');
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
  _Session(this.content, {this.spaceId = 's1'});
  final String spaceId;
  @override
  final ContentRepository content;
  @override
  SpaceDescriptor get space => SpaceDescriptor(
    id: spaceId,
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

class _Settings implements AppSettingsRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
