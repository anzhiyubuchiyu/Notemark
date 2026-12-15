import 'dart:convert';
import 'dart:io';

/// 规则文件名候选：Pi 与工作区规则共用同一组名字。
///
/// `AGENTS.override.md` 存在时替代同目录其余候选；其余名字按顺序加载，
/// 内容相同的只保留先出现的一份。顺序与 Pi 自己的查找顺序一致。
const List<String> ruleFileCandidates = <String>[
  'AGENTS.override.md',
  'AGENTS.md',
  'AGENTS.MD',
  'CLAUDE.md',
  'CLAUDE.MD',
];

/// 同目录局部覆盖层，在基础文件之后加载；用于个人或本机覆盖。
const List<String> ruleLocalFileCandidates = <String>[
  'AGENTS.local.md',
  'CLAUDE.local.md',
];

/// Pi 全局目录（`~/.pi/agent`）里可直接复用的资源类别。
enum PiGlobalResourceKind {
  /// `skills/**/SKILL.md`：纯文本技能说明，随系统提示词下发。
  skill('skill', '技能'),

  /// `extensions/*.ts|*.js|*.mjs`：Pi 扩展，加载即执行其中代码。
  extension('extension', '扩展'),

  /// `mcp.json`：与其他 MCP 客户端同形的服务器清单。
  mcp('mcp', 'MCP 服务'),

  /// `AGENTS.md`：全局规则，作为最低优先级规则文本合并。
  rules('rules', '全局规则');

  const PiGlobalResourceKind(this.wireName, this.label);

  final String wireName;
  final String label;
}

/// Pi 全局目录里的一个可复用条目。
///
/// 只描述磁盘上探测到的内容，不代表已经启用：技能与规则是否被会话采用由宿主
/// 按优先级裁决，扩展还需要用户逐项授权。
class PiGlobalEntry {
  const PiGlobalEntry({
    required this.kind,
    required this.name,
    required this.path,
    this.description = '',
    this.detail = '',
  });

  final PiGlobalResourceKind kind;

  /// 条目名：技能名取 SKILL.md 的 `name`，扩展与 MCP 取文件名或服务器名。
  final String name;

  /// 绝对路径；规则与 MCP 条目指向对应文件。
  final String path;

  /// 一行说明：技能取 `description`，MCP 取服务器描述。
  final String description;

  /// 供设置页展示的补充信息，例如 MCP 的连接目标或扩展的扩展名。
  final String detail;
}

/// Pi 全局目录探测结果。
class PiGlobalCatalog {
  const PiGlobalCatalog({
    required this.agentDirectory,
    required this.entries,
    required this.warnings,
  });

  /// 探测用的 Pi 全局目录；目录不存在时仍然给出路径，便于设置页显示。
  final String agentDirectory;

  final List<PiGlobalEntry> entries;

  /// 探测过程中的可恢复问题：单条解析失败不影响其余条目。
  final List<String> warnings;

  bool get exists => agentDirectory.trim().isNotEmpty;

  List<PiGlobalEntry> ofKind(PiGlobalResourceKind kind) => <PiGlobalEntry>[
    for (final PiGlobalEntry entry in entries)
      if (entry.kind == kind) entry,
  ];

  bool get isEmpty => entries.isEmpty;
}

/// 读取 Pi 全局目录（`~/.pi/agent`）中的技能、扩展、MCP 与规则。
///
/// 这是一个**只读**探测：不写回、不改动 Pi 的配置，也不替用户启用任何条目。
/// 目录约定与 Pi 自身一致：
///   - 技能：`skills/<name>/SKILL.md`，递归查找，最多 [maxSkills] 项；
///   - 扩展：`extensions/*.ts`、`*.js`、`*.mjs`，只列文件不加载；
///   - MCP：`mcp.json` 的 `mcpServers` 段，与其他 MCP 客户端同形；
///   - 规则：根下的 `AGENTS.md`。
///
/// 任何单条解析失败都记入 [PiGlobalCatalog.warnings] 并跳过，不阻断其余条目。
class PiGlobalCatalogReader {
  const PiGlobalCatalogReader({
    this.maxSkills = 64,
    this.maxExtensions = 64,
    this.maxRulesBytes = 1024 * 1024,
  });

  /// 技能数量上限，与宿主下发给模型的技能名单上限保持一致。
  final int maxSkills;
  final int maxExtensions;

  /// 单个规则文件的字节上限；超过则不读进上下文。
  final int maxRulesBytes;

  /// 单个技能头部读取上限（字符）：只用于取 `name` 与 `description`。
  static const int maxSkillHeaderCharacters = 8192;

  /// 探测 [agentDirectory]；目录不存在时返回空目录且不报错。
  Future<PiGlobalCatalog> read(String agentDirectory) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) {
      return const PiGlobalCatalog(
        agentDirectory: '',
        entries: <PiGlobalEntry>[],
        warnings: <String>[],
      );
    }
    final Directory directory = Directory(root);
    if (!await directory.exists()) {
      return PiGlobalCatalog(
        agentDirectory: root,
        entries: const <PiGlobalEntry>[],
        warnings: const <String>[],
      );
    }
    final List<PiGlobalEntry> entries = <PiGlobalEntry>[];
    final List<String> warnings = <String>[];
    entries.addAll(await _readSkills(directory, warnings));
    entries.addAll(await _readExtensions(directory, warnings));
    entries.addAll(await _readMcpServers(directory, warnings));
    entries.addAll(await _readRules(directory, warnings));
    return PiGlobalCatalog(
      agentDirectory: root,
      entries: entries,
      warnings: warnings,
    );
  }

  Future<List<PiGlobalEntry>> _readSkills(
    Directory root,
    List<String> warnings,
  ) async {
    final Directory skills = Directory(_join(root.path, 'skills'));
    if (!await skills.exists()) return const <PiGlobalEntry>[];
    final List<PiGlobalEntry> found = <PiGlobalEntry>[];
    final Set<String> names = <String>{};
    try {
      await for (final FileSystemEntity entity in skills.list(
        recursive: true,
        followLinks: false,
      )) {
        if (found.length >= maxSkills) break;
        if (entity is! File || _basename(entity.path) != 'SKILL.md') continue;
        final ({String name, String description})? header =
            await _readSkillHeader(entity, warnings);
        if (header == null) continue;
        // 同名技能只保留先出现的一份，与 Pi 自身的去重口径一致。
        if (!names.add(header.name)) continue;
        found.add(
          PiGlobalEntry(
            kind: PiGlobalResourceKind.skill,
            name: header.name,
            path: entity.path,
            description: header.description,
          ),
        );
      }
    } on FileSystemException catch (error) {
      warnings.add('读取 Pi 全局技能失败：${error.message}');
    }
    found.sort((PiGlobalEntry a, PiGlobalEntry b) => a.name.compareTo(b.name));
    return found;
  }

  /// 取 SKILL.md 头部 front matter 里的 `name` 与 `description`。
  ///
  /// 只读文件前段，避免一份超大技能被整块读入；没有 front matter 时退回目录名。
  Future<({String name, String description})?> _readSkillHeader(
    File file,
    List<String> warnings,
  ) async {
    String text;
    try {
      final FileStat stat = await file.stat();
      if (stat.size > 1024 * 1024) {
        warnings.add('技能文件过大已跳过：${file.path}');
        return null;
      }
      text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
    } on FileSystemException catch (error) {
      warnings.add('读取技能失败：${file.path}（${error.message}）');
      return null;
    }
    if (text.length > maxSkillHeaderCharacters) {
      text = text.substring(0, maxSkillHeaderCharacters);
    }
    final String fallbackName = _basename(_dirname(file.path));
    final RegExpMatch? block = RegExp(
      r'^---\r?\n([\s\S]*?)\r?\n---',
    ).firstMatch(text);
    if (block == null) {
      return (name: fallbackName, description: '');
    }
    final String front = block.group(1) ?? '';
    final String name = _frontMatterValue(front, 'name').trim();
    final String description = _frontMatterValue(front, 'description').trim();
    return (
      name: name.isEmpty ? fallbackName : name,
      description: _unquote(description),
    );
  }

  /// front matter 里的单值：支持 `key: value` 与 `key: "value"`。
  static String _frontMatterValue(String front, String key) {
    final RegExpMatch? match = RegExp(
      '^$key\\s*:\\s*(.+)\$',
      multiLine: true,
    ).firstMatch(front);
    return match?.group(1) ?? '';
  }

  static String _unquote(String value) {
    final String trimmed = value.trim();
    if (trimmed.length >= 2 &&
        ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
            (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
      return trimmed.substring(1, trimmed.length - 1);
    }
    return trimmed;
  }

  Future<List<PiGlobalEntry>> _readExtensions(
    Directory root,
    List<String> warnings,
  ) async {
    final Directory extensions = Directory(_join(root.path, 'extensions'));
    if (!await extensions.exists()) return const <PiGlobalEntry>[];
    const Set<String> suffixes = <String>{'.ts', '.js', '.mjs', '.cjs'};
    final List<PiGlobalEntry> found = <PiGlobalEntry>[];
    try {
      await for (final FileSystemEntity entity in extensions.list(
        followLinks: false,
      )) {
        if (found.length >= maxExtensions) break;
        if (entity is! File) continue;
        final String extension = _extensionOf(entity.path);
        if (!suffixes.contains(extension)) continue;
        found.add(
          PiGlobalEntry(
            kind: PiGlobalResourceKind.extension,
            name: _basenameWithoutExtension(entity.path),
            path: entity.path,
            detail: extension,
          ),
        );
      }
    } on FileSystemException catch (error) {
      warnings.add('读取 Pi 全局扩展失败：${error.message}');
    }
    found.sort((PiGlobalEntry a, PiGlobalEntry b) => a.name.compareTo(b.name));
    return found;
  }

  Future<List<PiGlobalEntry>> _readMcpServers(
    Directory root,
    List<String> warnings,
  ) async {
    final File file = File(_join(root.path, 'mcp.json'));
    if (!await file.exists()) return const <PiGlobalEntry>[];
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(await file.readAsBytes()));
    } on FileSystemException catch (error) {
      warnings.add('读取 Pi 全局 mcp.json 失败：${error.message}');
      return const <PiGlobalEntry>[];
    } on FormatException catch (error) {
      warnings.add('Pi 全局 mcp.json 不是合法 JSON：${error.message}');
      return const <PiGlobalEntry>[];
    }
    if (decoded is! Map<String, dynamic>) return const <PiGlobalEntry>[];
    final Object? servers = decoded['mcpServers'];
    if (servers is! Map<String, dynamic>) return const <PiGlobalEntry>[];
    final List<PiGlobalEntry> found = <PiGlobalEntry>[];
    for (final MapEntry<String, dynamic> entry in servers.entries) {
      final String name = entry.key.trim();
      if (name.isEmpty) continue;
      final Object? config = entry.value;
      if (config is! Map<String, dynamic>) {
        warnings.add('Pi 全局 mcp.json 里的 $name 不是对象，已跳过');
        continue;
      }
      final String command = (config['command'] as String?)?.trim() ?? '';
      final String url = (config['url'] as String?)?.trim() ?? '';
      found.add(
        PiGlobalEntry(
          kind: PiGlobalResourceKind.mcp,
          name: name,
          path: file.path,
          description: (config['description'] as String?)?.trim() ?? '',
          detail: command.isNotEmpty ? command : url,
        ),
      );
    }
    found.sort((PiGlobalEntry a, PiGlobalEntry b) => a.name.compareTo(b.name));
    return found;
  }

  /// 找出 Pi 全局目录里实际生效的规则文件；没有时返回 null。
  ///
  /// 候选名复用 [ruleFileCandidates]，与工作区规则和 Pi 自身的查找顺序一致：
  /// `AGENTS.override.md` 存在时替代其余候选名。
  Future<File?> _activeRuleFile(Directory root) async {
    final File override = File(_join(root.path, 'AGENTS.override.md'));
    if (await override.exists()) return override;
    for (final String name in ruleFileCandidates) {
      if (name == 'AGENTS.override.md') continue;
      final File file = File(_join(root.path, name));
      if (await file.exists()) return file;
    }
    return null;
  }

  Future<List<PiGlobalEntry>> _readRules(
    Directory root,
    List<String> warnings,
  ) async {
    final File? file = await _activeRuleFile(root);
    if (file == null) return const <PiGlobalEntry>[];
    try {
      final FileStat stat = await file.stat();
      if (stat.size > maxRulesBytes) {
        warnings.add('Pi 全局规则文件过大已跳过：${file.path}');
        return const <PiGlobalEntry>[];
      }
    } on FileSystemException catch (error) {
      warnings.add('读取 Pi 全局规则失败：${error.message}');
      return const <PiGlobalEntry>[];
    }
    return <PiGlobalEntry>[
      PiGlobalEntry(
        kind: PiGlobalResourceKind.rules,
        name: _basename(file.path),
        path: file.path,
      ),
    ];
  }

  static String _join(String base, String name) =>
      '$base${Platform.isWindows ? '\\' : '/'}$name';

  static String _basename(String path) {
    final int index = path.lastIndexOf(RegExp(r'[\\/]'));
    return index < 0 ? path : path.substring(index + 1);
  }

  static String _dirname(String path) {
    final int index = path.lastIndexOf(RegExp(r'[\\/]'));
    return index <= 0 ? path : path.substring(0, index);
  }

  static String _extensionOf(String path) {
    final String name = _basename(path);
    final int index = name.lastIndexOf('.');
    return index <= 0 ? '' : name.substring(index).toLowerCase();
  }

  static String _basenameWithoutExtension(String path) {
    final String name = _basename(path);
    final int index = name.lastIndexOf('.');
    return index <= 0 ? name : name.substring(0, index);
  }
}

/// 用户主目录下的 Pi 全局目录：`~/.pi/agent`。
///
/// 与 Pi 自己解析 agent 目录的结果一致；`PI_CODING_AGENT_DIR` 存在时以它为准，
/// 方便用户把 Pi 配置放在别处。
String defaultPiGlobalAgentDirectory() {
  final String configured =
      Platform.environment['PI_CODING_AGENT_DIR']?.trim() ?? '';
  if (configured.isNotEmpty) return configured;
  final String home =
      Platform.environment['HOME']?.trim() ??
      Platform.environment['USERPROFILE']?.trim() ??
      '';
  if (home.isEmpty) return '';
  return '$home${Platform.isWindows ? '\\' : '/'}.pi'
      '${Platform.isWindows ? '\\' : '/'}agent';
}
