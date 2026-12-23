import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';

import '../terminal/ssh_hosts.dart';
import '../terminal/terminal_providers.dart';
import '../../infrastructure/flutter_secure_storage_port.dart';
import 'ftp_file_client.dart';
import 'remote_connection.dart';
import 'remote_connection_repository.dart';
import 'remote_file_client.dart';
import 'remote_trust_store.dart';
import 'sftp_file_client.dart';
import 'smb_file_client.dart';

/// 已保存连接的仓储。
final Provider<RemoteConnectionRepository> remoteConnectionRepositoryProvider =
    Provider<RemoteConnectionRepository>((Ref ref) {
      final AppDependencies dependencies = ref.watch(appDependenciesProvider);
      return FileRemoteConnectionRepository(
        rootDirectory: dependencies.environment.dataRoot,
        secureStorage: const FlutterSecureStoragePort(),
      );
    });

/// 主机信任仓储：首次核验过的指纹按连接保存。
final Provider<RemoteTrustStore> remoteTrustStoreProvider =
    Provider<RemoteTrustStore>((Ref ref) {
      final AppDependencies dependencies = ref.watch(appDependenciesProvider);
      return FileRemoteTrustStore(
        rootDirectory: dependencies.environment.dataRoot,
      );
    });

/// 已保存的连接清单。
class RemoteConnectionsController
    extends AsyncNotifier<List<RemoteConnection>> {
  @override
  Future<List<RemoteConnection>> build() =>
      ref.watch(remoteConnectionRepositoryProvider).loadConnections();

  Future<void> reload() async {
    state = const AsyncLoading<List<RemoteConnection>>();
    state = await AsyncValue.guard(
      () => ref.read(remoteConnectionRepositoryProvider).loadConnections(),
    );
  }

  Future<void> save(
    RemoteConnection connection, {
    String? password,
    bool clearPassword = false,
  }) async {
    await ref
        .read(remoteConnectionRepositoryProvider)
        .saveConnection(
          connection,
          password: password,
          clearPassword: clearPassword,
        );
    await reload();
  }

  Future<void> remove(String id) async {
    await ref.read(remoteConnectionRepositoryProvider).deleteConnection(id);
    await reload();
  }

  Future<int> import(String raw) async {
    final int merged = await ref
        .read(remoteConnectionRepositoryProvider)
        .importConnections(raw);
    await reload();
    return merged;
  }
}

final remoteConnectionsProvider =
    AsyncNotifierProvider<RemoteConnectionsController, List<RemoteConnection>>(
      RemoteConnectionsController.new,
    );

/// 两种来源各自维护，派生项不写入远程文件的连接库。
final savedFileConnectionsProvider = Provider<List<RemoteConnection>>(
  (ref) => [
    ...?ref.watch(remoteConnectionsProvider).value,
    for (final host in ref.watch(sshHostsProvider).value ?? const <SshHost>[])
      connectionFromSshHost(host),
  ],
);

/// 一个已打开的远程文件会话：连接对象 + 当前目录 + 目录内容。
///
/// 用户的工作区持有当前连接，后台文件操作使用独立客户端。
class RemoteSession {
  RemoteSession({
    required this.id,
    required this.connection,
    required this.client,
    required this.path,
    required this.entries,
    required this.loading,
    this.history = const <String>[],
  });

  final String id;
  final RemoteConnection connection;
  final RemoteFileClient client;

  /// 当前浏览的远端目录。
  final String path;
  final List<RemoteEntry> entries;

  /// 是否正在读取目录。
  final bool loading;

  /// 已经访问过的目录栈：栈顶是上一个目录，「返回」据此回退。
  final List<String> history;

  String get title => connection.displayName;

  /// 是否有可回退的上一级浏览记录。
  bool get canGoBack => history.isNotEmpty;

  RemoteSession copyWith({
    String? path,
    List<RemoteEntry>? entries,
    bool? loading,
    List<String>? history,
  }) {
    return RemoteSession(
      id: id,
      connection: connection,
      client: client,
      path: path ?? this.path,
      entries: entries ?? this.entries,
      loading: loading ?? this.loading,
      history: history ?? this.history,
    );
  }
}

/// 打开远程连接的参数：口令与各类交互回调。
class RemoteConnectRequest {
  const RemoteConnectRequest({
    required this.connection,
    this.password,
    this.askTrust,
    this.askPassword,
    this.sshAccess,
  });

  final RemoteConnection connection;
  final String? password;
  final SshFileAccess? sshAccess;

  /// 首次连接时的指纹确认回调。
  final RemoteTrustPrompt? askTrust;

  final Future<String?> Function()? askPassword;
}

/// 两个入口都从终端仓库取认证信息，独立连接的密码和指纹不参与查找。
Future<RemoteConnectRequest> sshFileRequest(
  SshHostRepository repository,
  SshHost host, {
  bool Function()? allowed,
  RemoteTrustPrompt? askTrust,
  Future<String?> Function()? askPassword,
}) async {
  final password = host.authMethod == SshAuthMethod.password
      ? await repository.readPassword(host.id)
      : null;
  if (allowed?.call() == false) {
    throw const RemoteFileException('操作已取消或主机权限已变化。');
  }
  return RemoteConnectRequest(
    connection: connectionFromSshHost(host),
    password: password,
    askTrust: askTrust,
    askPassword: askPassword,
    sshAccess: SshFileAccess(
      knownHostsPath: repository.knownHostsPath(host.id),
      privateKeyPath: host.authMethod == SshAuthMethod.auto
          ? host.privateKeyPath.trim()
          : '',
      allowed: allowed,
    ),
  );
}

/// 建立连接：按协议分派到对应客户端。
final Provider<RemoteFileClientFactory> remoteFileClientFactoryProvider =
    Provider<RemoteFileClientFactory>((Ref ref) {
      return (RemoteConnectRequest request) async {
        final RemoteConnection connection = request.connection;
        switch (connection.protocol) {
          case RemoteProtocol.sftp:
            return SftpFileClient.connect(
              SftpConnectOptions(
                connection: connection,
                password: request.password,
                trustStore: connection.fromSsh
                    ? null
                    : ref.read(remoteTrustStoreProvider),
                sshAccess: request.sshAccess,
                askTrust: request.askTrust,
                askPassword: request.askPassword,
              ),
            );
          case RemoteProtocol.ftp:
            return FtpFileClient.connect(
              FtpConnectOptions(
                connection: connection,
                password: request.password,
                askPassword: request.askPassword,
              ),
            );
          case RemoteProtocol.smb:
            return SmbFileClient.connect(
              connection: connection,
              password: request.password,
            );
        }
      };
    });

/// 按协议建连的工厂；界面与测试都通过这层替换实现。
typedef RemoteFileClientFactory = Future<RemoteFileClient> Function(
  RemoteConnectRequest request,
);

/// 连接成功后打开会话：建连并读出首个目录。
Future<RemoteSession> openRemoteSession(
  RemoteFileClientFactory factory,
  String sessionId,
  RemoteConnectRequest request,
) async {
  final RemoteFileClient client = await factory(request);
  RemoteSession session = RemoteSession(
    id: sessionId,
    connection: request.connection,
    client: client,
    path: client.homePath,
    entries: const <RemoteEntry>[],
    loading: true,
  );
  try {
    final List<RemoteEntry> entries = await client.list(session.path);
    session = session.copyWith(entries: entries, loading: false);
  } catch (error) {
    // 家目录读不出来也要保留会话：用户可以手动上溯到可访问的目录。
    session = session.copyWith(loading: false);
  }
  return session;
}

/// 远端传输任务队列：上传下载共用一份，界面顶部展示进度。
class RemoteTransfersController extends Notifier<List<RemoteTransferTask>> {
  int _sequence = 0;

  @override
  List<RemoteTransferTask> build() => const <RemoteTransferTask>[];

  String _nextId() =>
      'remote-transfer-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';

  /// 登记一个任务并返回 id。
  String begin({
    required RemoteTransferDirection direction,
    required String name,
    required int totalBytes,
  }) {
    final String id = _nextId();
    state = <RemoteTransferTask>[
      ...state,
      RemoteTransferTask(
        id: id,
        direction: direction,
        name: name,
        totalBytes: totalBytes,
      ),
    ];
    return id;
  }

  void update(String id, {int? transferred, int? totalBytes, bool? completed}) {
    state = <RemoteTransferTask>[
      for (final RemoteTransferTask task in state)
        if (task.id == id)
          task.copyWith(
            transferred: transferred,
            totalBytes: totalBytes,
            completed: completed,
          )
        else
          task,
    ];
  }

  void fail(String id, String message) {
    state = <RemoteTransferTask>[
      for (final RemoteTransferTask task in state)
        if (task.id == id)
          task.copyWith(failed: true, message: message)
        else
          task,
    ];
  }

  void dismiss(String id) {
    state = <RemoteTransferTask>[
      for (final RemoteTransferTask task in state)
        if (task.id != id) task,
    ];
  }
}

final remoteTransfersProvider =
    NotifierProvider<RemoteTransfersController, List<RemoteTransferTask>>(
      RemoteTransfersController.new,
    );

/// 从 SSH 主机配置直接派生一条远程文件连接。
///
/// 保留主机 ID 和来源，建连时通过 [sshFileRequest] 使用终端的认证与信任记录。
RemoteConnection connectionFromSshHost(SshHost host) => RemoteConnection(
  id: host.id,
  fromSsh: true,
  name: host.displayName,
  host: host.host,
  userName: host.userName,
  protocol: RemoteProtocol.sftp,
  port: host.port,
  initialDirectory: '',
  updatedMs: host.updatedMs,
);
