import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:path/path.dart' as p;

const String _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aKDcAAAAASUVORK5CYII=';

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  setUp(() {
    root = Directory.systemTemp.createTempSync('assistant_media_');
    paths = NotemarkV2PathsImpl(root.path);
    NotemarkDatabase.openSpace(paths.databaseFile('s1')).close();
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('附件 id 解析成入模图片：去重、跳过缺失与非图片，最多 8 张', () async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      for (var i = 0; i < 10; i++) {
        final String fileId = 'img-$i';
        final String localPath = p.join(root.path, '$fileId.png');
        File(localPath).writeAsBytesSync(base64Decode(_png));
        database.execute(
          'INSERT INTO file_objects(id,created_at,local_path,mime_type) '
          'VALUES (?,?,?,?)',
          <Object?>[fileId, 1, localPath, 'image/png'],
        );
      }
      database.execute(
        'INSERT INTO file_objects(id,created_at,local_path,mime_type) '
        'VALUES (?,?,?,?)',
        <Object?>['doc-1', 1, p.join(root.path, 'doc.pdf'), 'application/pdf'],
      );
      final List<AssistantImage> images = await attachmentImagesById(
        database,
        <String>['img-0', 'img-0', for (var i = 1; i < 10; i++) 'img-$i'],
      );
      expect(images, hasLength(8));
      expect(images.first.mimeType, 'image/png');
      expect(images.first.dataBase64, _png);
      // 缺失、非图片与已删除附件被跳过，不影响同一批里的有效图片。
      final List<AssistantImage> filtered = await attachmentImagesById(
        database,
        <String>['missing', 'doc-1', 'img-3'],
      );
      expect(filtered, hasLength(1));
      expect(filtered.single.dataBase64, _png);
    } finally {
      database.close();
    }
  });

  test('图片工具按内容去重、隔离待办关联并分页回传真实字节', () async {
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.fullAccess,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    Future<Map<String, dynamic>> call(
      String name,
      Map<String, dynamic> args,
    ) async =>
        jsonDecode(
              await executor.execute(
                AssistantToolCall(
                  id: 'call',
                  name: name,
                  argumentsJson: jsonEncode(args),
                ),
              ),
            )
            as Map<String, dynamic>;
    final String id =
        (await call('create_note', <String, dynamic>{'title': '图像笔记'}))['id']
            as String;
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      for (var i = 0; i < 11; i++) {
        final String fileId = 'image-${i.toString().padLeft(2, '0')}';
        final String localPath = p.join(root.path, '$fileId.png');
        if (i != 9) File(localPath).writeAsBytesSync(base64Decode(_png));
        database.execute(
          'INSERT INTO file_objects(id,created_at,local_path,mime_type) VALUES (?,?,?,?)',
          <Object?>[fileId, 1, localPath, 'image/png'],
        );
        database.execute(
          'INSERT INTO file_usages(file_id,entity_type,entity_id) VALUES (?,?,?)',
          <Object?>[fileId, i == 10 ? 'todo' : 'content', id],
        );
        if (i == 0) {
          database.execute(
            'INSERT INTO file_usages(file_id,entity_type,entity_id) VALUES (?,?,?)',
            <Object?>[fileId, 'body', id],
          );
        }
      }
    } finally {
      database.close();
    }
    final Map<String, dynamic> first = await call(
      'read_note',
      <String, dynamic>{'id': id},
    );
    expect(first['image_count'], 10);
    expect(first['has_more_images'], isTrue);
    expect(first['next_image_offset'], 8);
    expect(first['__notemark_tool_images__'], hasLength(8));
    expect(
      (first['__notemark_tool_images__'] as List).first['dataBase64'],
      _png,
    );
    final Map<String, dynamic> second = await call(
      'read_note',
      <String, dynamic>{'id': id, 'image_offset': 8},
    );
    expect(second['__notemark_tool_images__'], hasLength(1));
    expect(second['unavailable_images'], <String>['image-09']);
    expect(second['has_more_images'], isFalse);
  });
}
