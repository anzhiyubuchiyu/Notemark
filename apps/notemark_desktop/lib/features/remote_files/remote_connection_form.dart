import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'remote_connection.dart';

/// 连接表单：协议、地址、账号与口令。
///
/// 表单自己持有输入控制器，调用方通过 [current] 取一条完整配置；
/// 切换已保存连接时用 [apply] 把整份配置灌进来，走输入框而不是重建 widget。
class RemoteConnectionForm extends StatefulWidget {
  const RemoteConnectionForm({
    super.key,
    required this.busy,
    required this.onConnect,
    this.initial,
    this.hasSavedPassword = false,
    this.onClearPassword,
    this.onClearTrust,
  });

  final bool busy;

  /// 点击「连接」时收到当前表单内容。
  final Future<void> Function(RemoteConnection connection, String? password)
  onConnect;

  final RemoteConnection? initial;

  /// 该连接是否已保存过口令；影响口令框的提示文案。
  final bool hasSavedPassword;

  final Future<void> Function()? onClearPassword;
  final Future<void> Function()? onClearTrust;

  @override
  State<RemoteConnectionForm> createState() => RemoteConnectionFormState();
}

class RemoteConnectionFormState extends State<RemoteConnectionForm> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _host = TextEditingController();
  final TextEditingController _userName = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '22');
  final TextEditingController _password = TextEditingController();
  final TextEditingController _share = TextEditingController();
  final TextEditingController _domain = TextEditingController();
  final TextEditingController _initialDirectory = TextEditingController();

  RemoteProtocol _protocol = RemoteProtocol.sftp;
  bool _obscure = true;

  /// 当前表单对应的连接 id；为空表示正在新建。
  String? _editingId;

  @override
  void initState() {
    super.initState();
    _port.text = '${_protocol.defaultPort}';
    _userName.text = PlatformEnvironment.defaultUserName;
    final RemoteConnection? initial = widget.initial;
    if (initial != null) {
      _applyTo(initial);
    }
  }

  @override
  void didUpdateWidget(covariant RemoteConnectionForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String? next = widget.initial?.id;
    if (widget.initial != null &&
        next != oldWidget.initial?.id &&
        next != _editingId) {
      _applyTo(widget.initial!);
    }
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

  /// 把一条已保存配置灌进表单。
  void apply(RemoteConnection connection) => _applyTo(connection);

  void _applyTo(RemoteConnection connection) {
    setState(() {
      _editingId = connection.id;
      _name.text = connection.name;
      _host.text = connection.host;
      _userName.text = connection.userName;
      _protocol = connection.protocol;
      _port.text = '${connection.port}';
      _password.clear();
      _share.text = connection.shareName;
      _domain.text = connection.domain;
      _initialDirectory.text = connection.initialDirectory;
      _obscure = true;
    });
  }

  /// 清空表单，改用新连接的默认值。
  void reset({String? userName}) {
    setState(() {
      _editingId = null;
      _name.clear();
      _host.clear();
      _userName.text = userName ?? PlatformEnvironment.defaultUserName;
      _protocol = RemoteProtocol.sftp;
      _port.text = '${_protocol.defaultPort}';
      _password.clear();
      _share.clear();
      _domain.clear();
      _initialDirectory.clear();
      _obscure = true;
    });
  }

  /// 当前表单内容；校验失败时返回 null 并把原因写进 [error]。
  RemoteConnection? current({required void Function(String? problem) error}) {
    if (_host.text.trim().isEmpty) {
      error('主机地址不能为空。');
      return null;
    }
    final int? port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      error('端口必须是 1 到 65535 之间的整数。');
      return null;
    }
    if (_protocol.needsShare && _share.text.trim().isEmpty) {
      error('SMB 需要填写共享名称，例如 shared。');
      return null;
    }
    error(null);
    return RemoteConnection(
      id: _editingId ?? '',
      name: _name.text.trim(),
      host: _host.text.trim(),
      userName: _userName.text.trim(),
      protocol: _protocol,
      port: port,
      shareName: _protocol.needsShare ? _share.text.trim() : '',
      domain: _protocol.needsShare ? _domain.text.trim() : '',
      initialDirectory: _initialDirectory.text.trim(),
      updatedMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  String? _validate() {
    String? problem;
    current(error: (String? value) => problem = value);
    return problem;
  }

  /// 校验并提交当前表单内容。
  Future<void> submit() => _submit();

  Future<void> _submit() async {
    final String? problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() => _error = null);
    final RemoteConnection? connection = current(error: (_) {});
    if (connection == null) return;
    await widget.onConnect(
      connection,
      _password.text.isEmpty ? null : _password.text,
    );
  }

  String? _error;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 列表面板默认宽度只有 220 像素：并排字段在窄面板里会把端口框
        // 挤成看不清内容的一条缝，窄面板改为单列堆叠。
        final bool narrow = constraints.maxWidth < 280;
        final Widget hostField = _field(
          controller: _host,
          label: '主机 / IP',
          textInputAction: TextInputAction.next,
        );
        final Widget portField = _field(
          controller: _port,
          label: '端口',
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(5),
          ],
          textInputAction: TextInputAction.next,
        );
        return Column(
          key: const ValueKey<String>('remote-connection-form'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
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
                  onChanged: widget.busy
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
            const SizedBox(height: AppSpacing.sm),
            Text(
              _protocol.hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            if (narrow) ...<Widget>[
              hostField,
              const SizedBox(height: AppSpacing.md),
              portField,
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(flex: 3, child: hostField),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: portField),
                ],
              ),
            const SizedBox(height: AppSpacing.md),
            if (narrow) ...<Widget>[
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
              ],
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: _field(
                      controller: _userName,
                      label: '用户名',
                      textInputAction: TextInputAction.next,
                    ),
                  ),
                  if (_protocol.needsShare) ...<Widget>[
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: _field(
                        controller: _domain,
                        label: '域 / 工作组（可选）',
                        textInputAction: TextInputAction.next,
                      ),
                    ),
                  ],
                ],
              ),
            if (_protocol.needsShare) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              _field(
                controller: _share,
                label: '共享名称',
                textInputAction: TextInputAction.next,
              ),
            ],
            // 口令框随协议切换：交叉淡入淡出，SMB 走系统凭据时整块收起。
            NotemarkFadeSwitcher(
              alignment: Alignment.topCenter,
              child: _protocol.supportsPassword
                  ? Column(
                      key: ValueKey<String>('password-${_protocol.wireName}'),
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          key: const ValueKey<String>('remote-password-field'),
                          controller: _password,
                          obscureText: _obscure,
                          enableSuggestions: false,
                          autocorrect: false,
                          enabled: !widget.busy,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurface,
                          ),
                          onChanged: (_) {
                            if (_error != null) setState(() => _error = null);
                          },
                          decoration: _decoration('密码').copyWith(
                            hintText: widget.hasSavedPassword
                                ? '已保存；输入新口令可覆盖'
                                : null,
                            suffixIcon: IconButton(
                              tooltip: _obscure ? '显示密码' : '隐藏密码',
                              icon: LucideIcon(
                                _obscure ? 'eye' : 'eye-off',
                                size: 16,
                              ),
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                            ),
                          ),
                          onSubmitted: (_) => _submit(),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(height: AppSpacing.md),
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
            if (_protocol.supportsPassword &&
                widget.hasSavedPassword) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: <Widget>[
                  LucideIcon('shield-check', size: 14, color: scheme.primary),
                  const SizedBox(width: AppSpacing.xs + 2),
                  Expanded(
                    child: Text(
                      '本机已保存这条连接的口令，连接时自动使用',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            // 校验失败提示按行展开收起：出现时把动作条下推，按钮不被提示压住。
            NotemarkAnimatedExpand(
              expanded: _error != null,
              duration: AppDuration.fast,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  NotemarkBanner(
                    tone: NotemarkTone.danger,
                    icon: const LucideIcon('circle-alert'),
                    message: _error ?? '',
                  ),
                ],
              ),
            ),
          ],
        );
      },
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
      enabled: !widget.busy,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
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
      contentPadding: const EdgeInsets.fromLTRB(12, 20, 12, 10),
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
}

/// 连接操作条：清理入口加上「连接」主按钮。
///
/// 从表单字段区分离出来，好让页面把它固定在左栏底部——表单会随协议增减
/// 字段，主操作不该跟着被挤出视野。
class RemoteConnectActions extends StatelessWidget {
  const RemoteConnectActions({
    super.key,
    required this.busy,
    required this.onConnect,
    this.onClearPassword,
    this.onClearTrust,
  });

  final bool busy;

  /// 点击「连接」时执行校验与提交。
  final Future<void> Function() onConnect;

  final Future<void> Function()? onClearPassword;
  final Future<void> Function()? onClearTrust;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 列表面板默认宽度（220）下三个元素挤不进一行：清理入口放上一行、
        // 「连接」占满下一行，主操作仍然固定在面板底部。阈值留出字号放大
        // 的余量：非正文字号调到最大时，窄面板里并排仍会溢出。
        final bool narrow = constraints.maxWidth < 300;
        final List<Widget> links = <Widget>[
          if (onClearPassword != null) _link(context, '清空密码', onClearPassword!),
          if (onClearTrust != null) _link(context, '清除主机信任', onClearTrust!),
        ];
        final Widget connectButton = FilledButton.icon(
          key: const ValueKey<String>('remote-connect-button'),
          onPressed: busy ? null : () => onConnect(),
          icon: const LucideIcon('link', size: 16),
          label: const Text('连接'),
        );
        if (narrow && links.isNotEmpty) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.xs,
                children: links,
              ),
              const SizedBox(height: AppSpacing.sm),
              connectButton,
            ],
          );
        }
        return Row(
          children: <Widget>[
            for (int index = 0; index < links.length; index += 1) ...<Widget>[
              if (index > 0) const SizedBox(width: AppSpacing.md),
              links[index],
            ],
            const Spacer(),
            connectButton,
          ],
        );
      },
    );
  }

  Widget _link(
    BuildContext context,
    String label,
    Future<void> Function() action,
  ) {
    final ThemeData theme = Theme.of(context);
    return TextButton(
      onPressed: busy ? null : () => action(),
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: const Size(0, 26),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: theme.colorScheme.primary,
        textStyle: theme.textTheme.bodyMedium,
      ),
      child: Text(label),
    );
  }
}

/// 表单里需要的一条环境信息：当前系统用户名，作为账号默认值。
abstract final class PlatformEnvironment {
  static String get defaultUserName => Platform.environment['USERNAME'] ?? '';
}
