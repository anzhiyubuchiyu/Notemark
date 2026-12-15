import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notemark_ai/notemark_ai.dart' show WorkspaceFileWriters;
import 'package:path/path.dart' as p;

enum LocalFileKind { markdown, text, image, binary }

class LocalFileEntry {
  const LocalFileEntry({
    required this.path,
    required this.directory,
    this.link = false,
  });
  final String path;
  final bool directory;
  final bool link;
  String get name => p.basename(path);
}

class LocalFileDocument {
  const LocalFileDocument({
    required this.path,
    required this.kind,
    required this.text,
    required this.fingerprint,
    required this.byteSize,
    this.lineEnding = '\n',
    this.hasBom = false,
    this.recovered = false,
  });
  final String path;
  final LocalFileKind kind;
  final String text;
  final String fingerprint;
  final int byteSize;
  final String lineEnding;

  /// 磁盘文件是否以 UTF-8 BOM 开头。
  ///
  /// 编辑过的文本写回去时要补回这个 BOM，否则 Windows 上的编辑器与其他读 UTF-8
  /// 却不认无 BOM 的工具会把文件当成另一种编码。
  final bool hasBom;
  final bool recovered;
  bool get editable =>
      kind == LocalFileKind.markdown || kind == LocalFileKind.text;
  LocalFileDocument atPath(String value) => LocalFileDocument(
    path: value,
    kind: kind,
    text: text,
    fingerprint: fingerprint,
    byteSize: byteSize,
    lineEnding: lineEnding,
    hasBom: hasBom,
    recovered: recovered,
  );
}

class LocalFileConflict implements Exception {
  const LocalFileConflict(this.path, {this.diskText});
  final String path;
  final String? diskText;
  @override
  String toString() => '文件已在外部修改或删除，请比较后选择重新载入或覆盖保存。';
}

/// 本机工作目录、项目关联和 UTF-8 文件编辑。目录登记与磁盘文件分开管理。
class LocalFileWorkspace {
  LocalFileWorkspace({required this.stateFile});
  final String stateFile;
  static const int maxEditableBytes = 8 * 1024 * 1024;
  List<String> _roots = <String>[];
  Map<String, List<String>> _projects = <String, List<String>>{};
  final _changes = StreamController<int>.broadcast();
  final _watchers = <String, StreamSubscription<FileSystemEvent>>{};
  int _revision = 0;
  bool _watching = false;
  bool _disposed = false;
  Future<void> _pendingState = Future<void>.value();
  List<String> get roots => List<String>.unmodifiable(_roots);
  List<String> projectDirectories(String id) =>
      List<String>.unmodifiable(_projects[id] ?? const <String>[]);
  Stream<int> get changes => _changes.stream;
  String get draftsDirectory =>
      p.join(p.dirname(stateFile), 'local-file-drafts');

  Future<void> load() async {
    final file = File(stateFile);
    if (!await file.exists()) return;
    final data = jsonDecode(await file.readAsString(encoding: utf8));
    if (data is! Map || data['version'] != 1) {
      throw const FormatException('本地文件工作区记录格式不受支持。');
    }
    _roots = _paths(data['roots']);
    final projects = data['projects'];
    if (projects is Map) {
      _projects = {
        for (final entry in projects.entries)
          if (entry.key is String) entry.key as String: _paths(entry.value),
      };
    }
  }

  List<String> _paths(Object? value) {
    final result = <String>[];
    if (value is List) {
      for (final item in value.whereType<String>()) {
        if (item.trim().isEmpty) continue;
        final path = normalize(item);
        if (!result.any((other) => p.equals(other, path))) result.add(path);
      }
    }
    return result;
  }

  String normalize(String path) => p.normalize(p.absolute(path.trim()));

  Future<void> _saveState(
    List<String> Function() rootsBuilder,
    Map<String, List<String>> Function() projectsBuilder,
  ) async {
    final operation = _pendingState.then((_) async {
      final roots = rootsBuilder();
      final projects = projectsBuilder();
      final file = File(stateFile);
      await file.parent.create(recursive: true);
      final temporary = File('$stateFile.tmp');
      await temporary.writeAsString(
        jsonEncode({'version': 1, 'roots': roots, 'projects': projects}),
        encoding: utf8,
        flush: true,
      );
      await temporary.rename(stateFile);
      _roots = roots;
      _projects = projects;
      if (_watching) await _refreshWatchers();
      _changed();
    });
    _pendingState = operation.catchError((Object _) {});
    await operation;
  }

  Future<void> addRoot(String path) async {
    final root = normalize(path);
    if (!await Directory(root).exists()) throw StateError('所选工作文件夹不存在。');
    await Directory(root).list(followLinks: false).take(1).toList();
    if (_roots.any((item) => p.equals(item, root))) return;
    await _saveState(
      () => _roots.any((item) => p.equals(item, root))
          ? [..._roots]
          : [..._roots, root],
      () => Map.of(_projects),
    );
  }

  Future<void> removeRoot(String path) async {
    final target = normalize(path);
    await _saveState(
      () => _roots.where((item) => !p.equals(item, target)).toList(),
      () => {
        for (final entry in _projects.entries)
          entry.key: entry.value
              .where((item) => !p.equals(item, target))
              .toList(),
      },
    );
  }

  Future<void> setProjectDirectories(
    String projectId,
    Iterable<String> paths,
  ) async {
    if (projectId.trim().isEmpty) throw ArgumentError('项目标识不能为空。');
    final directories = _paths(paths.toList());
    for (final path in directories) {
      if (!await Directory(path).exists()) {
        throw StateError('文件夹不存在或无法访问：$path');
      }
      await Directory(path).list(followLinks: false).take(1).toList();
    }
    await _saveState(() {
      final roots = [..._roots];
      for (final path in directories) {
        if (!roots.any((item) => p.equals(item, path))) roots.add(path);
      }
      return roots;
    }, () => {..._projects, projectId: directories});
  }

  bool contains(String path) {
    final target = normalize(path);
    return _roots.any(
      (root) => p.equals(root, target) || p.isWithin(root, target),
    );
  }

  Future<void> _requirePath(
    String path, {
    bool existing = true,
    bool rootAllowed = true,
  }) async {
    final target = normalize(path);
    final roots = _roots
        .where((root) => p.equals(root, target) || p.isWithin(root, target))
        .toList();
    if (roots.isEmpty) throw StateError('路径不在已添加的本地工作目录中。');
    if (!rootAllowed && _roots.any((root) => p.equals(root, target))) {
      throw StateError('工作目录请使用“移除目录（不删除文件）”。');
    }
    final probe = existing ? target : p.dirname(target);
    final resolved = await File(probe).resolveSymbolicLinks();
    bool inside = false;
    for (final root in roots) {
      final actualRoot = await Directory(root).resolveSymbolicLinks();
      if (p.equals(actualRoot, resolved) || p.isWithin(actualRoot, resolved)) {
        inside = true;
        break;
      }
    }
    if (!inside) throw StateError('该链接指向工作目录之外，不能在此修改。');
  }

  Future<List<LocalFileEntry>> listDirectory(String directory) async {
    final target = normalize(directory);
    await _requirePath(target);
    final entries = <LocalFileEntry>[];
    await for (final entity in Directory(target).list(followLinks: false)) {
      final link = entity is Link;
      final type = await FileSystemEntity.type(entity.path, followLinks: true);
      entries.add(
        LocalFileEntry(
          path: entity.path,
          directory: type == FileSystemEntityType.directory,
          link: link,
        ),
      );
    }
    entries.sort(
      (a, b) => a.directory != b.directory
          ? (a.directory ? -1 : 1)
          : a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return entries;
  }

  static LocalFileKind kindFor(String path) {
    final extension = p.extension(path).toLowerCase();
    if (const {'.md', '.markdown', '.mdown'}.contains(extension)) {
      return LocalFileKind.markdown;
    }
    if (const {
      '.png',
      '.jpg',
      '.jpeg',
      '.gif',
      '.webp',
      '.bmp',
      '.ico',
    }.contains(extension)) {
      return LocalFileKind.image;
    }
    if (const {
          '.cxx',
          '.cc',
          '.hpp',
          '.hxx',
          '.m',
          '.mm',
          '.swift',
          '.kt',
          '.kts',
          '.vue',
          '.svelte',
          '.less',
          '.sass',
          '.php',
          '.rb',
          '.r',
          '.lua',
          '.pl',
          '.ex',
          '.exs',
          '.scala',
          '.gradle',
          '.groovy',
          '.properties',
          '.proto',
          '.graphql',
          '.gql',
          '.cmake',
          '.lock',
          '.tex',
          '.rst',
          '.adoc',
          '.txt',
          '.json',
          '.jsonl',
          '.yaml',
          '.yml',
          '.toml',
          '.xml',
          '.html',
          '.htm',
          '.css',
          '.scss',
          '.js',
          '.jsx',
          '.ts',
          '.tsx',
          '.dart',
          '.py',
          '.rs',
          '.go',
          '.java',
          '.c',
          '.h',
          '.cpp',
          '.cs',
          '.sql',
          '.sh',
          '.ps1',
          '.bat',
          '.cmd',
          '.ini',
          '.cfg',
          '.conf',
          '.log',
          '.csv',
          '.tsv',
          '.svg',
          '.gitignore',
          '.gitattributes',
          '.editorconfig',
        }.contains(extension) ||
        extension.isEmpty ||
        const {
          '.env',
          '.gitignore',
          '.gitattributes',
          '.editorconfig',
          '.dockerignore',
          '.npmrc',
          '.yarnrc',
          '.prettierrc',
          '.eslintrc',
        }.contains(p.basename(path).toLowerCase()) ||
        p.basename(path).toLowerCase().startsWith('.env.')) {
      return LocalFileKind.text;
    }
    return LocalFileKind.binary;
  }

  Future<LocalFileDocument> readFile(
    String path, {
    bool recoverDraft = true,
  }) async {
    final target = normalize(path);
    await _requirePath(target);
    final file = File(target), kind = kindFor(target);
    final size = await file.length();
    if (kind == LocalFileKind.image || kind == LocalFileKind.binary) {
      throw StateError('文件夹内仅支持 TXT、Markdown 和代码等文字文件。其他格式请通过右键“在系统中打开”。');
    }
    if (size > maxEditableBytes) throw StateError('文本文件超过 8 MB，请使用系统程序打开。');
    final bytes = await file.readAsBytes();
    final decoded = utf8.decode(bytes);
    if (decoded.contains(String.fromCharCode(0))) {
      throw const FormatException('该文件不是可编辑的 UTF-8 文本。');
    }
    final bool hasBom =
        bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf;
    final original = decoded.startsWith(String.fromCharCode(0xfeff))
        ? decoded.substring(1)
        : decoded;
    // 换行风格按「第一个换行符」判定，而不是「文件里出现过 CRLF」：
    // 混合换行的文件按多数/首个换行保持其一，总比统统改成另一种好。
    final int firstLf = original.indexOf('\n');
    final String lineEnding =
        firstLf > 0 && original.codeUnitAt(firstLf - 1) == 0x0d
        ? '\r\n'
        : '\n';
    var document = LocalFileDocument(
      path: target,
      kind: kind,
      text: original.replaceAll('\r\n', '\n').replaceAll('\r', '\n'),
      fingerprint: sha256.convert(bytes).toString(),
      byteSize: bytes.length,
      lineEnding: lineEnding,
      hasBom: hasBom,
    );
    if (recoverDraft) {
      final draft = await _readDraft(target);
      if (draft != null &&
          draft['text'] is String &&
          draft['fingerprint'] is String) {
        final text = draft['text'] as String;
        if (text != document.text) {
          document = LocalFileDocument(
            path: target,
            kind: kind,
            text: text,
            fingerprint: draft['fingerprint'] as String,
            byteSize: bytes.length,
            lineEnding: draft['lineEnding'] as String? ?? document.lineEnding,
            hasBom: draft['hasBom'] is bool
                ? draft['hasBom'] as bool
                : document.hasBom,
            recovered: true,
          );
        } else {
          await discardDraft(target);
        }
      }
    }
    return document;
  }

  Future<LocalFileDocument> saveFile(
    LocalFileDocument original,
    String text, {
    bool overwrite = false,
  }) async {
    final path = normalize(original.path);
    await _requirePath(path, existing: false);
    if (!original.editable) throw StateError('此格式请在系统程序中打开。');
    Future<void> verify() async {
      if (overwrite) return;
      final file = File(path);
      if (!await file.exists()) throw LocalFileConflict(path);
      final bytes = await file.readAsBytes();
      if (sha256.convert(bytes).toString() != original.fingerprint) {
        throw LocalFileConflict(
          path,
          diskText: utf8.decode(bytes, allowMalformed: true),
        );
      }
    }

    await verify();
    final output = original.lineEnding == '\r\n'
        ? text.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n')
        : text;
    // 原文件带 BOM 就补回去：去掉它会让部分 Windows 工具把 UTF-8 误认成
    // ANSI 代码页，中文全变乱码。
    final String withBom = original.hasBom
        ? '${String.fromCharCode(0xfeff)}$output'
        : output;
    final bytes = utf8.encode(withBom);
    final fingerprint = sha256.convert(bytes).toString();
    final temporary = File(
      p.join(
        p.dirname(path),
        '.${p.basename(path)}.notemark-${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await verify();
      await temporary.rename(path);
      WorkspaceFileWriters.shared.recordHuman(path, fingerprint);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    _changed();
    return LocalFileDocument(
      path: path,
      kind: original.kind,
      text: text,
      fingerprint: fingerprint,
      byteSize: bytes.length,
      lineEnding: original.lineEnding,
      hasBom: original.hasBom,
    );
  }

  static void validateName(String value) {
    if (value.trim().isEmpty ||
        value != value.trim() ||
        value == '.' ||
        value == '..' ||
        RegExp(r'[<>:"/\\|?*]').hasMatch(value) ||
        value.endsWith('.') ||
        RegExp(
          r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
          caseSensitive: false,
        ).hasMatch(value) ||
        value.runes.any((r) => r < 32)) {
      throw const FormatException('请输入有效的文件或文件夹名称，不得包含路径分隔符或 Windows 保留名称。');
    }
  }

  Future<String> createEntry(
    String directory,
    String name, {
    bool isDirectory = false,
  }) async {
    validateName(name);
    final target = p.join(normalize(directory), name);
    await _requirePath(target, existing: false);
    if (await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('同名文件或文件夹已存在。');
    }
    if (isDirectory) {
      await Directory(target).create();
    } else {
      await File(target).create(exclusive: true);
    }
    _changed();
    return target;
  }

  Future<String> renameEntry(String path, String name) async {
    validateName(name);
    final source = normalize(path);
    await _requirePath(source, rootAllowed: false);
    final target = p.join(p.dirname(source), name);
    if (p.equals(source, target)) return source;
    if (await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('同名文件或文件夹已存在。');
    }
    final type = await FileSystemEntity.type(source, followLinks: false);
    if (type == FileSystemEntityType.link) {
      await Link(source).rename(target);
    } else if (type == FileSystemEntityType.directory) {
      await Directory(source).rename(target);
    } else {
      await File(source).rename(target);
    }
    _changed();
    return target;
  }

  Future<void> deleteEntry(String path) async {
    final source = normalize(path);
    await _requirePath(source, rootAllowed: false);
    final type = await FileSystemEntity.type(source, followLinks: false);
    if (type == FileSystemEntityType.link) {
      await Link(source).delete();
    } else if (type == FileSystemEntityType.directory) {
      await Directory(source).delete(recursive: true);
    } else {
      await File(source).delete();
    }
    _changed();
  }

  String _draftPath(String path) => p.join(
    draftsDirectory,
    '${sha256.convert(utf8.encode(normalize(path)))}.json',
  );
  Future<Map<String, dynamic>?> _readDraft(String path) async {
    final file = File(_draftPath(path));
    if (!await file.exists()) return null;
    final value = jsonDecode(await file.readAsString(encoding: utf8));
    return value is Map<String, dynamic> ? value : null;
  }

  Future<void> preserveDraft(LocalFileDocument document, String text) async {
    final file = File(_draftPath(document.path));
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'path': document.path,
        'text': text,
        'fingerprint': document.fingerprint,
        'lineEnding': document.lineEnding,
        'hasBom': document.hasBom,
      }),
      encoding: utf8,
      flush: true,
    );
    await temporary.rename(file.path);
  }

  Future<void> discardDraft(String path) async {
    final file = File(_draftPath(path));
    if (await file.exists()) await file.delete();
  }

  Future<void> enableWatching() async {
    _watching = true;
    await _refreshWatchers();
  }

  Future<void> _refreshWatchers() async {
    for (final path in _watchers.keys.toList()) {
      if (!_roots.contains(path)) {
        await _watchers.remove(path)?.cancel();
      }
    }
    for (final root in _roots) {
      if (_watchers.containsKey(root) || !await Directory(root).exists()) {
        continue;
      }
      try {
        _watchers[root] = Directory(root)
            .watch(recursive: true)
            .listen((_) => (_changed()), onError: (Object _) => _changed());
      } on FileSystemException {
        _changed();
      }
    }
  }

  void _changed() {
    if (!_disposed) _changes.add(++_revision);
  }

  Future<void> dispose() async {
    _disposed = true;
    for (final watcher in _watchers.values) {
      await watcher.cancel();
    }
    _watchers.clear();
    await _changes.close();
  }
}
