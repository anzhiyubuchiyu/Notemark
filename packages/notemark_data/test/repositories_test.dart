import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';

import 'sqlite_test_env.dart';

void main() {

  late Directory root;
  late NotemarkDatabase database;
  late SqliteContentRepository content;
  late SqliteTodoRepository todos;
  late SqliteSearchRepository search;

  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    content = SqliteContentRepository(database);
    todos = SqliteTodoRepository(database);
    search = SqliteSearchRepository(database);
  });

  tearDown(() {
    database.close();
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  ContentEntity document(String id, {String title = '文档', int updated = 100}) =>
      ContentEntity(
        id: id,
        kind: ContentKind.document,
        title: title,
        createdMs: 10,
        updatedMs: updated,
      );

  test('插入、读取正文、列表与计数', () async {
    await content.insert(
      document('d1'),
      body: const ContentBody(contentId: 'd1', body: '# 标题', updatedMs: 100),
    );
    await content.insert(document('d2', title: '第二篇', updated: 200));

    expect(await content.count(), 2);
    final List<ContentEntity> listed = await content.list(
      kind: ContentKind.document,
    );
    expect(listed.map((ContentEntity e) => e.id), <String>['d2', 'd1']);

    final ContentBody? body = await content.readBody('d1');
    expect(body?.body, '# 标题');
    expect(body?.format, ContentFormats.markdown);
  });

  test('更新正文与元信息', () async {
    await content.insert(document('d1'));
    await content.writeBody(
      const ContentBody(contentId: 'd1', body: '新正文', updatedMs: 300),
    );
    final ContentEntity before = (await content.findById('d1'))!;
    await content.update(before.copyWith(title: '改名', updatedMs: 400));

    final ContentEntity after = (await content.findById('d1'))!;
    expect(after.title, '改名');
    expect((await content.readBody('d1'))?.body, '新正文');
  });

  test('软删除后列表隐藏，可恢复', () async {
    await content.insert(document('d1'));
    await content.softDelete('d1', deletedAtMs: 500);
    expect(await content.list(), isEmpty);
    expect(await content.list(includeDeleted: true), hasLength(1));
    await content.restore('d1', updatedAtMs: 600);
    expect(await content.list(), hasLength(1));
  });

  test('搜索标题与正文', () async {
    await content.insert(
      document('d1', title: 'Rust 所有权'),
      body: const ContentBody(
        contentId: 'd1',
        body: '借用检查器与生命周期',
        updatedMs: 100,
      ),
    );
    await content.insert(document('d2', title: 'Flutter 布局'));

    final List<ContentSearchHit> byTitle = await search.search('Rust');
    expect(byTitle.single.content.id, 'd1');

    final List<ContentSearchHit> byBody = await search.search('生命周期');
    expect(byBody.single.content.id, 'd1');
    expect(byBody.single.snippet, contains('生命周期'));
  });

  test('富文本搜索摘要显示段落、表格与代码，异常数据回退到标题', () async {
    await content.insert(
      document('rich', title: '笔记样例'),
      body: const ContentBody(
        contentId: 'rich',
        format: ContentFormats.richTextJson,
        body: '{"version":1,"blocks":['
            '{"id":"hidden","inlines":[{"text":"第一段"}]},'
            '{"table":{"rows":[{"cells":[{"inlines":[{"text":"表格内容"}]}]}]}},'
            '{"code":"print(123)"}]}',
        updatedMs: 100,
      ),
    );
    final result = (await search.search('表格内容')).single;
    expect(result.snippet, '第一段 表格内容 print(123)');
    expect((await search.search('笔记样例')).single.snippet, result.snippet);
    await content.insert(
      document('broken', title: '无正文'),
      body: const ContentBody(
        contentId: 'broken',
        format: ContentFormats.richTextJson,
        body: '{"blocks":',
        updatedMs: 100,
      ),
    );
    expect((await search.search('无正文')).single.snippet, '无正文');
  });

  test('待办增删改与统计', () async {
    const TodoItem item = TodoItem(
      id: 't1',
      projectId: 'p',
      title: '写文档',
      orderIndex: 1,
      createdMs: 1,
      updatedMs: 1,
    );
    await todos.insert(item);
    expect(await todos.activeCount(), 1);

    await todos.update(item.copyWith(completed: true, updatedMs: 2));
    expect(await todos.activeCount(), 0);
    expect(await todos.activeCount(projectId: 'p'), 0);

    final List<TodoSummary> summaries = await todos.summaries();
    expect(summaries.single.projectId, 'p');
    expect(summaries.single.completedCount, 1);
  });

  test('标签与双链', () async {
    final SqliteTagRepository tags = SqliteTagRepository(database);
    final SqliteLinkRepository links = SqliteLinkRepository(database);
    await tags.createTag(const Tag(id: 'tag1', name: '架构', createdMs: 1));
    await tags.attachTag('d1', 'tag1', createdMs: 1);
    expect(await tags.tagsForEntity('d1'), <String>['tag1']);

    await links.addLink(
      const ContentLink(sourceId: 'd1', targetId: 'd2', createdMs: 1),
    );
    expect((await links.linksFrom('d1')).single.targetId, 'd2');
    expect((await links.backlinks('d2')).single.sourceId, 'd1');
  });

  test('设置持久化', () async {
    final Directory settingsRoot = createTempDataRoot();
    addTearDown(() {
      if (settingsRoot.existsSync()) {
        settingsRoot.deleteSync(recursive: true);
      }
    });
    final NotemarkDatabase settingsDb = NotemarkDatabase.openSettings(
      p.join(settingsRoot.path, 'settings.db'),
    );
    addTearDown(settingsDb.close);
    final SqliteAppSettingsRepository repository = SqliteAppSettingsRepository(
      settingsDb,
    );

    expect((await repository.load()).themePreference, ThemePreference.system);
    await repository.save(
      (await repository.load()).copyWith(
        themePreference: ThemePreference.dark,
        bodyFontSize: 18,
        uiFontSize: 17,
      ),
    );
    final AppSettings loaded = await repository.load();
    expect(loaded.themePreference, ThemePreference.dark);
    expect(loaded.bodyFontSize, 18);
    expect(loaded.uiFontSize, 17);
  });

  test('旧版设置载荷只有 editorFontSize 时读成正文字号，保存后写新键', () async {
    final Directory settingsRoot = createTempDataRoot();
    addTearDown(() {
      if (settingsRoot.existsSync()) {
        settingsRoot.deleteSync(recursive: true);
      }
    });
    final NotemarkDatabase settingsDb = NotemarkDatabase.openSettings(
      p.join(settingsRoot.path, 'settings.db'),
    );
    addTearDown(settingsDb.close);
    final SqliteAppSettingsRepository repository = SqliteAppSettingsRepository(
      settingsDb,
    );
    const String legacyPayload =
        '{"themePreference":"dark","editorFontSize":19}';
    settingsDb.execute(
      'INSERT INTO user_settings_records(kind, id, ordinal, name, payload, size_bytes) VALUES (?,?,?,?,?,?)',
      <Object?>[
        'app',
        'settings',
        0,
        'app-settings',
        legacyPayload,
        legacyPayload.length,
      ],
    );

    final AppSettings loaded = await repository.load();
    expect(loaded.bodyFontSize, 19);
    expect(loaded.uiFontSize, AppSettings.defaultUiFontSize);
    expect(loaded.themePreference, ThemePreference.dark);

    await repository.save(loaded);
    final dynamic saved = settingsDb.select(
      'SELECT payload FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>['app', 'settings'],
    ).first['payload'];
    expect('$saved', contains('bodyFontSize'));
    expect('$saved', contains('uiFontSize'));
  });

  test('空间会话创建目录', () async {
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final SpaceSession session = SpaceSession.open(
      SpaceDescriptor(
        id: 's1',
        name: '测试空间',
        rootPath: paths.spaceRoot('s1'),
        createdMs: 1,
      ),
      paths,
    );
    addTearDown(session.close);
    expect(Directory(paths.attachmentsDir('s1')).existsSync(), isTrue);
    expect(Directory(paths.spaceRoot('s1')).existsSync(), isTrue);
  });
}
