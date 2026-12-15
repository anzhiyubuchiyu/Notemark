/// 模块节点初始化失败的原因，携带足以让用户判断的上下文。
class MemoryModuleInitException implements Exception {
  const MemoryModuleInitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次提交的模块行：完整路径、导航说明与归类的索引对象 id。
typedef MemoryModuleEntry = ({
  String name,
  String summary,
  List<String> objectRefs,
});

/// 模块节点初始化的提示词与提交校验。
///
/// 归纳由 Agent 会话完成：页面只负责打开会话并预填提示词，模型用
/// `initialize_memory_modules` 提交模块树，这里负责硬性校验与父级补全。
/// 校验不通过时整份拒绝，不会写入半份模块树。
abstract final class MemoryModuleInit {
  /// 允许的模块数量上限（模型提交的模块）。
  static const int maxModules = 80;

  /// 模块树上限：提交的模块加上由路径补出的父级不能超过它。
  static const int maxTreeModules = 240;

  /// 单个模块最多归类的索引对象数量。
  static const int maxObjectsPerModule = 40;

  /// 单段模块路径的最大长度。
  static const int maxPathCharacters = 200;

  /// 单个模块说明的最大长度。
  static const int maxSummaryCharacters = 200;

  /// 单段模块名的最大长度。
  static const int maxSegmentCharacters = 64;

  /// 打开模块初始化会话时预填的提示词。
  static String prompt({
    required String projectName,
    required bool hasIndex,
    required bool reinitializing,
  }) {
    final String label = projectName.trim().isEmpty
        ? '当前项目'
        : projectName.trim();
    final StringBuffer buffer = StringBuffer()
      ..writeln('为项目「$label」初始化模块节点。')
      ..writeln()
      ..writeln('这一步只产出模块清单：把本项目归纳成模块树，让用户一眼看懂项目被分成哪些知识模块。')
      ..writeln()
      ..writeln('可以读取的数据：')
      ..writeln(
        '- 当前会话的工作目录就是本项目根：用 read / bash 直接读这里的文件与目录，'
        '不要读同级其它目录里的项目内容。',
      )
      ..writeln(
        '- 本项目记忆：用 read_memory_graph / search_memory_graph 读取（项目参数由会话自带，不需要手填；'
        '查未归类记忆时 module 传「$unclassifiedModuleName」）。',
      )
      ..writeln(
        hasIndex
            ? '- 本项目已接入 AOCI 索引：读项目根的 aoci.txt（文件名与卷文件）；'
                  '也可以用 aoci_ 工具读取索引对象，作为模块划分与导航归类的依据。'
            : '- 本项目没有接入 AOCI 索引：不要凭空编造索引对象，objectRefs 一律留空数组。',
      )
      ..writeln(
        reinitializing
            ? '- 本项目已有模块清单：先用 list_memory_modules 读取现有模块，'
                  '重新归纳时优先沿用仍然成立的路径与说明，不要无故改名或丢掉有效分区。'
            : '- 本项目还没有模块清单：不需要先读取模块。',
      )
      ..writeln()
      ..writeln('模块树规则：')
      ..writeln(
        '- 模块数量按项目实际复杂度决定，不要凑数，也不要过度拆分；提交的模块总数不超过 $maxModules 个（父级路径由程序补出，不计入）。',
      )
      ..writeln('- 每个模块给出完整路径，父级用 / 分隔（例如「研发/编辑器」）；父级不必单独列出。')
      ..writeln('- 路径是规范的相对路径：不含空段、点段（. 或 ..）、冒号与不可见字符，不以 / 开头或结尾。')
      ..writeln('- 路径里不要使用「未分类」作为模块名：它是记忆挂不上模块时由图谱合成的兜底节点。')
      ..writeln('- summary 用一句话说明该模块如何帮助组织记忆与导航，不要复述 AOCI 的职责、契约或约束。')
      ..writeln(
        '- objectRefs 是该模块相关的索引对象 id，只能来自本项目根 aoci.txt 里的对象'
        '（形如 code:... 或 database://...）；这些对象只作为模块导航归类，不表示实现关系；没有对象就留空数组。',
      )
      ..writeln()
      ..writeln(
        reinitializing
            ? '本项目已有模块清单，这次是重新初始化：提交后整体覆盖现有模块清单，记忆记录本身不受影响。'
            : '本项目还没有模块清单：提交后写入模块清单，记忆记录本身不受影响。',
      )
      ..writeln(
        '完成后调用 initialize_memory_modules 一次性提交完整模块树；工具返回校验错误时按错误信息修正后重新提交。'
        '不要写记忆正文，也不要改动现有记忆的模块归属。最后用一句话报告模块数量和覆盖范围。',
      );
    return buffer.toString();
  }

  /// 校验模型提交的模块数组，返回可直接落库的模块行。
  ///
  /// [objectIds] 是该项目 AOCI 索引里的真实对象 id：给出时模块只保留指向
  /// 这些对象的导航归类；没有索引时按 id 形状过滤。
  /// 任一硬性条件不满足就抛出 [MemoryModuleInitException]，调用方整体放弃，
  /// 不会写入半份模块树。
  static List<MemoryModuleEntry> parse(Object? raw, {Set<String>? objectIds}) {
    if (raw is! List || raw.isEmpty) {
      throw const MemoryModuleInitException('提交内容缺少 modules 数组。');
    }
    if (raw.length > maxModules) {
      throw MemoryModuleInitException('模块数量 ${raw.length} 超过上限 $maxModules。');
    }
    final Map<String, MemoryModuleEntry> modules =
        <String, MemoryModuleEntry>{};
    for (final Object? item in raw) {
      if (item is! Map) {
        throw const MemoryModuleInitException('存在结构不完整的模块定义。');
      }
      final Object? rawPath = item['path'];
      final Object? rawSummary = item['summary'];
      final Object? rawObjects = item['objectRefs'];
      if (rawPath is! String) {
        throw const MemoryModuleInitException('存在缺少完整路径的模块定义。');
      }
      if (rawSummary != null && rawSummary is! String) {
        throw const MemoryModuleInitException('模块 summary 必须是字符串。');
      }
      if (rawObjects != null && rawObjects is! List) {
        throw const MemoryModuleInitException('模块 objectRefs 必须是数组。');
      }
      final String? path = canonicalPath(rawPath);
      if (path == null) {
        throw MemoryModuleInitException('模块路径不合法：${rawPath.trim()}。');
      }
      if (modules.containsKey(path)) {
        throw MemoryModuleInitException('模块路径重复：$path。');
      }
      final List<String> objectRefs = <String>[];
      for (final Object? value
          in (rawObjects as List<dynamic>?) ?? const <dynamic>[]) {
        if (value is! String) {
          throw MemoryModuleInitException('模块「$path」的对象 id 必须是字符串。');
        }
        final String objectId = value.trim();
        if (!_objectIdPattern.hasMatch(objectId)) continue;
        if (objectIds != null && !objectIds.contains(objectId)) continue;
        if (objectRefs.contains(objectId)) continue;
        if (objectRefs.length >= maxObjectsPerModule) break;
        objectRefs.add(objectId);
      }
      modules[path] = (
        name: path,
        summary: _bounded(
          (rawSummary as String?)?.trim() ?? '',
          maxSummaryCharacters,
        ),
        objectRefs: List<String>.unmodifiable(objectRefs),
      );
    }

    // 父级路径由 / 推出：模型只给出叶子时补出中间层，让记忆也能挂到父级模块。
    for (final String path in modules.keys.toList()) {
      final List<String> parts = path.split('/');
      for (int depth = 1; depth < parts.length; depth++) {
        final String parent = parts.take(depth).join('/');
        modules.putIfAbsent(
          parent,
          () => (name: parent, summary: '', objectRefs: const <String>[]),
        );
      }
    }
    if (modules.length > maxTreeModules) {
      throw MemoryModuleInitException(
        '模块树节点数量 ${modules.length}（含父级路径）超过上限 $maxTreeModules。',
      );
    }
    return List<MemoryModuleEntry>.unmodifiable(
      modules.values.toList()..sort(
        (MemoryModuleEntry a, MemoryModuleEntry b) => a.name.compareTo(b.name),
      ),
    );
  }

  /// 模块路径的规范形式；不是规范相对路径时返回 null。
  ///
  /// 允许中文、空格与括号，不允许空段、点段、冒号、不可见字符与「未分类」段名。
  static String? canonicalPath(String raw) {
    final String value = raw.replaceAll('\\', '/').trim();
    if (value.isEmpty || value.runes.length > maxPathCharacters) return null;
    if (_unsafePathCharacters.hasMatch(value)) return null;
    final List<String> parts = value.split('/');
    for (final String part in parts) {
      final String segment = part.trim();
      if (segment.isEmpty || segment == '.' || segment == '..') return null;
      if (segment == unclassifiedModuleName) return null;
      if (segment.runes.length > maxSegmentCharacters) return null;
    }
    return parts.map((String part) => part.trim()).join('/');
  }

  /// 记忆挂不上模块时图谱合成的兜底节点名；模块路径不得使用它。
  static const String unclassifiedModuleName = '未分类';

  /// 合法的索引对象 id：代码对象或数据库对象。
  static final RegExp _objectIdPattern = RegExp(r'^(code:.+|database://\S.*)$');

  static final RegExp _unsafePathCharacters = RegExp(r'[\\:\x00-\x1F\x7F]');

  static String _bounded(String value, int maxCharacters) =>
      value.runes.length > maxCharacters
      ? String.fromCharCodes(value.runes.take(maxCharacters))
      : value;
}
