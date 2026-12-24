import 'dart:io';

/// 一个磁盘上的技能定义。
class AssistantSkill {
  const AssistantSkill({
    required this.name,
    required this.path,
    required this.description,
    this.builtIn = false,
  });

  final String name;
  final String path;
  final String description;
  final bool builtIn;
}

/// 技能发现结果。
class AssistantSkillDiscoveryResult {
  const AssistantSkillDiscoveryResult({
    required this.skills,
    required this.truncated,
    required this.skippedRoots,
  });

  final List<AssistantSkill> skills;
  final bool truncated;
  final List<String> skippedRoots;
}

/// 从绝对路径的技能根目录发现 SKILL.md，最多向模型提供 64 项。
///
/// [discover] 的 `roots` **按优先级排列**：同名技能保留先出现的那个，
/// 后面的根里的同名技能被忽略（工作区技能优先于全局技能）。
class AssistantSkillCatalog {
  const AssistantSkillCatalog({
    this.limit = 64,
    this.fileName = 'SKILL.md',
    this.builtInFiles = const {},
  });

  /// 内置项仅认随包文件。名称保留，不能被同名用户技能覆盖。
  final Map<String, String> builtInFiles;

  /// 单页技能正文的字符上限，offset 与 Dart 字符串下标使用同一单位。
  static const int maxSkillCharacters = 24000;

  final int limit;
  final String fileName;

  Future<AssistantSkillDiscoveryResult> discover(
    List<String> roots, {
    Set<String> disabledPaths = const <String>{},
  }) async {
    final List<AssistantSkill> skills = <AssistantSkill>[];
    final List<String> skippedRoots = <String>[];
    final Set<String> seen = <String>{};
    final names = builtInFiles.keys.map((name) => name.toLowerCase()).toSet();
    final Set<String> disabled = disabledPaths.map(_pathKey).toSet();
    var truncated = false;
    for (final entry in builtInFiles.entries) {
      if (skills.length >= limit.clamp(1, 64)) {
        truncated = true;
        break;
      }
      try {
        final file = File(entry.value);
        final path = await file.resolveSymbolicLinks();
        final content = await file.readAsString();
        if (_metadata(content, 'name') != entry.key ||
            !seen.add(_pathKey(path))) {
          skippedRoots.add(entry.value);
          continue;
        }
        skills.add(
          AssistantSkill(
            name: entry.key,
            path: path,
            description: _descriptionOf(content),
            builtIn: true,
          ),
        );
      } on FileSystemException {
        skippedRoots.add(entry.value);
      }
    }
    for (final String root in roots) {
      if (!_isAbsolute(root)) {
        skippedRoots.add(root);
        continue;
      }
      final Directory directory = Directory(root);
      if (!await directory.exists()) continue;
      try {
        final String realRoot = _pathKey(
          await directory.resolveSymbolicLinks(),
        );
        await for (final FileSystemEntity entity in directory.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File || entity.uri.pathSegments.last != fileName) {
            continue;
          }
          final String realPath = await entity.resolveSymbolicLinks();
          final String key = _pathKey(realPath);
          if (!key.startsWith('$realRoot/') || !seen.add(key)) continue;
          if (disabled.contains(key) ||
              disabled.contains(_pathKey(entity.path))) {
            continue;
          }
          if (skills.length >= limit.clamp(1, 64)) {
            truncated = true;
            break;
          }
          final String content;
          try {
            content = await entity.readAsString();
          } on FileSystemException {
            // 非 UTF-8 或读不出内容的单个技能文件直接跳过：
            // 一个坏文件不应该让整个根目录的技能清单都失败。
            continue;
          }
          final declared = _metadata(content, 'name');
          final name = declared.isNotEmpty
              ? declared
              : _titleOf(content, realPath);
          final String nameKey = name.trim().toLowerCase();
          if (nameKey.isNotEmpty && !names.add(nameKey)) continue;
          skills.add(
            AssistantSkill(
              name: name,
              path: realPath,
              description: _descriptionOf(content),
            ),
          );
        }
      } on FileSystemException {
        skippedRoots.add(root);
      }
      if (truncated) break;
    }
    return AssistantSkillDiscoveryResult(
      skills: skills,
      truncated: truncated,
      skippedRoots: skippedRoots,
    );
  }

  /// 只读取当前目录中已发现且启用的技能，拒绝任意路径和已禁用技能。
  ///
  /// 正文超过 [maxSkillCharacters] 时截断并注明，避免单份技能撑爆上下文。
  Future<String> read(
    String path, {
    required List<String> roots,
    Set<String> disabledPaths = const <String>{},
  }) async {
    if (!_isAbsolute(path)) throw const FormatException('Skill 路径必须为绝对路径。');
    final AssistantSkillDiscoveryResult result = await discover(
      roots,
      disabledPaths: disabledPaths,
    );
    final String requested = _pathKey(await File(path).resolveSymbolicLinks());
    for (final AssistantSkill skill in result.skills) {
      if (_pathKey(skill.path) != requested) continue;
      return _contentOf(skill.path);
    }
    throw const FormatException('Skill 不在当前工作区目录内、已禁用或未被发现。');
  }

  /// 按技能名读取正文，名字取自 [discover] 的清单。
  ///
  /// 名字大小写不敏感；不在已发现清单里的名字一律拒绝，因此调用方无需自行
  /// 校验路径——这保证了「只能读工作区里已启用的技能」这条边界。
  Future<String> readByName(
    String name, {
    required List<String> roots,
    Set<String> disabledPaths = const <String>{},
    int offset = 0,
  }) async {
    final String wanted = name.trim().toLowerCase();
    if (wanted.isEmpty) throw const FormatException('技能名不能为空。');
    final AssistantSkillDiscoveryResult result = await discover(
      roots,
      disabledPaths: disabledPaths,
    );
    for (final AssistantSkill skill in result.skills) {
      if (skill.name.trim().toLowerCase() != wanted) continue;
      final String page = await _contentOf(skill.path, offset: offset);
      return 'Skill file: ${skill.path}\n$page';
    }
    throw FormatException('未找到技能：$name（名字须来自可用技能清单）。');
  }

  /// 分页保留完整字符，续读时仅接受上一页返回的字符边界。
  Future<String> _contentOf(String path, {int offset = 0}) async {
    final String content;
    try {
      content = await File(path).readAsString();
    } on FileSystemException {
      throw const FormatException('Skill 文件无法按 UTF-8 读取。');
    }
    if (offset < 0 ||
        offset > content.length ||
        (offset < content.length &&
            _isLowSurrogate(content.codeUnitAt(offset)))) {
      throw const FormatException('技能 offset 无效，请使用上页返回的 next_offset。');
    }
    if (content.length - offset <= maxSkillCharacters) {
      return content.substring(offset);
    }
    int end = offset + maxSkillCharacters;
    if (_isLowSurrogate(content.codeUnitAt(end))) end--;
    return '${content.substring(offset, end)}\n\n'
        '(Page truncated, next_offset=$end; continue reading with the same name.)';
  }

  static bool _isLowSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;

  static String _pathKey(String path) {
    final String normalized = path
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static bool _isAbsolute(String path) =>
      path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

  static String _metadata(String content, String field) {
    if (!content.trimLeft().startsWith('---')) return '';
    final List<String> lines = content.trimLeft().split('\n');
    for (final String line in lines.skip(1)) {
      final String value = line.trim();
      if (value == '---') break;
      if (value.startsWith('$field:')) {
        return value
            .substring(field.length + 1)
            .trim()
            .replaceAll(RegExp('^["\']|["\']\$'), '');
      }
    }
    return '';
  }

  static String _titleOf(String content, String path) {
    for (final String line in content.split('\n')) {
      if (line.trim().startsWith('# ')) return line.trim().substring(2).trim();
    }
    final List<String> parts = path.split(RegExp(r'[\\/]'));
    return parts.length >= 2 ? parts[parts.length - 2] : path;
  }

  static String _descriptionOf(String content) {
    final String description = _metadata(content, 'description');
    if (description.isNotEmpty) return description;
    for (final String line in content.split('\n')) {
      final String trimmed = line.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('#') ||
          trimmed == '---' ||
          trimmed.startsWith('name:')) {
        continue;
      }
      return trimmed;
    }
    return '';
  }
}
