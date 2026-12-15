import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

/// 自动双链的解析规则：知识库文档里的站内链接按标题 / 文件名 / 路径末段匹配。
void main() {
  late Directory root;
  late NotemarkDatabase database;
  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.sqlite'));
  });
  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });

  /// 写入一条内容：默认是知识库文档（document），[kind] 决定文档还是笔记。
  void content(
    String id,
    String title, {
    String body = '',
    ContentKind kind = ContentKind.document,
  }) {
    database.execute(
      'INSERT INTO content_rows(id,kind,title,created_ms,updated_ms) VALUES (?,?,?,1,1)',
      <Object?>[id, kind.wireName, title],
    );
    database.execute(
      'INSERT INTO content_body_rows(content_id,body,format,updated_ms) VALUES (?,?,?,1)',
      <Object?>[id, body, ContentFormats.markdown],
    );
  }

  /// 重建索引并返回自动产生的 body 边（源 → 目标）。
  Future<List<(String, String)>> rebuild() async {
    final KnowledgeStore store = KnowledgeStore(database);
    await store.rebuildLinks();
    final KnowledgeSnapshot snapshot = await store.snapshot();
    return <(String, String)>[
      for (final ContentLink link in snapshot.links)
        if (link.kind == 'body') (link.sourceId, link.targetId),
    ];
  }

  test('知识库文档里的 .md 链接按文件名建立双链', () async {
    content('doc-a', '甲', body: '[乙](乙.md)\n[丙](丙.markdown)');
    content('doc-b', '乙');
    content('doc-c', '丙');
    expect(await rebuild(), <(String, String)>[
      ('doc-a', 'doc-b'),
      ('doc-a', 'doc-c'),
    ]);
  });

  test('相对路径与多级路径只按路径末段匹配', () async {
    content('doc-a', '甲', body: '[乙](../乙.md)\n[乙](./乙.md)\n[乙](sub/目录/乙.md)');
    content('doc-b', '乙');
    expect(await rebuild(), <(String, String)>[('doc-a', 'doc-b')]);
  });

  test('带锚点与小节的链接去掉片段后匹配', () async {
    content('doc-a', '甲', body: '[[乙#小节]]\n[乙](乙.md#小节)');
    content('doc-b', '乙');
    expect(await rebuild(), <(String, String)>[('doc-a', 'doc-b')]);
  });

  test('URL 编码的中文文件名解码后匹配', () async {
    content('doc-a', '甲', body: '[中文](%E4%B8%AD%E6%96%87.md)');
    content('doc-b', '中文');
    expect(await rebuild(), <(String, String)>[('doc-a', 'doc-b')]);
  });

  test('notemark 内部链接与 documents 前缀按 id 匹配', () async {
    content(
      'doc-a',
      '甲',
      body: '[乙](notemark://documents/doc-b)\n[乙](documents/doc-b)',
    );
    content('doc-b', '乙');
    expect(await rebuild(), <(String, String)>[('doc-a', 'doc-b')]);
  });

  test('markdown 链接的标题部分不参与匹配', () async {
    content('doc-a', '甲', body: '[乙](乙.md "乙的标题")');
    content('doc-b', '乙');
    expect(await rebuild(), <(String, String)>[('doc-a', 'doc-b')]);
  });

  test('同名内容不建立双链', () async {
    content('doc-a', '甲', body: '[[同名]]\n[同名](同名.md)');
    content('doc-b', '同名');
    content('doc-c', '同名');
    expect(await rebuild(), isEmpty);
  });

  test('外部链接与纯锚点不参与索引', () async {
    content(
      'doc-a',
      '甲',
      body: '[外部](https://example.com)\n[锚](#小节)\n![图](图.md)',
    );
    content('doc-b', '图');
    expect(await rebuild(), isEmpty);
  });

  test('笔记与知识库文档双向建边', () async {
    content('note-a', '笔记甲', kind: ContentKind.note, body: '[乙](乙.md)');
    content('doc-b', '乙', body: '[[笔记甲]]');
    expect(await rebuild(), <(String, String)>[
      ('doc-b', 'note-a'),
      ('note-a', 'doc-b'),
    ]);
  });

  test('只替换自动 body 链接，手工链接保留', () async {
    content('doc-a', '甲', body: '[[乙]]');
    content('doc-b', '乙');
    database.execute(
      "INSERT INTO links(source_id,target_id,kind,created_ms) VALUES ('doc-b','doc-a','reference',1)",
    );
    expect(await rebuild(), <(String, String)>[('doc-a', 'doc-b')]);
    final KnowledgeSnapshot snapshot = await KnowledgeStore(
      database,
    ).snapshot();
    expect(
      snapshot.links.map((link) => link.kind),
      containsAll(<String>['body', 'reference']),
    );
  });
}
