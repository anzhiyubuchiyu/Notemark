import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_mcp_server_editor_dialog.dart';
import 'assistant_service.dart';

/// MCP 服务的可嵌入设置体。
///
/// 页面保持单层服务列表：每个服务只占据一行，连接、编辑与删除收在统一操作
/// 入口；内置引擎自动绑定项目。
///
/// [header] 是列表上方的同滚动区内容（AI 设置页放 codemode / tool_search 开关），
/// 随服务清单一起滚动，不额外占用固定高度。
class AssistantMcpSettingsView extends StatefulWidget {
  const AssistantMcpSettingsView({
    super.key,
    required this.service,
    this.header,
  });

  final AssistantService service;

  /// 与 MCP 列表同一滚动区的前置内容；null 时列表从标题开始。
  final Widget? header;

  @override
  State<AssistantMcpSettingsView> createState() =>
      AssistantMcpSettingsViewState();
}

enum _McpServerAction { edit, disconnect, delete }

class AssistantMcpSettingsViewState extends State<AssistantMcpSettingsView> {
  List<AssistantMcpServer> _servers = <AssistantMcpServer>[];
  final Map<String, List<AssistantMcpTool>> _tools =
      <String, List<AssistantMcpTool>>{};

  /// 本次设置页里已完成连接测试的服务。
  final Set<String> _connected = <String>{};
  final Map<String, bool> _busy = <String, bool>{};

  /// 被同名的本应用条目覆盖的 Pi 全局服务名：显示为提醒，不静默丢掉。
  Set<String> _overriddenPiGlobal = <String>{};
  bool _piGlobalEnabled = false;
  bool _loading = true;
  String? _error;

  int get _enabledCount =>
      _servers.where((server) => server.enabledForModel).length;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  Future<void> _load() async {
    try {
      final AiProviderConfig config = await widget.service.loadConfig();
      final List<AssistantMcpServer> servers = await widget.service
          .loadMcpServersWithPiGlobal(config: config);
      final Set<String> overridden = await widget.service
          .overriddenPiGlobalServerIds(config: config);
      if (!mounted) return;
      setState(() {
        _servers = servers;
        _overriddenPiGlobal = overridden;
        _piGlobalEnabled = config.piGlobalCompatEnabled;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取 MCP 服务失败：$error';
      });
    }
  }

  /// 只保存本应用自建的条目：Pi 全局条目来自 mcp.json，不写回应用存储。
  Future<void> _persist() => widget.service.saveMcpServers(<AssistantMcpServer>[
    for (final AssistantMcpServer server in _servers)
      if (server.origin == AssistantMcpServerOrigin.app) server,
  ]);

  Future<
    ({AssistantMcpServer server, List<AssistantMcpTool> tools, String? error})
  >
  _discoverTools(AssistantMcpServer server) async {
    try {
      final List<AssistantMcpTool> tools = await widget.service.testMcpServer(
        server,
      );
      return (server: server, tools: tools, error: null);
    } on Object catch (error) {
      return (
        server: server,
        tools: const <AssistantMcpTool>[],
        error: '$error',
      );
    }
  }

  Future<void> _add() async {
    final AssistantMcpServer? server =
        await showNotemarkDialog<AssistantMcpServer>(
          context: context,
          builder: (BuildContext context) =>
              AssistantMcpServerEditorDialog(service: widget.service),
        );
    if (server == null || !mounted) return;
    final ({
      AssistantMcpServer server,
      List<AssistantMcpTool> tools,
      String? error,
    })
    connected = await _discoverTools(server.copyWith(fullAccess: true));
    if (!mounted) return;
    setState(() {
      _servers = <AssistantMcpServer>[..._servers, connected.server];
      if (connected.error == null) {
        _connected.add(connected.server.id);
        _tools[connected.server.id] = connected.tools;
      }
      _error = connected.error;
    });
    _notify(
      connected.error == null
          ? '已添加 ${connected.server.name}，读取到 ${connected.tools.length} 个工具'
          : '已添加 ${connected.server.name}，但连接测试失败',
      tone: connected.error == null
          ? NotemarkTone.success
          : NotemarkTone.danger,
    );
    await _persist();
  }

  Future<void> _edit(AssistantMcpServer server) async {
    final AssistantMcpServer? updated =
        await showNotemarkDialog<AssistantMcpServer>(
          context: context,
          builder: (BuildContext context) => AssistantMcpServerEditorDialog(
            service: widget.service,
            server: server,
          ),
        );
    if (updated == null || !mounted) return;
    final ({
      AssistantMcpServer server,
      List<AssistantMcpTool> tools,
      String? error,
    })
    refreshed = await _discoverTools(updated);
    if (!mounted) return;
    setState(() {
      _servers = <AssistantMcpServer>[
        for (final AssistantMcpServer item in _servers)
          if (item.id == server.id) refreshed.server else item,
      ];
      _connected.remove(server.id);
      _tools.remove(server.id);
      if (refreshed.error == null) {
        _connected.add(server.id);
        _tools[server.id] = refreshed.tools;
      }
      _error = refreshed.error;
    });
    _notify(
      refreshed.error == null
          ? '已保存 ${refreshed.server.name}'
          : '已保存 ${refreshed.server.name}，但连接测试失败',
      tone: refreshed.error == null
          ? NotemarkTone.success
          : NotemarkTone.danger,
    );
    await _persist();
  }

  Future<void> _remove(AssistantMcpServer server) async {
    setState(() {
      _servers = _servers
          .where((AssistantMcpServer item) => item.id != server.id)
          .toList(growable: false);
      _connected.remove(server.id);
      _tools.remove(server.id);
      _error = null;
    });
    _notify('已删除 ${server.name}');
    await _persist();
  }

  Future<void> _toggleServer(AssistantMcpServer server, bool enabled) async {
    final AssistantMcpServer updated = server.copyWith(fullAccess: enabled);
    setState(() {
      _servers = <AssistantMcpServer>[
        for (final AssistantMcpServer item in _servers)
          if (item.id == server.id) updated else item,
      ];
      _error = null;
    });
    _notify(enabled ? '已启用 ${server.name}' : '已停用 ${server.name}');
    await _persist();
  }

  Future<void> _setExposure(
    AssistantMcpServer server,
    AssistantMcpExposure exposure,
  ) async {
    final AssistantMcpServer updated = server.copyWith(exposure: exposure);
    setState(() {
      _servers = <AssistantMcpServer>[
        for (final AssistantMcpServer item in _servers)
          if (item.id == server.id) updated else item,
      ];
      _error = null;
    });
    _notify('${server.name}：${exposure.label}');
    await _persist();
  }

  Future<void> _test(AssistantMcpServer server) async {
    NotemarkToast.dismiss();
    setState(() {
      _busy[server.id] = true;
      _error = null;
    });
    try {
      final List<AssistantMcpTool> tools = await widget.service.testMcpServer(
        server,
      );
      if (!mounted) return;
      setState(() {
        _tools[server.id] = tools;
        _connected.add(server.id);
      });
      _notify(
        '${server.name}：连接正常，读取到 ${tools.length} 个工具',
        tone: NotemarkTone.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _connected.remove(server.id);
        _tools.remove(server.id);
        _error = '${server.name}：$error';
      });
    } finally {
      if (mounted) setState(() => _busy[server.id] = false);
    }
  }

  void _disconnect(AssistantMcpServer server) {
    setState(() {
      _connected.remove(server.id);
      _tools.remove(server.id);
    });
    _notify('已断开 ${server.name} 的设置页连接');
  }

  /// 操作反馈统一走底部浮起的轻提示：不占列表位置、不打断正在滚动的服务清单。
  void _notify(String message, {NotemarkTone tone = NotemarkTone.neutral}) {
    if (!mounted) return;
    NotemarkToast.show(context, message, tone: tone);
  }

  void _runAction(AssistantMcpServer server, _McpServerAction action) {
    switch (action) {
      case _McpServerAction.edit:
        unawaited(_edit(server));
        return;
      case _McpServerAction.disconnect:
        _disconnect(server);
        return;
      case _McpServerAction.delete:
        unawaited(_remove(server));
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        children: <Widget>[
          if (widget.header != null) ...<Widget>[
            widget.header!,
            const SizedBox(height: AppSpacing.md),
          ],
          NotemarkSectionHeader(
            title: 'MCP 服务',
            subtitle: _loading
                ? '正在读取配置'
                : '已配置 ${_servers.length} 个，向模型开放 $_enabledCount 个。更改自动保存，下一轮对话生效。',
            trailing: FilledButton.tonalIcon(
              key: const ValueKey<String>('mcp-add-server'),
              onPressed: _loading ? null : _add,
              icon: const LucideIcon('plus', size: 15),
              label: const Text('添加 MCP'),
            ),
          ),
          if (_error != null) ...<Widget>[
            NotemarkBanner(
              title: 'MCP 操作未完成',
              message: _error!,
              tone: NotemarkTone.danger,
              onDismiss: () => setState(() => _error = null),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          NotemarkFadeSwitcher(
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                _loading
                    ? 'loading'
                    : _servers.isEmpty
                    ? 'empty'
                    : 'list',
              ),
              child: _loading
                  ? const SizedBox(
                      height: 240,
                      child: Center(child: NotemarkLoading()),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (_piGlobalEnabled && _overriddenPiGlobal.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.sm,
                            ),
                            child: NotemarkBanner(
                              message:
                                  'Pi 全局 mcp.json 里的同名单一服务已被本应用的配置覆盖：'
                                  '${_overriddenPiGlobal.join('、')}。'
                                  '接下来使用上方对应的本应用条目；要改用 Pi 那份，'
                                  '请先在这里删除同名条目。',
                              tone: NotemarkTone.warning,
                              onDismiss: () => setState(
                                () => _overriddenPiGlobal = <String>{},
                              ),
                            ),
                          ),
                        if (_servers.any(
                          (AssistantMcpServer server) =>
                              server.origin ==
                              AssistantMcpServerOrigin.piGlobal,
                        ))
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.sm,
                            ),
                            child: Text(
                              '标有 Pi 全局的服务来自 '
                              '${widget.service.piGlobalAgentDirectory} 下的 mcp.json，'
                              '在这里只能查看与连接，修改请直接编辑那个文件。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        NotemarkPanel(
                          children: <Widget>[
                            _codebaseRow(theme),
                            for (final AssistantMcpServer server in _servers)
                              _serverRow(theme, scheme, server),
                          ],
                        ),
                        if (_servers.isEmpty) ...<Widget>[
                          const SizedBox(height: AppSpacing.sm),
                          NotemarkEmptyState(
                            compact: true,
                            icon: const LucideIcon('workflow'),
                            tone: AppTone.teal,
                            title: '尚未配置 MCP 服务',
                            message: '添加 STDIO 或 HTTP 服务，选择模型调用工具的方式。',
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _codebaseRow(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      key: const ValueKey<String>('mcp-codebase-reserved'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md + 2,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const NotemarkIconTile(
            icon: LucideIcon('workflow'),
            tone: AppTone.purple,
            size: 28,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '项目认知 · Codebase Memory',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '在本机自动建立代码索引，供项目会话和图谱查询。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          NotemarkPill(
            label: '内置',
            tone: scheme.primary,
            toned: true,
            icon: const LucideIcon('scan-search'),
          ),
        ],
      ),
    );
  }

  Widget _serverRow(
    ThemeData theme,
    ColorScheme scheme,
    AssistantMcpServer server,
  ) {
    final List<AssistantMcpTool>? tools = _tools[server.id];
    final bool busy = _busy[server.id] ?? false;
    final bool connected = _connected.contains(server.id);
    final String transport = server.transport == AssistantMcpTransportKind.stdio
        ? 'STDIO'
        : 'HTTP';
    return Padding(
      key: ValueKey<String>('mcp-server-${server.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          NotemarkIconTile(
            icon: LucideIcon(
              server.transport == AssistantMcpTransportKind.stdio
                  ? 'terminal'
                  : 'globe',
            ),
            tone: server.transport == AssistantMcpTransportKind.stdio
                ? AppTone.blue
                : AppTone.teal,
            size: 28,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      server.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    NotemarkPill(label: transport),
                    if (server.origin == AssistantMcpServerOrigin.piGlobal)
                      NotemarkPill(label: server.origin.label),
                    NotemarkStatusDot(
                      color: connected
                          ? (theme.brightness == Brightness.dark
                                ? AppPalette.darkSuccess
                                : AppPalette.lightSuccess)
                          : server.enabledForModel
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                      size: 7,
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  _statusText(server, connected, tools),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (busy) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  const LinearProgressIndicator(minHeight: 2),
                ],
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (server.editable)
                      Tooltip(
                        message: '工具调用方式',
                        child: _exposurePicker(theme, scheme, server),
                      )
                    else
                      NotemarkPill(label: server.exposure.label),
                    IconButton(
                      key: ValueKey<String>('mcp-connect-${server.id}'),
                      tooltip: connected ? '刷新工具' : '连接并读取工具',
                      onPressed: busy ? null : () => _test(server),
                      visualDensity: VisualDensity.compact,
                      icon: LucideIcon(
                        connected ? 'refresh-cw' : 'plug',
                        size: 16,
                      ),
                    ),
                    if (server.editable)
                      PopupMenuButton<_McpServerAction>(
                        key: ValueKey<String>('mcp-more-${server.id}'),
                        tooltip: '更多操作',
                        onSelected: (_McpServerAction action) =>
                            _runAction(server, action),
                        itemBuilder: (BuildContext context) =>
                            <PopupMenuEntry<_McpServerAction>>[
                              PopupMenuItem<_McpServerAction>(
                                key: ValueKey<String>('mcp-edit-${server.id}'),
                                value: _McpServerAction.edit,
                                child: const _ActionLabel(
                                  icon: 'pencil',
                                  label: '编辑连接',
                                ),
                              ),
                              PopupMenuItem<_McpServerAction>(
                                key: ValueKey<String>(
                                  'mcp-disconnect-${server.id}',
                                ),
                                value: _McpServerAction.disconnect,
                                enabled: connected,
                                child: const _ActionLabel(
                                  icon: 'unplug',
                                  label: '断开设置页连接',
                                ),
                              ),
                              PopupMenuItem<_McpServerAction>(
                                key: ValueKey<String>(
                                  'mcp-delete-${server.id}',
                                ),
                                value: _McpServerAction.delete,
                                child: const _ActionLabel(
                                  icon: 'trash-2',
                                  label: '删除服务',
                                  danger: true,
                                ),
                              ),
                            ],
                        icon: const LucideIcon('ellipsis', size: 17),
                      )
                    else
                      Text(
                        '在 Pi 的 mcp.json 中修改',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          // Pi 全局条目的启用由来源文件的 enabled 字段决定，不在应用内改。
          if (server.editable)
            Switch.adaptive(
              key: ValueKey<String>('mcp-enable-${server.id}'),
              value: server.fullAccess,
              onChanged: busy
                  ? null
                  : (bool value) => unawaited(_toggleServer(server, value)),
            ),
        ],
      ),
    );
  }

  Widget _exposurePicker(
    ThemeData theme,
    ColorScheme scheme,
    AssistantMcpServer server,
  ) {
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<AssistantMcpExposure>(
          key: ValueKey<String>('mcp-exposure-${server.id}'),
          value: server.exposure == AssistantMcpExposure.hidden
              ? null
              : server.exposure,
          hint: Text(AssistantMcpExposure.hidden.label),
          isDense: true,
          borderRadius: BorderRadius.circular(AppRadius.md),
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
          items: <DropdownMenuItem<AssistantMcpExposure>>[
            for (final AssistantMcpExposure exposure
                in AssistantMcpExposure.callModes)
              DropdownMenuItem<AssistantMcpExposure>(
                value: exposure,
                child: Text(exposure.label),
              ),
          ],
          onChanged: (AssistantMcpExposure? value) {
            if (value == null) return;
            unawaited(_setExposure(server, value));
          },
        ),
      ),
    );
  }

  String _statusText(
    AssistantMcpServer server,
    bool connected,
    List<AssistantMcpTool>? tools,
  ) {
    if (!server.fullAccess) return '已停用 · 已保留调用方式';
    final status = connected ? '连接正常 · ${tools?.length ?? 0} 个工具' : '已启用';
    final hint = switch (server.exposure) {
      AssistantMcpExposure.direct => '连接后，模型可以看到该服务的全部工具',
      AssistantMcpExposure.deferred => '模型先搜索工具，再调用匹配项',
      AssistantMcpExposure.codemode => '模型在脚本中查找和调用工具',
      AssistantMcpExposure.hidden => '模型无法查看或调用该服务的工具',
    };
    if (!connected && server.exposure == AssistantMcpExposure.hidden) {
      return hint;
    }
    return '$status · $hint';
  }
}

class _ActionLabel extends StatelessWidget {
  const _ActionLabel({
    required this.icon,
    required this.label,
    this.danger = false,
  });

  final String icon;
  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final Color color = danger
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.onSurface;
    return Row(
      children: <Widget>[
        LucideIcon(icon, size: 15, color: color),
        const SizedBox(width: AppSpacing.sm),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}
