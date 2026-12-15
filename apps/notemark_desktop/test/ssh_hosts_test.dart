import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';

void main() {
  late Directory root;
  late _MemorySecureStorage storage;
  late FileSshHostRepository repository;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_ssh_');
    storage = _MemorySecureStorage();
    repository = FileSshHostRepository(
      rootDirectory: root.path,
      secureStorage: storage,
    );
  });

  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  SshHost host({
    String id = 'host-1',
    String name = 'autotrate',
    int updatedMs = 1,
  }) => SshHost(
    id: id,
    name: name,
    host: '47.116.75.103',
    userName: 'Administrator',
    port: 22,
    allowAiAccess: true,
    updatedMs: updatedMs,
  );

  test('主机清单与口令分开存储', () async {
    await repository.saveHost(host(), password: 's3cret');
    final List<SshHost> hosts = await repository.loadHosts();
    expect(hosts, hasLength(1));
    expect(hosts.single.name, 'autotrate');
    expect(hosts.single.allowAiAccess, isTrue);
    expect(await repository.readPassword('host-1'), 's3cret');

    final File hostsFile = File('${root.path}/terminal/ssh-hosts.json');
    final String raw = hostsFile.readAsStringSync();
    expect(raw.contains('s3cret'), isFalse, reason: '口令不能写进主机清单');
    expect(jsonDecode(raw)['hosts'], hasLength(1));

    // 列表按更新时间倒序，最近改过的排在前面。
    await repository.saveHost(host(id: 'host-2', name: 'other', updatedMs: 9));
    final List<SshHost> sorted = await repository.loadHosts();
    expect(sorted.first.name, 'other');
  });

  test('删除主机同时清理口令与信任记录', () async {
    await repository.saveHost(host(), password: 's3cret');
    final File trust = File(repository.knownHostsPath('host-1'))
      ..createSync(recursive: true);
    trust.writeAsStringSync('fingerprint');
    expect(await trust.exists(), isTrue);

    await repository.deleteHost('host-1');
    expect(await repository.loadHosts(), isEmpty);
    expect(await repository.readPassword('host-1'), isNull);
    expect(await trust.exists(), isFalse);
  });

  test('清除密码与清除主机信任互不影响', () async {
    await repository.saveHost(host(), password: 's3cret');
    final File trust = File(repository.knownHostsPath('host-1'))
      ..createSync(recursive: true);
    await repository.clearPassword('host-1');
    expect(await repository.readPassword('host-1'), isNull);
    expect(await trust.exists(), isTrue);
    await repository.clearKnownHost('host-1');
    expect(await trust.exists(), isFalse);
    expect(await repository.loadHosts(), hasLength(1));
  });

  test('导出不含密码，导入按 id/同名覆盖合并', () async {
    await repository.saveHost(host(), password: 's3cret');
    final String exported = await repository.exportHosts();
    expect(exported.contains('s3cret'), isFalse);
    expect(jsonDecode(exported)['apiKeysOmitted'], isTrue);

    final int merged = await repository.importHosts(exported);
    expect(merged, 1);
    expect(await repository.loadHosts(), hasLength(1));

    final String extra = jsonEncode(<String, dynamic>{
      'version': 1,
      'hosts': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'new-host',
          'name': '第二台',
          'host': '10.0.0.2',
          'userName': 'root',
          'port': 2222,
          'authMethod': 'password',
        },
      ],
    });
    expect(await repository.importHosts(extra), 1);
    final List<SshHost> hosts = await repository.loadHosts();
    expect(hosts, hasLength(2));
    expect(
      hosts.any((SshHost item) => item.host == '10.0.0.2' && item.port == 2222),
      isTrue,
    );

    expect(
      () => repository.importHosts('{"version":1}'),
      throwsA(isA<FormatException>()),
    );
  });

  test('建连前创建信任记录目录，ssh 才能写入首次指纹', () async {
    final String path = repository.knownHostsPath('host-1');
    final Directory parent = Directory(File(path).parent.path);
    expect(parent.existsSync(), isFalse, reason: '初始状态下目录不存在');

    await repository.ensureKnownHostsDirectory();
    expect(
      parent.existsSync(),
      isTrue,
      reason: '目录缺失时 ssh 无法写入指纹，每次连接都会重复要求确认',
    );

    // 重复调用不报错。
    await repository.ensureKnownHostsDirectory();
    expect(parent.existsSync(), isTrue);
  });

  test('OpenSSH 启动参数指向应用自己的信任记录', () {
    final TerminalLaunchSpec spec = SshLauncher.buildSpec(
      host(),
      knownHostsPath: r'C:\data\known-hosts\host-1.known_hosts',
      executable: r'C:\Windows\System32\OpenSSH\ssh.exe',
    );
    expect(spec.executable, endsWith('ssh.exe'));
    expect(spec.arguments, contains('-t'));
    expect(spec.arguments, contains('-p'));
    expect(spec.arguments, contains('22'));
    expect(
      spec.arguments,
      contains(r'UserKnownHostsFile="C:\data\known-hosts\host-1.known_hosts"'),
    );
    expect(spec.arguments, contains('StrictHostKeyChecking=ask'));
    expect(spec.arguments.last, 'Administrator@47.116.75.103');
  });

  test('两种认证方式：密码登录强制密码优先，自动方式交给 OpenSSH 默认顺序', () {
    final TerminalLaunchSpec passwordSpec = SshLauncher.buildSpec(
      host(),
      knownHostsPath: 'known',
      executable: 'ssh.exe',
    );
    expect(
      passwordSpec.arguments,
      contains(
        'PreferredAuthentications=password,keyboard-interactive,publickey',
      ),
    );

    final SshHost autoHost = host().copyWith(
      authMethod: SshAuthMethod.auto,
      privateKeyPath: r'C:\keys\id_ed25519',
    );
    final TerminalLaunchSpec autoSpec = SshLauncher.buildSpec(
      autoHost,
      knownHostsPath: 'known',
      executable: 'ssh.exe',
    );
    expect(
      autoSpec.arguments.any(
        (String argument) => argument.startsWith('PreferredAuthentications='),
      ),
      isFalse,
      reason: '自动 / 密钥 / Agent 不覆盖 ssh 的默认认证顺序',
    );
    final int keyIndex = autoSpec.arguments.indexOf('-i');
    expect(keyIndex, isNonNegative, reason: '指定私钥时传 -i');
    expect(autoSpec.arguments[keyIndex + 1], r'C:\keys\id_ed25519');
    final String json = jsonEncode(autoHost.toJson());
    final SshHost restored = SshHost.fromJson(
      jsonDecode(json) as Map<String, dynamic>,
    );
    expect(restored.authMethod, SshAuthMethod.auto);
    expect(restored.privateKeyPath, r'C:\keys\id_ed25519');

    // 不填私钥时不传 -i，交给 ssh-agent 与默认密钥。
    final TerminalLaunchSpec noKeySpec = SshLauncher.buildSpec(
      host().copyWith(authMethod: SshAuthMethod.auto),
      knownHostsPath: 'known',
      executable: 'ssh.exe',
    );
    expect(noKeySpec.arguments, isNot(contains('-i')));
  });
}

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
