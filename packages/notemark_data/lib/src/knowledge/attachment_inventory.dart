import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;
import '../database/database.dart';

class AttachmentInventoryItem {
  const AttachmentInventoryItem({
    required this.file,
    required this.references,
    required this.missing,
    this.entityTitles = const <String, String>{},
    this.entityKinds = const <String, String>{},
  });
  final FileObject file;
  final List<FileUsage> references;
  final bool missing;

  /// 引用来源 id → 内容标题；用于页面展示引用来源。
  final Map<String, String> entityTitles;

  /// 引用来源 id → 内容 kind；用于页面展示“文档 / 笔记 / 文本”标签。
  final Map<String, String> entityKinds;

  bool get unreferenced => references.isEmpty;
}

/// 扫描真实正文和待办关联；任何正文仍引用的文件都不可清理。
///
/// 回收站里的内容同样参与匹配：它们的正文还在库里等待恢复，若判为未引用，
/// 清理就会删掉磁盘文件，恢复后留下一堆断链。
class AttachmentInventory {
  AttachmentInventory(this.database);
  final NotemarkDatabase database;

  List<AttachmentInventoryItem> scan({
    bool repairIndex = true,
    Map<String, List<String>> additionalBodies = const {},
  }) {
    final List<FileObject> files = <FileObject>[
      for (final row in database.select(
        'SELECT * FROM file_objects WHERE deleted_at IS NULL ORDER BY created_at DESC',
      ))
        FileObject(
          id: row['id'] as String,
          createdMs: row['created_at'] as int,
          localPath: row['local_path'] as String?,

          mimeType: row['mime_type'] as String?,
          byteSize: row['byte_size'] as int?,
          sha256: row['sha256'] as String?,
        ),
    ];
    final Map<String, String> entityTitles = <String, String>{};
    final Map<String, String> entityKinds = <String, String>{};
    final Map<String, List<FileUsage>> bodyReferences =
        <String, List<FileUsage>>{};
    for (final row in database.select(
      'SELECT c.id,c.kind,c.title,c.metadata_json,c.deleted_at,'
      "COALESCE(b.body,'') AS body,"
      "COALESCE((SELECT cover_file_id FROM document_rows WHERE id=c.id),'') AS cover_file_id "
      'FROM content_rows c LEFT JOIN content_body_rows b ON b.content_id=c.id ',
    )) {
      final String id = row['id'] as String;
      // 已删除内容只参与引用判定，不作为可跳转的引用来源展示。
      if (row['deleted_at'] == null) {
        entityTitles[id] = row['title'] as String;
        entityKinds[id] = row['kind'] as String;
      }
      final String body = row['body'] as String;
      final List<String> values = <String>[row['cover_file_id'] as String];
      void strings(Object? value) {
        if (value is String) {
          values.add(value);
        } else if (value is List) {
          for (final item in value) {
            strings(item);
          }
        } else if (value is Map) {
          for (final item in value.values) {
            strings(item);
          }
        }
      }

      void collect(String source, {required bool markdownFallback}) {
        try {
          strings(jsonDecode(source));
        } on FormatException {
          // 非 JSON 正文按原文与 Markdown 链接路径参与匹配。
          values.add(source);
          if (markdownFallback) {
            values.addAll(_markdownReferencePaths(source));
          }
        }
      }

      collect(row['metadata_json'] as String, markdownFallback: false);
      collect(body, markdownFallback: true);
      for (final pending in additionalBodies[id] ?? const <String>[]) {
        collect(pending, markdownFallback: true);
      }
      final List<String> decoded = values.map(_normalizeReference).toList();
      for (final file in files) {
        final String local = file.localPath == null
            ? ''
            : _normalizeReference(file.localPath!);
        final String fileName = local.isEmpty
            ? ''
            : p.basename(local).toLowerCase();
        if (decoded.any(
          (value) => _referencesFile(value, file, local, fileName),
        )) {
          (bodyReferences[file.id] ??= <FileUsage>[]).add(
            FileUsage(fileId: file.id, entityType: 'body', entityId: id),
          );
        }
      }
    }
    if (repairIndex) {
      database.transaction(() {
        database.execute(
          "DELETE FROM file_usages WHERE entity_type IN ('body','content','todo')",
        );
        database.execute(
          "INSERT OR IGNORE INTO file_usages(file_id,entity_type,entity_id) SELECT file_id,'todo',task_node_id FROM task_node_files",
        );
        for (final usages in bodyReferences.values) {
          for (final usage in usages) {
            database.execute(
              'INSERT OR IGNORE INTO file_usages(file_id,entity_type,entity_id) VALUES (?,?,?)',
              <Object?>[usage.fileId, usage.entityType, usage.entityId],
            );
          }
        }
      });
    }
    final Map<String, List<FileUsage>> usages = <String, List<FileUsage>>{};
    for (final row in database.select(
      "SELECT file_id,entity_type,entity_id FROM file_usages WHERE entity_type NOT IN ('body','content','todo')",
    )) {
      (usages[row['file_id'] as String] ??= <FileUsage>[]).add(
        FileUsage(
          fileId: row['file_id'] as String,
          entityType: row['entity_type'] as String,
          entityId: row['entity_id'] as String,
        ),
      );
    }
    for (final row in database.select(
      'SELECT file_id,task_node_id FROM task_node_files',
    )) {
      (usages[row['file_id'] as String] ??= <FileUsage>[]).add(
        FileUsage(
          fileId: row['file_id'] as String,
          entityType: 'todo',
          entityId: row['task_node_id'] as String,
        ),
      );
    }
    return <AttachmentInventoryItem>[
      for (final file in files)
        AttachmentInventoryItem(
          file: file,
          missing:
              file.localPath == null || !File(file.localPath!).existsSync(),
          entityTitles: entityTitles,
          entityKinds: entityKinds,
          references: <FileUsage>[
            ...?usages[file.id],
            ...?bodyReferences[file.id],
          ],
        ),
    ];
  }

  Future<void> deleteUnreferenced(
    String id, {
    required String attachmentsDir,
    required int now,
    Map<String, List<String>> additionalBodies = const {},
  }) async {
    final AttachmentInventoryItem? item = scan(
      additionalBodies: additionalBodies,
    ).where((item) => item.file.id == id).firstOrNull;
    if (item == null) throw StateError('附件已不存在。');
    if (!item.unreferenced) throw StateError('附件仍被正文或关联资料引用，不能删除。');
    final String? path = item.file.localPath;
    if (path != null && File(path).existsSync()) {
      final String root = p.normalize(p.absolute(attachmentsDir));
      final String target = p.normalize(p.absolute(path));
      if (!p.isWithin(root, target)) throw StateError('附件文件不在当前空间附件目录内。');
      await File(target).delete();
    }
    database.execute(
      'UPDATE file_objects SET deleted_at=? WHERE id=?',
      <Object?>[now, id],
    );
  }
}

/// 归一化引用字符串：解码百分号转义并统一路径分隔符，便于与正文比较。
String _normalizeReference(String value) => value
    .replaceAllMapped(RegExp(r'(?:%[0-9A-Fa-f]{2})+'), (Match match) {
      try {
        return Uri.decodeComponent(match[0]!);
      } on ArgumentError {
        return match[0]!;
      } on FormatException {
        return match[0]!;
      }
    })
    .replaceAll('\\', '/');

/// 提取 Markdown 图片与链接的目标路径。
Iterable<String> _markdownReferencePaths(String source) sync* {
  final linkStart = RegExp(r'!?\[[^\]\n]*\]\(\s*');
  for (final match in linkStart.allMatches(source)) {
    var cursor = match.end;
    final angle = cursor < source.length && source[cursor] == '<';
    if (angle) cursor++;
    final path = StringBuffer();
    var depth = 0;
    var complete = false;
    for (; cursor < source.length; cursor++) {
      final char = source[cursor];
      if (char == '\\' &&
          cursor + 1 < source.length &&
          r'\()<> []'.contains(source[cursor + 1])) {
        path.write(source[++cursor]);
      } else if (angle && char == '>') {
        complete = true;
        break;
      } else if (!angle && char == '(') {
        depth++;
        path.write(char);
      } else if (!angle && char == ')') {
        if (depth == 0) {
          complete = true;
          break;
        }
        depth--;
        path.write(char);
      } else if (char == '\n' || char == '\r') {
        break;
      } else {
        path.write(char);
      }
    }
    if (complete && path.isNotEmpty) yield path.toString().trimRight();
  }
}

/// 单个正文引用字符串是否指向该附件：id、file 协议、路径与文件名均参与匹配。
bool _referencesFile(
  String value,
  FileObject file,
  String local,
  String fileName,
) {
  if (value == file.id || value.contains('notemark://files/${file.id}')) {
    return true;
  }
  if (local.isEmpty) {
    return false;
  }
  if (value == local || value.contains(local)) {
    return true;
  }
  if (fileName.isNotEmpty && p.basename(value).toLowerCase() == fileName) {
    return true;
  }
  if (!value.toLowerCase().startsWith('file:')) {
    return false;
  }
  try {
    final String decoded = _normalizeReference(Uri.parse(value).toFilePath());
    return decoded == local ||
        decoded.contains(local) ||
        (fileName.isNotEmpty && p.basename(decoded).toLowerCase() == fileName);
  } catch (_) {
    return false;
  }
}
