/// 远程文件管理的连接协议。
///
/// 三种协议共用一套「保存连接 → 一键连接 → 浏览远端目录」的交互，
/// 差异集中在各自的客户端实现里：SFTP 走 `dartssh2`，FTP 走 `ftpconnect`，
/// SMB 通过 Windows 共享路径（UNC）访问，由系统网络凭据完成认证。
enum RemoteProtocol {
  sftp('sftp', 'SFTP', 'SFTP（SSH 加密）', '推荐使用：认证与传输均加密，默认端口 22。', 22),
  ftp('ftp', 'FTP', 'FTP（明文）', '明文传输，仅在可信内网使用，默认端口 21。', 21),
  smb('smb', 'SMB', 'SMB（共享文件夹）', '按 Windows 共享访问，需填写共享名称，默认端口 445。', 445);

  const RemoteProtocol(
    this.wireName,
    this.label,
    this.title,
    this.hint,
    this.defaultPort,
  );

  /// 落盘与比较用的稳定标识。
  final String wireName;

  /// 简短标签，用于列表与胶囊。
  final String label;

  /// 协议选择器里的完整名称。
  final String title;

  /// 协议说明，随选择变化展示在表单下方。
  final String hint;

  final int defaultPort;

  /// SMB 走系统共享，不需要在本应用里保存口令。
  bool get supportsPassword => this != RemoteProtocol.smb;

  bool get needsShare => this == RemoteProtocol.smb;

  static RemoteProtocol fromWire(String? value) {
    for (final RemoteProtocol protocol in values) {
      if (protocol.wireName == value) {
        return protocol;
      }
    }
    return RemoteProtocol.sftp;
  }
}

/// 一条已保存的远程文件连接。
///
/// 口令不进这份配置：它按 [id] 存进系统安全存储，导出时不会带走凭据。
class RemoteConnection {
  const RemoteConnection({
    required this.id,
    required this.name,
    required this.host,
    required this.userName,
    this.protocol = RemoteProtocol.sftp,
    this.port = 22,
    this.shareName = '',
    this.domain = '',
    this.initialDirectory = '',
    this.updatedMs = 0,
    this.fromSsh = false,
  });

  final String id;
  final String name;
  final String host;
  final String userName;
  final RemoteProtocol protocol;
  final int port;

  /// SMB 共享名称，例如 `shared`；其它协议留空。
  final String shareName;

  /// SMB 域或工作组名称，可留空。
  final String domain;

  /// 连接成功后进入的目录；留空表示协议默认目录。
  final String initialDirectory;

  final int updatedMs;

  /// SSH 派生连接只在内存中存在，与独立保存的同 ID 连接分别管理。
  final bool fromSsh;
  String get sourceKey => fromSsh ? 'ssh:$id' : 'files:$id';

  String get displayName => name.trim().isEmpty ? host : name.trim();

  /// 登录名：SMB 允许 `域\用户` 形式，其它协议直接用用户名。
  String get loginName {
    final String user = userName.trim();
    final String realm = domain.trim();
    if (protocol != RemoteProtocol.smb || realm.isEmpty || user.isEmpty) {
      return user;
    }
    return '$realm\\$user';
  }

  /// 连接目标：[userName]@[host]。
  String get target => userName.trim().isEmpty ? host : '$userName@$host';

  /// 列表与工具栏里的一行摘要。
  String get summary => '${protocol.label} · $target:$port';

  /// SMB 根路径：`\\host\share`；非 SMB 返回空字符串。
  String get smbRoot {
    if (protocol != RemoteProtocol.smb) return '';
    final String share = shareName.trim();
    return share.isEmpty ? '\\\\${host.trim()}' : '\\\\${host.trim()}\\$share';
  }

  /// 连接建立后打开的第一个目录。
  ///
  /// SMB 以共享根为起点，可以再叠加 [initialDirectory]；SFTP/FTP 直接用
  /// [initialDirectory]，留空时交给协议自身决定（SFTP 家目录、FTP 登录目录）。
  String get startPath {
    if (protocol == RemoteProtocol.smb) {
      final String base = smbRoot;
      final String extra = initialDirectory.trim();
      if (extra.isEmpty) return base;
      return RemotePath.join(
        RemoteProtocol.smb,
        base,
        extra.replaceAll('/', '\\'),
      );
    }
    final String extra = initialDirectory.trim();
    if (extra.isEmpty) return '';
    return RemotePath.normalize(protocol, extra);
  }

  RemoteConnection copyWith({
    String? id,
    String? name,
    String? host,
    String? userName,
    RemoteProtocol? protocol,
    int? port,
    String? shareName,
    String? domain,
    String? initialDirectory,
    int? updatedMs,
  }) {
    return RemoteConnection(
      id: id ?? this.id,
      name: name ?? this.name,
      host: host ?? this.host,
      userName: userName ?? this.userName,
      protocol: protocol ?? this.protocol,
      port: port ?? this.port,
      shareName: shareName ?? this.shareName,
      domain: domain ?? this.domain,
      initialDirectory: initialDirectory ?? this.initialDirectory,
      updatedMs: updatedMs ?? this.updatedMs,
      fromSsh: fromSsh,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'host': host,
    'userName': userName,
    'protocol': protocol.wireName,
    'port': port,
    'shareName': shareName,
    'domain': domain,
    'initialDirectory': initialDirectory,
    'updatedMs': updatedMs,
  };

  factory RemoteConnection.fromJson(Map<String, dynamic> json) {
    final RemoteProtocol protocol = RemoteProtocol.fromWire(
      json['protocol'] as String?,
    );
    final int port = (json['port'] as num?)?.toInt() ?? protocol.defaultPort;
    return RemoteConnection(
      id: '${json['id'] ?? ''}'.trim(),
      name: '${json['name'] ?? ''}',
      host: '${json['host'] ?? ''}'.trim(),
      userName: '${json['userName'] ?? ''}'.trim(),
      protocol: protocol,
      port: port.clamp(1, 65535),
      shareName: '${json['shareName'] ?? ''}'.trim(),
      domain: '${json['domain'] ?? ''}'.trim(),
      initialDirectory: '${json['initialDirectory'] ?? ''}'.trim(),
      updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 远端目录里的一条条目。
class RemoteEntry {
  const RemoteEntry({
    required this.name,
    required this.isDirectory,
    this.size,
    this.modifiedMs,
  });

  final String name;
  final bool isDirectory;
  final int? size;

  /// 远端修改时间；协议未提供时为 null。
  final int? modifiedMs;

  /// 人类可读的大小，目录不显示尺寸。
  String get sizeLabel {
    if (isDirectory || size == null) return '';
    return RemoteFileFormat.bytes(size!);
  }

  String get modifiedLabel =>
      modifiedMs == null ? '' : RemoteFileFormat.time(modifiedMs!);

  /// 类型列文案。
  String get typeLabel => isDirectory ? '目录' : '文件';
}

/// 传输任务的方向。
enum RemoteTransferDirection {
  upload('上传'),
  download('下载');

  const RemoteTransferDirection(this.label);

  final String label;
}

/// 正在进行的传输任务。
///
/// 只承载界面展示需要的状态；真正的读写由各协议客户端完成，
/// 进度通过 [transferred] 递增回传。
class RemoteTransferTask {
  const RemoteTransferTask({
    required this.id,
    required this.direction,
    required this.name,
    required this.totalBytes,
    this.transferred = 0,
    this.failed = false,
    this.completed = false,
    this.message,
  });

  final String id;
  final RemoteTransferDirection direction;
  final String name;
  final int totalBytes;
  final int transferred;
  final bool failed;
  final bool completed;
  final String? message;

  bool get done => failed || completed;

  double get progress =>
      totalBytes <= 0 ? 0 : (transferred / totalBytes).clamp(0.0, 1.0);

  RemoteTransferTask copyWith({
    int? transferred,
    bool? failed,
    bool? completed,
    String? message,
    int? totalBytes,
  }) {
    return RemoteTransferTask(
      id: id,
      direction: direction,
      name: name,
      totalBytes: totalBytes ?? this.totalBytes,
      transferred: transferred ?? this.transferred,
      failed: failed ?? this.failed,
      completed: completed ?? this.completed,
      message: message ?? this.message,
    );
  }
}

/// 远端文件界面用到的格式化。
abstract final class RemoteFileFormat {
  /// 字节数转可读尺寸，保留一位小数。
  static String bytes(int value) {
    if (value < 1024) return '$value B';
    const List<String> units = <String>['KB', 'MB', 'GB', 'TB'];
    double size = value / 1024;
    int unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit += 1;
    }
    return '${size.toStringAsFixed(size >= 10 ? 0 : 1)} ${units[unit]}';
  }

  /// 时间戳转 `2026-11-25 21:00`。
  static String time(int ms) {
    final DateTime value = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int part) => part.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}';
  }
}

/// 远端路径拼接：按协议使用分隔符，并处理 `.`、`..` 与重复分隔符。
///
/// 两种形态各自独立处理：FTP/SFTP 是 POSIX 绝对路径，SMB 是以
/// `\\host\share` 打头的共享内路径，`..` 不会把共享本身弹出去。
abstract final class RemotePath {
  /// 协议分隔符：SMB 用反斜杠，FTP/SFTP 用正斜杠。
  static String separatorOf(RemoteProtocol protocol) =>
      protocol == RemoteProtocol.smb ? '\\' : '/';

  /// 把 [relative] 接到 [base] 上。
  ///
  /// [relative] 以分隔符开头时视为绝对路径，直接接管（SMB 除外：
  /// 共享根始终保留，绝对路径只在其内部解析）。
  static String join(RemoteProtocol protocol, String base, String relative) {
    final String name = relative.trim();
    if (name.isEmpty) return base;
    if (protocol == RemoteProtocol.smb) {
      if (name.startsWith(r'\\')) return normalize(protocol, name);
      if (name == '..') return parent(protocol, base);
      if (name == '.') return base;
      if (name.startsWith(r'\')) return normalize(protocol, '$base$name');
      return normalize(protocol, '$base\\$name');
    }
    if (name.startsWith('/')) return normalize(protocol, name);
    if (name == '..') return parent(protocol, base);
    if (name == '.') return base;
    return normalize(protocol, '$base/$name');
  }

  /// 当前目录的上级目录；已到根时返回原路径。
  static String parent(RemoteProtocol protocol, String path) {
    if (protocol == RemoteProtocol.smb) return _parentSmb(path);
    final String normalized = normalize(protocol, path);
    if (normalized == '/') return '/';
    final int index = normalized.lastIndexOf('/');
    return index <= 0 ? '/' : normalized.substring(0, index);
  }

  /// 去掉重复分隔符与 `.`，解析 `..`；绝对路径保持绝对。
  static String normalize(RemoteProtocol protocol, String path) {
    if (protocol == RemoteProtocol.smb) return _normalizeSmb(path);
    final List<String> parts = <String>[];
    for (final String segment in path.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(segment);
    }
    return '/${parts.join('/')}';
  }

  static String _parentSmb(String path) {
    final String normalized = _normalizeSmb(path);
    final List<String> segments = _smbSegments(normalized);
    // 主机与共享名两段构成 SMB 的根目录，不再继续上溯。
    if (segments.length <= 2) return normalized;
    segments.removeLast();
    return '\\\\${segments.join('\\')}';
  }

  static String _normalizeSmb(String path) {
    final List<String> segments = _smbSegments(path.trim());
    final List<String> resolved = <String>[];
    for (final String segment in segments) {
      if (segment == '.') continue;
      if (segment == '..') {
        if (resolved.length > 2) resolved.removeLast();
        continue;
      }
      resolved.add(segment);
    }
    if (resolved.isEmpty) return r'\\';
    return '\\\\${resolved.join('\\')}';
  }

  /// 拆分 UNC 路径：去掉开头的反斜杠，保留每一段。
  static List<String> _smbSegments(String path) => <String>[
    for (final String segment in path.split('\\'))
      if (segment.isNotEmpty) segment,
  ];

  /// 条目展示名只取最后一段。
  static String nameOf(RemoteProtocol protocol, String path) {
    final String sep = separatorOf(protocol);
    final String trimmed = path.endsWith(sep)
        ? path.substring(0, path.length - 1)
        : path;
    final int index = trimmed.lastIndexOf(sep);
    return index < 0 ? trimmed : trimmed.substring(index + 1);
  }

  /// 面包屑分段：按协议拆开后回填完整路径，便于逐级跳转。
  static List<RemotePathSegment> segmentsOf(
    RemoteProtocol protocol,
    String path,
  ) {
    if (protocol == RemoteProtocol.smb) {
      final List<String> parts = _smbSegments(_normalizeSmb(path));
      final List<RemotePathSegment> result = <RemotePathSegment>[];
      for (int index = 0; index < parts.length; index += 1) {
        if (index == 0) {
          result.add(RemotePathSegment(label: parts[index], path: r'\\'));
          continue;
        }
        result.add(
          RemotePathSegment(
            label: parts[index],
            path: '\\\\${parts.take(index + 1).join('\\')}',
          ),
        );
      }
      return result;
    }
    final String normalized = normalize(protocol, path);
    final List<RemotePathSegment> result = <RemotePathSegment>[
      RemotePathSegment(label: protocol.label, path: '/'),
    ];
    final List<String> parts = <String>[
      for (final String segment in normalized.split('/'))
        if (segment.isNotEmpty) segment,
    ];
    String built = '';
    for (final String part in parts) {
      built = '$built/$part';
      result.add(RemotePathSegment(label: part, path: built));
    }
    return result;
  }

  /// 过长的远端路径从中间省略，保留首尾可辨认的部分。
  static String ellipsis(String path, {int max = 64}) {
    if (path.length <= max) return path;
    final int head = (max - 3) ~/ 2;
    final int tail = max - 3 - head;
    return '${path.substring(0, head)}...${path.substring(path.length - tail)}';
  }
}

/// 面包屑的一段：显示名与点击后跳转的完整路径。
class RemotePathSegment {
  const RemotePathSegment({required this.label, required this.path});

  final String label;
  final String path;
}
