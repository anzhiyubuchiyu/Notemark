import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../terminal/terminal_providers.dart';
import '../terminal/ssh_hosts.dart';
import 'remote_connection.dart';
import 'remote_file_client.dart';
import 'remote_files_providers.dart';
import 'remote_trust_store.dart';
import 'remote_transfer_service.dart';

/// 远程文件工作区的界面状态。
@immutable
class RemoteFilesWorkspaceState {
  const RemoteFilesWorkspaceState({
    this.connecting = false,
    this.error,
    this.session,
    this.loadingEntries = false,
  });

  /// 是否正在建连。
  final bool connecting;

  /// 最近一次连接失败的可读原因。
  final String? error;

  /// 已打开的远端会话；为空表示还没连上。
  final RemoteSession? session;

  /// 是否正在读取当前目录。
  final bool loadingEntries;

  RemoteFilesWorkspaceState copyWith({
    bool? connecting,
    String? error,
    bool clearError = false,
    RemoteSession? session,
    bool clearSession = false,
    bool? loadingEntries,
  }) {
    return RemoteFilesWorkspaceState(
      connecting: connecting ?? this.connecting,
      error: clearError ? null : (error ?? this.error),
      session: clearSession ? null : (session ?? this.session),
      loadingEntries: loadingEntries ?? this.loadingEntries,
    );
  }
}

/// 远程文件工作区：当前连接与远端浏览操作。
///
/// 左侧导航面板负责连接清单与新建入口，工作台标签只负责目录浏览，两侧
/// 共享这份状态。连接不随标签创建或销毁：面板常驻，连接由「断开」按钮、
/// 删除连接或退出应用结束。
class RemoteFilesWorkspace extends Notifier<RemoteFilesWorkspaceState> {
  /// 当前会话的镜像：provider 销毁（应用退出）时用它关闭底层连接。
  RemoteSession? _liveSession;

  @override
  RemoteFilesWorkspaceState build() {
    ref.listen(sshHostsProvider, (_, next) {
      final connection = _liveSession?.connection;
      if (connection == null || !connection.fromSsh || !next.hasValue) return;
      if (!next.requireValue.any((host) => _matches(connection, host))) {
        unawaited(disconnect());
      }
    });
    ref.onDispose(() {
      final RemoteSession? session = _liveSession;
      _liveSession = null;
      if (session != null) {
        unawaited(session.client.close());
      }
    });
    return const RemoteFilesWorkspaceState();
  }

  @override
  set state(RemoteFilesWorkspaceState next) {
    _liveSession = next.session;
    super.state = next;
  }

  bool _matches(RemoteConnection connection, SshHost host) =>
      host.id == connection.id &&
      host.host == connection.host &&
      host.port == connection.port &&
      host.userName == connection.userName &&
      host.updatedMs == connection.updatedMs;

  void clearError() => state = state.copyWith(clearError: true);

  /// 选中一条已保存连接：直接用保存的配置与口令建连。
  ///
  /// 「选择已保存的连接可一键重连」是这一页的主路径：点一下就把口令、
  /// 主机信任与目录都带过来，不需要再填一遍表单。
  Future<void> selectConnection(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    if (state.connecting) return;
    if (state.session != null) {
      await disconnect();
    }
    state = state.copyWith(clearError: true);
    if (!context.mounted) {
      return;
    }
    // 已保存口令的连接由服务端直接认证；没有口令时连接过程会就地询问。
    await connect(context, connection);
  }

  /// 建连：打开远端会话并读出家目录；口令已存时自动使用，未存时就地询问。
  Future<void> connect(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    if (state.connecting) {
      return;
    }
    state = state.copyWith(connecting: true, clearError: true);
    try {
      Future<RemoteHostTrust?> askTrust(
        String host,
        RemoteHostTrust offered, {
        required RemoteHostTrust? known,
      }) => _askTrust(context, connection.id, host, offered, known: known);
      Future<String?> askPassword() => _askPasswordInline(context);

      final RemoteConnectRequest request;
      if (connection.fromSsh) {
        final repository = ref.read(sshHostRepositoryProvider);
        final host = (await repository.loadHosts())
            .where((h) => _matches(connection, h))
            .firstOrNull;
        if (host == null) {
          throw const RemoteFileException('SSH 主机已变更或删除，请重新选择已保存的连接。');
        }
        request = await sshFileRequest(
          repository,
          host,
          askTrust: askTrust,
          askPassword: askPassword,
        );
      } else {
        request = RemoteConnectRequest(
          connection: connection,
          password: await ref
              .read(remoteConnectionRepositoryProvider)
              .readPassword(connection.id),
          askTrust: askTrust,
          askPassword: askPassword,
        );
      }
      final session = await openRemoteSession(
        ref.read(remoteFileClientFactoryProvider),
        'remote-session-${connection.sourceKey}',
        request,
      );
      if (!ref.mounted) {
        await session.client.close();
        return;
      }
      if (connection.fromSsh &&
          !(await ref.read(sshHostRepositoryProvider).loadHosts()).any(
            (h) => _matches(connection, h),
          )) {
        await session.client.close();
        throw const RemoteFileException('SSH 主机已变更或删除。');
      }
      state = state.copyWith(session: session, connecting: false);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        connecting: false,
        error: describeFailure(error, action: '连接').toString(),
      );
    }
  }

  /// 断开当前连接；远端连接对象随之关闭。
  Future<void> disconnect() async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    state = state.copyWith(clearSession: true);
    await session.client.close();
  }

  /// 打开远端目录并刷新内容。
  ///
  /// [remember] 为真时把当前目录压进历史栈，供工具栏「返回」逐级回退；
  /// 刷新与「返回」自身都用假值，避免在同一对目录之间来回堆栈。
  Future<void> openPath(
    BuildContext context,
    String path, {
    bool remember = true,
  }) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    state = state.copyWith(loadingEntries: true);
    try {
      final List<RemoteEntry> entries = await session.client.list(path);
      if (state.session?.id != session.id) {
        return;
      }
      final List<String> history = remember && path != session.path
          ? <String>[...session.history, session.path]
          : session.history;
      state = state.copyWith(
        session: session.copyWith(
          path: path,
          entries: entries,
          loading: false,
          history: history,
        ),
        loadingEntries: false,
      );
    } catch (error) {
      if (state.session?.id != session.id) {
        return;
      }
      state = state.copyWith(loadingEntries: false);
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '读取目录').message,
          failed: true,
        );
      }
    }
  }

  /// 回到上一个浏览过的目录；没有历史时留在原地。
  Future<void> goBack(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null || session.history.isEmpty) {
      return;
    }
    final List<String> history = List<String>.of(session.history);
    final String target = history.removeLast();
    if (!context.mounted) {
      return;
    }
    await openPath(context, target, remember: false);
    // openPath 用旧的 history 组装会话，这里把弹出栈顶后的结果写回去。
    final RemoteSession? current = state.session;
    if (current != null && current.id == session.id) {
      state = state.copyWith(session: current.copyWith(history: history));
    }
  }

  Future<void> refresh(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    await openPath(context, session.path, remember: false);
  }

  /// 上传：选本地文件后逐个写入当前远端目录。
  Future<void> upload(BuildContext context) async {
    final List<XFile> files = await openFiles();
    if (files.isEmpty || !context.mounted) {
      return;
    }
    await uploadPaths(context, files.map((XFile file) => file.path));
  }

  /// 上传一批本地路径到当前远端目录。
  ///
  /// 工具栏的「上传」与把文件拖进页面走同一条路径：进度、失败提示与刷新
  /// 行为一致，拖入的文件不会绕过传输队列。
  Future<void> uploadPaths(
    BuildContext context,
    Iterable<String> localPaths,
  ) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    final List<String> paths = <String>[
      for (final String path in localPaths)
        if (path.trim().isNotEmpty) path,
    ];
    if (paths.isEmpty) {
      return;
    }
    final transfers = ref.read(remoteTransferServiceProvider);
    for (final String localPath in paths) {
      if (!identical(state.session?.client, session.client)) break;
      final String name = p.basename(localPath);
      final String remotePath = RemotePath.join(
        session.connection.protocol,
        session.path,
        name,
      );
      try {
        await transfers.transfer(
          client: session.client,
          direction: RemoteTransferDirection.upload,
          localPath: localPath,
          remotePath: remotePath,
          allowed: () =>
              ref.mounted && identical(state.session?.client, session.client),
        );
      } catch (error) {
        if (context.mounted) {
          _toast(
            context,
            describeFailure(error, action: '上传 $name').message,
            failed: true,
          );
        }
        continue;
      }
    }
    if (context.mounted && identical(state.session?.client, session.client)) {
      await refresh(context);
    }
  }

  /// 下载：把远端文件存到用户选定的位置。
  Future<void> download(BuildContext context, RemoteEntry entry) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    final String remotePath = RemotePath.join(
      session.connection.protocol,
      session.path,
      entry.name,
    );
    final FileSaveLocation? location = await getSaveLocation(
      suggestedName: entry.name,
    );
    if (location == null || !context.mounted) {
      return;
    }
    try {
      await ref
          .read(remoteTransferServiceProvider)
          .transfer(
            client: session.client,
            direction: RemoteTransferDirection.download,
            localPath: location.path,
            remotePath: remotePath,
            size: entry.size,
            allowed: () =>
                ref.mounted && identical(state.session?.client, session.client),
          );
      if (context.mounted) {
        _toast(context, '已下载到 ${location.path}', failed: false);
      }
    } catch (error) {
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '下载 ${entry.name}').message,
          failed: true,
        );
      }
    }
  }

  /// 新建远端目录。
  ///
  /// 输入框控制器由对话框自身所在的页面持有，关闭后延迟到下一帧再释放：
  /// 弹窗退场动画期间输入框仍在构建，提前释放会读到已销毁的控制器。
  Future<void> createDirectory(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    final TextEditingController controller = TextEditingController();
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('新建目录'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '目录名称'),
          onSubmitted: (String text) => Navigator.of(context).pop(text.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    if (name == null || name.isEmpty || !context.mounted) {
      return;
    }
    try {
      await session.client.createDirectory(session.path, name);
      if (context.mounted) {
        await refresh(context);
      }
    } catch (error) {
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '新建目录').message,
          failed: true,
        );
      }
    }
  }

  /// 删除：目录要求为空，删除前确认。
  Future<void> delete(BuildContext context, RemoteEntry entry) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除远端条目'),
        content: Text(
          entry.isDirectory
              ? '将删除目录「${entry.name}」。目录必须为空，否则删除会失败。'
              : '将删除文件「${entry.name}」，此操作不可撤销。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    final String remotePath = RemotePath.join(
      session.connection.protocol,
      session.path,
      entry.name,
    );
    try {
      await session.client.delete(remotePath, isDirectory: entry.isDirectory);
      if (context.mounted) {
        await refresh(context);
      }
    } catch (error) {
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '删除').message,
          failed: true,
        );
      }
    }
  }

  Future<void> copyPath(BuildContext context, RemoteEntry entry) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    final String remotePath = RemotePath.join(
      session.connection.protocol,
      session.path,
      entry.name,
    );
    await Clipboard.setData(ClipboardData(text: remotePath));
    if (context.mounted) {
      _toast(context, '已复制远端路径', failed: false);
    }
  }

  /// 主机指纹核验：首次连接询问是否信任，已记录但变化时提示风险。
  Future<RemoteHostTrust?> _askTrust(
    BuildContext context,
    String connectionId,
    String host,
    RemoteHostTrust offered, {
    required RemoteHostTrust? known,
  }) async {
    if (!context.mounted) {
      return null;
    }
    final RemoteHostTrust? previous = known;
    final bool changed = previous != null && previous != offered;
    final bool? accepted = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: LucideIcon(changed ? 'triangle-alert' : 'shield'),
        title: Text(changed ? '主机指纹已改变' : '确认主机指纹'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              changed
                  ? '这台主机返回的指纹与上次记录不一致。除非你确认服务器换过密钥，'
                        '否则可能是中间人攻击，建议取消连接。'
                  : '首次连接需要确认主机指纹。请与服务器管理员提供的指纹核对，'
                        '确认后本机会记住它，后续连接不再询问。',
            ),
            const SizedBox(height: AppSpacing.md),
            AppSelectableText(
              '$host\n${offered.type}\n${offered.fingerprint}',
              style: const TextStyle(
                fontFamily: NotemarkTheme.monoFont,
                fontFamilyFallback: NotemarkTheme.monoFallback,
                fontSize: AppTextSize.footnote,
                height: 1.6,
              ),
            ),
            if (changed) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                '上次记录：${previous.fingerprint}',
                style: TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontSize: AppTextSize.footnote,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(changed ? '仍然信任并替换' : '信任并连接'),
          ),
        ],
      ),
    );
    if (accepted != true) {
      return null;
    }
    if (changed) {
      await ref.read(remoteTrustStoreProvider).write(connectionId, offered);
    }
    return offered;
  }

  /// 服务器要求口令但本地没有保存时，就地询问一次。
  Future<String?> _askPasswordInline(BuildContext context) async {
    if (!context.mounted) {
      return null;
    }
    final TextEditingController controller = TextEditingController();
    final String? value = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('输入登录口令'),
        content: TextField(
          controller: controller,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: '密码'),
          onSubmitted: (String text) => Navigator.of(context).pop(text),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('连接'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    return value;
  }

  void _toast(BuildContext context, String message, {required bool failed}) {
    if (!context.mounted) {
      return;
    }
    NotemarkToast.show(
      context,
      message,
      tone: failed ? NotemarkTone.danger : NotemarkTone.success,
    );
  }
}

final remoteFilesWorkspaceProvider =
    NotifierProvider<RemoteFilesWorkspace, RemoteFilesWorkspaceState>(
      RemoteFilesWorkspace.new,
    );
