import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/infrastructure/attachment_service.dart';
import 'package:path/path.dart' as p;

class _MemoryFileRepository implements FileRepository {
  final Map<String, FileObject> objects = <String, FileObject>{};
  final List<FileUsage> usages = <FileUsage>[];

  @override
  Future<FileObject?> findById(String id) async => objects[id];

  @override
  Future<FileObject> register(FileObject file) async {
    objects[file.id] = file;
    return file;
  }

  @override
  Future<void> addUsage(FileUsage usage) async {
    usages.add(usage);
  }

  @override
  Future<void> removeUsage(
    String fileId,
    String entityType,
    String entityId,
  ) async {}
}

void main() {
  late Directory root;

  setUp(() {
    final fixtures = Directory(p.absolute('../../dshtmp'))
      ..createSync(recursive: true);
    root = fixtures.createTempSync('notemark_attachment_');
  });

  tearDown(() {
    try {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  test('导入附件：复制到附件目录并登记文件对象与引用', () async {
    final File source = File(p.join(root.path, '图片.png'));
    await source.writeAsBytes(<int>[1, 2, 3, 4], flush: true);
    final _MemoryFileRepository files = _MemoryFileRepository();
    final String attachmentsDir = p.join(root.path, 'attachments');

    final AttachmentReference reference = await const AttachmentService()
        .importFile(
          sourcePath: source.path,
          attachmentsDir: attachmentsDir,
          files: files,
          entityId: 'doc-1',
          nowMs: 1000,
        );

    expect(reference.fileId, startsWith('file-1000-'));
    expect(reference.name, '图片.png');
    expect(reference.mimeType, 'image/png');
    expect(reference.byteSize, 4);
    expect(reference.localPath, isNotNull);
    expect(File(reference.localPath!).existsSync(), isTrue);
    expect(File(reference.localPath!).readAsBytesSync(), <int>[1, 2, 3, 4]);

    final FileObject? registered = files.objects[reference.fileId];
    expect(registered, isNotNull);
    expect(registered!.localPath, reference.localPath);
    expect(registered.sha256, reference.sha256);
    expect(files.usages.single.fileId, reference.fileId);
    expect(files.usages.single.entityId, 'doc-1');
    expect(files.usages.single.entityType, 'content');
  });

  test('附件不存在时抛出文件系统异常', () async {
    final _MemoryFileRepository files = _MemoryFileRepository();
    await expectLater(
      const AttachmentService().importFile(
        sourcePath: p.join(root.path, 'missing.png'),
        attachmentsDir: p.join(root.path, 'attachments'),
        files: files,
        entityId: 'doc-1',
      ),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('常见媒体扩展映射 MIME 类型', () {
    expect(AttachmentService.mimeTypeOf('a.png'), 'image/png');
    expect(AttachmentService.mimeTypeOf('a.JPG'), 'image/jpeg');
    expect(AttachmentService.mimeTypeOf('a.mp4'), 'video/mp4');
    expect(AttachmentService.mimeTypeOf('a.webm'), 'video/webm');
    expect(AttachmentService.mimeTypeOf('a.pdf'), 'application/pdf');
    expect(AttachmentService.mimeTypeOf('a.bin'), 'application/octet-stream');
  });
  test('剪贴板图片按附件登记，未知后缀也能导入', () async {
    final files = _MemoryFileRepository();
    final image = await const AttachmentService().importBytes(
      bytes: [1, 2, 3],
      name: '截图.png',
      attachmentsDir: p.join(root.path, 'attachments'),
      files: files,
      entityId: 'doc',
    );
    expect(files.objects[image.fileId]?.mimeType, 'image/png');
    expect(files.usages.single.entityId, 'doc');
    expect(File(image.localPath!).readAsBytesSync(), [1, 2, 3]);
    final source = File(p.join(root.path, '数据.custom-format'))
      ..writeAsBytesSync([0, 255]);
    final other = await const AttachmentService().importFile(
      sourcePath: source.path,
      attachmentsDir: p.join(root.path, 'attachments'),
      files: files,
      entityId: 'doc',
    );
    expect(other.name, '数据.custom-format');
    expect(other.mimeType, 'application/octet-stream');
    expect(File(other.localPath!).readAsBytesSync(), [0, 255]);
  });
}
