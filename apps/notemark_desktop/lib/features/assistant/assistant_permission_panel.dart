import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_capability_settings_dialog.dart';
import 'tools/assistant_tool_catalog.dart';

/// 应用权限面板：工作区权限三档、应用数据权限八项与一项「远程」许可，
/// 是权限的唯一编辑入口。
///
/// 工作区三档同时决定执行模式与写入授权：只读为 readonly 且不授权写入，
/// 编辑为 acceptEdits 且授权写入，全部权限为 fullAccess 且授权写入；
/// 写入范围再受「应用数据权限」八项约束，数据域未授权时工具调用直接拒绝。
/// 从会话输入区底部的执行权限 chip 打开。面板里的每次变更都立即落盘，
/// 关闭面板不会回滚已经保存的配置；切换「全部权限」沿用
/// [confirmAssistantFullAccess] 的二次确认。未配置 AI 模型时面板照常打开，
/// 只显示不可操作的说明，提示先配置模型。
///
/// 保存后立即收回权限并刷新工具与提示词。新增权限从新一轮开始授予。
///
/// 版式是一块安静的设置面板：小节标题只用一行小字，说明退到脚注色；
/// 工作区三档与「远程」是同一种行（左图标、标题、一行说明、右侧状态），
/// 应用数据权限是两列八格（读取在左、写入在右）。只有当前生效处用品牌色，
/// 其余一律中性灰，层次由留白、底色差与发丝线建立。
class AssistantPermissionPanel extends StatefulWidget {
  const AssistantPermissionPanel({
    super.key,
    required this.config,
    required this.onSave,
    this.onSaved,
  });

  /// 当前配置；为空表示尚未配置 AI 模型，面板只显示说明。
  final AiProviderConfig? config;

  /// 保存配置；页面注入 assistantService.saveConfig 或 saveConfigForConversation。
  final Future<void> Function(AiProviderConfig config) onSave;

  /// 保存成功后回调，让打开面板的一方同步本地配置。
  final ValueChanged<AiProviderConfig>? onSaved;

  @override
  State<AssistantPermissionPanel> createState() =>
      _AssistantPermissionPanelState();
}

/// 工作区权限档位：执行模式与写入授权由同一档一起决定。
typedef _WorkspaceMode = ({
  AssistantPermissionMode mode,
  bool allowWrites,
  String title,
  String hint,
  String icon,
});

class _AssistantPermissionPanelState extends State<AssistantPermissionPanel> {
  AiProviderConfig? _config;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _config = widget.config;
  }

  /// 三个工作区档位：每个档位同时给出执行模式与写入授权。
  static const List<_WorkspaceMode> _workspaceModes = <_WorkspaceMode>[
    (
      mode: AssistantPermissionMode.readonly,
      allowWrites: false,
      title: '只读',
      hint: '仅开放文件读取与检索，禁止修改文档或执行命令。',
      icon: 'eye',
    ),
    (
      mode: AssistantPermissionMode.acceptEdits,
      allowWrites: true,
      title: '编辑',
      hint: '允许文件编辑，后台任务和终端操作逐次确认。',
      icon: 'pen-line',
    ),
    (
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
      title: '全部权限',
      hint: '开放命令执行，应用数据仍按下方授权。',
      icon: 'shield',
    ),
  ];

  String _modeTitle(AssistantPermissionMode mode) => switch (mode) {
    AssistantPermissionMode.readonly => '只读',
    AssistantPermissionMode.defaultMode => '默认（逐次确认）',
    AssistantPermissionMode.acceptEdits => '编辑',
    AssistantPermissionMode.bypassPermissions => '跳过确认',
    AssistantPermissionMode.fullAccess => '全部权限',
  };

  Future<void> _save(AiProviderConfig next) async {
    if (_saving) return;
    final previous = _config;
    setState(() {
      _saving = true;
      _config = next;
      _error = null;
    });
    try {
      await widget.onSave(next);
      widget.onSaved?.call(next);
    } catch (error) {
      if (mounted) {
        setState(() {
          _config = previous;
          _error = '保存失败：$error';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 选中一个工作区档位：执行模式与写入授权一起保存。
  ///
  /// 当前档位已选中时不重复保存；切到「全部权限」仍先走
  /// [confirmAssistantFullAccess] 的二次确认。
  Future<void> _selectMode(_WorkspaceMode workspace) async {
    final AiProviderConfig? config = _config;
    if (config == null ||
        (config.mode == workspace.mode &&
            config.allowWrites == workspace.allowWrites)) {
      return;
    }
    if (workspace.mode == AssistantPermissionMode.fullAccess &&
        !await confirmAssistantFullAccess(context)) {
      return;
    }
    if (!mounted) return;
    await _save(
      config.copyWith(mode: workspace.mode, allowWrites: workspace.allowWrites),
    );
  }

  Future<void> _toggleData(AssistantDataAccess access) async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AssistantDataPermissions next = config.dataPermissions.withAccess(
      access,
      !config.dataPermissions.canAccess(access),
    );
    await _save(config.copyWith(dataPermissions: next));
  }

  /// 远程许可：打开主机的读取输出与发送输入都算这一项，不再区分读写。
  Future<void> _toggleRemote() async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AssistantDataPermissions next = config.dataPermissions.copyWith(
      remote: !config.dataPermissions.remote,
    );
    await _save(config.copyWith(dataPermissions: next));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final AiProviderConfig? config = _config;
    // 面板高度按屏幕留出上下边距，内容超出时只在面板内部滚动。
    final Size screen = MediaQuery.sizeOf(context);
    final double maxHeight = math.max(320, screen.height - 96);
    // 窄窗口下按可用宽度收缩，面板不越过屏幕边缘。
    final double width = math.min(480, math.max(280, screen.width - 64));
    return Dialog(
      backgroundColor: colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: BorderSide(color: context.surfaces.line),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SizedBox(
          key: const ValueKey<String>('assistant-permission-panel'),
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _header(theme, colors),
              Divider(height: 1, color: context.surfaces.line),
              Flexible(
                child: NotemarkScrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl,
                      AppSpacing.lg + AppSpacing.xs,
                      AppSpacing.xl + AppScrollbar.gap,
                      AppSpacing.xl,
                    ),
                    child: config == null
                        ? _missingConfigHint(theme, colors)
                        : _permissions(theme, colors, config),
                  ),
                ),
              ),
              if (config != null) ...<Widget>[
                Divider(height: 1, color: context.surfaces.line),
                _footer(theme, colors),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 面板头：一枚图标块 + 标题与一行统计，右侧关闭。
  Widget _header(ThemeData theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.xl,
      AppSpacing.lg,
      AppSpacing.md,
      AppSpacing.lg,
    ),
    child: Row(
      children: <Widget>[
        NotemarkIconTile(
          icon: const LucideIcon('shield-check'),
          tone: AppTone.blue,
          size: 32,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '应用权限',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                _config == null
                    ? '工作区与应用数据'
                    : '内置函数  ${availableDesktopTools(_config!).length} / ${desktopToolSpecs.length} 可用',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _metaStyle(theme, colors),
              ),
            ],
          ),
        ),
        IconButton(
          key: const ValueKey<String>('assistant-permission-close'),
          tooltip: '关闭',
          visualDensity: VisualDensity.compact,
          icon: const LucideIcon('x', size: 15),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ],
    ),
  );

  /// 工作区三档、应用数据权限八项与「远程」。
  Widget _permissions(
    ThemeData theme,
    ColorScheme colors,
    AiProviderConfig config,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      _sectionHeader(
        theme,
        colors,
        title: '工作区权限',
        description: '当前：${_modeTitle(config.mode)}',
      ),
      for (final _WorkspaceMode workspace in _workspaceModes)
        _WorkspaceModeRow(
          key: ValueKey<String>(
            'assistant-permission-mode-${workspace.mode.wireName}',
          ),
          title: workspace.title,
          hint: workspace.hint,
          icon: workspace.icon,
          selected: config.mode == workspace.mode,
          enabled: !_saving,
          onTap: () => unawaited(_selectMode(workspace)),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm + 2,
          AppSpacing.sm,
          AppSpacing.sm,
          0,
        ),
        child: Text(
          'Pi · ${PiWorkerGateway.builtinToolsFor(config).join('、')}',
          key: const ValueKey('assistant-permission-pi-tools'),
          style: _metaStyle(theme, colors).copyWith(
            fontWeight: FontWeight.w400,
            color: colors.onSurfaceVariant.withValues(alpha: 0.8),
          ),
        ),
      ),
      const SizedBox(height: AppSpacing.xl + AppSpacing.xxs),
      _sectionHeader(
        theme,
        colors,
        title: '应用数据权限',
        description: '可用函数 / 总数 · 读取与写入独立授权',
      ),
      _dataGrid(theme, colors, config),
      const SizedBox(height: AppSpacing.sm + 2),
      _memoryScopeHint(theme, colors),
      const SizedBox(height: AppSpacing.xl + AppSpacing.xxs),
      _sectionHeader(
        theme,
        colors,
        title: '远程权限',
        description: '允许 AI 打开已开启「允许 AI 访问」的 SSH 主机；读取输出与发送输入都归这一项。',
      ),
      _remoteRow(config),
      // 保存失败提示按行展开收起：面板内容整体下移，按钮不会被提示盖住。
      NotemarkAnimatedExpand(
        expanded: _error != null,
        duration: AppDuration.fast,
        child: Padding(
          padding: const EdgeInsets.only(top: AppSpacing.md),
          child: Text(
            _error ?? '',
            style: theme.textTheme.labelSmall?.copyWith(color: colors.error),
          ),
        ),
      ),
    ],
  );

  /// 小节标题：一行小字标题 + 一行脚注说明，不带装饰线。
  Widget _sectionHeader(
    ThemeData theme,
    ColorScheme colors, {
    required String title,
    required String description,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm + 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            fontSize: AppTextSize.footnote,
            fontWeight: FontWeight.w600,
            color: colors.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(description, style: _hintStyle(theme, colors)),
      ],
    ),
  );

  /// 应用数据权限：八个入口按两列排布，每格是一个可点的开关。
  Widget _dataGrid(
    ThemeData theme,
    ColorScheme colors,
    AiProviderConfig config,
  ) {
    final List<Widget> tiles = <Widget>[
      for (final AssistantDataDomain domain
          in AssistantDataDomain.values) ...<Widget>[
        _dataTile(theme, colors, config, AssistantDataAccess(domain)),
        _dataTile(
          theme,
          colors,
          config,
          AssistantDataAccess(domain, write: true),
        ),
      ],
    ];
    // 分组容器：浅色靠下沉表面，深色靠一层极淡提亮，两者都能看出这八格是一组。
    final bool dark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.xxs),
      decoration: BoxDecoration(
        color: dark
            ? colors.onSurface.withValues(alpha: 0.035)
            : context.surfaces.subtle,
        borderRadius: BorderRadius.circular(AppRadius.md + AppSpacing.xxs),
        border: Border.all(
          color: dark
              ? Colors.transparent
              : context.surfaces.line.withValues(alpha: 0.7),
        ),
      ),
      child: Column(
        children: <Widget>[
          for (int index = 0; index < tiles.length; index += 2)
            Row(
              children: <Widget>[
                Expanded(child: tiles[index]),
                const SizedBox(width: AppSpacing.xs),
                Expanded(child: tiles[index + 1]),
              ],
            ),
        ],
      ),
    );
  }

  /// 应用数据权限的一个格子：图标、条目名、可用计数与行尾勾选圈。
  Widget _dataTile(
    ThemeData theme,
    ColorScheme colors,
    AiProviderConfig config,
    AssistantDataAccess access,
  ) {
    final bool granted = config.dataPermissions.canAccess(access);
    final specs = desktopToolSpecs
        .where((spec) => spec.dataAccess == access)
        .toList();
    final active = specs
        .where((spec) => spec.unavailableReason(config) == null)
        .length;
    final details = specs
        .map(
          (spec) => '${spec.name} · ${spec.unavailableReason(config) ?? '可用'}',
        )
        .join('\n');
    return Tooltip(
      message: details,
      child: _DataPermissionTile(
        key: ValueKey<String>(
          'assistant-permission-data-${access.domain.wireName}-'
          '${access.write ? 'write' : 'read'}',
        ),
        label: access.label,
        icon: _domainIcon(access.domain),
        granted: granted,
        active: active,
        total: specs.length,
        enabled: !_saving,
        onTap: () => unawaited(_toggleData(access)),
      ),
    );
  }

  String _domainIcon(AssistantDataDomain domain) => switch (domain) {
    AssistantDataDomain.notes => 'book-open',
    AssistantDataDomain.knowledge => 'library',
    AssistantDataDomain.todos => 'list-checks',
    AssistantDataDomain.memory => 'brain',
  };

  /// 远程许可：与工作区档位同款行，右侧一个开关。
  Widget _remoteRow(AiProviderConfig config) => _RemotePermissionRow(
    granted: config.dataPermissions.remote,
    enabled: !_saving,
    onToggle: () => unawaited(_toggleRemote()),
  );

  /// 未配置 AI 模型时的说明：面板照常打开，但不提供可操作的项。
  Widget _missingConfigHint(ThemeData theme, ColorScheme colors) => Container(
    padding: const EdgeInsets.all(AppSpacing.md),
    decoration: BoxDecoration(
      color: context.surfaces.subtle,
      borderRadius: BorderRadius.circular(AppRadius.md),
      border: Border.all(color: context.surfaces.line),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: LucideIcon('info', size: 14, color: colors.onSurfaceVariant),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            '尚未配置 AI 模型。先在设置的 AI 供应商里选择供应商与模型，再调整工作区权限与应用数据权限。',
            style: _hintStyle(theme, colors),
          ),
        ),
      ],
    ),
  );

  /// 记忆库范围说明：只含记忆与记忆模块，不含项目认知。
  Widget _memoryScopeHint(ThemeData theme, ColorScheme colors) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 1),
        child: LucideIcon(
          'info',
          size: 12,
          color: colors.onSurfaceVariant.withValues(alpha: 0.75),
        ),
      ),
      const SizedBox(width: AppSpacing.xs + 2),
      Expanded(
        child: Text(
          '记忆库包含记忆与记忆模块；项目认知（AOCI）不在此范围。',
          style: _metaStyle(theme, colors).copyWith(
            fontWeight: FontWeight.w400,
            color: colors.onSurfaceVariant.withValues(alpha: 0.85),
          ),
        ),
      ),
    ],
  );

  /// 底部：左侧打开 AI 偏好，右侧说明保存与生效的时机。
  ///
  /// 说明文字占满剩余宽度，窄面板下换行而不是被挤成断词的两行。
  Widget _footer(ThemeData theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.md,
      AppSpacing.xs,
      AppSpacing.xl,
      AppSpacing.xs,
    ),
    child: Row(
      children: <Widget>[
        TextButton.icon(
          key: const ValueKey<String>('assistant-permission-preferences'),
          onPressed: () => Navigator.of(context).pop(true),
          icon: const LucideIcon('sliders-horizontal', size: 14),
          label: const Text('偏好设置'),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Text(
            _saving ? '正在刷新工具与提示词…' : '撤权即时生效，新增授权从下轮生效',
            textAlign: TextAlign.right,
            style: _metaStyle(theme, colors).copyWith(
              fontWeight: FontWeight.w400,
              color: colors.onSurfaceVariant.withValues(alpha: 0.8),
            ),
          ),
        ),
      ],
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 行
// ═══════════════════════════════════════════════════════════════════════════

/// 工作区权限的一档：左图标、标题与说明，右侧单选圈。
///
/// 选中用品牌色浅底 + 淡描边 + 实心勾选圈；悬停只用中性提亮，两者不会混淆。
class _WorkspaceModeRow extends StatefulWidget {
  const _WorkspaceModeRow({
    super.key,
    required this.title,
    required this.hint,
    required this.icon,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String title;
  final String hint;
  final String icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_WorkspaceModeRow> createState() => _WorkspaceModeRowState();
}

class _WorkspaceModeRowState extends State<_WorkspaceModeRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool selected = widget.selected;
    final bool hovered = _hovering && !selected;
    return Semantics(
      button: true,
      selected: selected,
      label: '${widget.title}。${widget.hint}',
      child: NotemarkHoverRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: InkWell(
              onTap: widget.enabled ? widget.onTap : null,
              borderRadius: BorderRadius.circular(AppRadius.md),
              hoverColor: Colors.transparent,
              splashColor: Colors.transparent,
              focusColor: notemarkHoverColor(
                colors.primary.withValues(alpha: 0.08),
              ),
              highlightColor: Colors.transparent,
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeStandard,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm + 2,
                  AppSpacing.sm,
                  AppSpacing.sm + 2,
                  AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: selected
                      ? colors.primary.withValues(alpha: 0.06)
                      : (hovered
                            ? AppSelectionStyle.hoverBackground(context)
                            : Colors.transparent),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: selected
                        ? colors.primary.withValues(alpha: 0.26)
                        : Colors.transparent,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: LucideIcon(
                        widget.icon,
                        size: 15,
                        color: selected
                            ? colors.primary
                            : colors.onSurfaceVariant.withValues(
                                alpha: hovered ? 0.95 : 0.8,
                              ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            widget.title,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              height: 1.35,
                              color: colors.onSurface,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            widget.hint,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: _hintStyle(theme, colors),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: _SelectionRing(selected: selected),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 单选圈：未选中是一枚发丝描边的空心圈，选中是实心品牌色圆点加白勾。
class _SelectionRing extends StatelessWidget {
  const _SelectionRing({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: 17,
      height: 17,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colors.primary : Colors.transparent,
        border: Border.all(
          color: selected
              ? colors.primary
              : colors.onSurfaceVariant.withValues(alpha: dark ? 0.3 : 0.26),
        ),
      ),
      child: selected
          ? Center(
              child: LucideIcon('check', size: 10, color: colors.onPrimary),
            )
          : null,
    );
  }
}

/// 应用数据权限的一个格子：图标、条目名、可用计数与行尾勾选圈。
class _DataPermissionTile extends StatefulWidget {
  const _DataPermissionTile({
    super.key,
    required this.label,
    required this.icon,
    required this.granted,
    required this.active,
    required this.total,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final String icon;
  final bool granted;
  final int active;
  final int total;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_DataPermissionTile> createState() => _DataPermissionTileState();
}

class _DataPermissionTileState extends State<_DataPermissionTile> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool granted = widget.granted;
    return Semantics(
      button: true,
      checked: granted,
      label:
          '${widget.label}，可用函数 ${widget.active}/${widget.total}，'
          '${granted ? '已授权' : '未授权'}',
      child: NotemarkHoverRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.enabled ? widget.onTap : null,
            borderRadius: BorderRadius.circular(AppRadius.md),
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            focusColor: notemarkHoverColor(
              colors.primary.withValues(alpha: 0.08),
            ),
            highlightColor: notemarkHoverColor(
              colors.onSurface.withValues(alpha: 0.05),
            ),
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm + 1,
                AppSpacing.sm - 1,
                AppSpacing.sm + 1,
                AppSpacing.sm - 1,
              ),
              decoration: BoxDecoration(
                color: _hovering
                    ? AppSelectionStyle.hoverBackground(context)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.sm + 1),
              ),
              child: Row(
                children: <Widget>[
                  LucideIcon(
                    widget.icon,
                    size: 13,
                    color: granted
                        ? colors.primary
                        : colors.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                  const SizedBox(width: AppSpacing.sm - 1),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: AppTextSize.footnote,
                        fontWeight: FontWeight.w400,
                        color: granted
                            ? colors.onSurface
                            : colors.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '${widget.active}/${widget.total}',
                    maxLines: 1,
                    style: _metaStyle(theme, colors).copyWith(
                      fontWeight: FontWeight.w400,
                      color: colors.onSurfaceVariant.withValues(
                        alpha: granted ? 0.9 : 0.6,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  _MiniCheck(on: granted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 小勾选圈：14 像素，授权时填品牌色并画白勾，未授权只留发丝圈。
///
/// 只是状态指示，点击热区由整格承担。
class _MiniCheck extends StatelessWidget {
  const _MiniCheck({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? colors.primary : Colors.transparent,
        border: Border.all(
          color: on
              ? colors.primary
              : colors.onSurfaceVariant.withValues(alpha: dark ? 0.28 : 0.24),
        ),
      ),
      child: on
          ? Center(child: LucideIcon('check', size: 9, color: colors.onPrimary))
          : null,
    );
  }
}

/// 远程许可：与工作区档位同款行，右侧一枚开关。
class _RemotePermissionRow extends StatefulWidget {
  const _RemotePermissionRow({
    required this.granted,
    required this.enabled,
    required this.onToggle,
  });

  final bool granted;
  final bool enabled;
  final VoidCallback onToggle;

  @override
  State<_RemotePermissionRow> createState() => _RemotePermissionRowState();
}

class _RemotePermissionRowState extends State<_RemotePermissionRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool granted = widget.granted;
    return Semantics(
      container: true,
      label: granted ? '远程权限已允许' : '远程权限已关闭',
      child: NotemarkHoverRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            onTap: widget.enabled ? widget.onToggle : null,
            borderRadius: BorderRadius.circular(AppRadius.md),
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            focusColor: notemarkHoverColor(
              colors.primary.withValues(alpha: 0.08),
            ),
            highlightColor: Colors.transparent,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm + 2,
                AppSpacing.sm,
                AppSpacing.xs + 2,
                AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: _hovering
                    ? AppSelectionStyle.hoverBackground(context)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.sm + 1),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: LucideIcon(
                      'network',
                      size: 15,
                      color: granted
                          ? colors.primary
                          : colors.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '远程',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: granted
                                ? FontWeight.w600
                                : FontWeight.w500,
                            height: 1.35,
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          granted
                              ? '已允许 AI 在授权主机上打开 SSH 后台终端'
                              : 'AI 无法打开任何 SSH 后台终端',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _hintStyle(theme, colors),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Transform.scale(
                    scale: 0.76,
                    alignment: Alignment.topCenter,
                    child: Switch(
                      key: const ValueKey<String>(
                        'assistant-permission-remote',
                      ),
                      value: granted,
                      onChanged: widget.enabled
                          ? (_) => widget.onToggle()
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 文本样式
// ═══════════════════════════════════════════════════════════════════════════

/// 行说明：12 号、偏松行高、次要文字色。
TextStyle _hintStyle(ThemeData theme, ColorScheme colors) =>
    (theme.textTheme.bodySmall ?? theme.textTheme.bodyMedium!).copyWith(
      fontSize: AppTextSize.footnote,
      height: 1.5,
      color: colors.onSurfaceVariant,
    );

/// 元信息：11 号小字，用于统计、路径与范围说明。
TextStyle _metaStyle(ThemeData theme, ColorScheme colors) =>
    (theme.textTheme.labelSmall ?? theme.textTheme.bodySmall!).copyWith(
      height: 1.45,
      color: colors.onSurfaceVariant,
    );
