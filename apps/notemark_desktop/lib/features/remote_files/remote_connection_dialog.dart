import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/uuid_id_generator.dart';
import 'remote_connection.dart';
import 'remote_connection_repository.dart';
import 'remote_connection_type_menu.dart';
import 'remote_trust_store.dart';

/// 对话框的收口动作。
enum RemoteDialogAction { canceled, saved, savedAndConnected, deleted }

class RemoteDialogOutcome {
  const RemoteDialogOutcome(
    this.action, {
    this.connection,
    this.password,
  });

  final RemoteDialogAction action;
  final RemoteConnection? connection;

  /// 本次在表单里新输入的口令；保存并连接时直接交给建连流程。
  final String? password;
}

/// 打开「远程连接管理」对话框。
Future<RemoteDialogOutcome> showRemoteConnectionDialog(
  BuildContext context, {
  required RemoteConnectionRepository repository,
  required RemoteTrustStore trustStore,
  RemoteProtocol? initialProtocol,
  RemoteConnection? initialConnection,
  String? initialPassword,
  int Function()? nowMs,
}) async {
  final RemoteDialogOutcome? outcome =
      await showNotemarkDialog<RemoteDialogOutcome>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.5),
        builder: (BuildContext context) => RemoteConnectionDialog(
          repository: repository,
          trustStore: trustStore,
          initialProtocol: initialProtocol,
          initialConnection: initialConnection,
          initialPassword: initialPassword,
          nowMs: nowMs,
        ),
      );
  return outcome ?? const RemoteDialogOutcome(RemoteDialogAction.canceled);
}

/// 远程连接管理：连接清单、协议、地址账号、口令存储与主机信任。
///
/// 对话框只负责配置与保存，真正连接由远程文件页按返回的连接建立会话；
/// 「保存并连接」把两者串起来，取消/关闭不会留下半条配置。
class RemoteConnectionDialog extends StatefulWidget {
  const RemoteConnectionDialog({
    super.key,
    required this.repository,
    required this.trustStore,
    this.initialProtocol,
    this.initialConnection,
    this.initialPassword,
    this.nowMs,
  });

  final RemoteConnectionRepository repository;
  final RemoteTrustStore trustStore;
  final RemoteProtocol? initialProtocol;
  final RemoteConnection? initialConnection;
  final String? initialPassword;

  /// 测试可注入固定时间；默认取系统时钟。
  final int Function()? nowMs;

  @override
  State<RemoteConnectionDialog> createState() => _RemoteConnectionDialogState();
}

class _RemoteConnectionDialogState extends State<RemoteConnectionDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _host = TextEditingController();
  final TextEditingController _userName = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '22');
  final TextEditingController _password = TextEditingController();
  final TextEditingController _share = TextEditingController();
  final TextEditingController _domain = TextEditingController();
  final TextEditingController _initialDirectory = TextEditingController();

  List<RemoteConnection> _connections = const <RemoteConnection>[];
  RemoteConnection? _selected;
  String? _newConnectionId;
  RemoteProtocol _protocol = RemoteProtocol.sftp;
  bool _obscurePassword = true;
  bool _loading = true;
  bool _busy = false;
  bool _hasSavedPassword = false;
  String? _error;
  String? _notice;

  int get _now => widget.nowMs?.call() ?? DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    _newConnectionId = const UuidIdGenerator().newId();
    _userName.text = Platform.environment['USERNAME'] ?? '';
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _host.dispose();
    _userName.dispose();
    _port.dispose();
    _password.dispose();
    _share.dispose();
    _domain.dispose();
    _initialDirectory.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final List<RemoteConnection> connections =
        await widget.repository.loadConnections();
    if (!mounted) {
      return;
    }
    final RemoteConnection? initial = widget.initialConnection;
    RemoteConnection? target;
    if (initial != null) {
      for (final RemoteConnection connection in connections) {
        if (connection.id == initial.id) {
          target = connection;
          break;
        }
      }
      target ??= initial;
    } else if (widget.initialProtocol == null) {
      target = connections.isEmpty ? null : connections.first;
    }
    setState(() {
      _connections = connections;
      _loading = false;
    });
    await _applyConnection(target);
  }

  Future<void> _applyConnection(RemoteConnection? connection) async {
    final RemoteProtocol? initialProtocol = widget.initialProtocol;
    setState(() {
      _selected = connection;
      _error = null;
      _notice = null;
      if (connection == null) {
        _newConnectionId = const UuidIdGenerator().newId();
        _name.clear();
        _host.clear();
        _userName.text = Platform.environment['USERNAME'] ?? '';
        _protocol = initialProtocol ?? RemoteProtocol.sftp;
        _port.text = '${_protocol.defaultPort}';
        _password.clear();
        _share.clear();
        _domain.clear();
        _initialDirectory.clear();
        _hasSavedPassword = false;
      } else {
        _name.text = connection.name;
        _host.text = connection.host;
        _userName.text = connection.userName;
        _protocol = connection.protocol;
        _port.text = '${connection.port}';
        _password.clear();
        _share.text = connection.shareName;
        _domain.text = connection.domain;
        _initialDirectory.text = connection.initialDirectory;
        _hasSavedPassword = false;
      }
      _obscurePassword = true;
    });
    if (widget.initialPassword != null && connection == null) {
      _password.text = widget.initialPassword!;
    }
    if (connection != null && _protocol.supportsPassword) {
      final String? saved = await widget.repository.readPassword(
        connection.id,
      );
      if (mounted && _selected?.id == connection.id) {
        setState(() => _hasSavedPassword = saved != null && saved.isNotEmpty);
      }
    }
  }

  Future<void> _selectConnectionId(String id) async {
    if (id.isEmpty) {
      await _applyConnection(null);
      return;
    }
    for (final RemoteConnection connection in _connections) {
      if (connection.id == id) {
        await _applyConnection(connection);
        return;
      }
    }
  }

  String? _validate() {
    if (_host.text.trim().isEmpty) {
      return '主机地址不能为空。';
    }
    final int? port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      return '端口必须是 1 到 65535 之间的整数。';
    }
    if (_protocol.needsShare && _share.text.trim().isEmpty) {
      return 'SMB 需要填写共享名称，例如 shared。';
    }
    return null;
  }

  RemoteConnection? _draft() {
    final String? problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return null;
    }
    return RemoteConnection(
      id: _selected?.id ?? _newConnectionId!,
      name: _name.text.trim(),
      host: _host.text.trim(),
      userName: _userName.text.trim(),
      protocol: _protocol,
      port: int.parse(_port.text.trim()),
      shareName: _protocol.needsShare ? _share.text.trim() : '',
      domain: _protocol.needsShare ? _domain.text.trim() : '',
      initialDirectory: _initialDirectory.text.trim(),
      updatedMs: _now,
    );
  }

  Future<RemoteConnection?> _persist() async {
    final RemoteConnection? connection = _draft();
    if (connection == null) {
      return null;
    }
    final String password = _password.text;
    await widget.repository.saveConnection(
      connection,
      password: _protocol.supportsPassword && password.isNotEmpty
          ? password
          : null,
    );
    _newConnectionId = connection.id;
    _hasSavedPassword =
        _hasSavedPassword ||
        (_protocol.supportsPassword && password.isNotEmpty);
    return connection;
  }

  Future<void> _save({required bool connect}) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final RemoteConnection? connection = await _persist();
      if (connection == null || !mounted) {
        return;
      }
      final String password = _password.text;
      Navigator.of(context).pop(
        RemoteDialogOutcome(
          connect
              ? RemoteDialogAction.savedAndConnected
              : RemoteDialogAction.saved,
          connection: connection,
          password: _protocol.supportsPassword && password.isNotEmpty
              ? password
              : null,
        ),
      );
    } catch (error) {
      if (mounted) {
        setState(() => _error = '保存失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete() async {
    final RemoteConnection? connection = _selected;
    if (connection == null || _busy) {
      return;
    }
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
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.repository.deleteConnection(connection.id);
      await widget.trustStore.clear(connection.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(
        RemoteDialogOutcome(
          RemoteDialogAction.deleted,
          connection: connection,
        ),
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '删除失败：$error';
        });
      }
    }
  }

  Future<void> _clearPassword() async {
    final RemoteConnection? connection = _selected;
    if (connection == null) {
      setState(() => _error = '当前是新建连接，还没有已保存的口令。');
      return;
    }
    final String? saved = await widget.repository.readPassword(connection.id);
    if (!mounted) {
      return;
    }
    if (saved == null || saved.isEmpty) {
      setState(() => _notice = '这条连接没有已保存的口令。');
      return;
    }
    await widget.repository.clearPassword(connection.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _hasSavedPassword = false;
      _password.clear();
      _notice = '已清除本机保存的口令。';
    });
  }

  Future<void> _clearTrust() async {
    final RemoteConnection? connection = _selected;
    if (connection == null) {
      setState(() => _error = '当前是新建连接，还没有主机信任记录。');
      return;
    }
    await widget.trustStore.clear(connection.id);
    if (!mounted) {
      return;
    }
    setState(() => _notice = '已清除主机信任，下次连接会重新核验指纹。');
  }

  Future<void> _importConnections() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final XFile? file = await openFile(
        acceptedTypeGroups: <XTypeGroup>[
          const XTypeGroup(label: '远程连接配置', extensions: <String>['json']),
        ],
      );
      if (file == null || !mounted) {
        return;
      }
      final int merged = await widget.repository.importConnections(
        await file.readAsString(),
      );
      final List<RemoteConnection> connections =
          await widget.repository.loadConnections();
      if (!mounted) {
        return;
      }
      await _applyConnection(
        connections.isEmpty ? null : connections.first,
      );
      if (mounted) {
        setState(() {
          _connections = connections;
          _notice = '已导入 $merged 条连接配置。';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '导入失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _exportConnections() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final FileSaveLocation? location = await getSaveLocation(
        suggestedName: 'remote-connections.json',
        acceptedTypeGroups: <XTypeGroup>[
          const XTypeGroup(label: '远程连接配置', extensions: <String>['json']),
        ],
      );
      if (location == null || !mounted) {
        return;
      }
      final String payload = await widget.repository.exportConnections();
      await File(location.path).writeAsString(payload, flush: true);
      if (mounted) {
        setState(() => _notice = '已导出到 ${location.path}（不含口令）。');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '导出失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final double maxHeight =
        (MediaQuery.sizeOf(context).height - AppSpacing.xl * 2).clamp(320, 860);
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpacing.xl),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: BorderSide(
          color: scheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
          ),
        ),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 760, maxHeight: maxHeight),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.xl,
                  AppSpacing.xl,
                  AppSpacing.md,
                ),
                child: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(AppSpacing.xxxl),
                        child: Center(child: NotemarkLoading()),
                      )
                    : _buildContent(theme, scheme),
              ),
            ),
            _buildMessages(),
            _buildActions(theme, scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(ThemeData theme, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          '远程连接管理',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: AppTextSize.pageTitle,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: AppSpacing.sm + 2),
        Row(
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _busy ? null : _importConnections,
              icon: const LucideIcon('upload', size: 15),
              label: const Text('导入连接配置'),
            ),
            const SizedBox(width: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: _busy ? null : _exportConnections,
              icon: const LucideIcon('download', size: 15),
              label: const Text('导出连接配置'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          '选择一种远程文件协议并填写连接信息。口令可保存到本机安全存储；主机指纹仍需核验。',
          style: theme.textTheme.bodyMedium?.copyWith(
            height: 1.75,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.lg + 2),
        _buildConnectionSelector(theme, scheme),
        const SizedBox(height: AppSpacing.lg + 4),
        InputDecorator(
          decoration: _decoration('协议'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<RemoteProtocol>(
              value: _protocol,
              isExpanded: true,
              isDense: true,
              icon: const LucideIcon('chevron-down', size: 16),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurface,
              ),
              items: <DropdownMenuItem<RemoteProtocol>>[
                for (final RemoteProtocol protocol in RemoteProtocol.values)
                  DropdownMenuItem<RemoteProtocol>(
                    value: protocol,
                    child: Text(protocol.title),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (RemoteProtocol? value) {
                      if (value == null || value == _protocol) return;
                      setState(() {
                        _protocol = value;
                        // 端口跟着协议走，用户改过端口时同样重置为该协议默认值。
                        _port.text = '${value.defaultPort}';
                        _error = null;
                      });
                    },
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          _protocol.hint,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        _field(
          controller: _host,
          label: '主机 / IP',
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: AppSpacing.md),
        _field(
          controller: _port,
          label: '端口',
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(5),
          ],
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: AppSpacing.md),
        _field(
          controller: _userName,
          label: '用户名',
          textInputAction: TextInputAction.next,
        ),
        if (_protocol.needsShare) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _field(
            controller: _domain,
            label: '域 / 工作组（可选）',
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: AppSpacing.md),
          _field(
            controller: _share,
            label: '共享名称',
            textInputAction: TextInputAction.next,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        if (_protocol.supportsPassword) ...<Widget>[
          _buildPasswordField(theme, scheme),
          const SizedBox(height: AppSpacing.md),
        ],
        _field(
          controller: _initialDirectory,
          label: _protocol.needsShare ? '共享内初始目录（可选）' : '初始目录（可选）',
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: AppSpacing.md),
        _field(
          controller: _name,
          label: '显示名称（可选）',
          textInputAction: TextInputAction.next,
        ),
        if (_protocol.supportsPassword) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          Text(
            _hasSavedPassword
                ? '本机已保存这条连接的口令，连接时自动使用；输入新口令可覆盖。'
                : '点击“保存”或“保存并连接”后，口令保存到本机系统安全存储；'
                      '未保存口令时连接过程会就地询问。首次连接需确认主机指纹，'
                      '确认后保存为本机信任记录。',
            style: theme.textTheme.bodyMedium?.copyWith(
              height: 1.75,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (_hasSavedPassword) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: <Widget>[
                const LucideIcon('shield-check', size: 14),
                const SizedBox(width: AppSpacing.xs + 2),
                Text(
                  '本机已保存这条连接的口令',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.sm + 2),
          Row(
            children: <Widget>[
              _linkButton('清除已保存密码', _clearPassword),
              const SizedBox(width: AppSpacing.lg),
              _linkButton('清除主机信任', _clearTrust),
            ],
          ),
        ] else ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          Text(
            'SMB 按 Windows 共享访问，使用系统网络凭据认证，不在本应用里保存口令。'
            '首次连接仍需确认主机指纹，确认后保存为本机信任记录。',
            style: theme.textTheme.bodyMedium?.copyWith(
              height: 1.75,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          Row(
            children: <Widget>[
              _linkButton('清除主机信任', _clearTrust),
            ],
          ),
        ],
      ],
    );
  }

  /// 错误与提示条固定在动作栏上方：校验失败时窗口偏矮也不会被滚出视口。
  Widget _buildMessages() {
    final bool any = _error != null || _notice != null;
    return NotemarkAnimatedExpand(
      expanded: any,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.sm,
          AppSpacing.xl,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (_error != null)
              NotemarkBanner(
                tone: NotemarkTone.danger,
                icon: const LucideIcon('circle-alert'),
                message: _error!,
              ),
            if (_error != null && _notice != null)
              const SizedBox(height: AppSpacing.xs),
            if (_notice != null)
              NotemarkBanner(
                tone: NotemarkTone.success,
                icon: const LucideIcon('circle-check'),
                message: _notice!,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionSelector(ThemeData theme, ColorScheme scheme) {
    final String label = _selected?.displayName ?? '新建连接';
    return PopupMenuButton<String>(
      tooltip: '切换连接',
      position: PopupMenuPosition.under,
      color: context.surfaces.raised,
      onSelected: (String id) => _selectConnectionId(id),
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        for (final RemoteConnection connection in _connections)
          PopupMenuItem<String>(
            value: connection.id,
            child: Row(
              children: <Widget>[
                LucideIcon(
                  remoteProtocolIcon(connection.protocol),
                  size: 16,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        connection.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        connection.summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (_connections.isNotEmpty) const PopupMenuDivider(),
        const PopupMenuItem<String>(
          value: '',
          child: Row(
            children: <Widget>[
              LucideIcon('plus', size: 16),
              SizedBox(width: AppSpacing.sm),
              Text('新建连接'),
            ],
          ),
        ),
      ],
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.1 : 0.12,
            ),
          ),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ),
            LucideIcon(
              'chevron-down',
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  void _clearMessages() {
    if (_error == null && _notice == null) {
      return;
    }
    setState(() {
      _error = null;
      _notice = null;
    });
  }

  Widget _buildPasswordField(ThemeData theme, ColorScheme scheme) {
    return TextField(
      key: const ValueKey<String>('remote-password-field'),
      controller: _password,
      obscureText: _obscurePassword,
      enableSuggestions: false,
      autocorrect: false,
      enabled: !_busy,
      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
      onChanged: (_) => _clearMessages(),
      decoration: _decoration('密码').copyWith(
        hintText: _hasSavedPassword ? '已保存；输入新口令可覆盖' : null,
        suffixIcon: IconButton(
          tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
          icon: LucideIcon(_obscurePassword ? 'eye' : 'eye-off', size: 16),
          onPressed: () =>
              setState(() => _obscurePassword = !_obscurePassword),
        ),
      ),
      onSubmitted: (_) => _save(connect: false),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    TextInputAction? textInputAction,
  }) {
    final ThemeData theme = Theme.of(context);
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      textInputAction: textInputAction,
      enabled: !_busy,
      onChanged: (_) => _clearMessages(),
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurface,
      ),
      decoration: _decoration(label),
    );
  }

  InputDecoration _decoration(String label) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return InputDecoration(
      labelText: label,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      contentPadding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.lg + AppSpacing.xs,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      labelStyle: TextStyle(
        fontSize: AppTextSize.footnote,
        height: 1.4,
        color: scheme.onSurfaceVariant,
      ),
      floatingLabelStyle: TextStyle(
        fontSize: AppTextSize.footnote,
        height: 1.4,
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  Widget _linkButton(String label, Future<void> Function() action) {
    return TextButton(
      onPressed: _busy ? null : () => action(),
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: const Size(0, 26),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: Theme.of(context).colorScheme.primary,
        textStyle: Theme.of(context).textTheme.bodyMedium,
      ),
      child: Text(label),
    );
  }

  Widget _buildActions(ThemeData theme, ColorScheme scheme) {
    final bool canDelete = _selected != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      child: Row(
        children: <Widget>[
          TextButton(
            onPressed: canDelete && !_busy ? _delete : null,
            style: TextButton.styleFrom(
              foregroundColor: scheme.primary,
              textStyle: theme.textTheme.bodyMedium,
            ),
            child: const Text('删除'),
          ),
          const Spacer(),
          TextButton(
            onPressed: _busy
                ? null
                : () => Navigator.of(context).pop(
                    const RemoteDialogOutcome(RemoteDialogAction.canceled),
                  ),
            style: TextButton.styleFrom(
              foregroundColor: scheme.primary,
              textStyle: theme.textTheme.bodyMedium,
            ),
            child: const Text('取消'),
          ),
          const SizedBox(width: AppSpacing.sm),
          TextButton(
            onPressed: _busy ? null : () => _save(connect: false),
            style: TextButton.styleFrom(
              foregroundColor: scheme.primary,
              textStyle: theme.textTheme.bodyMedium,
            ),
            child: const Text('保存'),
          ),
          const SizedBox(width: AppSpacing.sm),
          FilledButton(
            key: const ValueKey<String>('remote-connect-button'),
            onPressed: _busy ? null : () => _save(connect: true),
            child: const Text('保存并连接'),
          ),
        ],
      ),
    );
  }
}
