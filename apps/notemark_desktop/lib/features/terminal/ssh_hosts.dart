import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;

import 'terminal_pty.dart';

/// 认证方式。
///
/// 密码登录由应用保存并在提示出现时自动输入；自动 / 密钥 / Agent 交给
/// OpenSSH 按默认顺序尝试本机密钥与 ssh-agent，需要口令时在终端里输入。
enum SshAuthMethod {
  password('password', '密码登录'),
  auto('auto', '自动 / 密钥 / Agent');

  const SshAuthMethod(this.wireName, this.label);

  final String wireName;
  final String label;

  static SshAuthMethod fromWire(String? value) {
    for (final SshAuthMethod method in values) {
      if (method.wireName == value) {
        return method;
      }
    }
    return SshAuthMethod.password;
  }
}

/// 一条已保存的 SSH 主机配置。
///
/// 口令不放在这里：它按 [id] 存进系统安全存储，导出配置时不会带走凭据。
class SshHost {
  const SshHost({
    required this.id,
    required this.name,
    required this.host,
    required this.userName,
    this.port = 22,
    this.authMethod = SshAuthMethod.password,
    this.privateKeyPath = '',
    this.allowAiAccess = false,
    this.updatedMs = 0,
  });

  final String id;
  final String name;
  final String host;
  final String userName;
  final int port;
  final SshAuthMethod authMethod;

  /// 私钥文件路径；仅在「自动 / 密钥 / Agent」方式下使用，留空表示走 ssh-agent 与默认密钥。
  final String privateKeyPath;

  /// 是否允许 AGENT 用这条连接打开远程会话（默认关闭）。
  final bool allowAiAccess;
  final int updatedMs;

  String get displayName => name.trim().isEmpty ? host : name.trim();

  /// 连接目标：[userName]@[host]。
  String get target => userName.trim().isEmpty ? host : '$userName@$host';

  /// 连接存续期间据此识别目标、凭据或授权的变更。
  bool sameConfiguration(SshHost other) =>
      id == other.id &&
      host == other.host &&
      userName == other.userName &&
      port == other.port &&
      authMethod == other.authMethod &&
      privateKeyPath == other.privateKeyPath &&
      allowAiAccess == other.allowAiAccess &&
      updatedMs == other.updatedMs;

  SshHost copyWith({
    String? id,
    String? name,
    String? host,
    String? userName,
    int? port,
    SshAuthMethod? authMethod,
    String? privateKeyPath,
    bool? allowAiAccess,
    int? updatedMs,
  }) {
    return SshHost(
      id: id ?? this.id,
      name: name ?? this.name,
      host: host ?? this.host,
      userName: userName ?? this.userName,
      port: port ?? this.port,
      authMethod: authMethod ?? this.authMethod,
      privateKeyPath: privateKeyPath ?? this.privateKeyPath,
      allowAiAccess: allowAiAccess ?? this.allowAiAccess,
      updatedMs: updatedMs ?? this.updatedMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'host': host,
    'userName': userName,
    'port': port,
    'authMethod': authMethod.wireName,
    'privateKeyPath': privateKeyPath,
    'allowAiAccess': allowAiAccess,
    'updatedMs': updatedMs,
  };

  factory SshHost.fromJson(Map<String, dynamic> json) {
    final int port = (json['port'] as num?)?.toInt() ?? 22;
    return SshHost(
      id: '${json['id'] ?? ''}'.trim(),
      name: '${json['name'] ?? ''}',
      host: '${json['host'] ?? ''}'.trim(),
      userName: '${json['userName'] ?? ''}'.trim(),
      port: port.clamp(1, 65535),
      authMethod: SshAuthMethod.fromWire(json['authMethod'] as String?),
      privateKeyPath: '${json['privateKeyPath'] ?? ''}'.trim(),
      allowAiAccess: json['allowAiAccess'] == true,
      updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// SSH 主机配置仓储：主机清单落盘，口令进系统安全存储，主机信任单独一份。
abstract interface class SshHostRepository {
  Future<List<SshHost>> loadHosts();

  /// 保存主机；[password] 非空时同时写入安全存储，[clearPassword] 为真时删除。
  Future<void> saveHost(
    SshHost host, {
    String? password,
    bool clearPassword = false,
  });

  Future<void> deleteHost(String id);

  Future<String?> readPassword(String id);

  Future<void> clearPassword(String id);

  /// 主机信任记录文件：应用自己维护，独立于 OpenSSH 的 known_hosts。
  String knownHostsPath(String id);

  /// 建连前创建信任记录目录，保证 ssh 能把指纹写进去。
  Future<void> ensureKnownHostsDirectory();

  Future<void> clearKnownHost(String id);

  Future<String> exportHosts();

  /// 导入并合并主机配置，返回新增与覆盖的条数。
  Future<int> importHosts(String raw);
}

/// 文件实现：`<数据根>/terminal/ssh-hosts.json` + 每主机一份 known_hosts。
class FileSshHostRepository implements SshHostRepository {
  FileSshHostRepository({
    required this.rootDirectory,
    required this.secureStorage,
  });

  /// 应用数据根目录（`AppEnvironment.dataRoot`）。
  final String rootDirectory;
  final SecureStoragePort secureStorage;

  String get _terminalDirectory => p.join(rootDirectory, 'terminal');

  File get _hostsFile => File(p.join(_terminalDirectory, 'ssh-hosts.json'));

  Directory get _knownHostsDirectory =>
      Directory(p.join(_terminalDirectory, 'known-hosts'));

  static const String _passwordPrefix = 'notemark.terminal.ssh.password.';

  String _passwordKey(String id) => '$_passwordPrefix$id';

  @override
  String knownHostsPath(String id) =>
      p.join(_knownHostsDirectory.path, '$id.known_hosts');

  /// 连接前确保信任记录目录已存在。
  ///
  /// ssh 只在文件已存在时写入指纹，首次连接时目录不存在会让
  /// `UserKnownHostsFile` 指向一个无法创建的路径，指纹永远存不下来。
  @override
  Future<void> ensureKnownHostsDirectory() async {
    await _knownHostsDirectory.create(recursive: true);
  }

  @override
  Future<List<SshHost>> loadHosts() async {
    try {
      if (!await _hostsFile.exists()) {
        return const <SshHost>[];
      }
      final Object? decoded = jsonDecode(await _hostsFile.readAsString());
      if (decoded is! Map) {
        return const <SshHost>[];
      }
      final Object? list = decoded['hosts'];
      if (list is! List) {
        return const <SshHost>[];
      }
      return <SshHost>[
        for (final Object? item in list)
          if (item is Map) SshHost.fromJson(Map<String, dynamic>.from(item)),
      ]..sort((SshHost a, SshHost b) => b.updatedMs.compareTo(a.updatedMs));
    } on FormatException {
      return const <SshHost>[];
    } on FileSystemException {
      return const <SshHost>[];
    }
  }

  Future<void> _writeHosts(List<SshHost> hosts) async {
    await Directory(_terminalDirectory).create(recursive: true);
    final String payload = const JsonEncoder.withIndent('  ')
        .convert(<String, dynamic>{'version': 1, 'hosts': hosts});
    final File temporary = File('${_hostsFile.path}.tmp');
    await temporary.writeAsString(payload, flush: true);
    await temporary.rename(_hostsFile.path);
  }

  @override
  Future<void> saveHost(
    SshHost host, {
    String? password,
    bool clearPassword = false,
  }) async {
    final List<SshHost> hosts = (await loadHosts()).toList();
    final int index = hosts.indexWhere((SshHost item) => item.id == host.id);
    if (index >= 0) {
      hosts[index] = host;
    } else {
      hosts.add(host);
    }
    await _writeHosts(hosts);
    if (clearPassword) {
      await secureStorage.delete(_passwordKey(host.id));
    } else if (password != null && password.isNotEmpty) {
      await secureStorage.write(_passwordKey(host.id), password);
    }
  }

  @override
  Future<void> deleteHost(String id) async {
    final List<SshHost> hosts = (await loadHosts())
        .where((SshHost item) => item.id != id)
        .toList();
    await _writeHosts(hosts);
    await clearPassword(id);
    await clearKnownHost(id);
  }

  @override
  Future<String?> readPassword(String id) =>
      secureStorage.read(_passwordKey(id));

  @override
  Future<void> clearPassword(String id) =>
      secureStorage.delete(_passwordKey(id));

  @override
  Future<void> clearKnownHost(String id) async {
    final File file = File(knownHostsPath(id));
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<String> exportHosts() async {
    final List<SshHost> hosts = await loadHosts();
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'version': 1,
      'apiKeysOmitted': true,
      'hosts': <Map<String, dynamic>>[
        for (final SshHost host in hosts) host.toJson(),
      ],
    });
  }

  @override
  Future<int> importHosts(String raw) async {
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['hosts'] is! List) {
      throw const FormatException('主机配置文件必须包含 hosts 数组。');
    }
    final List<Map<String, dynamic>> incoming =
        <Map<String, dynamic>>[
          for (final Object? item in decoded['hosts'] as List)
            if (item is Map) Map<String, dynamic>.from(item),
        ].where((Map<String, dynamic> item) {
          return '${item['host'] ?? ''}'.trim().isNotEmpty;
        }).toList();
    final List<SshHost> hosts = (await loadHosts()).toList();
    int merged = 0;
    for (final Map<String, dynamic> item in incoming) {
      final SshHost candidate = SshHost.fromJson(item);
      final String id = candidate.id.trim();
      int index = id.isEmpty
          ? -1
          : hosts.indexWhere((SshHost host) => host.id == id);
      if (index < 0) {
        index = hosts.indexWhere(
          (SshHost host) =>
              host.name.toLowerCase() == candidate.name.toLowerCase() &&
              host.host == candidate.host &&
              host.userName == candidate.userName,
        );
      }
      final SshHost mergedHost = candidate.copyWith(
        id: index >= 0 ? hosts[index].id : candidate.id,
      );
      if (index >= 0) {
        hosts[index] = mergedHost;
      } else {
        hosts.add(mergedHost);
      }
      merged += 1;
    }
    await _writeHosts(hosts);
    return merged;
  }
}

/// 用已保存的主机构造 OpenSSH 启动参数。
///
/// 关键点：`UserKnownHostsFile` 指向本应用维护的信任记录文件，
/// 首次连接会在终端里要求核验指纹，确认后由 ssh 写入该文件；
/// 「清除主机信任」删掉这份文件即可让下次连接重新核验。
abstract final class SshLauncher {
  static TerminalLaunchSpec buildSpec(
    SshHost host, {
    required String knownHostsPath,
    String? executable,
  }) {
    final String ssh = executable ?? 'ssh.exe';
    return TerminalLaunchSpec(
      executable: ssh,
      arguments: <String>[
        '-t',
        '-p',
        '${host.port}',
        '-o',
        'UserKnownHostsFile="$knownHostsPath"',
        '-o',
        'StrictHostKeyChecking=ask',
        '-o',
        'ConnectTimeout=15',
        // 心跳：网络中断后由客户端先发现并结束进程，交给会话的自动重连处理；
        // ServerAliveCountMax=3 让链路真的死掉时在约 45 秒内失败，而不是
        // 一直挂着一个已经不通的连接。
        '-o',
        'ServerAliveInterval=15',
        '-o',
        'ServerAliveCountMax=3',
        // 阻止 ssh 在连接中途等待口令/确认类提示：无人值守重连时这些提示
        // 会让进程静默卡住。
        '-o',
        'ConnectionAttempts=1',
        '-o',
        'LogLevel=ERROR',
        if (host.authMethod == SshAuthMethod.password) ...<String>[
          '-o',
          'PreferredAuthentications=password,keyboard-interactive,publickey',
        ] else if (host.privateKeyPath.trim().isNotEmpty) ...<String>[
          // 指定私钥后仍然保留 ssh-agent 与默认密钥的尝试顺序。
          '-i',
          host.privateKeyPath.trim(),
        ],
        host.target,
      ],
      environment: const <String, String>{
        'TERM': 'xterm-256color',
        'COLORTERM': 'truecolor',
      },
    );
  }
}
