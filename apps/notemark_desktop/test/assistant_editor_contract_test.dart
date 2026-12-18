import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/active_editor_bridge.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  Future<
    ({
      NotemarkV2PathsImpl paths,
      NotemarkDatabase db,
      SqliteContentRepository content,
    })
  >
  fixture({String? body, String format = ContentFormats.markdown}) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'assistant_contract_',
    );
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase db = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    addTearDown(() {
      db.close();
      root.deleteSync(recursive: true);
    });
    final SqliteContentRepository content = SqliteContentRepository(db);
    await content.insert(
      const ContentEntity(
        id: 'd1',
        kind: ContentKind.document,
        title: '测试文档',
        createdMs: 1,
        updatedMs: 1,
      ),
      body: ContentBody(
        contentId: 'd1',
        body: body ?? '原文',
        format: format,
        updatedMs: 1,
      ),
    );
    await SqliteAssistantRepository(
      db,
    ).createConversation(id: 'c1', title: '测试会话', nowMs: 1);
    return (paths: paths, db: db, content: content);
  }

  Future<String> call(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) => executor.execute(
    AssistantToolCall(id: 'call', name: name, argumentsJson: jsonEncode(args)),
  );
  Future<Map<String, dynamic>> jsonCall(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) async =>
      jsonDecode(await call(executor, name, args)) as Map<String, dynamic>;

  for (final AssistantPermissionMode mode in <AssistantPermissionMode>[
    AssistantPermissionMode.readonly,
    AssistantPermissionMode.acceptEdits,
  ]) {
    test('${mode.wireName} 拦截所有已有写工具及别名', () async {
      final space = await fixture();
      final executor = DesktopToolExecutor(
        paths: space.paths,
        spaceId: 's1',
        allowWrites: mode == AssistantPermissionMode.readonly,
        mode: mode,
      );
      for (final String name in <String>[
        'insert_block',
        'delete_block',
        'move_block',
        'write_notes',
        'apply_patch',
        'replace_text',
        'insert_attachment',
        'move_file',
        'delete_file',
      ]) {
        expect(
          await call(executor, name, <String, dynamic>{}),
          contains('未授权'),
          reason: name,
        );
      }
      expect((await space.content.readBody('d1'))!.body, '原文');
    });
  }

  test('JSON 块移动插入删除保持原块、格式和文档元数据', () async {
    final RichTextDocument doc = const MarkdownCodec().decode(
      '# 标题\n\n```dart\nline1\n\nline2\n```\n\n![图](notemark-attachment://image)',
    );
    final String original = const RichTextJsonCodec().encode(doc);
    final space = await fixture(
      body: original,
      format: ContentFormats.richTextJson,
    );
    final executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
    );
    await jsonCall(executor, 'move_block', <String, dynamic>{
      'id': 'd1',
      'from': 1,
      'to': 0,
    });
    ContentBody stored = (await space.content.readBody('d1'))!;
    expect(stored.format, ContentFormats.richTextJson);
    RichTextDocument after = const RichTextJsonCodec().decode(stored.body);
    expect(after.blockAt(0).toJson(), doc.blockAt(1).toJson());
    expect(after.blockAt(1).toJson(), doc.blockAt(0).toJson());
    await jsonCall(executor, 'insert_block', <String, dynamic>{
      'id': 'd1',
      'index': 1,
      'text': '**新增**',
    });
    await jsonCall(executor, 'delete_block', <String, dynamic>{
      'id': 'd1',
      'index': 1,
    });
    stored = (await space.content.readBody('d1'))!;
    after = const RichTextJsonCodec().decode(stored.body);
    expect(after.blockAt(0).toJson(), doc.blockAt(1).toJson());
    expect(after.blockAt(2).toJson(), doc.blockAt(2).toJson());
    final String invalid = await call(
      executor,
      'delete_block',
      <String, dynamic>{'id': 'd1', 'index': 99},
    );
    expect(invalid, contains('超出范围'));
    expect((await space.content.readBody('d1'))!.body, stored.body);
  });

  test('JSON 文本替换不搜索序列化键且保留未改块与原格式', () async {
    final RichTextDocument original = const MarkdownCodec().decode(
      '# 标题\n\n```dart\n旧代码\n```\n\n![图](notemark-attachment://image)',
    );
    final space = await fixture(
      body: const RichTextJsonCodec().encode(original),
      format: ContentFormats.richTextJson,
    );
    final executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
    );
    expect(
      await call(executor, 'replace_text', <String, dynamic>{
        'id': 'd1',
        'oldText': 'blocks',
        'newText': '坏字段',
        'all': true,
      }),
      contains('未找到匹配'),
    );
    await jsonCall(executor, 'replace_text', <String, dynamic>{
      'id': 'd1',
      'oldText': '旧代码',
      'newText': '新代码',
      'all': true,
    });
    final ContentBody stored = (await space.content.readBody('d1'))!;
    expect(stored.format, ContentFormats.richTextJson);
    final after = const RichTextJsonCodec().decode(stored.body);
    expect(after.blockAt(0).toJson(), original.blockAt(0).toJson());
    expect(after.blockAt(1).plainText, '新代码');
    expect(after.blockAt(2).toJson(), original.blockAt(2).toJson());
    expect(
      await call(executor, 'insert_block', <String, dynamic>{
        'id': 'd1',
        'index': 1,
        'text': '过期',
        'snapshot_token': 'old',
      }),
      contains('快照已变化'),
    );
    expect((await space.content.readBody('d1'))!.body, stored.body);
  });

  test('空白正文删除最后块始终保留合法编辑器文档', () async {
    final space = await fixture(body: '');
    final executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
    );
    final deleted = await jsonCall(executor, 'delete_block', <String, dynamic>{
      'id': 'd1',
      'index': 0,
    });
    expect(deleted['blocks'], 1);
    expect((await space.content.readBody('d1'))!.body.trim(), isEmpty);
  });

  test('读取实时未保存块与 UTF-16 选区，按空间隔离且支持分页', () async {
    final space = await fixture();
    final controller = NotemarkRichTextController(
      document: const MarkdownCodec().decode('未保存😀\n\n第二块'),
    );
    controller.setCaret(0, 5);
    final unregister = activeEditorBridge.register(
      spaceId: 's1',
      contentId: 'd1',
      controller: controller,
    );
    addTearDown(() {
      unregister();
      controller.dispose();
    });
    final executor = DesktopToolExecutor(paths: space.paths, spaceId: 's1');
    final editor = await jsonCall(
      executor,
      'read_library_editor',
      <String, dynamic>{
        'id': 'd1',
        'scope': 'document',
        'offset': 0,
        'limit': 1,
      },
    );
    expect(editor['body'], contains('未保存😀'));
    expect((editor['selection'] as Map)['anchor']['offset'], 5);
    expect((editor['blocks'] as List).length, 1);
    expect(editor['source'], 'editor');
    expect(editor['hasMore'], isTrue);
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 3), DocumentPosition(0, 5)),
    );
    final selected = await jsonCall(
      executor,
      'read_library_editor',
      <String, dynamic>{'id': 'd1', 'scope': 'selection'},
    );
    expect(selected['body'], '😀');
    expect(selected['selectedText'], '😀');
    expect(activeEditorBridge.read('s2', 'd1'), isNull);
    expect((await space.content.readBody('d1'))!.body, '原文');
  });

  test('注册替换后旧注销闭包不移除新编辑器，且只读桥禁止应用', () {
    final bridge = ActiveEditorBridge();
    final first = NotemarkRichTextController();
    final second = NotemarkRichTextController(readOnly: true);
    final oldDetach = bridge.register(
      spaceId: 's1',
      contentId: 'd1',
      controller: first,
    );
    final detach = bridge.register(
      spaceId: 's1',
      contentId: 'd1',
      controller: second,
    );
    oldDetach();
    final snapshot = bridge.read('s1', 'd1')!;
    expect(snapshot.readOnly, isTrue);
    expect(
      bridge.apply(
        spaceId: 's1',
        contentId: 'd1',
        expectedSnapshotToken: snapshot.snapshotToken,
        document: const MarkdownCodec().decode('不写'),
      ),
      isFalse,
    );
    detach();
    expect(bridge.read('s1', 'd1'), isNull);
    first.dispose();
    second.dispose();
  });
}
