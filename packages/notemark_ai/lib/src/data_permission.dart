/// AI 可以访问的应用数据域。
///
/// 四个数据域覆盖笔记、知识库、待办任务与记忆库；项目认知（AOCI）与文件、
/// 会话、技能、网络、界面、目标、团队等工具不属于这四个域，不受应用数据
/// 权限限制。
enum AssistantDataDomain {
  notes('notes', '笔记'),
  knowledge('knowledge', '知识库'),
  todos('todos', '待办任务'),
  memory('memory', '记忆库');

  const AssistantDataDomain(this.wireName, this.label);

  /// 配置文件里的稳定标识。
  final String wireName;

  /// 界面与提示文案里的中文名。
  final String label;

  static AssistantDataDomain? fromWire(String? value) {
    for (final AssistantDataDomain domain in values) {
      if (domain.wireName == value) {
        return domain;
      }
    }
    return null;
  }
}

/// 一次工具调用用到的数据域与读/写性质。
class AssistantDataAccess {
  const AssistantDataAccess(this.domain, {this.write = false});

  final AssistantDataDomain domain;

  /// 是否写入该数据域；只读工具为 false。
  final bool write;

  /// 权限条目名：例如「笔记读取」「待办任务写入」。
  String get label => '${domain.label}${write ? '写入' : '读取'}';

  @override
  bool operator ==(Object other) =>
      other is AssistantDataAccess &&
      other.domain == domain &&
      other.write == write;

  @override
  int get hashCode => Object.hash(domain, write);

  @override
  String toString() => 'AssistantDataAccess(${domain.wireName}, write: $write)';
}

/// 应用数据权限：按数据域分别登记读取与写入授权，另有独立的「远程」许可。
///
/// 缺省与历史配置都按「全部授权」处理，旧配置没有该字段时不会锁死任何数据域；
/// 旧配置没有 `remote` 字段时同样按允许远程处理，主机自身的「允许 AI 访问」
/// 仍是逐台开关。
class AssistantDataPermissions {
  const AssistantDataPermissions({
    this.read = _allDomains,
    this.write = _allDomains,
    this.remote = true,
  });

  /// 四个数据域全部可读可写，并允许远程。
  static const AssistantDataPermissions all = AssistantDataPermissions();

  /// 四个数据域全部可读、全部不可写，并允许远程。
  static const AssistantDataPermissions readsOnly = AssistantDataPermissions(
    write: <AssistantDataDomain>{},
  );

  /// 全部数据域。
  static Set<AssistantDataDomain> get domains =>
      Set<AssistantDataDomain>.unmodifiable(_allDomains);

  final Set<AssistantDataDomain> read;
  final Set<AssistantDataDomain> write;

  /// 是否允许 AI 打开 SSH 后台终端：读取输出与发送输入都归这一项，不再区分读写。
  final bool remote;

  bool canRead(AssistantDataDomain domain) => read.contains(domain);

  bool canWrite(AssistantDataDomain domain) => write.contains(domain);

  /// 该数据访问是否已授权：写入看写入集合，读取看读取集合。
  bool canAccess(AssistantDataAccess access) =>
      access.write ? canWrite(access.domain) : canRead(access.domain);

  /// 该数据访问是否被关闭，用于界面与提示文案。
  bool isClosed(AssistantDataAccess access) => !canAccess(access);

  /// 已关闭的权限条目数：读取与写入各有四个数据域，远程算一项。
  int get closedCount =>
      AssistantDataDomain.values.length * 2 -
      read.length -
      write.length +
      (remote ? 0 : 1);

  /// 四条数据域的读写与远程是否全部授权。
  bool get isAllGranted => closedCount == 0;

  AssistantDataPermissions copyWith({
    Set<AssistantDataDomain>? read,
    Set<AssistantDataDomain>? write,
    bool? remote,
  }) => AssistantDataPermissions(
    read: read ?? this.read,
    write: write ?? this.write,
    remote: remote ?? this.remote,
  );

  /// 切换一个权限条目：勾选即授权，取消即关闭。
  AssistantDataPermissions withAccess(
    AssistantDataAccess access,
    bool granted,
  ) {
    final Set<AssistantDataDomain> target = access.write ? write : read;
    final Set<AssistantDataDomain> next = <AssistantDataDomain>{...target};
    if (granted) {
      next.add(access.domain);
    } else {
      next.remove(access.domain);
    }
    return access.write ? copyWith(write: next) : copyWith(read: next);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'read': _toWireList(read),
    'write': _toWireList(write),
    'remote': remote,
  };

  /// 解析配置里的数据权限；字段缺失或结构不可识别时按全部授权处理，
  /// 保证没有该字段的历史配置仍然可用。旧配置没有 `remote` 时按允许处理。
  factory AssistantDataPermissions.fromJson(Object? json) {
    if (json is! Map) return AssistantDataPermissions.all;
    final Set<AssistantDataDomain> read = _parseDomains(json['read']);
    final Set<AssistantDataDomain> write = _parseDomains(json['write']);
    return AssistantDataPermissions(
      read: read,
      write: write,
      remote: json['remote'] != false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AssistantDataPermissions &&
      _sameDomains(other.read, read) &&
      _sameDomains(other.write, write) &&
      other.remote == remote;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(_toWireList(read)),
    Object.hashAll(_toWireList(write)),
    remote,
  );

  @override
  String toString() =>
      'AssistantDataPermissions(read: ${_toWireList(read)}, '
      'write: ${_toWireList(write)}, remote: $remote)';
}

const Set<AssistantDataDomain> _allDomains = <AssistantDataDomain>{
  AssistantDataDomain.notes,
  AssistantDataDomain.knowledge,
  AssistantDataDomain.todos,
  AssistantDataDomain.memory,
};

List<String> _toWireList(Set<AssistantDataDomain> domains) {
  final List<String> names = <String>[
    for (final AssistantDataDomain domain in domains) domain.wireName,
  ];
  names.sort();
  return names;
}

Set<AssistantDataDomain> _parseDomains(Object? raw) {
  if (raw is! List) return _allDomains;
  final Set<AssistantDataDomain> domains = <AssistantDataDomain>{};
  for (final Object? item in raw) {
    final AssistantDataDomain? domain = AssistantDataDomain.fromWire(
      item is String ? item : null,
    );
    if (domain != null) domains.add(domain);
  }
  return domains;
}

bool _sameDomains(
  Set<AssistantDataDomain> left,
  Set<AssistantDataDomain> right,
) {
  if (left.length != right.length) return false;
  for (final AssistantDataDomain domain in left) {
    if (!right.contains(domain)) return false;
  }
  return true;
}
