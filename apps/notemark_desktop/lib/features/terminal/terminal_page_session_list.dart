import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/hover_action.dart';
import 'ssh_hosts.dart';
import 'terminal_reconnect.dart';
import 'terminal_session.dart';

/// 终端页左侧的会话列表。
///
/// 上半部分是当前进程里的会话，下半部分是已保存的 SSH 主机：
/// 主机不占会话，点一下才建连，因此重启应用后仍能一键重连。
class TerminalSessionList extends StatelessWidget {
  const TerminalSessionList({
    super.key,
    required this.sessions,
    required this.newTerminalAnchor,
    required this.onSelect,
    required this.onClose,
    required this.onNew,
    this.savedHosts = const <SshHost>[],
    this.onConnectHost,
    this.onEditHost,
    this.onDeleteHost,
    this.activeId,
  });

  final List<TerminalSession> sessions;
  final String? activeId;
  final GlobalKey newTerminalAnchor;
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onClose;
  final VoidCallback onNew;

  /// 已保存的 SSH 主机：点击直接用保存的连接新建会话。
  final List<SshHost> savedHosts;
  final ValueChanged<SshHost>? onConnectHost;

  /// 编辑一条已保存主机；为空时不显示编辑入口。
  final ValueChanged<SshHost>? onEditHost;

  /// 删除一条已保存主机；为空时不显示删除入口。
  final ValueChanged<SshHost>? onDeleteHost;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    // 隔离两类会话：用户自己开的在前，AGENT 后台开的单列在后。
    final List<TerminalSession> userSessions = <TerminalSession>[
      for (final TerminalSession s in sessions)
        if (s.userControlled) s,
    ];
    final List<TerminalSession> agentSessions = <TerminalSession>[
      for (final TerminalSession s in sessions)
        if (s.agentControlled) s,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: 42,
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              right: AppSpacing.xs,
            ),
            child: Row(
              children: <Widget>[
                Text(
                  '终端',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (sessions.isNotEmpty)
                  NotemarkPill(label: '${sessions.length}'),
                const Spacer(),
                IconButton(
                  key: newTerminalAnchor,
                  tooltip: '新建终端',
                  onPressed: onNew,
                  icon: const LucideIcon('plus', size: 16),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        ),
        Divider(
          height: 1,
          color: scheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
          ),
        ),
        Expanded(
          child: sessions.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(
                    savedHosts.isEmpty
                        ? '还没有会话。点击右上角的「+」，选择一种终端类型开始。'
                        : '还没有会话。展开下方「已保存的连接」开始，或点击右上角的「+」。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.7,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  children: <Widget>[
                    ..._sessionGroup(context, '我的终端', userSessions),
                    ..._sessionGroup(context, 'AI 后台终端', agentSessions),
                  ],
                ),
        ),
        if (savedHosts.isNotEmpty) ...<Widget>[
          Divider(
            height: 1,
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
            ),
          ),
          _SavedHostSection(
            hosts: savedHosts,
            onConnect: onConnectHost,
            onEdit: onEditHost,
            onDelete: onDeleteHost,
          ),
        ],
      ],
    );
  }

  /// 一个带标题与计数的会话分组（用户终端 / AI 后台终端隔离展示）。
  List<Widget> _sessionGroup(
    BuildContext context,
    String title,
    List<TerminalSession> group,
  ) {
    if (group.isEmpty) return const <Widget>[];
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.xs,
        ),
        child: Row(
          children: <Widget>[
            Text(
              title,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            NotemarkPill(label: '${group.length}'),
          ],
        ),
      ),
      for (final TerminalSession session in group)
        _TerminalSessionRow(
          session: session,
          selected: session.id == activeId,
          onTap: () => onSelect(session.id),
          onClose: () => onClose(session.id),
        ),
    ];
  }
}

/// 已保存的 SSH 主机：位于会话列表下方，默认折叠，展开后点击即用保存的连接建连。
///
/// 主机配置与口令都已落盘，这里不占会话，因此重启应用后依然可见。
/// 折叠只保留标题行与数量，展开后按内容定高、最多 240 像素。
class _SavedHostSection extends StatefulWidget {
  const _SavedHostSection({
    required this.hosts,
    required this.onConnect,
    required this.onEdit,
    required this.onDelete,
  });

  final List<SshHost> hosts;
  final ValueChanged<SshHost>? onConnect;
  final ValueChanged<SshHost>? onEdit;
  final ValueChanged<SshHost>? onDelete;

  @override
  State<_SavedHostSection> createState() => _SavedHostSectionState();
}

class _SavedHostSectionState extends State<_SavedHostSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<SshHost> hosts = widget.hosts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey<String>('terminal-saved-hosts-toggle'),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                AppSpacing.xs,
              ),
              child: Row(
                children: <Widget>[
                  NotemarkChevron(
                    expanded: _expanded,
                    size: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '已保存的连接',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  NotemarkPill(label: '${hosts.length}'),
                ],
              ),
            ),
          ),
        ),
        NotemarkAnimatedRevealSlot(
          visible: _expanded,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              shrinkWrap: true,
              itemCount: hosts.length,
              itemBuilder: (BuildContext context, int index) {
                final SshHost host = hosts[index];
                return _SavedHostRow(
                  host: host,
                  onConnect: widget.onConnect == null
                      ? null
                      : () => widget.onConnect!.call(host),
                  onEdit: widget.onEdit == null
                      ? null
                      : () => widget.onEdit!.call(host),
                  onDelete: widget.onDelete == null
                      ? null
                      : () => widget.onDelete!.call(host),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _SavedHostRow extends StatelessWidget {
  const _SavedHostRow({
    required this.host,
    required this.onConnect,
    this.onEdit,
    this.onDelete,
  });

  final SshHost host;
  final VoidCallback? onConnect;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final SshHost item = host;
    return NotemarkInteractive(
      enabled: onConnect != null,
      onTap: onConnect,
      builder: (BuildContext context, NotemarkInteractionState state) {
        // 悬停进度驱动浅底与右侧箭头：底色插值，行高固定不跳动。
        final double hover = state.hover.clamp(0.0, 1.0);
        return Container(
          margin: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 1,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs + 2,
          ),
          decoration: BoxDecoration(
            color: context.surfaces.subtle.withValues(
              alpha: context.surfaces.subtle.a * hover,
            ),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Row(
            children: <Widget>[
              const LucideIcon('network', size: 15),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            item.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (item.allowAiAccess)
                          const Padding(
                            padding: EdgeInsets.only(left: AppSpacing.xs),
                            child: LucideIcon('bot', size: 12),
                          ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '${item.target}:${item.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFamily: NotemarkTheme.monoFont,
                        fontFamilyFallback: NotemarkTheme.monoFallback,
                      ),
                    ),
                  ],
                ),
              ),
              // 右侧固定槽位：有操作入口时悬停淡入，否则显示连接箭头。
              if (onEdit != null || onDelete != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (onEdit != null)
                      HoverAction(
                        visible: hover > 0.35,
                        tooltip: '编辑连接',
                        icon: 'pencil',
                        onPressed: onEdit!,
                      ),
                    if (onDelete != null)
                      HoverAction(
                        visible: hover > 0.35,
                        tooltip: '删除连接',
                        icon: 'trash-2',
                        onPressed: onDelete!,
                      ),
                  ],
                )
              else
                SizedBox(
                  width: 18,
                  child: AnimatedOpacity(
                    opacity: hover,
                    duration: AppMotion.of(context, AppDuration.fast),
                    curve: AppDuration.easeStandard,
                    child: Transform.translate(
                      offset: Offset(3 * (1 - hover), 0),
                      child: IconTheme(
                        data: IconThemeData(
                          size: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                        child: const LucideIcon('chevron-right'),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TerminalSessionRow extends StatelessWidget {
  const _TerminalSessionRow({
    required this.session,
    required this.selected,
    required this.onTap,
    required this.onClose,
  });

  final TerminalSession session;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onClose;

  Color _statusColor(ThemeData theme) {
    final TerminalReconnectPhase phase = session.reconnectState.phase;
    if (phase == TerminalReconnectPhase.failed) {
      return theme.colorScheme.error;
    }
    if (phase == TerminalReconnectPhase.waiting ||
        phase == TerminalReconnectPhase.connecting) {
      return theme.colorScheme.tertiary;
    }
    return switch (session.status) {
      TerminalSessionStatus.running => AppPalette.darkSuccess,
      TerminalSessionStatus.failed => theme.colorScheme.error,
      TerminalSessionStatus.starting => theme.colorScheme.tertiary,
      TerminalSessionStatus.exited => theme.colorScheme.outline,
    };
  }

  /// 副标题：重连中优先显示重连进度，其余仍是会话身份信息。
  String get _subtitle {
    final TerminalReconnectState reconnect = session.reconnectState;
    switch (reconnect.phase) {
      case TerminalReconnectPhase.waiting:
        return '${reconnect.phase.label} · 第 ${reconnect.attempt} 次';
      case TerminalReconnectPhase.connecting:
        return reconnect.phase.label;
      case TerminalReconnectPhase.failed:
        return reconnect.phase.label;
      case TerminalReconnectPhase.idle:
        return session.status == TerminalSessionStatus.exited
            ? '已退出${session.exitCode == null ? '' : ' · ${session.exitCode}'}'
            : session.subtitle;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkInteractive(
      onTap: onTap,
      builder: (BuildContext context, NotemarkInteractionState state) {
        // 悬停与按住进度插值底色；选中态由宿主给定，不参与插值抖动。
        final double highlight = (state.hover * 0.65 + state.press * 0.35)
            .clamp(0.0, 1.0);
        final bool showClose =
            (session.userControlled || session.hasEnded) &&
            (selected || state.hover > 0.35);
        return Container(
          margin: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 1,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs + 2,
          ),
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: selected,
            hovered: highlight > 0,
          ),
          child: Row(
            children: <Widget>[
              // 选中墨条：终端列表靠左对齐图标，竖条给出与悬停不同的信号。
              // 槽位常驻，切换选中不改变图标与标题的起始位置。
              SizedBox(
                width: 3,
                height: 18,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: selected
                        ? AppSelectionStyle.indicator(context)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm - 1),
              LucideIcon(
                session.kind.icon,
                size: 15,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      session.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: selected ? scheme.primary : scheme.onSurface,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    if (session.isAgentOwned) ...<Widget>[
                      const SizedBox(height: 1),
                      Tooltip(
                        message: session.userControlled
                            ? '原 AI 对话仍可查看屏幕'
                            : '由 AI 控制的后台终端',
                        child: NotemarkPill(
                          label: session.userControlled ? 'AI 可查看' : '后台',
                          toned: true,
                        ),
                      ),
                    ],
                    const SizedBox(height: 1),
                    Text(
                      _subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              // 固定 22 宽槽位：状态点在右、关闭按钮叠在同一位置淡入淡出，
              // 悬停切换不改变行宽与行高。
              SizedBox(
                width: 22,
                height: 22,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    IgnorePointer(
                      ignoring: showClose,
                      child: AnimatedOpacity(
                        opacity: showClose ? 0 : 1,
                        duration: AppMotion.of(context, AppDuration.fast),
                        curve: AppDuration.easeExit,
                        child: _SessionStatusDot(
                          color: _statusColor(theme),
                          running:
                              session.status == TerminalSessionStatus.running,
                        ),
                      ),
                    ),
                    IgnorePointer(
                      ignoring: !showClose,
                      child: AnimatedOpacity(
                        opacity: showClose ? 1 : 0,
                        duration: AppMotion.of(context, AppDuration.fast),
                        curve: AppDuration.easeEnter,
                        child: Tooltip(
                          message: '关闭会话',
                          child: InkWell(
                            onTap: showClose ? onClose : null,
                            borderRadius: BorderRadius.circular(AppRadius.xs),
                            child: Padding(
                              padding: const EdgeInsets.all(AppSpacing.xs),
                              child: LucideIcon(
                                'x',
                                size: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 会话状态点：颜色变化按插值过渡，运行中做轻微呼吸；减少动效时静止。
class _SessionStatusDot extends StatefulWidget {
  const _SessionStatusDot({required this.color, required this.running});

  final Color color;
  final bool running;

  @override
  State<_SessionStatusDot> createState() => _SessionStatusDotState();
}

class _SessionStatusDotState extends State<_SessionStatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    // 呼吸周期由动效令牌组合而来，不另写毫秒数。
    duration: AppDuration.slow * 3,
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: .45,
    end: 1,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.running || AppMotion.reduced(context)) {
      _controller
        ..stop()
        ..value = 1;
      return;
    }
    if (!_controller.isAnimating) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _SessionStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.running || AppMotion.reduced(context)) {
      _controller
        ..stop()
        ..value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 颜色变化用 AnimatedContainer 插值；尺寸固定，不引起行内跳动。
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: 6,
      height: 6,
      decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      child: widget.running
          ? AnimatedBuilder(
              animation: _opacity,
              builder: (BuildContext context, Widget? child) => Opacity(
                opacity: AppMotion.reduced(context) ? 1 : _opacity.value,
                child: child,
              ),
              child: const SizedBox.expand(),
            )
          : null,
    );
  }
}
