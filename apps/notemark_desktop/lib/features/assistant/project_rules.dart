import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:path/path.dart' as p;

/// 项目规则基础文件名：同一目录下的这些文件都会加载。
///
/// 取值来自 [ruleFileCandidates]：Pi 全局规则与工作区规则用同一组候选名，
/// 两边不会因名单不一致而出现「Pi 读得到、应用读不到」。
/// `AGENTS.override.md` 仍保留最高优先级：它存在时替代同目录的其余文件。
const List<String> projectRuleFileNames = ruleFileCandidates;

/// 同目录局部覆盖层，在基础文件之后加载；用于个人或本机覆盖。
const List<String> projectRuleLocalFileNames = ruleLocalFileCandidates;

/// 随系统提示词下发的项目规则上限（字符数）。超出时保留最靠近工作区的文件。
const int maxProjectRuleCharacters = 24000;

/// 单个规则文件超过这个字节数时不读进上下文，避免把大文件整块塞给模型。
const int _maxProjectRuleFileBytes = 1024 * 1024;

/// 收集工作区及其上级目录的项目规则文件，拼成一段可下发的系统提示词。
///
/// 项目根由 `.git` 标记识别：找到时只读到该目录，不越过项目边界；没有标记时
/// 保持原有的向上查找行为。每个目录先加载基础文件，再加载 `.local.md` 覆盖层；
/// 同目录内容（trim 后）相同的文件只保留先出现的一份。越靠近工作区的目录优先级
/// 越高，[maxCharacters] 不够时先丢掉最外层的文件。没有规则文件或目录不可读时
/// 返回空串。
///
/// [globalRulesPath] 给出时追加一段全局规则：它属于最低优先级，排在所有
/// 工作区规则之后，内容相同则不重复写入。
///
/// [skipGlobalRules] 为 true 时不追加全局规则：调用方已把同一份内容作为系统
/// 提示词正文下发，再拼进规则清单会重复。
Future<String> loadProjectRules(
  String workspaceDirectory, {
  int maxCharacters = maxProjectRuleCharacters,
  String globalRulesPath = '',
  bool skipGlobalRules = false,
}) async {
  final String workspace = workspaceDirectory.trim();
  if (workspace.isEmpty || maxCharacters <= 0) return '';
  Directory directory;
  try {
    directory = Directory(await Directory(workspace).resolveSymbolicLinks());
  } on FileSystemException {
    return '';
  }
  final Directory? foundRoot = await findWorkspaceProjectRoot(directory);
  // 只有工作区位于项目根之内（或就是项目根）时才把该标记当边界；
  // 否则标记在另一棵目录树上，继续按无边界处理。
  final Directory? projectRoot =
      foundRoot != null &&
          (p.equals(foundRoot.path, directory.path) ||
              p.isWithin(foundRoot.path, directory.path))
      ? foundRoot
      : null;
  // 由内向外按目录收集：同目录内保持基础文件 → 局部覆盖层的顺序，
  // 目录之间在渲染时反转为“外层在前、工作区在后”。
  final List<List<({String path, String content})>> nearestFirst =
      <List<({String path, String content})>>[];
  var budget = maxCharacters;
  var current = directory;
  while (budget > 0) {
    final List<({String path, String content})> rules = await _readRulesOf(
      current,
    );
    final List<({String path, String content})> retained =
        <({String path, String content})>[];
    for (final ({String path, String content}) rule in rules) {
      if (budget <= 0) break;
      final String content = _clipToBudget(rule.content, budget);
      final bool clipped = content.length < rule.content.length;
      retained.add((
        path: rule.path,
        content: clipped ? '$content\n… (truncated)' : content,
      ));
      budget -= content.length;
      if (clipped) break;
    }
    if (retained.isNotEmpty) nearestFirst.add(retained);
    final Directory parent = current.parent;
    if (p.equals(parent.path, current.path)) break;
    // 到达项目根后停止：项目边界之外的规则不属于当前项目。
    if (projectRoot != null && p.equals(current.path, projectRoot.path)) {
      break;
    }
    current = parent;
  }
  if (nearestFirst.isEmpty &&
      (skipGlobalRules || globalRulesPath.trim().isEmpty)) {
    return '';
  }
  final StringBuffer buffer = StringBuffer()..write('\n\n<system-reminder>');
  if (nearestFirst.isNotEmpty) {
    buffer.write('\nProject rules follow; they have lower priority than global rules.');
  }
  for (final List<({String path, String content})> directoryRules
      in nearestFirst.reversed) {
    for (final ({String path, String content}) rule in directoryRules) {
      buffer
        ..write('\n\n### ')
        ..write(_displayPath(rule.path, directory.path))
        ..write('\n')
        ..write(rule.content);
    }
  }
  // 全局规则排在最后：它是整个清单里最宽泛的一层，工作区规则更具体。
  final ({String path, String content})? globalRule = skipGlobalRules
      ? null
      : await _readGlobalRules(
          globalRulesPath,
          budget: budget,
          skipContent: <String>{
            for (final List<({String path, String content})> directoryRules
                in nearestFirst)
              for (final ({String path, String content}) rule in directoryRules)
                rule.content.trim(),
          },
        );
  // 两条都没有内容时不下发空壳：只有全局规则且它已被当作系统提示词下发时，
  // 这里没有任何新信息。
  if (nearestFirst.isEmpty && globalRule == null) return '';
  if (globalRule != null) {
    buffer
      ..write('\n\n### ')
      ..write('Pi global rules (')
      ..write(p.basename(globalRule.path))
      ..write(')\n')
      ..write(globalRule.content);
  }
  buffer.write('\n</system-reminder>');
  return buffer.toString();
}

/// 读取一份全局规则，作为最低优先级的一条；不可读、超预算或与已有规则重复时返回 null。
Future<({String path, String content})?> _readGlobalRules(
  String path, {
  required int budget,
  required Set<String> skipContent,
}) async {
  if (path.trim().isEmpty || budget <= 0) return null;
  final ({String path, String content})? rule = await _readRule(path.trim());
  if (rule == null) return null;
  if (skipContent.contains(rule.content.trim())) return null;
  final String content = _clipToBudget(rule.content, budget);
  if (content.isEmpty) return null;
  final bool clipped = content.length < rule.content.length;
  return (
    path: rule.path,
    content: clipped ? '$content\n… (truncated)' : content,
  );
}

/// 规则标题里显示的位置：工作区之内的规则给相对路径。
///
/// 绝对路径会随系统提示词一起进入模型上下文，既暴露本机目录结构，也随机器变化
/// 破坏提示缓存；模型只需要知道「哪一层目录、哪个文件名」，相对路径已经足够。
String _displayPath(String path, String workspace) {
  final String relative = p.relative(path, from: workspace);
  return p.isAbsolute(relative) ? p.basename(path) : p.normalize(relative);
}

/// 按 [budget] 截断规则正文，绝不切开代理对。
///
/// Dart 的 `String.length` 与 `substring` 都以 UTF-16 码元计数：直接按预算切会
/// 把表情等补充平面字符切成孤立代理对，下发后既不是合法文本，也可能让下游编码
/// 失败。这里在预算位置是代理对的中段时退回一个码元。
String _clipToBudget(String content, int budget) {
  if (content.length <= budget) return content;
  var end = budget;
  if (end > 0 && _isHighSurrogate(content.codeUnitAt(end - 1))) {
    end -= 1;
  }
  return content.substring(0, end);
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

/// 工作区与 Git worktree 都以最近的 .git 目录或文件为项目边界。
Future<Directory?> findWorkspaceProjectRoot(Directory workspace) async {
  var current = workspace;
  while (true) {
    try {
      final type = await FileSystemEntity.type(p.join(current.path, '.git'));
      if (type == FileSystemEntityType.directory ||
          type == FileSystemEntityType.file) {
        return current;
      }
    } on FileSystemException {
      // 目录不可读时继续向上，不因为一次探测失败放弃全部规则。
    }
    final Directory parent = current.parent;
    if (p.equals(parent.path, current.path)) return null;
    current = parent;
  }
}

/// 一个目录里的规则内容，按基础文件、局部覆盖层的顺序返回，并去掉内容重复项。
Future<List<({String path, String content})>> _readRulesOf(
  Directory directory,
) async {
  final String overridePath = p.join(directory.path, 'AGENTS.override.md');
  final ({String path, String content})? override = await _readRule(
    overridePath,
  );
  if (override != null) {
    return <({String path, String content})>[override];
  }
  final List<({String path, String content})> rules =
      <({String path, String content})>[];
  final Set<String> seen = <String>{};
  for (final String name in <String>[
    ...projectRuleFileNames,
    ...projectRuleLocalFileNames,
  ]) {
    if (name == 'AGENTS.override.md') continue;
    final ({String path, String content})? rule = await _readRule(
      p.join(directory.path, name),
    );
    if (rule == null) continue;
    if (!seen.add(rule.content.trim())) continue;
    rules.add(rule);
  }
  return rules;
}

/// 一个规则文件的内容；不存在、不可读或不是 UTF-8 时返回 null。
Future<({String path, String content})?> _readRule(String path) async {
  final File file = File(path);
  try {
    if (!await file.exists()) return null;
    final FileStat stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) return null;
    if (stat.size > _maxProjectRuleFileBytes) return null;
    final String content = utf8
        .decode(await file.readAsBytes())
        .replaceFirst('\uFEFF', '')
        .trimRight();
    if (content.trim().isEmpty) return null;
    return (path: p.normalize(file.path), content: content);
  } on FileSystemException {
    return null;
  } on FormatException {
    // 非 UTF-8 规则文件跳过，不影响其它目录。
    return null;
  }
}
