import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_extended_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return (root: root, paths: paths);
  }

  DesktopToolExecutor executorFor(
    ({Directory root, NotemarkV2PathsImpl paths}) space, {
    String? conversationId,
  }) => DesktopToolExecutor(
    paths: space.paths,
    spaceId: 's1',
    conversationId: conversationId,
    allowWrites: true,
    mode: AssistantPermissionMode.acceptEdits,
    clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
  );

  Future<String> raw(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) => executor.execute(
    AssistantToolCall(id: 'call', name: name, argumentsJson: jsonEncode(args)),
  );

  Future<Map<String, dynamic>> call(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) async =>
      jsonDecode(await raw(executor, name, args)) as Map<String, dynamic>;

  test('文档大纲与文本替换', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = executorFor(space);
    final Map<String, dynamic> note = await call(executor, 'create_note', {
      'title': '大纲笔记',
      'body': '# 一级\n## 二级\n正文内容',
    });
    final String id = note['id'] as String;

    final Map<String, dynamic> outline = await call(
      executor,
      'read_content_outline',
      <String, dynamic>{'id': id},
    );
    expect(outline['outline'], hasLength(2));

    final Map<String, dynamic> replaced = await call(executor, 'replace_text', {
      'id': id,
      'oldText': '正文内容',
      'newText': '替换后',
    });
    expect(replaced['changed'], isTrue);
    final Map<String, dynamic> read = await call(
      executor,
      'read_note',
      <String, dynamic>{'id': id},
    );
    expect(read['body'], contains('替换后'));
    expect(read['body'], contains('一级'));
  });

  test('任务、标签与链接工具', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = executorFor(space);
    final Map<String, dynamic> noteA = await call(executor, 'create_note', {
      'title': 'A',
    });
    final Map<String, dynamic> noteB = await call(executor, 'create_note', {
      'title': 'B',
    });
    final String idA = noteA['id'] as String;
    final String idB = noteB['id'] as String;

    final Map<String, dynamic> todo = await call(executor, 'create_todo', {
      'title': '待办',
    });
    final String todoId = todo['id'] as String;
    final Map<String, dynamic> updatedTodo = await call(
      executor,
      'todo_update',
      {'id': todoId, 'title': '改标题', 'completed': true},
    );
    expect(updatedTodo['title'], '改标题');
    expect(updatedTodo['completed'], isTrue);

    final Map<String, dynamic> tag = await call(executor, 'create_tag', {
      'name': '重要',
    });
    final String tagId = tag['id'] as String;
    final Map<String, dynamic> attached = await call(executor, 'assign_tag', {
      'entityId': idA,
      'tagId': tagId,
    });
    expect(attached['attached'], isTrue);
    final Map<String, dynamic> detached = await call(executor, 'remove_tag', {
      'entityId': idA,
      'tagId': tagId,
    });
    expect(detached['attached'], isFalse);

    final Map<String, dynamic> linked = await call(executor, 'create_link', {
      'sourceId': idA,
      'targetId': idB,
    });
    expect(linked['linked'], isTrue);
    final Map<String, dynamic> links = await call(
      executor,
      'search_links',
      <String, dynamic>{'id': idA},
    );
    expect(links['outgoing'], hasLength(1));
    expect(links['backlinks'], isEmpty);
    await call(executor, 'delete_link', {'sourceId': idA, 'targetId': idB});
    final Map<String, dynamic> afterDelete = await call(
      executor,
      'search_links',
      <String, dynamic>{'id': idA},
    );
    expect(afterDelete['outgoing'], isEmpty);
  });

  test('批量更新待办按真实命中计数，全部缺失时返回结构化失败', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = executorFor(space);
    final String first =
        (await call(executor, 'create_todo', <String, dynamic>{
              'title': '第一条',
            }))['id']
            as String;
    final String second =
        (await call(executor, 'create_todo', <String, dynamic>{
              'title': '第二条',
            }))['id']
            as String;

    final Map<String, dynamic> partial = await call(
      executor,
      'todo_update',
      <String, dynamic>{
        'ids': <String>[first, first, second, 'missing-todo'],
        'completed': true,
      },
    );
    expect(partial['ok'], isTrue);
    expect(partial['updated'], 2);
    expect(partial['missing'], <String>['missing-todo']);

    final Map<String, dynamic> missing = await call(
      executor,
      'todo_update',
      <String, dynamic>{
        'ids': <String>['missing-a', 'missing-b'],
        'completed': false,
      },
    );
    expect(missing['ok'], isFalse);
    expect(missing['code'], 'missing_todo');
    expect(missing['retriable'], isFalse);
    expect(missing['missing'], <String>['missing-a', 'missing-b']);
  });

  test('会话工具与失败提示', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = executorFor(space);
    final Map<String, dynamic> created = await call(
      executor,
      'create_conversation',
      {'title': '新主题'},
    );
    final String conversationId = created['id'] as String;

    final List<dynamic> found =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'search',
                  name: 'search_conversations',
                  argumentsJson: '{"query":"新主题"}',
                ),
              ),
            )
            as List<dynamic>;
    expect(found, hasLength(1));

    await call(executor, 'rename_conversation', {
      'id': conversationId,
      'title': '改名后',
    });
    final List<dynamic> renamed =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'search2',
                  name: 'search_conversations',
                  argumentsJson: '{"query":"改名后"}',
                ),
              ),
            )
            as List<dynamic>;
    expect(renamed, hasLength(1));
  });

  test('搜索按类型下推：知识库只出文档，笔记搜索尊重 limit', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = executorFor(space);
    await call(executor, 'create_library_item', {
      'title': '会议纪要',
      'body': '季度目标',
    });
    for (int index = 0; index < 3; index += 1) {
      await call(executor, 'create_note', {
        'title': '随手记 $index',
        'body': '季度目标备忘',
      });
    }

    final List<dynamic> libraryHits =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'sl',
                  name: 'search_library',
                  argumentsJson: '{"query":"季度目标"}',
                ),
              ),
            )
            as List<dynamic>;
    // 知识库搜索不应把命中同一关键词的笔记带出来。
    expect(libraryHits, hasLength(1));
    expect((libraryHits.single as Map<String, dynamic>)['title'], '会议纪要');

    final List<dynamic> limitedNotes =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'sn',
                  name: 'search_notes',
                  argumentsJson: '{"query":"季度目标","limit":2}',
                ),
              ),
            )
            as List<dynamic>;
    // limit 必须真正生效，而不是固定返回全部命中。
    expect(limitedNotes, hasLength(2));
  });

  test('富文本块 JSON 正文也能得到大纲', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    // 富文本正文的存储格式是块 JSON；大纲必须按块结构解析，而不是按 # 扫行。
    await SqliteContentRepository(database).insert(
      const ContentEntity(
        id: 'rich-doc',
        kind: ContentKind.document,
        title: '结构化文档',
        createdMs: 1,
        updatedMs: 1,
      ),
      body: const ContentBody(
        contentId: 'rich-doc',
        body:
            '{"version":1,"blocks":['
            '{"type":"heading1","inlines":[{"text":"总览"}]},'
            '{"type":"paragraph","inlines":[{"text":"正文"}]},'
            '{"type":"heading2","inlines":[{"text":"细节"}]}]}',
        format: ContentFormats.richTextJson,
        updatedMs: 1,
      ),
    );
    database.close();
    final DesktopToolExecutor executor = executorFor(space);
    final Map<String, dynamic> outline = await call(
      executor,
      'read_content_outline',
      <String, dynamic>{'id': 'rich-doc'},
    );
    final List<dynamic> entries = outline['outline'] as List<dynamic>;
    expect(entries, hasLength(2));
    expect((entries[0] as Map<String, dynamic>)['level'], 1);
    expect((entries[0] as Map<String, dynamic>)['title'], '总览');
    expect((entries[1] as Map<String, dynamic>)['level'], 2);
    expect((entries[1] as Map<String, dynamic>)['title'], '细节');
  });

  test('删文件夹把子项上提到父级，移动校验目标必须是文件夹', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final SqliteContentRepository repository = SqliteContentRepository(
      database,
    );
    await repository.insert(
      const ContentEntity(
        id: 'folder-outer',
        kind: ContentKind.folder,
        title: '外层',
        createdMs: 1,
        updatedMs: 1,
      ),
    );
    await repository.insert(
      const ContentEntity(
        id: 'folder-inner',
        kind: ContentKind.folder,
        title: '内层',
        parentId: 'folder-outer',
        createdMs: 1,
        updatedMs: 1,
      ),
    );
    await repository.insert(
      const ContentEntity(
        id: 'doc-in-folder',
        kind: ContentKind.document,
        title: '子文档',
        parentId: 'folder-inner',
        createdMs: 1,
        updatedMs: 1,
      ),
    );
    database.close();
    final DesktopToolExecutor executor = executorFor(space);

    // 目标必须是文件夹：指向文档时拒绝，不能把 parent_id 指向任意内容。
    final String rejected = await raw(
      executor,
      'move_content',
      <String, dynamic>{'id': 'doc-in-folder', 'parentId': 'doc-in-folder'},
    );
    expect(rejected, contains('目标不是文件夹'));

    // 指向不存在的文件夹同样拒绝。
    final String missing = await raw(
      executor,
      'move_content',
      <String, dynamic>{'id': 'doc-in-folder', 'parentId': 'nope'},
    );
    expect(missing, contains('目标文件夹不存在'));

    await call(executor, 'delete_content', <String, dynamic>{
      'id': 'folder-inner',
    });
    final Map<String, dynamic> library = await call(
      executor,
      'read_library_items',
      <String, dynamic>{},
    );
    final List<dynamic> items = library['items'] as List<dynamic>;
    final Map<String, dynamic> child =
        items.firstWhere(
              (dynamic item) =>
                  (item as Map<String, dynamic>)['id'] == 'doc-in-folder',
            )
            as Map<String, dynamic>;
    // 子项被上提到外层文件夹，而不是留在已删除的内层下变成孤儿。
    expect(child['parentId'], 'folder-outer');
    // 文件夹随列表一起返回，模型才拿得到可移动的目标 id。
    final List<dynamic> folders = library['folders'] as List<dynamic>;
    expect(
      folders.map((dynamic it) => (it as Map<String, dynamic>)['id']),
      contains('folder-outer'),
    );
    expect(
      folders.map((dynamic it) => (it as Map<String, dynamic>)['id']),
      isNot(contains('folder-inner')),
    );
  });
}
