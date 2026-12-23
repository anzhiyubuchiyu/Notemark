import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:notemark_desktop/features/assistant/assistant_ui_tools.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection.dart';
import 'package:notemark_desktop/features/remote_files/remote_file_client.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_providers.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_workspace.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';

const _host = SshHost(
  id: 'visible',
  name: '测试',
  host: 'unit.invalid',
  userName: 'user',
  allowAiAccess: true,
  port: 2222,
  privateKeyPath: 'local-only',
);

class _Hosts extends Fake implements SshHostRepository {
  final hosts = [
    _host,
    _host.copyWith(id: 'hidden', name: '隐藏', allowAiAccess: false),
  ];
  int reads = 0;
  @override
  Future<List<SshHost>> loadHosts() async {
    reads++;
    return List.of(hosts);
  }

  @override
  Future<String?> readPassword(String id) async => 'fixture-only';
  @override
  String knownHostsPath(String id) => 'local-only/$id';
}

class _Files extends Fake implements RemoteFileClient, RemoteExclusiveUpload {
  final bytes = List<int>.generate(93707, (i) => i % 256);
  int closes = 0;
  String? target;
  List<int>? uploaded;
  Future<void> Function()? midway;
  @override
  String get homePath => '/home/demo';
  @override
  Future<List<RemoteEntry>> list(String path) async {
    target = path;
    return const [
      RemoteEntry(name: 'dir', isDirectory: true),
      RemoteEntry(name: 'part.bin', isDirectory: false, size: 7),
    ];
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int)? onProgress,
  }) async {
    target = remotePath;
    await File(localPath).writeAsBytes(bytes.sublist(0, 64000));
    onProgress?.call(64000);
    await midway?.call();
    await File(localPath)
        .writeAsBytes(bytes.sublist(64000), mode: FileMode.append);
    onProgress?.call(bytes.length);
  }

  @override
  Future<void> uploadNew(
    String localPath,
    String remotePath, {
    required void Function(int) onProgress,
  }) async {
    if (uploaded != null) throw const RemoteFileException('目标已存在');
    target = remotePath;
    final data = await File(localPath).readAsBytes();
    onProgress(data.length);
    uploaded = data;
  }

  @override
  Future<void> close() async => closes++;
}

void main() {
  late Directory root;
  late ProviderContainer container;
  late _Hosts hosts;
  late _Files files;
  late List<RemoteConnectRequest> connections;
  late DesktopToolExecutor executor;
  late AiProviderConfig config;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('remote-files-');
    addTearDown(() => root.delete(recursive: true));
    hosts = _Hosts();
    files = _Files();
    connections = [];
    container = ProviderContainer(
      overrides: [
        sshHostRepositoryProvider.overrideWithValue(hosts),
        remoteFileClientFactoryProvider.overrideWithValue((request) async {
          connections.add(request);
          return files;
        }),
      ],
    );
    addTearDown(container.dispose);
    config = const AiProviderConfig(
      providerId: 'test',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: 'test',
      allowWrites: true,
      mode: AssistantPermissionMode.fullAccess,
    );
    executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl(root.path),
      workspaceDirectory: root.path,
      spaceId: 's',
      conversationId: 'c',
      allowWrites: true,
      mode: config.mode,
      currentConfig: () => config,
      uiToolBridge: container.read(
        Provider((ref) => DesktopAssistantUiToolBridge(ref)),
      ),
    );
  });

  Future<Map<String, dynamic>> run(
    String name,
    Map<String, dynamic> args,
  ) async => jsonDecode(
    await executor.execute(
      AssistantToolCall(
        id: 'test',
        name: name,
        argumentsJson: jsonEncode(args),
      ),
    ),
  ) as Map<String, dynamic>;
  Future<Map<String, dynamic>> transfer(
    String action,
    String path, {
    String? hash,
  }) => run('remote_file', {
    'hostId': 'visible',
    'action': action,
    'remotePath': 'report.bin',
    'localPath': path,
    'sha256': ?hash,
  });

  test('无活动终端时发现已授权主机，关闭远程后不读取主机仓库', () async {
    config = config.copyWith(
      dataPermissions: const AssistantDataPermissions(remote: false),
    );
    final hidden = await run('terminal_read', {'action': 'list'});
    expect(hidden, isNot(contains('saved_hosts')));
    expect(hosts.reads, 0);
    config = config.copyWith(dataPermissions: AssistantDataPermissions.all);
    final list = await run('terminal_read', {'action': 'list'});
    expect(list['terminals'], isEmpty);
    expect(list['saved_hosts'], [
      {'id': 'visible', 'name': '测试', 'host': 'unit.invalid', 'port': 2222},
    ]);
    expect(connections, isEmpty);
  });

  test('通过共享工厂分页浏览家目录，不打开终端或改变用户工作区', () async {
    final workspace = container.read(remoteFilesWorkspaceProvider);
    final list = await run('remote_file', {
      'action': 'list',
      'hostId': 'visible',
      'count': 1,
    });
    expect(list['ok'], isTrue, reason: list.toString());
    expect(list['next_offset'], 1);
    expect(files.target, '/home/demo');
    expect(list['entries'], [
      {'name': 'dir', 'is_directory': true},
    ]);
    expect(list.toString(), isNot(contains('local-only')));
    expect(list.toString(), isNot(contains('fixture-only')));
    final request = connections.single;
    expect(request.connection.fromSsh, isTrue);
    expect(request.sshAccess!.knownHostsPath, 'local-only/visible');
    expect(request.password, 'fixture-only');
    expect(request.askTrust, isNull);
    expect(request.askPassword, isNull);
    expect(files.closes, 1);
    expect(container.read(terminalSessionsProvider).sessions, isEmpty);
    expect(container.read(remoteFilesWorkspaceProvider), same(workspace));
  });

  test('共享队列上传和下载，按二进制校验，已有文件不覆盖', () async {
    final digest = sha256.convert(files.bytes).toString();
    final download = await transfer('download', 'sample.bin', hash: digest);
    expect(download['ok'], isTrue, reason: download.toString());
    expect(download['sha256'], digest);
    expect(download['progress_bytes'], [64000, 93707]);
    expect(await File('${root.path}/sample.bin').readAsBytes(), files.bytes);
    expect((await transfer('upload', 'sample.bin'))['ok'], isTrue);
    expect(files.uploaded, files.bytes);
    expect(files.target, '/home/demo/report.bin');
    final tasks = container.read(remoteTransfersProvider);
    expect(tasks.map((t) => t.direction), [
      RemoteTransferDirection.download,
      RemoteTransferDirection.upload,
    ]);
    expect(tasks.every((t) => t.done && !t.failed), isTrue);
    expect((await transfer('upload', 'sample.bin'))['ok'], isFalse);
    expect((await transfer('download', 'sample.bin'))['ok'], isFalse);
    expect(await File('${root.path}/sample.bin').readAsBytes(), files.bytes);
    expect(files.closes, connections.length);
  });

  test('路径越界、校验失败、传输中撤权均不残留未完成文件', () async {
    expect((await transfer('download', '../outside'))['ok'], isFalse);
    expect((await transfer('upload', '../outside'))['ok'], isFalse);
    expect(connections, isEmpty);
    expect(
      (await transfer('download', 'bad-hash', hash: 'a' * 64))['ok'],
      isFalse,
    );
    files.midway = () async {
      config = config.copyWith(
        dataPermissions: const AssistantDataPermissions(remote: false),
      );
    };
    expect((await transfer('download', 'cancelled'))['ok'], isFalse);
    expect(root.listSync(), isEmpty);
    expect(files.closes, connections.length);
    expect(
      container.read(remoteTransfersProvider).every((t) => t.failed),
      isTrue,
    );
  });

  test('撤销主机授权或修改目标后中止，后续请求不再建连', () async {
    files.midway = () async {
      hosts.hosts[0] = _host.copyWith(allowAiAccess: false);
      await container.read(sshHostsProvider.notifier).reload();
    };
    expect((await transfer('download', 'changed'))['ok'], isFalse);
    expect((await transfer('download', 'next'))['ok'], isFalse);
    expect(root.listSync(), isEmpty);
    expect(connections, hasLength(1));
    expect(files.closes, 1);
  });
}
