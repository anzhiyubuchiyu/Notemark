import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection_repository.dart';
import 'package:notemark_desktop/features/remote_files/remote_trust_store.dart';
import 'package:path/path.dart' as p;

/// 内存安全存储：口令读写与真实实现语义一致，不起系统服务。
class _MemoryStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  group('远端路径拼接', () {
    test('POSIX 形态规整重复分隔符与相对段', () {
      expect(
        RemotePath.normalize(RemoteProtocol.sftp, '/home//user/./docs'),
        '/home/user/docs',
      );
      expect(
        RemotePath.normalize(RemoteProtocol.sftp, '/home/user/../other'),
        '/home/other',
      );
      // 已经到根时 `..` 不再上溯。
      expect(RemotePath.normalize(RemoteProtocol.ftp, '/../..'), '/');
    });

    test('SMB 形态保留主机与共享名，`..` 不弹出共享根', () {
      const String root = r'\\host\share';
      expect(
        RemotePath.join(RemoteProtocol.smb, root, 'docs'),
        r'\\host\share\docs',
      );
      expect(
        RemotePath.join(RemoteProtocol.smb, '$root\\docs', '..'),
        root,
        reason: '共享名是 SMB 的根目录',
      );
      expect(
        RemotePath.normalize(RemoteProtocol.smb, r'\\host\share\\a\..\b'),
        r'\\host\share\b',
      );
      expect(RemotePath.parent(RemoteProtocol.smb, root), root);
    });

    test('绝对路径直接接管父目录；相对路径接到父目录下', () {
      expect(
        RemotePath.join(RemoteProtocol.sftp, '/home/user', '/etc'),
        '/etc',
      );
      expect(
        RemotePath.join(RemoteProtocol.sftp, '/home/user', 'docs'),
        '/home/user/docs',
      );
    });

    test('面包屑逐级给出完整路径', () {
      final List<RemotePathSegment> sftp = RemotePath.segmentsOf(
        RemoteProtocol.sftp,
        '/home/user/docs',
      );
      expect(sftp.map((RemotePathSegment s) => s.label), <String>[
        'SFTP',
        'home',
        'user',
        'docs',
      ]);
      expect(sftp.last.path, '/home/user/docs');

      final List<RemotePathSegment> smb = RemotePath.segmentsOf(
        RemoteProtocol.smb,
        r'\\host\share\docs',
      );
      expect(smb.map((RemotePathSegment s) => s.label), <String>[
        'host',
        'share',
        'docs',
      ]);
      expect(smb.last.path, r'\\host\share\docs');
    });
  });

  group('连接配置', () {
    test('JSON 往返保留协议、端口与共享信息', () {
      const RemoteConnection connection = RemoteConnection(
        id: 'host-1',
        name: '测试共享',
        host: '47.116.75.103',
        userName: 'Administrator',
        protocol: RemoteProtocol.smb,
        port: 445,
        shareName: 'shared',
        domain: 'WORKGROUP',
        initialDirectory: 'docs',
        updatedMs: 1700000000000,
      );
      final RemoteConnection restored = RemoteConnection.fromJson(
        jsonDecode(jsonEncode(connection.toJson())) as Map<String, dynamic>,
      );
      expect(restored.id, connection.id);
      expect(restored.protocol, RemoteProtocol.smb);
      expect(restored.port, 445);
      expect(restored.shareName, 'shared');
      expect(restored.domain, 'WORKGROUP');
      expect(restored.smbRoot, r'\\47.116.75.103\shared');
      expect(restored.startPath, r'\\47.116.75.103\shared\docs');
      expect(restored.loginName, r'WORKGROUP\Administrator');
    });

    test('协议缺省值决定端口与起始路径', () {
      const RemoteConnection ftp = RemoteConnection(
        id: 'host-2',
        name: '',
        host: '10.0.0.2',
        userName: 'ftp',
        protocol: RemoteProtocol.ftp,
        port: 21,
      );
      expect(ftp.displayName, '10.0.0.2');
      expect(ftp.summary, 'FTP · ftp@10.0.0.2:21');
      expect(ftp.startPath, '');
      expect(RemoteProtocol.fromWire('smb'), RemoteProtocol.smb);
      // 未知协议退回 SFTP，避免旧配置读出后不可用。
      expect(RemoteProtocol.fromWire('rsync'), RemoteProtocol.sftp);
    });

    test('初始目录会被规整成绝对路径', () {
      const RemoteConnection sftp = RemoteConnection(
        id: 'host-3',
        name: 'docs',
        host: '10.0.0.3',
        userName: 'root',
        initialDirectory: 'var//log/',
      );
      expect(sftp.startPath, '/var/log');
    });
  });

  group('条目与传输任务', () {
    test('尺寸与时间按可读格式输出', () {
      expect(RemoteFileFormat.bytes(0), '0 B');
      expect(RemoteFileFormat.bytes(1023), '1023 B');
      expect(RemoteFileFormat.bytes(1024), '1.0 KB');
      expect(RemoteFileFormat.bytes(1024 * 1024 * 12), '12 MB');
      const RemoteEntry directory = RemoteEntry(
        name: 'docs',
        isDirectory: true,
      );
      expect(directory.sizeLabel, '');
      expect(directory.typeLabel, '目录');
      const RemoteEntry file = RemoteEntry(
        name: 'a.txt',
        isDirectory: false,
        size: 2048,
      );
      expect(file.sizeLabel, '2.0 KB');
    });

    test('任务进度在总长为零时不报错', () {
      const RemoteTransferTask pending = RemoteTransferTask(
        id: 't1',
        direction: RemoteTransferDirection.upload,
        name: 'a.txt',
        totalBytes: 0,
      );
      expect(pending.progress, 0);
      expect(pending.done, isFalse);
      final RemoteTransferTask failed = pending.copyWith(failed: true);
      expect(failed.done, isTrue);
      final RemoteTransferTask half = pending.copyWith(
        totalBytes: 100,
        transferred: 50,
      );
      expect(half.progress, 0.5);
      expect(half.done, isFalse);
    });
  });

  group('连接配置仓储', () {
    late Directory root;
    late _MemoryStorage storage;
    late FileRemoteConnectionRepository repository;

    setUp(() {
      root = Directory.systemTemp.createTempSync('remote-repo-');
      storage = _MemoryStorage();
      repository = FileRemoteConnectionRepository(
        rootDirectory: root.path,
        secureStorage: storage,
      );
    });

    tearDown(() {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });

    test('保存多条连接并按更新时间倒序读回', () async {
      await repository.saveConnection(
        const RemoteConnection(
          id: 'a',
          name: '甲',
          host: '10.0.0.1',
          userName: 'root',
          updatedMs: 100,
        ),
        password: 'secret-a',
      );
      await repository.saveConnection(
        const RemoteConnection(
          id: 'b',
          name: '乙',
          host: '10.0.0.2',
          userName: 'root',
          protocol: RemoteProtocol.ftp,
          port: 21,
          updatedMs: 200,
        ),
        password: 'secret-b',
      );

      final List<RemoteConnection> hosts = await repository.loadConnections();
      expect(hosts.map((RemoteConnection h) => h.id), <String>['b', 'a']);
      // 口令进安全存储，不进配置文件。
      expect(await repository.readPassword('a'), 'secret-a');
      expect(await repository.readPassword('b'), 'secret-b');
      final String raw = File(
        p.join(root.path, 'remote-files', 'connections.json'),
      ).readAsStringSync();
      expect(raw, isNot(contains('secret-a')));
      expect(raw, isNot(contains('secret-b')));
    });

    test('覆盖保存不产生重复记录', () async {
      const RemoteConnection first = RemoteConnection(
        id: 'a',
        name: '旧名',
        host: '10.0.0.1',
        userName: 'root',
        updatedMs: 100,
      );
      await repository.saveConnection(first, password: 'one');
      await repository.saveConnection(
        first.copyWith(name: '新名', updatedMs: 200),
      );
      final List<RemoteConnection> hosts = await repository.loadConnections();
      expect(hosts, hasLength(1));
      expect(hosts.single.name, '新名');
      // 不传新口令时保留原口令。
      expect(await repository.readPassword('a'), 'one');
    });

    test('清空口令只删凭据，配置仍在', () async {
      await repository.saveConnection(
        const RemoteConnection(
          id: 'a',
          name: '甲',
          host: '10.0.0.1',
          userName: 'root',
        ),
        password: 'secret',
      );
      await repository.clearPassword('a');
      expect(await repository.readPassword('a'), isNull);
      expect(await repository.loadConnections(), hasLength(1));
    });

    test('删除连接同时移除口令', () async {
      await repository.saveConnection(
        const RemoteConnection(
          id: 'a',
          name: '甲',
          host: '10.0.0.1',
          userName: 'root',
        ),
        password: 'secret',
      );
      await repository.deleteConnection('a');
      expect(await repository.loadConnections(), isEmpty);
      expect(await repository.readPassword('a'), isNull);
    });

    test('导出不写口令，导入按主机与账号合并', () async {
      await repository.saveConnection(
        const RemoteConnection(
          id: 'a',
          name: '甲',
          host: '10.0.0.1',
          userName: 'root',
          protocol: RemoteProtocol.sftp,
        ),
        password: 'secret',
      );
      final String exported = await repository.exportConnections();
      expect(exported, contains('passwordsOmitted'));
      expect(exported, isNot(contains('secret')));

      // 同一主机与账号导入应覆盖原记录，而不是并列两条。
      final String payload = jsonEncode(<String, dynamic>{
        'version': 1,
        'connections': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': '',
            'name': '改名后',
            'host': '10.0.0.1',
            'userName': 'root',
            'protocol': 'sftp',
            'port': 22,
            'updatedMs': 500,
          },
          <String, dynamic>{
            'id': '',
            'name': '新增',
            'host': '10.0.0.9',
            'userName': 'root',
            'protocol': 'ftp',
            'port': 21,
          },
        ],
      });
      expect(await repository.importConnections(payload), 2);
      final List<RemoteConnection> hosts = await repository.loadConnections();
      expect(hosts, hasLength(2));
      expect(hosts.any((RemoteConnection h) => h.host == '10.0.0.1'), isTrue);
      expect(hosts.any((RemoteConnection h) => h.host == '10.0.0.9'), isTrue);
    });

    test('导入格式不对时抛出可读异常', () async {
      expect(
        () => repository.importConnections('{"hosts": []}'),
        throwsA(isA<FormatException>()),
      );
    });

    test('配置文件损坏时退回空清单而不抛出', () async {
      final File file = File(
        p.join(root.path, 'remote-files', 'connections.json'),
      );
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{ 这不是 JSON');
      expect(await repository.loadConnections(), isEmpty);
    });
  });

  group('主机信任仓储', () {
    late Directory root;
    late FileRemoteTrustStore store;

    setUp(() {
      root = Directory.systemTemp.createTempSync('remote-trust-');
      store = FileRemoteTrustStore(rootDirectory: root.path);
    });

    tearDown(() {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });

    test('写入后可读回同一份指纹', () async {
      expect(await store.read('a'), isNull);
      const RemoteHostTrust trust = RemoteHostTrust(
        type: 'ssh-ed25519',
        fingerprint: 'SHA256:abcdef',
      );
      await store.write('a', trust);
      expect(await store.read('a'), trust);
    });

    test('清除后下次读取为空', () async {
      await store.write(
        'a',
        const RemoteHostTrust(type: 'ssh-rsa', fingerprint: 'SHA256:xyz'),
      );
      await store.clear('a');
      expect(await store.read('a'), isNull);
    });

    test('记录文件损坏时退回未信任', () async {
      final File file = File(
        p.join(root.path, 'remote-files', 'trust', 'a.json'),
      );
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('nan');
      expect(await store.read('a'), isNull);
    });
  });
}
