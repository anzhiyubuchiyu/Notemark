import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

import 'attachment_service.dart';

/// Markdown 文件与空间附件目录之间的桥接。
///
/// 导出时把本地附件复制到 Markdown 同目录的 `assets/` 并改写为相对路径；
/// 导入时把相对路径解析为 Markdown 所在目录下的真实文件，复制到空间附件目录。
class MarkdownAttachmentBridge {
  const MarkdownAttachmentBridge({
    this.attachments = const AttachmentService(),
  });

  final AttachmentService attachments;

  Future<RichTextDocument> prepareForExport(
    RichTextDocument document,
    String markdownPath,
  ) async {
    final Directory assets = Directory(
      p.join(p.dirname(markdownPath), 'assets'),
    );
    final List<BlockNode> blocks = <BlockNode>[];
    for (final BlockNode block in document.blocks.items) {
      if (block is ImageBlockNode) {
        final String? relative = await _exportSource(block.source, assets);
        blocks.add(relative == null ? block : block.copyWith(source: relative));
      } else if (block is FileBlockNode) {
        final String? relative = await _exportSource(block.path, assets);
        blocks.add(relative == null ? block : block.copyWith(path: relative));
      } else {
        blocks.add(block);
      }
    }
    return document.copyWith(blocks: PersistentBlockList(blocks));
  }

  Future<RichTextDocument> importIntoSpace(
    RichTextDocument document,
    String markdownPath, {
    required String attachmentsDir,
    required FileRepository files,
    required String entityId,
  }) async {
    final String baseDir = p.dirname(markdownPath);
    final List<BlockNode> blocks = <BlockNode>[];
    for (final BlockNode block in document.blocks.items) {
      if (block is ImageBlockNode) {
        final String? local = await _importSource(
          block.source,
          baseDir,
          attachmentsDir: attachmentsDir,
          files: files,
          entityId: entityId,
        );
        blocks.add(local == null ? block : block.copyWith(source: local));
      } else if (block is FileBlockNode) {
        final String? local = await _importSource(
          block.path,
          baseDir,
          attachmentsDir: attachmentsDir,
          files: files,
          entityId: entityId,
        );
        blocks.add(local == null ? block : block.copyWith(path: local));
      } else {
        blocks.add(block);
      }
    }
    return document.copyWith(blocks: PersistentBlockList(blocks));
  }

  Future<String?> _exportSource(String source, Directory assets) async {
    final String? path = _resolveLocal(source, null);
    if (path == null || !File(path).existsSync()) {
      return null;
    }
    final sourceFile = File(path);
    final String hash = (await sha256.bind(sourceFile.openRead()).first)
        .toString()
        .substring(0, 8);
    final String name = '$hash-${p.basename(path)}';
    if (!assets.existsSync()) {
      await assets.create(recursive: true);
    }
    final File target = File(p.join(assets.path, name));
    if (!target.existsSync()) {
      await sourceFile.copy(target.path);
    }
    return p.posix.join('assets', name);
  }

  Future<String?> _importSource(
    String source,
    String baseDir, {
    required String attachmentsDir,
    required FileRepository files,
    required String entityId,
  }) async {
    final String? path = _resolveLocal(source, baseDir);
    if (path == null || !File(path).existsSync()) {
      return null;
    }
    final AttachmentReference reference = await attachments.importFile(
      sourcePath: path,
      attachmentsDir: attachmentsDir,
      files: files,
      entityId: entityId,
    );
    return reference.localPath;
  }

  /// 解析本地路径；远端 URL 返回 null，相对路径按 [baseDir] 解析。
  String? _resolveLocal(String source, String? baseDir) {
    final String trimmed = source.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    if (RegExp(r'^https?://', caseSensitive: false).hasMatch(trimmed)) {
      return null;
    }
    if (trimmed.startsWith('file:')) {
      try {
        return Uri.parse(trimmed).toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (p.isAbsolute(trimmed) || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(trimmed)) {
      return trimmed;
    }
    if (baseDir == null) {
      return null;
    }
    String decoded = trimmed;
    try {
      decoded = Uri.decodeFull(trimmed);
    } on FormatException {
      /* 保留含普通百分号的文件名。 */
    }
    return p.normalize(p.join(baseDir, decoded.replaceAll('/', p.separator)));
  }
}
