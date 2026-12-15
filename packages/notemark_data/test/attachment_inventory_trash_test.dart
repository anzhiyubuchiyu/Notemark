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
  late AttachmentInventory inventory;

  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    content = SqliteContentRepository(database);
    inventory = AttachmentInventory(database);
  });

  tearDown(() {
    database.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<String> registerFile(String name) async {
    final Directory attachments = Directory(
      p.join(root.path, 'attachments'),
    )..createSync(recursive: true);
    final File file = File(p.join(attachments.path, name));
    await file.writeAsString('data');
    final String id = 'file-$name';
    await SqliteFileRepository(database).register(
      FileObject(
        id: id,
        createdMs: 10,
        localPath: file.path,
        byteSize: 4,
        mimeType: 'image/png',
      ),
    );
    return file.path;
  }

  test('只被回收站内容引用的附件不算未引用，清理不会删掉磁盘文件', () async {
    final String path = await registerFile('a.png');
    await content.insert(
      ContentEntity(
        id: 'd1',
        kind: ContentKind.document,
        title: '旅行计划',
        createdMs: 10,
        updatedMs: 100,
      ),
      body: ContentBody(
        contentId: 'd1',
        body: '![图](attachments/a.png)',
        updatedMs: 100,
      ),
    );
    await content.softDelete('d1', deletedAtMs: 500);

    final List<AttachmentInventoryItem> items = inventory.scan();
    expect(items, hasLength(1));
    expect(items.single.unreferenced, isFalse);
    expect(File(path).existsSync(), isTrue);
  });

  test('已删除内容不作为可跳转的引用来源展示', () async {
    await registerFile('a.png');
    await content.insert(
      ContentEntity(
        id: 'd1',
        kind: ContentKind.document,
        title: '旅行计划',
        createdMs: 10,
        updatedMs: 100,
      ),
      body: ContentBody(
        contentId: 'd1',
        body: '![图](attachments/a.png)',
        updatedMs: 100,
      ),
    );
    database.execute(
      'UPDATE content_rows SET deleted_at=? WHERE id=?',
      <Object?>[500, 'd1'],
    );

    final AttachmentInventoryItem item = inventory.scan().single;
    expect(
      item.references.map((FileUsage usage) => usage.entityId),
      contains('d1'),
    );
    expect(item.entityTitles.containsKey('d1'), isFalse);
  });

  test('恢复后附件重新出现在引用来源里', () async {
    await registerFile('a.png');
    await content.insert(
      ContentEntity(
        id: 'd1',
        kind: ContentKind.document,
        title: '旅行计划',
        createdMs: 10,
        updatedMs: 100,
      ),
      body: ContentBody(
        contentId: 'd1',
        body: '![图](attachments/a.png)',
        updatedMs: 100,
      ),
    );
    await content.softDelete('d1', deletedAtMs: 500);
    await content.restore('d1', updatedAtMs: 900);

    final AttachmentInventoryItem item = inventory.scan().single;
    expect(item.unreferenced, isFalse);
    expect(item.entityTitles['d1'], '旅行计划');
  });
}
