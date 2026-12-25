import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/uuid_id_generator.dart';
import 'ssh_hosts.dart';

/// 对话框的收口动作。
enum SshDialogAction { canceled, saved, savedAndConnected, deleted }

class SshDialogOutcome {
  const SshDialogOutcome(this.action, {this.host});

  final SshDialogAction action;
  final SshHost? host;
}

/// 打开「SSH 连接管理」对话框。
Future<SshDialogOutcome> showSshConnectionDialog(
  BuildContext context, {
  required SshHostRepository repository,
  SshHost? initialHost,
  String? initialPassword,
}) async {
  final SshDialogOutcome? outcome = await showNotemarkDialog<SshDialogOutcome>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.5),
    builder: (BuildContext context) => SshConnectionDialog(
      repository: repository,
      initialHost: initialHost,
      initialPassword: initialPassword,
    ),
  );
  return outcome ?? const SshDialogOutcome(SshDialogAction.canceled);
}

/// SSH 连接管理：主机清单、认证方式、口令存储与主机信任。
///
/// 对话框只负责配置与保存，真正连接由终端页按返回的主机新建会话；
/// 「保存并连接」把两者串起来，取消/关闭不会留下半条配置。
class SshConnectionDialog extends StatefulWidget {
  const SshConnectionDialog({
    super.key,
    required this.repository,
    this.initialHost,
    this.initialPassword,
    this.nowMs,
  });

  final SshHostRepository repository;
  final SshHost? initialHost;
  final String? initialPassword;

  /// 测试可注入固定时间；默认取系统时钟。
  final int Function()? nowMs;

  @override
  State<SshConnectionDialog> createState() => _SshConnectionDialogState();
}

class _SshConnectionDialogState extends State<SshConnectionDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _host = TextEditingController();
  final TextEditingController _userName = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '22');
  final TextEditingController _password = TextEditingController();
  final TextEditingController _privateKey = TextEditingController();

  List<SshHost> _hosts = const <SshHost>[];
  SshHost? _selectedHost;
  String? _newHostId;
  SshAuthMethod _authMethod = SshAuthMethod.password;
  bool _allowAiAccess = false;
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
    _newHostId = const UuidIdGenerator().newId();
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
    _privateKey.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final List<SshHost> hosts = await widget.repository.loadHosts();
    if (!mounted) {
      return;
    }
    final SshHost? initial = widget.initialHost;
    SshHost? target;
    if (initial != null) {
      for (final SshHost host in hosts) {
        if (host.id == initial.id) {
          target = host;
          break;
        }
      }
      target ??= initial;
    }
    target ??= hosts.isEmpty ? null : hosts.first;
    setState(() {
      _hosts = hosts;
      _loading = false;
    });
    await _applyHost(target);
  }

  Future<void> _applyHost(SshHost? host) async {
    setState(() {
      _selectedHost = host;
      _error = null;
      _notice = null;
      if (host == null) {
        _newHostId = const UuidIdGenerator().newId();
        _name.clear();
        _host.clear();
        _userName.text = Platform.environment['USERNAME'] ?? '';
        _port.text = '22';
        _authMethod = SshAuthMethod.password;
        _allowAiAccess = false;
        _password.clear();
        _privateKey.clear();
        _hasSavedPassword = false;
      } else {
        _name.text = host.name;
        _host.text = host.host;
        _userName.text = host.userName;
        _port.text = '${host.port}';
        _authMethod = host.authMethod;
        _allowAiAccess = host.allowAiAccess;
        _password.clear();
        _privateKey.text = host.privateKeyPath;
        _hasSavedPassword = false;
      }
      _obscurePassword = true;
    });
    if (widget.initialPassword != null && host == null) {
      _password.text = widget.initialPassword!;
    }
    if (host != null) {
      final String? saved = await widget.repository.readPassword(host.id);
      if (mounted && _selectedHost?.id == host.id) {
        setState(() => _hasSavedPassword = saved != null && saved.isNotEmpty);
      }
    }
  }

  Future<void> _selectHostId(String id) async {
    if (id.isEmpty) {
      await _applyHost(null);
      return;
    }
    for (final SshHost host in _hosts) {
      if (host.id == id) {
        await _applyHost(host);
        return;
      }
    }
  }

  String? _validate() {
    if (_name.text.trim().isEmpty) {
      return '连接名称不能为空。';
    }
    if (_host.text.trim().isEmpty) {
      return '主机 / IP 不能为空。';
    }
    if (_userName.text.trim().isEmpty) {
      return '用户名不能为空。';
    }
    final int? port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      return '端口必须是 1 到 65535 之间的整数。';
    }
    final String keyPath = _privateKeyPath();
    if (_authMethod == SshAuthMethod.auto &&
        keyPath.isNotEmpty &&
        !File(keyPath).existsSync()) {
      return '私钥文件不存在：$keyPath';
    }
    return null;
  }

  /// 私钥路径：去掉用户可能粘贴进来的成对引号。
  String _privateKeyPath() {
    String value = _privateKey.text.trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1).trim();
    }
    return value;
  }

  Future<SshHost?> _persist() async {
    final String? problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return null;
    }
    final SshHost entity = SshHost(
      id: _selectedHost?.id ?? _newHostId!,
      name: _name.text.trim(),
      host: _host.text.trim(),
      userName: _userName.text.trim(),
      port: int.parse(_port.text.trim()),
      authMethod: _authMethod,
      // 私钥路径与认证方式解耦保存：切回密码登录再切回来不会丢失。
      privateKeyPath: _privateKeyPath(),
      allowAiAccess: _allowAiAccess,
      updatedMs: _now,
    );
    final String password = _password.text;
    await widget.repository.saveHost(
      entity,
      password: _authMethod == SshAuthMethod.password && password.isNotEmpty
          ? password
          : null,
    );
    _newHostId = entity.id;
    _hasSavedPassword =
        _hasSavedPassword ||
        (_authMethod == SshAuthMethod.password && password.isNotEmpty);
    return entity;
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
      final SshHost? host = await _persist();
      if (host == null || !mounted) {
        return;
      }
      Navigator.of(context).pop(
        SshDialogOutcome(
          connect ? SshDialogAction.savedAndConnected : SshDialogAction.saved,
          host: host,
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
    final SshHost? host = _selectedHost;
    if (host == null || _busy) {
      return;
    }
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除 SSH 连接'),
        content: Text('将删除「${host.displayName}」的配置、已保存密码与主机信任记录。'),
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
      await widget.repository.deleteHost(host.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context)
          .pop(SshDialogOutcome(SshDialogAction.deleted, host: host));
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
    final SshHost? host = _selectedHost;
    if (host == null) {
      setState(() => _error = '当前是新建连接，还没有已保存的密码。');
      return;
    }
    final String? saved = await widget.repository.readPassword(host.id);
    if (!mounted) {
      return;
    }
    if (saved == null || saved.isEmpty) {
      setState(() => _notice = '这条连接没有已保存的密码。');
      return;
    }
    await widget.repository.clearPassword(host.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _hasSavedPassword = false;
      _password.clear();
      _notice = '已清除本机保存的密码。';
    });
  }

  Future<void> _clearKnownHost() async {
    final SshHost? host = _selectedHost;
    if (host == null) {
      setState(() => _error = '当前是新建连接，还没有主机信任记录。');
      return;
    }
    await widget.repository.clearKnownHost(host.id);
    if (!mounted) {
      return;
    }
    setState(() => _notice = '已清除主机信任，下次连接会重新核验指纹。');
  }

  Future<void> _importHosts() async {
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
          const XTypeGroup(label: 'SSH 主机配置', extensions: <String>['json']),
        ],
      );
      if (file == null || !mounted) {
        return;
      }
      final int merged = await widget.repository.importHosts(
        await file.readAsString(),
      );
      final List<SshHost> hosts = await widget.repository.loadHosts();
      if (!mounted) {
        return;
      }
      await _applyHost(hosts.isEmpty ? null : hosts.first);
      if (mounted) {
        setState(() {
          _hosts = hosts;
          _notice = '已导入 $merged 条主机配置。';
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

  Future<void> _exportHosts() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final FileSaveLocation? location = await getSaveLocation(
        suggestedName: 'ssh-hosts.json',
        acceptedTypeGroups: <XTypeGroup>[
          const XTypeGroup(label: 'SSH 主机配置', extensions: <String>['json']),
        ],
      );
      if (location == null || !mounted) {
        return;
      }
      final String payload = await widget.repository.exportHosts();
      await File(location.path).writeAsString(payload, flush: true);
      if (mounted) {
        setState(() => _notice = '已导出到 ${location.path}（不含密码）。');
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
          'SSH 连接管理',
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
              onPressed: _busy ? null : _importHosts,
              icon: const LucideIcon('upload', size: 15),
              label: const Text('导入主机配置'),
            ),
            const SizedBox(width: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: _busy ? null : _exportHosts,
              icon: const LucideIcon('download', size: 15),
              label: const Text('导出主机配置'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          '将在新终端中连接 SSH。密码可在下方输入并保存到本机安全存储；主机指纹仍需核验。',
          style: theme.textTheme.bodyMedium?.copyWith(
            height: 1.75,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.lg + 2),
        _buildConnectionSelector(theme, scheme),
        const SizedBox(height: AppSpacing.lg + 4),
        _buildAiAccessRow(theme, scheme),
        const SizedBox(height: AppSpacing.lg + 4),
        _field(
          controller: _name,
          label: '连接名称',
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: AppSpacing.md),
        _field(
          controller: _host,
          label: '主机 / IP',
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: AppSpacing.md),
        _field(
          controller: _userName,
          label: '用户名',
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
        InputDecorator(
          decoration: _decoration('认证方式'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<SshAuthMethod>(
              value: _authMethod,
              isExpanded: true,
              isDense: true,
              icon: const LucideIcon('chevron-down', size: 16),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurface,
              ),
              items: <DropdownMenuItem<SshAuthMethod>>[
                for (final SshAuthMethod method in SshAuthMethod.values)
                  DropdownMenuItem<SshAuthMethod>(
                    value: method,
                    child: Text(method.label),
                  ),
              ],
              onChanged: (SshAuthMethod? value) {
                if (value != null) {
                  setState(() => _authMethod = value);
                }
              },
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        // 密码登录与密钥/Agent 登录互斥：密码框随认证方式卸载重建，
        // 密钥与提示作为「高级选项」展开收起，子件收起后仍保留输入内容。
        if (_authMethod == SshAuthMethod.password)
          _buildPasswordField(theme, scheme),
        NotemarkAnimatedExpand(
          expanded: _authMethod != SshAuthMethod.password,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _buildPrivateKeyField(theme, scheme),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '留空则使用 ssh-agent 与本机默认密钥；需要口令时在终端输入。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          _authMethod == SshAuthMethod.password
              ? '点击“保存”或“保存并连接”后，密码保存到本机系统安全存储。后续连接自动使用；'
                    '未保存密码时可在连接时输入。终端和远程文件共用此主机的指纹记录。'
              : '点击“保存”或“保存并连接”后，私钥路径随主机配置保存，不会保存任何口令；'
                    '终端支持 ssh-agent，远程文件可使用指定的私钥。两者共用此主机的指纹记录。',
          style: theme.textTheme.bodyMedium?.copyWith(
            height: 1.75,
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (_hasSavedPassword &&
            _authMethod == SshAuthMethod.password) ...<Widget>[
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
            _linkButton('清除主机信任', _clearKnownHost),
          ],
        ),
      ],
    );
  }

  /// 错误与提示条固定在动作栏上方：校验失败时窗口偏矮也不会被滚出视口。
  ///
  /// 高度从 0 展开、收起时回收，出现与消失都不会把表单瞬间顶开。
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
    final String label = _selectedHost?.displayName ?? '新建连接';
    return PopupMenuButton<String>(
      tooltip: '切换连接',
      position: PopupMenuPosition.under,
      color: context.surfaces.raised,
      onSelected: (String id) => _selectHostId(id),
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        for (final SshHost host in _hosts)
          PopupMenuItem<String>(
            value: host.id,
            child: Row(
              children: <Widget>[
                const LucideIcon('network', size: 16),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        host.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${host.target}:${host.port}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (host.allowAiAccess)
                  const Padding(
                    padding: EdgeInsets.only(left: AppSpacing.xs),
                    child: LucideIcon('bot', size: 14),
                  ),
              ],
            ),
          ),
        if (_hosts.isNotEmpty) const PopupMenuDivider(),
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

  Widget _buildAiAccessRow(ThemeData theme, ColorScheme scheme) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '允许 AI 访问',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontSize: AppTextSize.cardTitle,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpacing.xs + 2),
              Text(
                '开启后，具有远程权限的 AI 可查看主机名称、地址和端口，使用 SSH 终端和 SFTP。凭据保留在本机。'
                '关闭并保存后终止 AI 连接。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  height: 1.75,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Switch(
          value: _allowAiAccess,
          onChanged: (bool value) => setState(() => _allowAiAccess = value),
        ),
      ],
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
      controller: _password,
      obscureText: _obscurePassword,
      enableSuggestions: false,
      autocorrect: false,
      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
      onChanged: (_) => _clearMessages(),
      decoration: _decoration('密码').copyWith(
        hintText: _hasSavedPassword ? '已保存；输入新口令可覆盖' : null,
        suffixIcon: IconButton(
          tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
          icon: LucideIcon(_obscurePassword ? 'eye' : 'eye-off', size: 16),
          onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
        ),
      ),
      onSubmitted: (_) => _save(connect: false),
    );
  }

  /// 私钥文件：可直接输入路径，也可用右侧按钮在系统文件选择器里挑。
  Widget _buildPrivateKeyField(ThemeData theme, ColorScheme scheme) {
    return TextField(
      controller: _privateKey,
      enableSuggestions: false,
      autocorrect: false,
      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
      onChanged: (_) => _clearMessages(),
      decoration: _decoration('私钥文件（可选）').copyWith(
        hintText: r'例如 C:\Users\<用户>\.ssh\id_ed25519',
        suffixIcon: IconButton(
          tooltip: '选择私钥文件',
          icon: const LucideIcon('folder-open', size: 16),
          onPressed: _pickPrivateKey,
        ),
      ),
    );
  }

  Future<void> _pickPrivateKey() async {
    final XFile? file = await openFile();
    if (file == null || !mounted) {
      return;
    }
    setState(() => _privateKey.text = file.path);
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
    final bool canDelete = _selectedHost != null;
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
                : () => Navigator.of(context)
                      .pop(const SshDialogOutcome(SshDialogAction.canceled)),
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
            onPressed: _busy ? null : () => _save(connect: true),
            child: const Text('保存并连接'),
          ),
        ],
      ),
    );
  }
}
