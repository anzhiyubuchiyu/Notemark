import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../database/database.dart';

class TransferResult {
  const TransferResult({required this.imported, required this.skipped});
  final int imported;
  final int skipped;
}

/// 本地便携数据与当前格式空间备份，不传输应用连接设置。
class LocalDataTransfer {
  LocalDataTransfer(
    this.database, {
    required this.attachmentsDir,
    String Function()? newId,
    int Function()? now,
  }) : newId =
           newId ??
           (() =>
               'import-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(0x7fffffff)}'),
       now = now ?? (() => DateTime.now().millisecondsSinceEpoch);
  final NotemarkDatabase database;
  final String attachmentsDir;
  final String Function() newId;
  final int Function() now;
  static const List<String> tables = <String>[
    'content_rows',
    'content_body_rows',
    'document_rows',
    'todo_rows',
    'todo_activity_rows',
    'tags',
    'entity_tags',
    'links',
    'link_sets',
    'link_set_members',
    'file_objects',
    'file_usages',
    'task_node_notes',
    'task_node_files',
    'task_node_links',
    'task_node_issues',
  ];
  static const int maxArchiveBytes = 512 * 1024 * 1024;
  static const int maxEntryBytes = 128 * 1024 * 1024;

  String exportJsonl() {
    final lines = <String>[
      jsonEncode(<String, Object?>{'type': 'notemark-portable', 'version': 1}),
    ];
    for (final table in tables) {
      for (final row in database.select('SELECT * FROM $table')) {
        final Map<String, Object?> data = <String, Object?>{
          for (final key in row.keys) key: row[key],
        };

        lines.add(jsonEncode(<String, Object?>{'table': table, 'row': data}));
      }
    }
    return '${lines.join('\n')}\n';
  }

  List<({String table, Map<String, Object?> row})> parseJsonl(String text) {
    final records = <({String table, Map<String, Object?> row})>[];
    final lines = const LineSplitter().convert(
      text.startsWith(String.fromCharCode(0xfeff)) ? text.substring(1) : text,
    );
    bool header = false;
    for (int index = 0; index < lines.length; index++) {
      if (lines[index].trim().isEmpty) continue;
      Object? value;
      try {
        value = jsonDecode(lines[index]);
      } on FormatException {
        throw FormatException(
          'JSON 解析失败：第 ${index + 1} 行。数据必须是单行 UTF-8 JSONL。',
        );
      }
      if (value is! Map<String, dynamic>) {
        throw FormatException('第 ${index + 1} 行不是 JSON 对象。');
      }
      if (value['type'] == 'notemark-portable') {
        if (value['version'] != 1) throw const FormatException('不支持的便携数据版本。');
        header = true;
        continue;
      }
      final String? table = value['table'] as String?;
      if (!tables.contains(table)) {
        throw FormatException('第 ${index + 1} 行包含不允许传输的表：$table。应用连接配置不允许传输。');
      }
      if (value['row'] is! Map<String, dynamic>) {
        throw FormatException('第 ${index + 1} 行缺少 row 对象。');
      }
      final row = Map<String, Object?>.from(value['row'] as Map);
      final columns = database
          .select('PRAGMA table_info($table)')
          .map((column) => column['name'] as String)
          .toSet();
      if (row.isEmpty || !row.keys.every(columns.contains)) {
        throw FormatException('第 ${index + 1} 行包含无效字段。');
      }
      if (row.values.any(
        (value) => value != null && value is! String && value is! num,
      )) {
        throw FormatException('第 ${index + 1} 行字段必须为 SQLite 标量。');
      }
      if (table == 'content_rows' &&
          !<String>{'document', 'note', 'todoProject'}.contains(row['kind'])) {
        throw const FormatException('便携数据包含不支持的内容类型。');
      }
      records.add((table: table!, row: row));
    }
    if (!header) throw const FormatException('缺少 Notemark 便携数据格式头。');
    return records;
  }

  TransferResult importJsonl(String text, {bool replaceExisting = false}) =>
      _importRecords(parseJsonl(text), replaceExisting: replaceExisting);

  TransferResult _importRecords(
    List<({String table, Map<String, Object?> row})> records, {
    required bool replaceExisting,
  }) {
    int imported = 0;
    database.transaction(() {
      final importedTodos = <String>{};
      for (final table in tables) {
        if (table == 'todo_activity_rows') {
          final history = records.where((record) => record.table == table);
          final owners = history
              .map((record) => record.row['todo_id'])
              .whereType<String>()
              .where(importedTodos.contains)
              .toSet();
          for (final owner in owners) {
            database.execute('DELETE FROM todo_activity_rows WHERE todo_id=?', [
              owner,
            ]);
          }
          for (final record in history) {
            if (!owners.contains(record.row['todo_id'])) continue;
            final row = <String, Object?>{...record.row}..remove('id');
            final columns = row.keys.toList();
            database.execute(
              'INSERT INTO todo_activity_rows(${columns.map((key) => '"$key"').join(',')}) VALUES (${List.filled(columns.length, '?').join(',')})',
              [for (final key in columns) row[key]],
            );
            imported++;
          }
          continue;
        }
        final info = database.select('PRAGMA table_info($table)');
        final primary =
            info.where((column) => (column['pk'] as int) > 0).toList()
              ..sort((a, b) => (a['pk'] as int).compareTo(b['pk'] as int));
        final keys = primary.map((column) => column['name'] as String).toList();
        for (final record in records.where((record) => record.table == table)) {
          final row = <String, Object?>{...record.row};
          if (!keys.every((key) => row[key] != null)) {
            throw FormatException('$table 记录缺少主键。');
          }

          if (replaceExisting &&
              <String>{
                'content_rows',
                'content_body_rows',
                'todo_rows',
              }.contains(table)) {
            final String where = keys.map((key) => '"$key"=?').join(' AND ');
            final existing = database.select(
              'SELECT updated_ms FROM $table WHERE $where',
              <Object?>[for (final key in keys) row[key]],
            );
            final int previous = existing.isEmpty
                ? 0
                : existing.first['updated_ms'] as int;
            row['updated_ms'] =
                max(now(), max(previous, row['updated_ms'] as int? ?? 0)) + 1;
          }
          final columns = row.keys.toList();
          final updates = columns
              .where((key) => !keys.contains(key))
              .map((key) => '"$key"=excluded."$key"')
              .join(',');
          final String conflict =
              ' ON CONFLICT(${keys.map((key) => '"$key"').join(',')}) ${replaceExisting && updates.isNotEmpty ? 'DO UPDATE SET $updates' : 'DO NOTHING'}';
          database.execute(
            'INSERT INTO $table(${columns.map((key) => '"$key"').join(',')}) VALUES (${List<String>.filled(columns.length, '?').join(',')})$conflict',
            <Object?>[for (final key in columns) row[key]],
          );
          final changed =
              database.select('SELECT changes() AS count').first['count']
                  as int;
          imported += changed;
          if (table == 'todo_rows' && changed > 0) {
            importedTodos.add(row['id'] as String);
          }
        }
      }
    });
    return TransferResult(
      imported: imported,
      skipped: records.length - imported,
    );
  }

  int importText(String title, String body, {bool plainText = false}) {
    final int timestamp = now();
    final String id = newId();
    database.transaction(() {
      database.execute(
        'INSERT INTO content_rows(id,kind,title,created_ms,updated_ms) VALUES (?,?,?,?,?)',
        <Object?>[
          id,
          plainText ? 'note' : 'document',
          title,
          timestamp,
          timestamp,
        ],
      );
      if (!plainText) {
        database.execute('INSERT INTO document_rows(id) VALUES (?)', <Object?>[
          id,
        ]);
      }
      database.execute(
        'INSERT INTO content_body_rows(content_id,body,format,updated_ms) VALUES (?,?,?,?)',
        <Object?>[id, body, plainText ? 'plainText' : 'markdown', timestamp],
      );
    });
    return 1;
  }

  static Map<String, List<int>> readSafeZip(List<int> bytes) {
    if (bytes.length > maxArchiveBytes) {
      throw const FormatException('ZIP 文件超过 512 MB。');
    }
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    if (archive.length > 10000) {
      throw const FormatException('ZIP 条目超过 10000 个。');
    }
    final result = <String, List<int>>{};
    int total = 0;
    for (final entry in archive) {
      final String name = entry.name.replaceAll('\\', '/');
      final parts = name.split('/');
      if (name.startsWith('/') ||
          RegExp(r'^[A-Za-z]:').hasMatch(name) ||
          parts.contains('..') ||
          name.contains(':') ||
          entry.isSymbolicLink ||
          entry.isHardLink ||
          parts.any(
            (part) => RegExp(
              r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
              caseSensitive: false,
            ).hasMatch(part),
          )) {
        throw FormatException('ZIP 包含不安全路径：$name');
      }
      if (!entry.isFile) continue;
      if (entry.size > maxEntryBytes || entry.size < 0) {
        throw FormatException('ZIP 条目大小无效：$name');
      }
      total += entry.size;
      if (total > maxArchiveBytes) {
        throw const FormatException('ZIP 解压总量超过 512 MB。');
      }
      final String normalized = p.posix.normalize(name);
      if (result.keys.any(
        (key) => key.toLowerCase() == normalized.toLowerCase(),
      )) {
        throw FormatException('ZIP 包含重复路径：$name');
      }
      final List<int> data = entry.content;
      if (data.length != entry.size) throw FormatException('ZIP 条目长度不一致：$name');
      result[normalized] = data;
    }
    return result;
  }

  Future<void> exportPortableZip(String target) async {
    final archive = Archive()
      ..addFile(ArchiveFile.string('data.jsonl', exportJsonl()));
    final entries = await _addFiles(archive);
    archive.addFile(
      ArchiveFile.string(
        'notemark-portable.json',
        jsonEncode(<String, Object?>{'version': 1, 'files': entries}),
      ),
    );
    await File(target).writeAsBytes(ZipEncoder().encode(archive), flush: true);
  }

  Future<List<Map<String, Object?>>> _addFiles(Archive archive) async {
    final entries = <Map<String, Object?>>[];
    for (final row in database.select(
      'SELECT id,local_path FROM file_objects WHERE deleted_at IS NULL AND local_path IS NOT NULL',
    )) {
      final String path = row['local_path'] as String;
      final file = File(path);
      if (!await file.exists()) continue;
      final bytes = await file.readAsBytes();
      final String entry =
          'attachments/${entries.length}-${p.basename(path).replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')}';
      archive.addFile(ArchiveFile.bytes(entry, bytes));
      entries.add(<String, Object?>{
        'id': row['id'],
        'entry': entry,
        'oldPath': path,
        'sha256': sha256.convert(bytes).toString(),
      });
    }
    return entries;
  }

  static String _rewritePaths(String text, Map<String, String> replacements) {
    for (final entry in replacements.entries) {
      text = text
          .replaceAll(entry.key, entry.value)
          .replaceAll(
            Uri.file(entry.key).toString(),
            Uri.file(entry.value).toString(),
          );
      final String escaped = jsonEncode(entry.key);
      final String next = jsonEncode(entry.value);
      text = text.replaceAll(
        escaped.substring(1, escaped.length - 1),
        next.substring(1, next.length - 1),
      );
    }
    return text;
  }

  Future<TransferResult> importZip(
    List<int> bytes, {
    bool replaceExisting = false,
  }) async {
    final entries = readSafeZip(bytes);
    if (entries.containsKey('notemark-backup.json')) {
      throw const FormatException('这是空间备份，请使用“恢复到新空间”。');
    }
    final jsonl = entries.entries
        .where(
          (entry) => p.posix.extension(entry.key).toLowerCase() == '.jsonl',
        )
        .toList();
    if (jsonl.isNotEmpty) {
      var records = <({String table, Map<String, Object?> row})>[
        for (final entry in jsonl) ...parseJsonl(utf8.decode(entry.value)),
      ];
      final replacements = <String, String>{};
      final copied = <File>[];
      try {
        if (entries.containsKey('notemark-portable.json')) {
          final manifest =
              jsonDecode(utf8.decode(entries['notemark-portable.json']!))
                  as Map<String, dynamic>;
          if (manifest['version'] != 1) {
            throw const FormatException('不支持的便携 ZIP 版本。');
          }
          for (final item in manifest['files'] as List<dynamic>) {
            if (!records.any(
              (record) =>
                  record.table == 'file_objects' &&
                  record.row['id'] == item['id'],
            )) {
              throw const FormatException('便携附件缺少文件记录。');
            }
            final data = entries[item['entry']];
            if (data == null ||
                sha256.convert(data).toString() != item['sha256']) {
              throw const FormatException('便携附件校验失败。');
            }
            final existing = database.select(
              'SELECT local_path FROM file_objects WHERE id=?',
              <Object?>[item['id']],
            );
            if (!replaceExisting && existing.isNotEmpty) {
              final old = existing.single['local_path'] as String?;
              if (old != null) replacements[item['oldPath'] as String] = old;
              continue;
            }
            final target = p.join(
              attachmentsDir,
              '${newId()}-${p.posix.basename(item['entry'] as String)}',
            );
            await Directory(attachmentsDir).create(recursive: true);
            final file = await File(target).writeAsBytes(data, flush: true);
            copied.add(file);
            replacements[item['oldPath'] as String] = target;
            records = records
                .map(
                  (record) =>
                      record.table == 'file_objects' &&
                          record.row['id'] == item['id']
                      ? (
                          table: record.table,
                          row: <String, Object?>{
                            ...record.row,
                            'local_path': target,
                          },
                        )
                      : record,
                )
                .toList();
          }
          records = records
              .map(
                (record) => (
                  table: record.table,
                  row: <String, Object?>{
                    for (final field in record.row.entries)
                      field.key: field.value is String
                          ? _rewritePaths(field.value as String, replacements)
                          : field.value,
                  },
                ),
              )
              .toList();
        }
        return _importRecords(records, replaceExisting: replaceExisting);
      } catch (_) {
        for (final file in copied) {
          if (await file.exists()) await file.delete();
        }
        rethrow;
      }
    }
    final textEntries = entries.entries
        .where(
          (entry) => <String>{
            '.md',
            '.markdown',
            '.txt',
          }.contains(p.posix.extension(entry.key).toLowerCase()),
        )
        .toList();
    if (textEntries.isEmpty) {
      throw const FormatException('ZIP 内未发现 MD、TXT 或 JSONL 文件。');
    }
    final Map<String, String> text = <String, String>{
      for (final entry in textEntries) entry.key: utf8.decode(entry.value),
    };
    final copied = <File>[];
    final assetPaths = <String, String>{};
    try {
      for (final entry in entries.entries.where(
        (entry) => !text.containsKey(entry.key),
      )) {
        final target = p.join(
          attachmentsDir,
          '${newId()}-${p.posix.basename(entry.key)}',
        );
        await Directory(attachmentsDir).create(recursive: true);
        copied.add(await File(target).writeAsBytes(entry.value, flush: true));
        assetPaths[entry.key] = target;
      }
      int count = 0;
      database.transaction(() {
        for (final entry in text.entries) {
          String body = entry.value;
          body = body.replaceAllMapped(RegExp(r'(!?\[[^\]]*\]\()([^\)]+)(\))'), (
            match,
          ) {
            final String relative = Uri.decodeComponent(
              match[2]!.trim().split(' ').first,
            );
            final String source = p.posix.normalize(
              p.posix.join(p.posix.dirname(entry.key), relative),
            );
            return assetPaths.containsKey(source)
                ? '${match[1]}${Uri.file(assetPaths[source]!).toString()}${match[3]}'
                : match[0]!;
          });
          final int timestamp = now();
          final String id = newId();
          final bool plain =
              p.posix.extension(entry.key).toLowerCase() == '.txt';
          database.execute(
            'INSERT INTO content_rows(id,kind,title,created_ms,updated_ms) VALUES (?,?,?,?,?)',
            <Object?>[
              id,
              plain ? 'note' : 'document',
              p.posix.basenameWithoutExtension(entry.key),
              timestamp,
              timestamp,
            ],
          );
          database.execute(
            'INSERT INTO content_body_rows(content_id,body,format,updated_ms) VALUES (?,?,?,?)',
            <Object?>[id, body, plain ? 'plainText' : 'markdown', timestamp],
          );
          count++;
        }
        for (final entry in assetPaths.entries) {
          final data = entries[entry.key]!;
          database.execute(
            'INSERT INTO file_objects(id,created_at,local_path,byte_size,sha256) VALUES (?,?,?,?,?)',
            <Object?>[
              newId(),
              now(),
              entry.value,
              data.length,
              sha256.convert(data).toString(),
            ],
          );
        }
      });
      return TransferResult(imported: count, skipped: 0);
    } catch (_) {
      for (final file in copied) {
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
  }

  Future<void> createBackup(String target) async {
    final directory = await Directory.systemTemp.createTemp('notemark-backup-');
    try {
      final String snapshot = p.join(directory.path, 'space.sqlite');
      database.execute('VACUUM INTO ?', <Object?>[snapshot]);
      final data = await File(snapshot).readAsBytes();
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('space.sqlite', data));
      final files = await _addFiles(archive);
      archive.addFile(
        ArchiveFile.string(
          'notemark-backup.json',
          jsonEncode(<String, Object?>{
            'version': 1,
            'createdMs': now(),
            'database': 'space.sqlite',
            'sha256': sha256.convert(data).toString(),
            'files': files,
          }),
        ),
      );
      await File(
        target,
      ).writeAsBytes(ZipEncoder().encode(archive), flush: true);
    } finally {
      await directory.delete(recursive: true);
    }
  }

  static Future<void> restoreBackup(
    List<int> bytes, {
    required String databaseFile,
    required String attachmentsDir,
    required String spaceId,
    required String spaceName,
  }) async {
    if (await File(databaseFile).exists()) throw StateError('恢复目标必须是新空间。');
    final destination = Directory(attachmentsDir);
    if (await destination.exists() && !await destination.list().isEmpty) {
      throw StateError('恢复附件目录必须为空。');
    }
    final entries = readSafeZip(bytes);
    final manifestBytes = entries['notemark-backup.json'];
    if (manifestBytes == null) throw const FormatException('不是 Notemark 空间备份。');
    final manifest =
        jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
    if (manifest['version'] != 1) throw const FormatException('不支持的备份版本。');
    final data = entries[manifest['database']];
    if (data == null || sha256.convert(data).toString() != manifest['sha256']) {
      throw const FormatException('备份数据库校验失败。');
    }
    for (final item in manifest['files'] as List<dynamic>) {
      final file = entries[item['entry']];
      if (file == null || sha256.convert(file).toString() != item['sha256']) {
        throw const FormatException('备份附件校验失败。');
      }
    }
    await Directory(p.dirname(databaseFile)).create(recursive: true);
    await File(databaseFile).writeAsBytes(data, flush: true);
    NotemarkDatabase? restored;
    final copied = <File>[];
    bool complete = false;
    try {
      restored = NotemarkDatabase.open(databaseFile);
      final version =
          restored.select('PRAGMA user_version').single.columnAt(0) as int;
      if (version > NotemarkDatabase.spaceSchemaVersion) {
        throw const FormatException('备份来自较新版本，请更新应用后恢复。');
      }
      restored.close();
      restored = null;
      restored = NotemarkDatabase.openSpace(databaseFile);
      if (restored.quickCheck().isNotEmpty) {
        throw const FormatException('备份数据库完整性校验失败。');
      }
      final replacements = <String, String>{};
      int fileIndex = 0;
      for (final row in restored.select(
        'SELECT id,local_path FROM file_objects WHERE local_path IS NOT NULL',
      )) {
        replacements[row['local_path'] as String] = p.join(
          attachmentsDir,
          'missing-${fileIndex++}-${p.basename(row['local_path'] as String)}',
        );
      }
      restored.execute('UPDATE file_objects SET local_path=NULL');
      for (final item in manifest['files'] as List<dynamic>) {
        final String target = p.join(
          attachmentsDir,
          '${fileIndex++}-${p.posix.basename(item['entry'] as String)}',
        );
        await Directory(attachmentsDir).create(recursive: true);
        copied.add(
          await File(target).writeAsBytes(entries[item['entry']]!, flush: true),
        );
        replacements[item['oldPath'] as String] = target;
        restored.execute(
          'UPDATE file_objects SET local_path=? WHERE id=?',
          <Object?>[target, item['id']],
        );
      }
      restored.transaction(() {
        for (final row in restored!.select(
          'SELECT content_id,body FROM content_body_rows',
        )) {
          restored.execute(
            'UPDATE content_body_rows SET body=? WHERE content_id=?',
            <Object?>[
              _rewritePaths(row['body'] as String, replacements),
              row['content_id'],
            ],
          );
        }
        for (final row in restored.select(
          'SELECT id,metadata_json FROM content_rows',
        )) {
          restored.execute(
            'UPDATE content_rows SET metadata_json=? WHERE id=?',
            <Object?>[
              _rewritePaths(row['metadata_json'] as String, replacements),
              row['id'],
            ],
          );
        }
      });
      complete = true;
    } finally {
      restored?.close();
      if (!complete) {
        for (final file in <File>[
          ...copied,
          File(databaseFile),
          File('$databaseFile-wal'),
          File('$databaseFile-shm'),
        ]) {
          if (await file.exists()) await file.delete();
        }
      }
    }
  }
}
