import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

enum AociObjectKind { code, database }

class AociGraphEntry {
  const AociGraphEntry({
    required this.id,
    required this.kind,
    required this.title,
    required this.tag,
    required this.purpose,
    required this.relations,
    required this.access,
    required this.constraint,
    required this.volumePath,
    required this.lineNumber,
  });

  final String id;
  final AociObjectKind kind;
  final String title;
  final String tag;
  final String purpose;
  final List<String> relations;
  final String access;
  final String constraint;
  final String volumePath;
  final int lineNumber;
}

class AociGraphSnapshot {
  const AociGraphSnapshot({
    required this.rootPath,
    required this.project,
    required this.entries,
  });

  final String rootPath;
  final String project;
  final List<AociGraphEntry> entries;
}

/// 从用户选择的 AOCI Volumes v1 根文件读取记忆图谱所需的对象。
abstract final class AociGraphSource {
  /// Accept a new repository or an existing Volumes v1 root before opening Agent.
  static Future<void> requireVolumesRoot(File manifest) async {
    if (await FileSystemEntity.type(manifest.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    final RandomAccessFile file = await manifest.open();
    try {
      // Read the first line, allowing a UTF-8 BOM and CRLF.
      final List<int> prefix = await file.read(_rootMarker.length + 5);
      final String? marker = LineSplitter.split(
        utf8.decode(prefix, allowMalformed: true),
      ).firstOrNull;
      if (marker != _rootMarker) {
        throw const FormatException(
          'AOCI 仅支持 Volumes v1。请选择该格式的索引所在仓库或尚未初始化的仓库。',
        );
      }
    } finally {
      await file.close();
    }
  }

  static Future<AociGraphSnapshot> read(String rootPath) async {
    final manifest = File(p.normalize(p.absolute(rootPath)));
    final directory = p.normalize(await manifest.parent.resolveSymbolicLinks());
    final manifestName = p.basename(manifest.path);
    final root = await _parseRoot(directory, manifestName);
    final entries = <AociGraphEntry>[];
    for (final kind in _VolumeKind.values) {
      final declaration = root.volumes[kind];
      if (declaration == null || !declaration.enabled) continue;
      final path = declaration.path;
      final file = await _resolveFile(directory, path);
      final lines = await _readLines(file, path);
      _requireMarker(lines, kind.marker, path);
      final objectKind = kind.objectKind;
      if (objectKind != null) {
        entries.addAll(
          _parseEntries(lines, path, objectKind, manifest.parent.path),
        );
      }
    }
    return AociGraphSnapshot(
      rootPath: rootPath,
      project: root.project,
      entries: List.unmodifiable(entries),
    );
  }
}

enum _VolumeKind {
  meta('meta', 'meta-v1', '#AOCI-META-VOLUME: 1', null),
  code('code', 'object-fras-v2', '#AOCI-CODE-VOLUME: 1', AociObjectKind.code),
  database(
    'database',
    'table-fras-v2',
    '#AOCI-DATABASE-VOLUME: 1',
    AociObjectKind.database,
  );

  const _VolumeKind(this.wireName, this.format, this.marker, this.objectKind);

  /// 卷 ID 在 AOCI 根清单里的字面值。
  ///
  /// 必须显式声明而不能取 [Enum.name]：启用 `--obfuscate` 后枚举名会被改写，
  /// 索引文件里的卷声明将无法再对上。
  final String wireName;
  final String format;
  final String marker;
  final AociObjectKind? objectKind;
}

typedef _VolumeDeclaration = ({String path, bool enabled});

const _rootMarker = '#AOCI-ROOT-MANIFEST: 1';
const _rootFormat = '#Format-Version: cognition-volumes/v1';
const _volumePrefix = '#Volume:';
const _projectPrefix = '#Project:';
const _volumeKeys = ['id', 'kind', 'path', 'format', 'depends', 'state'];
const _maxAssetBytes = 8 * 1024 * 1024;

Future<({String project, Map<_VolumeKind, _VolumeDeclaration> volumes})>
_parseRoot(String directory, String path) async {
  final lines = await _readLines(await _resolveFile(directory, path), path);
  _requireMarker(lines, _rootMarker, path);
  final volumes = <_VolumeKind, _VolumeDeclaration>{};
  final usedPaths = <String>{path.toLowerCase()};
  var hasFormat = false;
  String? project;
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.startsWith('#AOCI-ROOT-MANIFEST')) {
      throw _invalid(path, i + 1, '重复或无效的 AOCI 根标记。');
    }
    if (line.startsWith('#Format-Version:')) {
      if (line != _rootFormat || hasFormat) {
        throw _invalid(path, i + 1, '格式版本无效或重复，要求 cognition-volumes/v1。');
      }
      hasFormat = true;
    } else if (line.startsWith(_projectPrefix)) {
      project ??= line.substring(_projectPrefix.length).trim();
    } else if (line.startsWith(_volumePrefix)) {
      final (kind, declaration) = _parseDeclaration(line, path, i + 1);
      if (volumes.containsKey(kind) ||
          !usedPaths.add(declaration.path.toLowerCase())) {
        throw _invalid(path, i + 1, '卷的 ID 或相对路径重复。');
      }
      volumes[kind] = declaration;
    }
  }
  if (!hasFormat) {
    throw _invalid(path, null, '缺少格式声明 $_rootFormat。');
  }
  if (volumes[_VolumeKind.meta]?.enabled != true) {
    throw _invalid(path, null, '必须声明并启用 meta 卷。');
  }
  return (project: project ?? '', volumes: volumes);
}

(_VolumeKind, _VolumeDeclaration) _parseDeclaration(
  String line,
  String source,
  int lineNumber,
) {
  final fields = line
      .substring(_volumePrefix.length)
      .trim()
      .split(RegExp(r'\s+'));
  if (fields.length != 5 && fields.length != 6) {
    throw _invalid(source, lineNumber, '卷声明应包含五个字段或末尾带 state 的六个字段。');
  }
  final values = <String, String>{};
  for (final (index, field) in fields.indexed) {
    final separator = field.indexOf('=');
    if (separator <= 0 || separator == field.length - 1) {
      throw _invalid(source, lineNumber, '卷声明字段必须使用键=值格式。');
    }
    final key = field.substring(0, separator);
    if (!_volumeKeys.contains(key) ||
        values.containsKey(key) ||
        (fields.length == 6 && key != _volumeKeys[index]) ||
        (fields.length == 5 && key == 'state')) {
      throw _invalid(source, lineNumber, '卷声明字段无效、重复或顺序不正确。');
    }
    values[key] = field.substring(separator + 1);
  }
  final id = values['id'];
  final kind = switch (id) {
    'meta' => _VolumeKind.meta,
    'code' => _VolumeKind.code,
    'database' => _VolumeKind.database,
    _ => throw _invalid(source, lineNumber, '不支持的卷 ID：$id。'),
  };
  final depends = kind == _VolumeKind.meta ? '-' : 'meta';
  if (values['kind'] != kind.wireName ||
      values['format'] != kind.format ||
      values['depends'] != depends) {
    throw _invalid(source, lineNumber, '$id 卷的类型、格式或依赖声明不正确。');
  }
  final state = values['state'] ?? 'enabled';
  if (state != 'enabled' && state != 'disabled') {
    throw _invalid(source, lineNumber, '卷的 state 必须是 enabled 或 disabled。');
  }
  final path = values['path']!;
  if (!_isCanonicalRelativePath(path) ||
      (Platform.isWindows &&
          path.split('/').any((part) => part.endsWith('.')))) {
    throw _invalid(source, lineNumber, '卷路径必须是规范的仓库相对路径：$path。');
  }
  return (kind, (path: path, enabled: state == 'enabled'));
}

final _unsafePathCharacters = RegExp(r'[:\\\x00-\x1F\x7F]');

bool _isCanonicalRelativePath(String path) =>
    !_unsafePathCharacters.hasMatch(path) &&
    path
        .split('/')
        .every((part) => part.isNotEmpty && part != '.' && part != '..');

Future<File> _resolveFile(String directory, String path) async {
  var current = directory;
  final parts = path.split('/');
  for (final (index, part) in parts.indexed) {
    final candidate = p.join(current, part);
    final last = index == parts.length - 1;
    final type = await FileSystemEntity.type(candidate, followLinks: false);
    final expectedType = last
        ? FileSystemEntityType.file
        : FileSystemEntityType.directory;
    if (type != FileSystemEntityType.notFound && type != expectedType) {
      throw _invalid(path, null, '只允许仓库中的普通文件，不允许链接或非普通文件。');
    }
    final entity = last ? File(candidate) : Directory(candidate);
    // 逐段解析也可识别被报告为普通目录的 junction。
    final resolved = await entity.resolveSymbolicLinks();
    if (!p.isWithin(directory, resolved) || !p.equals(candidate, resolved)) {
      throw _invalid(path, null, '文件路径不能经过链接或指向仓库外。');
    }
    current = resolved;
  }
  return File(current);
}

Future<List<String>> _readLines(File file, String path) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in file.openRead()) {
    if (bytes.length + chunk.length > _maxAssetBytes) {
      throw _invalid(path, null, '文件太大，单个 AOCI 文件最多 8 MiB。');
    }
    bytes.add(chunk);
  }
  try {
    // UTF-8 解码器接受首个 BOM。
    return const LineSplitter().convert(utf8.decode(bytes.takeBytes()));
  } on FormatException {
    throw _invalid(path, null, '文件编码不正确，请使用 UTF-8。');
  }
}

void _requireMarker(List<String> lines, String marker, String path) {
  if (lines.isEmpty || lines.first != marker) {
    throw _invalid(path, 1, '首行必须是 $marker。');
  }
}

final _codeHeader = RegExp(r'^===(.*?)((?:[A-Za-z]:)?/(?:.*?/)?)===$');
final _databaseHeader = RegExp(r'^===.*?/(database://[^\s=]+/)===$');
final _databaseName = RegExp(r'^[A-Za-z_][A-Za-z0-9_$-]*$');
final _entryHeader = RegExp(r'^(\S.*?)\[([^\[\]]+)\]:\s*(.*)$');
final _tagPattern = RegExp(
  r'^(?:[^\d\s.,，]{2,}[1-9][^\s.,，]+|[^\s.,，]+\.[^\s.,，]+\.[1-9](?:\.[^\s.,，]+){1,2})$',
);
const _frasPrefixes = ['F:', 'R:', 'A:', 'S:'];
const _neutralRoot = '/<repository>';

String? _relativeCodeDirectory(String absolute, String checkout) {
  final root = checkout.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '');
  final path = absolute.substring(0, absolute.length - 1);
  if (path == _neutralRoot) return '';
  if (path.startsWith('$_neutralRoot/')) {
    return path.substring(_neutralRoot.length + 1);
  }
  final comparisonPath = Platform.isWindows ? path.toLowerCase() : path;
  final comparisonRoot = Platform.isWindows ? root.toLowerCase() : root;
  if (comparisonPath == comparisonRoot) return '';
  if (comparisonPath.startsWith('$comparisonRoot/')) {
    return path.substring(root.length + 1);
  }
  return null;
}

String? _sectionFor(String line, AociObjectKind kind, String checkout) {
  if (kind == AociObjectKind.code) {
    final absolute = _codeHeader.firstMatch(line)?.group(2);
    if (absolute == null) return null;
    final relative = _relativeCodeDirectory(absolute, checkout);
    if (relative != null &&
        (relative.isEmpty || _isCanonicalRelativePath(relative))) {
      return relative;
    }
    return null;
  }
  final prefix = _databaseHeader.firstMatch(line)?.group(1);
  if (prefix == null) return null;
  final namespace = prefix.substring('database://'.length, prefix.length - 1);
  final names = namespace.split('/');
  return names.length == 2 && names.every(_databaseName.hasMatch)
      ? prefix
      : null;
}

Iterable<AociGraphEntry> _parseEntries(
  List<String> lines,
  String volumePath,
  AociObjectKind kind,
  String checkout,
) sync* {
  String? section;
  final seen = <String>{};
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    final text = line.trim();
    if (text.isEmpty) continue;
    if (text.startsWith('===')) {
      section = _sectionFor(text, kind, checkout);
      if (section == null) {
        throw _invalid(volumePath, i + 1, '无法识别 ${kind.name} 卷的段头。');
      }
      continue;
    }
    final match = _entryHeader.firstMatch(line);
    if (kind == AociObjectKind.code &&
        match == null &&
        text.startsWith('#') &&
        !text.startsWith('#AOCI-') &&
        !text.startsWith(_volumePrefix)) {
      continue;
    }
    if (match == null || section == null) {
      throw _invalid(
        volumePath,
        i + 1,
        '条目必须位于有效的段内，使用 名称[标签]: F:… | R:… | A:… | S:… 格式。',
      );
    }
    final title = match.group(1)!.trim();
    final tag = match.group(2)!;
    if (!_tagPattern.hasMatch(tag.trim())) {
      throw _invalid(volumePath, i + 1, '条目的标签格式不正确。');
    }
    final fields = match.group(3)!.trim().split(' | ');
    if (fields.length != _frasPrefixes.length) {
      throw _invalid(volumePath, i + 1, '条目必须按顺序包含 F、R、A、S 四个字段。');
    }
    final values = <String>[];
    for (final (index, field) in fields.indexed) {
      final name = _frasPrefixes[index];
      final segment = field.trim();
      if (!segment.startsWith(name)) {
        throw _invalid(volumePath, i + 1, '条目缺少字段 $name 或字段顺序不正确。');
      }
      final value = segment.substring(name.length).trim();
      if (value.isEmpty) {
        throw _invalid(volumePath, i + 1, '条目的 ${name[0]} 字段不能为空。');
      }
      values.add(value);
    }
    final String id;
    if (kind == AociObjectKind.code) {
      if (!_isCanonicalRelativePath(title)) {
        throw _invalid(volumePath, i + 1, '代码条目必须使用规范的相对路径。');
      }
      id = 'code:${section.isEmpty ? title : '$section/$title'}';
    } else {
      if (!_databaseName.hasMatch(title)) {
        throw _invalid(volumePath, i + 1, '数据库条目必须使用不带命名空间的表名。');
      }
      id = '$section$title';
    }
    if (!seen.add(id.toLowerCase())) {
      throw _invalid(volumePath, i + 1, '条目的规范 ID 重复：$id。');
    }
    yield AociGraphEntry(
      id: id,
      kind: kind,
      title: title,
      tag: tag,
      purpose: values[0],
      relations: values[1] == '-'
          ? const []
          : List.unmodifiable(values[1].split(',').map((item) => item.trim())),
      access: values[2],
      constraint: values[3],
      volumePath: volumePath,
      lineNumber: i + 1,
    );
  }
}

FormatException _invalid(String path, int? line, String detail) =>
    FormatException(line == null ? '$path：$detail' : '$path 第 $line 行：$detail');
