import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;

/// 附件导入：复制文件到当前空间附件目录，登记文件对象与引用。
class AttachmentService {
  const AttachmentService();

  Future<AttachmentReference> importFile({
    required String sourcePath,
    required String attachmentsDir,
    required FileRepository files,
    required String entityId,
    String entityType = 'content',
    int? nowMs,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) throw FileSystemException('附件不存在', sourcePath);
    final size = await source.length();
    final hash = (await sha256.bind(source.openRead()).first).toString();
    return _store(
      name: p.basename(sourcePath),
      attachmentsDir: attachmentsDir,
      files: files,
      entityId: entityId,
      entityType: entityType,
      nowMs: nowMs,
      byteSize: size,
      hash: hash,
      write: (target) async {
        await source.copy(target.path);
      },
    );
  }

  /// 截图等内存数据使用与磁盘文件相同的登记与引用流程。
  Future<AttachmentReference> importBytes({
    required List<int> bytes,
    required String name,
    required String attachmentsDir,
    required FileRepository files,
    required String entityId,
    String entityType = 'content',
    int? nowMs,
  }) => _store(
    name: p.basename(name),
    attachmentsDir: attachmentsDir,
    files: files,
    entityId: entityId,
    entityType: entityType,
    nowMs: nowMs,
    byteSize: bytes.length,
    hash: sha256.convert(bytes).toString(),
    write: (target) async {
      await target.writeAsBytes(bytes, flush: true);
    },
  );

  Future<AttachmentReference> _store({
    required String name,
    required String attachmentsDir,
    required FileRepository files,
    required String entityId,
    required String entityType,
    required int byteSize,
    required String hash,
    required Future<void> Function(File) write,
    int? nowMs,
  }) async {
    name = _safeName(name);
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final id =
        'file-$now-${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    final directory = await Directory(attachmentsDir).create(recursive: true);
    final target = File(p.join(directory.path, '$id-$name'));
    await write(target);
    final mimeType = mimeTypeOf(name);
    await files.register(
      FileObject(
        id: id,
        createdMs: now,
        localPath: target.path,
        mimeType: mimeType,
        byteSize: byteSize,
        sha256: hash,
      ),
    );
    await files.addUsage(
      FileUsage(fileId: id, entityType: entityType, entityId: entityId),
    );
    return AttachmentReference(
      fileId: id,
      name: name,
      mimeType: mimeType,
      byteSize: byteSize,
      localPath: target.path,
      sha256: hash,
    );
  }

  String _safeName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '附件';
    if (trimmed.length <= 80) return trimmed;
    final extension = p.extension(trimmed);
    final stem = p.basenameWithoutExtension(trimmed);
    final keep = (80 - extension.length).clamp(1, stem.length);
    return '${stem.substring(0, keep)}$extension';
  }

  static String mimeTypeOf(String name) {
    final extension = p.extension(name).toLowerCase().replaceFirst('.', '');
    return switch (extension) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'bmp' => 'image/bmp',
      'svg' => 'image/svg+xml',
      'ico' => 'image/x-icon',
      'tif' || 'tiff' => 'image/tiff',
      'avif' => 'image/avif',
      'heic' => 'image/heic',
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mkv' => 'video/x-matroska',
      'avi' => 'video/x-msvideo',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'flac' => 'audio/flac',
      'ogg' || 'opus' => 'audio/ogg',
      'm4a' => 'audio/mp4',
      'aac' => 'audio/aac',
      'pdf' => 'application/pdf',
      'txt' || 'md' => 'text/plain',
      'json' => 'application/json',
      'zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
  }
}
