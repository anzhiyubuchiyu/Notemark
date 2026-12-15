import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/uuid_id_generator.dart';
import 'remote_connection.dart';
import 'remote_connection_repository.dart';
import 'remote_file_client.dart';
import 'remote_files_providers.dart';
import 'remote_trust_store.dart';

/// 远程文件工作区的界面状态。
@immutable
class RemoteFilesWorkspaceState {
  const RemoteFilesWorkspaceState({
    this.editing,
    this.connecting = false,
    this.hasSavedPassword = false,
    this.error,
    this.session,
    this.loadingEntries = false,
  });

  /// 连接表单当前对应的已保存连接；为空表示正在新建。
  final RemoteConnection? editing;

  /// 是否正在建连。
  final bool connecting;

  /// 当前连接是否已保存过口令；影响表单里的密码提示。
  final bool hasSavedPassword;

  /// 最近一次连接失败的可读原因。
  final String? error;

  /// 已打开的远端会话；为空表示还没连上。
  final RemoteSession? session;

  /// 是否正在读取当前目录。
  final bool loadingEntries;

  RemoteFilesWorkspaceState copyWith({
    RemoteConnection? editing,
    bool clearEditing = false,
    bool? connecting,
    bool? hasSavedPassword,
    String? error,
    bool clearError = false,
    RemoteSession? session,
    bool clearSession = false,
    bool? loadingEntries,
  }) {
    return RemoteFilesWorkspaceState(
      editing: clearEditing ? null : (editing ?? this.editing),
      connecting: connecting ?? this.connecting,
      hasSavedPassword: hasSavedPassword ?? this.hasSavedPassword,
      error: clearError ? null : (error ?? this.error),
      session: clearSession ? null : (session ?? this.session),
      loadingEntries: loadingEntries ?? this.loadingEntries,
    );
  }
}

/// 远程文件工作区：连接表单、当前连接与远端浏览操作。
///
/// 左侧导航面板负责连接清单与连接表单，工作台标签只负责目录浏览，两侧
/// 共享这份状态。连接不随标签创建或销毁：面板常驻，连接由「断开」按钮、
/// 删除连接或退出应用结束。
class RemoteFilesWorkspace extends Notifier<RemoteFilesWorkspaceState> {
  /// 当前会话的镜像：provider 销毁（应用退出）时用它关闭底层连接。
  RemoteSession? _liveSession;

  @override
  RemoteFilesWorkspaceState build() {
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

  /// 切回新建连接表单。
  void startNewConnection() {
    state = state.copyWith(
      clearEditing: true,
      clearError: true,
      hasSavedPassword: false,
    );
  }

  void clearError() => state = state.copyWith(clearError: true);

  /// 选中一条已保存连接：填进表单并直接建连。
  ///
  /// 「选择已保存的连接可一键重连」是这一页的主路径：点一下就把口令、
  /// 主机信任与目录都带过来，不需要再按一次「连接」。
  Future<void> selectConnection(
    BuildContext context,
    RemoteConnection? connection,
  ) async {
    if (state.session != null) {
      await disconnect();
    }
    state = state.copyWith(
      editing: connection,
      clearEditing: connection == null,
      clearError: true,
      hasSavedPassword: false,
    );
    if (connection == null) {
      return;
    }
    final String? password = await ref
        .read(remoteConnectionRepositoryProvider)
        .readPassword(connection.id);
    if (state.editing?.id != connection.id) {
      return;
    }
    state = state.copyWith(
      hasSavedPassword: password != null && password.isNotEmpty,
    );
    if (!context.mounted) {
      return;
    }
    // 已保存口令的连接由服务端直接认证；没有口令时连接过程会就地询问。
    await connect(context, connection, null);
  }

  /// 建连：先落一条连接配置，再打开远端会话并读出家目录。
  Future<void> connect(
    BuildContext context,
    RemoteConnection draft,
    String? typedPassword,
  ) async {
    if (state.connecting) {
      return;
    }
    state = state.copyWith(connecting: true, clearError: true);
    try {
      // 表单没给 id 说明是新建连接：先落一条配置，后面的信任与口令都挂在它下面。
      RemoteConnection connection = draft;
      if (connection.id.isEmpty) {
        connection = connection.copyWith(id: const UuidIdGenerator().newId());
      }
      final RemoteConnectionRepository repository = ref.read(
        remoteConnectionRepositoryProvider,
      );
      final String? stored = await repository.readPassword(connection.id);
      final String? password = typedPassword ?? stored;
      if (typedPassword != null && typedPassword.isNotEmpty) {
        await repository.saveConnection(connection, password: typedPassword);
      } else {
        await repository.saveConnection(connection);
      }
      await ref.read(remoteConnectionsProvider.notifier).reload();
      state = state.copyWith(
        editing: connection,
        hasSavedPassword: password != null && password.isNotEmpty,
      );

      final RemoteSession session = await openRemoteSession(
        ref.read(remoteFileClientFactoryProvider),
        'remote-session-${connection.id}',
        RemoteConnectRequest(
          connection: connection,
          password: password,
          askTrust:
              (
                String host,
                RemoteHostTrust offered, {
                required RemoteHostTrust? known,
              }) => _askTrust(
                context,
                connection.id,
                host,
                offered,
                known: known,
              ),
          askPassword: () => _askPasswordInline(context),
        ),
      );
      state = state.copyWith(session: session, connecting: false);
    } on RemoteFileException catch (error) {
      state = state.copyWith(connecting: false, error: error.toString());
    } catch (error) {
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
    final RemoteTransfersController transfers = ref.read(
      remoteTransfersProvider.notifier,
    );
    for (final String localPath in paths) {
      final String name = p.basename(localPath);
      final String remotePath = RemotePath.join(
        session.connection.protocol,
        session.path,
        name,
      );
      int total = 0;
      try {
        total = await File(localPath).length();
      } catch (_) {
        // 取不到大小也继续尝试，进度条退化为不确定态。
      }
      final String taskId = transfers.begin(
        direction: RemoteTransferDirection.upload,
        name: name,
        totalBytes: total,
      );
      transfers.update(taskId, transferred: 0);
      try {
        await _uploadWithResume(
          session.client,
          localPath,
          remotePath,
          total: total,
          onProgress: (int bytes) {
            transfers.update(taskId, transferred: bytes);
          },
        );
        transfers.update(taskId, transferred: total);
      } catch (error) {
        transfers.fail(taskId, describeFailure(error, action: '上传').message);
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
    if (context.mounted) {
      await refresh(context);
    }
  }

  /// 单次传输的中断重试上限：一次网络抖动就整体失败代价太大，但无限重试
  /// 会把坏连接变成永远转不完的进度条。
  static const int _transferAttempts = 3;

  /// 上传，失败后按远端已有字节续传。
  ///
  /// 远端支持 stat 时才续传：远端大小小于本地文件时，从该偏移继续写，
  /// 已传部分不会重来；远端大小已等于文件长度说明上一次其实写完了，
  /// 直接按成功返回。
  Future<void> _uploadWithResume(
    RemoteFileClient client,
    String localPath,
    String remotePath, {
    required int total,
    required void Function(int bytes) onProgress,
  }) async {
    final RemoteTransferResume? resumable = client is RemoteTransferResume
        ? client as RemoteTransferResume
        : null;
    int offset = 0;
    Object? lastError;
    for (int attempt = 0; attempt < _transferAttempts; attempt += 1) {
      try {
        if (resumable != null) {
          await resumable.uploadResumable(
            localPath,
            remotePath,
            startOffset: offset,
            onProgress: onProgress,
          );
        } else {
          await client.upload(localPath, remotePath, onProgress: onProgress);
        }
        return;
      } catch (error) {
        lastError = error;
        if (resumable == null) {
          rethrow;
        }
        final int? size = await resumable.remoteSize(remotePath);
        if (size != null && total > 0 && size >= total) {
          // 断在最后一包之后：文件其实已经完整。
          onProgress(total);
          return;
        }
        offset = size ?? 0;
        if (attempt == _transferAttempts - 1) {
          break;
        }
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw lastError ?? const RemoteFileException('上传失败。');
  }

  /// 下载，失败后从本地已落盘的字节续传。
  Future<void> _downloadWithResume(
    RemoteFileClient client,
    String remotePath,
    String localPath, {
    required int total,
    required void Function(int bytes) onProgress,
  }) async {
    final RemoteTransferResume? resumable = client is RemoteTransferResume
        ? client as RemoteTransferResume
        : null;
    Object? lastError;
    for (int attempt = 0; attempt < _transferAttempts; attempt += 1) {
      int offset = 0;
      if (resumable != null) {
        try {
          offset = await File(localPath).length();
        } catch (_) {
          offset = 0;
        }
        if (total > 0 && offset >= total) {
          onProgress(total);
          return;
        }
      }
      try {
        if (resumable != null) {
          await resumable.downloadResumable(
            remotePath,
            localPath,
            startOffset: offset,
            onProgress: onProgress,
          );
        } else {
          await client.download(remotePath, localPath, onProgress: onProgress);
        }
        return;
      } catch (error) {
        lastError = error;
        if (resumable == null || attempt == _transferAttempts - 1) {
          break;
        }
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw lastError ?? const RemoteFileException('下载失败。');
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
    final RemoteTransfersController transfers = ref.read(
      remoteTransfersProvider.notifier,
    );
    final String taskId = transfers.begin(
      direction: RemoteTransferDirection.download,
      name: entry.name,
      totalBytes: entry.size ?? 0,
    );
    try {
      await _downloadWithResume(
        session.client,
        remotePath,
        location.path,
        total: entry.size ?? 0,
        onProgress: (int bytes) {
          transfers.update(taskId, transferred: bytes);
        },
      );
      transfers.update(taskId, transferred: entry.size ?? 0);
      if (context.mounted) {
        _toast(context, '已下载到 ${location.path}', failed: false);
      }
    } catch (error) {
      transfers.fail(taskId, describeFailure(error, action: '下载').message);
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

  /// 删除一条已保存连接：配置、口令与主机信任一并清除。
  Future<void> removeConnection(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除连接'),
        content: Text('将删除「${connection.displayName}」的配置、已保存口令与主机信任记录。'),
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
    if (state.session?.connection.id == connection.id) {
      await disconnect();
    }
    await ref.read(remoteTrustStoreProvider).clear(connection.id);
    await ref
        .read(remoteConnectionRepositoryProvider)
        .deleteConnection(connection.id);
    if (state.editing?.id == connection.id) {
      startNewConnection();
    }
    await ref.read(remoteConnectionsProvider.notifier).reload();
  }

  Future<void> clearPassword(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    await ref
        .read(remoteConnectionRepositoryProvider)
        .clearPassword(connection.id);
    if (state.editing?.id == connection.id) {
      state = state.copyWith(hasSavedPassword: false);
    }
    if (context.mounted) {
      _toast(context, '已清除本机保存的口令', failed: false);
    }
  }

  Future<void> clearTrust(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    await ref.read(remoteTrustStoreProvider).clear(connection.id);
    if (context.mounted) {
      _toast(context, '已清除主机信任，下次连接会重新核验指纹', failed: false);
    }
  }

  /// 导入连接配置（不含口令）。
  Future<void> importConnections(BuildContext context) async {
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: '远程连接配置', extensions: <String>['json']),
      ],
    );
    if (file == null || !context.mounted) {
      return;
    }
    try {
      final int merged = await ref
          .read(remoteConnectionsProvider.notifier)
          .import(await file.readAsString());
      if (context.mounted) {
        _toast(context, '已导入 $merged 条连接配置', failed: false);
      }
    } catch (error) {
      if (context.mounted) {
        _toast(context, '导入失败：$error', failed: true);
      }
    }
  }

  /// 导出连接配置；口令与主机信任记录不导出。
  Future<void> exportConnections(BuildContext context) async {
    final FileSaveLocation? location = await getSaveLocation(
      suggestedName: 'remote-connections.json',
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: '远程连接配置', extensions: <String>['json']),
      ],
    );
    if (location == null || !context.mounted) {
      return;
    }
    try {
      final String payload = await ref
          .read(remoteConnectionRepositoryProvider)
          .exportConnections();
      await File(location.path).writeAsString(payload, flush: true);
      if (context.mounted) {
        _toast(context, '已导出到 ${location.path}（不含口令）', failed: false);
      }
    } catch (error) {
      if (context.mounted) {
        _toast(context, '导出失败：$error', failed: true);
      }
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
