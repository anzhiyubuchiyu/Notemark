import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../terminal/terminal_session.dart';

import 'assistant_service.dart';

/// 后台任务层级状态项。
///
/// [depth] 用于父子层级缩进；[onOpenDetail] 为空时整行不可点，不显示蓝色标识。
class AssistantTaskNode {
  const AssistantTaskNode({
    required this.id,
    required this.label,
    required this.status,
    required this.detail,
    this.depth = 0,
    this.elapsedMs = 0,
    this.onOpenDetail,
  });

  final String id;
  final String label;
  final AssistantTaskStatus status;
  final String detail;
  final int depth;
  final int elapsedMs;
  final VoidCallback? onOpenDetail;
}

enum AssistantTaskStatus { running, completed, failed, cancelled }

/// 层级化后台任务列表：状态点 + 名称 + 当前工具/阶段 + 耗时，运行中带脉冲动效。
///
/// 数据取自 [AssistantSubAgentRegistry] 的子代理与团队运行状态；
/// 命令类工具启动的常驻进程由 [AssistantCommandRow] 单独成行。
class AssistantTaskTree extends StatefulWidget {
  const AssistantTaskTree({
    super.key,
    required this.service,
    required this.conversationId,
    required this.onOpenSubAgent,
    required this.onOpenTeam,
    this.onOpenAgentDetail,
    this.onOpenMemberDetail,
    this.teamMembers = const <AssistantTeamMember>[],
    this.teamName = '团队协作',
  });

  final AssistantService service;
  final String conversationId;
  final VoidCallback onOpenSubAgent;
  final VoidCallback onOpenTeam;

  /// 点击普通子代理打开其自身运行详情（携带该运行的 id）；为空时回退到
  /// [onOpenSubAgent]（打开全部运行列表）。
  final void Function(String runId)? onOpenAgentDetail;

  /// 点击非 lead 团队成员查看其自身运行详情；为空时回退到团队面板。
  final void Function(AssistantTeamMember member)? onOpenMemberDetail;
  final List<AssistantTeamMember> teamMembers;
  final String teamName;

  @override
  State<AssistantTaskTree> createState() => _AssistantTaskTreeState();
}

class _AssistantTaskTreeState extends State<AssistantTaskTree> {
  StreamSubscription<String>? _sub;
  bool _frameScheduled = false;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _sub?.cancel();
    _sub = widget.service.subAgentRegistry.summaryChanges.listen((id) {
      final owner = widget.service.subAgentRegistry.conversationOf(id);
      if (owner != null && owner != widget.conversationId) return;
      // 事件很密集：合并到下一帧再重建，避免每次推送都 setState。
      if (_frameScheduled || !mounted) return;
      _frameScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _frameScheduled = false;
        if (mounted) setState(() {});
      });
    });
  }

  @override
  void didUpdateWidget(covariant AssistantTaskTree oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) _listen();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  List<AssistantTaskNode> _collectNodes() {
    final AssistantSubAgentRegistry registry = widget.service.subAgentRegistry;
    final List<String> ids = registry.idsFor(
      conversationId: widget.conversationId,
    );
    final List<AssistantTaskNode> nodes = <AssistantTaskNode>[];
    final Set<String> registryIds = <String>{...ids};
    if (widget.teamMembers.isNotEmpty) {
      nodes.add(
        AssistantTaskNode(
          id: '__team_root',
          label: widget.teamName,
          status:
              widget.teamMembers.any(
                (AssistantTeamMember member) =>
                    member.status == AssistantTeamMemberStatus.busy,
              )
              ? AssistantTaskStatus.running
              : widget.teamMembers.any(
                  (AssistantTeamMember member) =>
                      member.status == AssistantTeamMemberStatus.failed,
                )
              ? AssistantTaskStatus.failed
              : AssistantTaskStatus.completed,
          detail: '${widget.teamMembers.length} 位成员',
          depth: 0,
          onOpenDetail: widget.onOpenTeam,
        ),
      );
    }
    for (final String id in ids) {
      final Map<String, dynamic> activity = registry.status(id);
      if (activity['exists'] == false) continue;
      final bool isTeam = registry.kindOf(id) == AssistantSubAgentKind.team;
      final AssistantTeamMember? member = isTeam ? _memberOf(id) : null;
      // 成员由注册表统一承载；leader 是主 agent，不列入后台任务。
      if (isTeam && member != null && member.role == AssistantTeamRole.lead) {
        continue;
      }
      final AssistantSubAgentResult? result = registry.result(id);
      final bool running = activity['finished'] != true;
      final AssistantTaskStatus status = result != null
          ? result.cancelled
                ? AssistantTaskStatus.cancelled
                : result.error != null
                ? AssistantTaskStatus.failed
                : AssistantTaskStatus.completed
          : activity['cancelled'] == true
          ? AssistantTaskStatus.cancelled
          : running
          ? AssistantTaskStatus.running
          : AssistantTaskStatus.completed;
      final int toolCalls = activity['toolCalls'] as int? ?? 0;
      final String event = '${activity['lastEvent'] ?? ''}';
      final String? currentTool = registry.currentTool(id)?.toolName;
      final int elapsedMs = activity['elapsedMs'] as int? ?? 0;
      String teamLabel = member?.name ?? '';
      if (teamLabel.trim().isEmpty) teamLabel = '${activity['name'] ?? ''}';
      if (teamLabel.trim().isEmpty) teamLabel = widget.teamName;
      final String preview = result?.text.trimLeft() ?? '';
      final String rawLabel = isTeam
          ? teamLabel.trim()
          : (preview.isNotEmpty
                ? preview
                      .substring(0, preview.length.clamp(0, 25))
                      .split('\n')
                      .first
                      .trimRight()
                : '子代理 $id');
      nodes.add(
        AssistantTaskNode(
          id: id,
          label: rawLabel.length > 24
              ? '${rawLabel.substring(0, 24)}…'
              : rawLabel,
          status: status,
          detail: '${currentTool ?? shortToolLabel(event)} · $toolCalls 次工具',
          depth: 1,
          elapsedMs: elapsedMs,
          onOpenDetail: isTeam
              ? (member != null && widget.onOpenMemberDetail != null
                    ? () => widget.onOpenMemberDetail!(member)
                    : widget.onOpenTeam)
              : (widget.onOpenAgentDetail != null
                    ? () => widget.onOpenAgentDetail!(id)
                    : widget.onOpenSubAgent),
        ),
      );
    }
    // 尚未进入注册表的成员（例如空跑成员）按快照补齐，与注册表行不重复。
    for (final AssistantTeamMember member in widget.teamMembers) {
      if (member.role == AssistantTeamRole.lead) continue;
      if (registryIds.contains(member.id)) continue;
      final bool canOpenDetail = widget.onOpenMemberDetail != null;
      nodes.add(
        AssistantTaskNode(
          id: 'team-member-${member.id}',
          label: member.name,
          status: switch (member.status) {
            AssistantTeamMemberStatus.busy => AssistantTaskStatus.running,
            AssistantTeamMemberStatus.failed => AssistantTaskStatus.failed,
            AssistantTeamMemberStatus.idle => AssistantTaskStatus.completed,
          },
          detail: member.error?.isNotEmpty == true
              ? member.error!
              : '继承主 agent 权限 · ${member.id}',
          depth: 1,
          onOpenDetail: canOpenDetail
              ? () => widget.onOpenMemberDetail!(member)
              : widget.onOpenTeam,
        ),
      );
    }
    return nodes;
  }

  AssistantTeamMember? _memberOf(String id) {
    for (final AssistantTeamMember member in widget.teamMembers) {
      if (member.id == id) return member;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<AssistantTaskNode> nodes = _collectNodes();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 任务行增删时高度平滑过渡，不再瞬间出现/消失。
        AnimatedSize(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (nodes.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.xs,
                    AppSpacing.md,
                    AppSpacing.xs,
                  ),
                  child: Text(
                    '暂无子代理任务',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final AssistantTaskNode node in nodes)
                  AssistantTaskRow(node: node),
            ],
          ),
        ),
        // 团队入口只保留一处：尚未加入团队时给出明确可点的入口，
        // 建队后由上方团队节点承载，避免同一目标出现两行。
        if (widget.teamMembers.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.xs,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: _EntryHint(
              label: '团队协作',
              tooltip: '打开团队协作面板',
              onTap: widget.onOpenTeam,
            ),
          ),
      ],
    );
  }
}

/// 后台命令行：正在执行的命令与命令启动后仍在运行的进程，右侧提供停止入口。
///
/// 普通命令跑完什么都不留，不在这里出现；能进入这一行的都是常驻服务：
/// 命令已经返回，但它派生的进程还在跑。
class AssistantCommandRow extends StatelessWidget {
  const AssistantCommandRow({
    super.key,
    required this.command,
    required this.onStop,
  });

  final AssistantBackgroundCommand command;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool running = command.status.isRunning;
    final Color statusColor = running
        ? theme.colorScheme.primary
        : scheme.onSurfaceVariant;
    final String statusLabel = switch (command.status) {
      AssistantCommandStatus.running => '命令仍在执行',
      AssistantCommandStatus.failed => '命令失败',
      AssistantCommandStatus.killed => '已停止',
      AssistantCommandStatus.done =>
        command.hasLeftovers
            ? '命令已返回 · ${command.leftoverCount} 个进程仍在跑'
            : '已结束',
    };
    return Semantics(
      label: '后台常驻命令 ${command.summary}，$statusLabel，可停止',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
        child: Row(
          children: <Widget>[
            _StatusDot(
              status: running || command.hasLeftovers
                  ? AssistantTaskStatus.running
                  : AssistantTaskStatus.completed,
              color: statusColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    command.summary.isEmpty
                        ? command.toolName
                        : command.summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFamily: 'Consolas',
                    ),
                  ),
                  Text(
                    '$statusLabel · ${formatElapsed(command.elapsedMs)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: statusColor,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            AssistantPanelIconButton(
              icon: 'square',
              tooltip: '停止并结束它的进程',
              onPressed: onStop,
              danger: true,
              dimension: 24,
              size: 12,
            ),
          ],
        ),
      ),
    );
  }
}

/// 后台终端行：与后台常驻命令同区展示，行尾关闭按钮结束终端进程。
///
/// 只列出 AGENT 打开、仍运行或启动失败的会话；自然退出的会话不再占行，
/// 其结束事件由助手服务转成通知投递给发起它的会话。
/// 状态行固定带「终端 · 类型 · 状态」，与后台任务行的「任务 · 状态 · 耗时」区分。
class AssistantTerminalRow extends StatelessWidget {
  const AssistantTerminalRow({
    super.key,
    required this.session,
    required this.onStop,
    this.onOpen,
  });

  final TerminalSession session;
  final VoidCallback onStop;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool running = session.status == TerminalSessionStatus.running;
    final bool failed = session.status == TerminalSessionStatus.failed;
    final Color statusColor = running
        ? theme.colorScheme.primary
        : failed
        ? scheme.error
        : scheme.tertiary;
    final String statusLabel = session.statusLabel;
    final String detail =
        '终端 · ${session.kindLabel} · $statusLabel'
        '${running ? ' · ${formatElapsed(session.elapsedMs)}' : ''}'
        '${session.userControlled ? ' · 用户控制 · AI 可查看' : ''}';
    final Widget row = Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
      child: Row(
        children: <Widget>[
          _StatusDot(
            status: running
                ? AssistantTaskStatus.running
                : AssistantTaskStatus.completed,
            color: statusColor,
          ),
          const SizedBox(width: 8),
          IconTheme(
            data: IconThemeData(size: 13, color: scheme.onSurfaceVariant),
            child: LucideIcon(session.kind.icon),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  onOpen == null ? detail : '$detail · 点击查看',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusColor,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          AssistantPanelIconButton(
            icon: session.userControlled ? 'unlink' : 'square',
            tooltip: session.userControlled ? '断开 AI 关联' : '关闭后台终端',
            onPressed: session.userControlled ? session.releaseToUser : onStop,
            danger: session.agentControlled,
            dimension: 24,
            size: 12,
          ),
        ],
      ),
    );
    return Semantics(
      label:
          '后台终端 ${session.title}，$statusLabel，${session.userControlled ? '断开 AI 关联' : '可关闭'}',
      child: onOpen == null
          ? row
          : InkWell(
              onTap: onOpen,
              borderRadius: BorderRadius.circular(6),
              child: row,
            ),
    );
  }
}

/// 空态下的轻量文字入口：强调色 + 右向箭头，明确“点这里可以进去”。
class _EntryHint extends StatelessWidget {
  const _EntryHint({
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: AppSpacing.xxs),
              IconTheme(
                data: IconThemeData(size: 12, color: scheme.primary),
                child: const LucideIcon('chevron-right'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单行层级任务状态：整行热区可点，蓝色 chevron 标识可进入详情。
class AssistantTaskRow extends StatelessWidget {
  const AssistantTaskRow({super.key, required this.node});

  final AssistantTaskNode node;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color statusColor = switch (node.status) {
      AssistantTaskStatus.running => theme.colorScheme.primary,
      AssistantTaskStatus.completed => Colors.green.shade600,
      AssistantTaskStatus.failed => scheme.error,
      AssistantTaskStatus.cancelled => scheme.onSurfaceVariant,
    };
    final String statusLabel = switch (node.status) {
      AssistantTaskStatus.running => '运行中',
      AssistantTaskStatus.completed => '已完成',
      AssistantTaskStatus.failed => '失败',
      AssistantTaskStatus.cancelled => '已取消',
    };
    final double indent = 10.0 + node.depth * 14.0;
    final Widget content = Padding(
      padding: EdgeInsets.fromLTRB(indent, 6, 8, 6),
      child: Row(
        children: <Widget>[
          _StatusDot(status: node.status, color: statusColor),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  node.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: node.onOpenDetail != null
                        ? scheme.primary
                        : scheme.onSurface,
                  ),
                ),
                Text(
                  node.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            statusLabel +
                (node.status == AssistantTaskStatus.running
                    ? ' · ${formatElapsed(node.elapsedMs)}'
                    : ''),
            style: theme.textTheme.labelSmall?.copyWith(
              color: statusColor,
              fontSize: 10,
            ),
          ),
          if (node.onOpenDetail != null) ...<Widget>[
            const SizedBox(width: 4),
            IconTheme(
              data: IconThemeData(size: 12, color: scheme.primary),
              child: const LucideIcon('chevron-right'),
            ),
          ],
        ],
      ),
    );
    if (node.onOpenDetail == null) {
      return Semantics(
        label: '${node.label} $statusLabel，点击查看',
        child: content,
      );
    }
    // 可进入详情的行：悬停与按住进度插值一行浅底，行高不变。
    return Semantics(
      label: '${node.label} $statusLabel，点击查看',
      child: NotemarkInteractive(
        onTap: node.onOpenDetail,
        builder: (BuildContext context, NotemarkInteractionState state) {
          final double highlight = (state.hover * 0.75 + state.press * 0.25)
              .clamp(0.0, 1.0);
          return DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.06 * highlight),
              borderRadius: BorderRadius.circular(6),
            ),
            child: content,
          );
        },
      ),
    );
  }
}

class _StatusDot extends StatefulWidget {
  const _StatusDot({required this.status, required this.color});

  final AssistantTaskStatus status;
  final Color color;

  @override
  State<_StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<_StatusDot>
    with SingleTickerProviderStateMixin {
  // 在 initState 里提前创建：若用 late final 惰性初始化，未运行过的圆点在
  // dispose 首次访问时才会创建 Ticker，届时元素已失活，查找祖先会抛断言。
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppDuration.slow * 4,
    );
    if (widget.status == AssistantTaskStatus.running) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 减少动态效果时只保留静止的实心圆点，不持续重绘。
    if (AppMotion.reduced(context)) {
      if (_controller.isAnimating) _controller.stop();
    } else if (widget.status == AssistantTaskStatus.running &&
        !_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.status == AssistantTaskStatus.running) {
      if (!AppMotion.reduced(context) && !_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (_controller.isAnimating) {
      // 非运行态停止动画，避免无意义的重绘与常驻 ticker。
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool running = widget.status == AssistantTaskStatus.running;
    final Duration duration = AppMotion.of(context, AppDuration.fast);
    // 固定 10×10 槽位：运行态的光环与结束后的实心点切换不改变行高。
    return SizedBox(
      width: 10,
      height: 10,
      child: Center(
        child: AnimatedContainer(
          duration: duration,
          curve: AppDuration.easeStandard,
          width: running ? 10 : 8,
          height: running ? 10 : 8,
          decoration: BoxDecoration(
            // 状态色变化按插值过渡：运行中的蓝、完成后的绿不瞬切。
            color: running
                ? widget.color.withValues(alpha: 0.25)
                : widget.color,
            shape: BoxShape.circle,
          ),
          child: running
              ? AnimatedBuilder(
                  animation: _controller,
                  builder: (BuildContext context, Widget? child) {
                    final double scale =
                        0.75 + 0.25 * mathSin(_controller.value * 6.283);
                    return Center(
                      child: Transform.scale(
                        scale: AppMotion.reduced(context) ? 1 : scale,
                        child: child,
                      ),
                    );
                  },
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: widget.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

// 避免引入 dart:math 只为 sin；此处手写周期近似足够用于脉冲视觉。
String formatElapsed(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  return '${(ms / 60000).toStringAsFixed(1)}min';
}

String shortToolLabel(String event) => switch (event) {
  'tool' => '调用工具',
  'reasoning' => '思考中',
  'response' => '生成回复',
  'request' => '请求模型',
  'started' => '准备中',
  'completed' => '已完成',
  'error' => '发生错误',
  'cancelled' => '已取消',
  '' => '准备中',
  final other => other,
};

double mathSin(double value) {
  double x = value % 6.283185307179586;
  if (x > 3.141592653589793) x -= 6.283185307179586;
  return x - (x * x * x) / 6 + (x * x * x * x * x) / 120;
}

/// 侧栏统一的小型图标按钮：平时幽灵态，悬停才显示底色；danger 项悬停转红。
///
/// 取代散落的 IconButton：尺寸/圆角/悬停反馈一致，视觉更轻，不抢内容。
class AssistantPanelIconButton extends StatefulWidget {
  const AssistantPanelIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.danger = false,
    this.dimension = 26,
    this.size = 15,
  });

  final String icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool danger;
  final double dimension;
  final double size;

  @override
  State<AssistantPanelIconButton> createState() =>
      _AssistantPanelIconButtonState();
}

class _AssistantPanelIconButtonState extends State<AssistantPanelIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool enabled = widget.onPressed != null;
    final Color color = !enabled
        ? scheme.onSurface.withValues(alpha: 0.3)
        : (widget.danger && _hover ? scheme.error : scheme.onSurfaceVariant);
    final Color background = _hover && enabled
        ? (widget.danger
              ? scheme.error.withValues(alpha: 0.10)
              : scheme.onSurface.withValues(alpha: 0.06))
        : Colors.transparent;
    return Tooltip(
      message: widget.tooltip,
      // 拖拽感知的悬停区：拖动滚动条划过侧栏图标按钮时不亮。
      child: NotemarkHoverRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) {
          if (enabled && !_hover) setState(() => _hover = true);
        },
        onExit: (_) {
          if (_hover) setState(() => _hover = false);
        },
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          width: widget.dimension,
          height: widget.dimension,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              onTap: widget.onPressed,
              child: Center(
                child: LucideIcon(widget.icon, size: widget.size, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
