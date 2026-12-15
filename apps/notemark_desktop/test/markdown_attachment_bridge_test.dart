import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/infrastructure/markdown_attachment_bridge.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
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
    root = fixtures.createTempSync('notemark_md_attachment_');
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

  test('导出：本地图片与文件复制到 assets 并改写为相对路径', () async {
    final File image = File(p.join(root.path, 'cover.png'));
    await image.writeAsBytes(<int>[9, 8, 7], flush: true);
    final File video = File(p.join(root.path, 'demo.mp4'));
    await video.writeAsBytes(<int>[1, 2, 3], flush: true);
    final String markdownPath = p.join(root.path, 'notes', 'doc.md');
    await Directory(p.dirname(markdownPath)).create(recursive: true);

    final RichTextDocument document = RichTextDocument.of(<BlockNode>[
      ImageBlockNode(id: 'img', source: image.path, alt: '封面'),
      FileBlockNode(id: 'vid', name: '演示.mp4', path: video.path),
    ]);

    final RichTextDocument prepared = await const MarkdownAttachmentBridge()
        .prepareForExport(document, markdownPath);
    final ImageBlockNode exportedImage = prepared.blockAt(0) as ImageBlockNode;
    final FileBlockNode exportedVideo = prepared.blockAt(1) as FileBlockNode;

    expect(exportedImage.source, startsWith('assets/'));
    expect(exportedVideo.path, startsWith('assets/'));
    expect(
      File(p.join(p.dirname(markdownPath), exportedImage.source)).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(p.dirname(markdownPath), exportedVideo.path)).existsSync(),
      isTrue,
    );

    final String markdown = const MarkdownCodec().encode(prepared);
    expect(markdown, contains('assets/'));
    expect(markdown, contains('::file['));
  });

  test('导入：相对路径解析到 Markdown 同目录并复制到空间附件目录', () async {
    final Directory mdDir = Directory(p.join(root.path, 'imported'))
      ..createSync(recursive: true);
    final File image = File(p.join(mdDir.path, 'assets', 'cover.png'));
    await image.parent.create(recursive: true);
    await image.writeAsBytes(<int>[4, 5, 6], flush: true);
    final String markdownPath = p.join(mdDir.path, 'doc.md');

    final RichTextDocument document = RichTextDocument.of(<BlockNode>[
      const ImageBlockNode(id: 'img', source: 'assets/cover.png', alt: '封面'),
    ]);
    final _MemoryFileRepository files = _MemoryFileRepository();
    final String attachmentsDir = p.join(root.path, 'space', 'attachments');

    final RichTextDocument imported = await const MarkdownAttachmentBridge()
        .importIntoSpace(
          document,
          markdownPath,
          attachmentsDir: attachmentsDir,
          files: files,
          entityId: 'doc-1',
        );

    final ImageBlockNode importedImage = imported.blockAt(0) as ImageBlockNode;
    expect(importedImage.source, startsWith(attachmentsDir));
    expect(File(importedImage.source).existsSync(), isTrue);
    expect(File(importedImage.source).readAsBytesSync(), <int>[4, 5, 6]);
    expect(files.usages.single.entityId, 'doc-1');
  });

  test('导入：远端 URL 保持不变', () async {
    final RichTextDocument document = RichTextDocument.of(<BlockNode>[
      const ImageBlockNode(id: 'img', source: 'https://example.com/a.png'),
    ]);
    final RichTextDocument imported = await const MarkdownAttachmentBridge()
        .importIntoSpace(
          document,
          p.join(root.path, 'doc.md'),
          attachmentsDir: p.join(root.path, 'attachments'),
          files: _MemoryFileRepository(),
          entityId: 'doc-1',
        );
    expect(
      (imported.blockAt(0) as ImageBlockNode).source,
      'https://example.com/a.png',
    );
  });
  test('导入含中文、空格和括号的百分号编码附件路径', () async {
    final asset = File(p.join(root.path, 'assets', '封面 (最终).png'));
    await asset.parent.create(recursive: true);
    await asset.writeAsBytes([2, 4, 6]);
    final files = _MemoryFileRepository();
    final document = RichTextDocument.of([
      ImageBlockNode(
        id: 'img',
        source: 'assets/${Uri.encodeComponent('封面 (最终).png')}',
      ),
    ]);
    final imported = await const MarkdownAttachmentBridge().importIntoSpace(
      document,
      p.join(root.path, 'doc.md'),
      attachmentsDir: p.join(root.path, 'attachments'),
      files: files,
      entityId: 'doc',
    );
    final image = imported.blockAt(0) as ImageBlockNode;
    expect(File(image.source).readAsBytesSync(), [2, 4, 6]);
    expect(files.objects.length, 1);
  });
}
