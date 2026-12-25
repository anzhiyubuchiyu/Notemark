import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../shell/desktop_navigation_controller.dart';
import '../../shared/sidebar_chrome.dart';
import '../terminal/terminal_providers.dart';
import '../terminal/terminal_session.dart';
import 'assistant_service.dart';
import 'assistant_task_tree.dart';
import 'assistant_ui_tools.dart';

/// 助手右侧活动栏：环境、上下文、变更与后台任务。
/// 缓存命中率文案：没有本次请求或供应商未上报缓存时为「—」。
String formatCacheHitRate({required int used, required int cached}) {
  if (used <= 0 || cached <= 0) return '缓存命中 —';
  final double rate = (cached / used).clamp(0.0, 1.0);
  return '缓存命中 ${(rate * 100).round()}%';
}

/// 从消息列表推导“当前上下文占用”与“缓存命中量”。
///
/// 取最近一条有输入用量的助手消息；各供应商适配器把 [AssistantMessage.promptTokens]
/// 定义为“不含缓存”的输入，因此上下文总量 = promptTokens + cachedTokens +
/// cacheWriteTokens，缓存命中量取该消息的 cacheRead。整段命中缓存时 input 可能为 0，
/// 仍算有效占用。
({int used, int cached}) assistantContextUsage(
  List<AssistantMessage> messages,
) {
  for (final AssistantMessage message in messages.reversed) {
    if (message.role != AssistantRole.assistant) continue;
    final int total =
        message.promptTokens + message.cachedTokens + message.cacheWriteTokens;
    if (total <= 0) continue;
    return (used: total, cached: message.cachedTokens);
  }
  return (used: 0, cached: 0);
}

class AssistantActivitySidebar extends ConsumerStatefulWidget {
  const AssistantActivitySidebar({
    super.key,
    required this.config,
    required this.spaceId,
    required this.conversationId,
    required this.spaceName,
    required this.service,
    required this.promptTokens,
    required this.completionTokens,
    required this.contextTokens,
    required this.cachedTokens,
    required this.onOpenGoals,
    required this.onOpenWire,
    required this.onOpenSubAgent,
    required this.onOpenTeam,
    this.onOpenAgentDetail,
    this.onOpenMemberDetail,
    required this.onOpenMemory,
    required this.onClose,
  });

  final AiProviderConfig config;
  final String spaceId;
  final String conversationId;
  final String? spaceName;
  final AssistantService service;
  final int promptTokens;
  final int completionTokens;

  /// 最近一次模型请求的输入 token，即当前真实上下文占用量。
  ///
  /// 不能用 [promptTokens]（全程累加）除预算：Pi 每次请求都重发完整历史，
  /// 累加值会随轮次线性膨胀，与"此刻上下文有多满"无关。
  final int contextTokens;

  /// 与该次请求相同的缓存命中量；供应商未上报缓存时为 0。
  final int cachedTokens;
  final VoidCallback onOpenGoals;
  final VoidCallback onOpenWire;
  final VoidCallback onOpenSubAgent;
  final VoidCallback onOpenTeam;

  /// 点击普通子代理打开其对应运行详情；为空时回退到 [onOpenSubAgent]。
  final void Function(String runId)? onOpenAgentDetail;

  /// 点击团队成员查看其自身运行详情；lead 仍进入团队面板。
  final void Function(AssistantTeamMember member)? onOpenMemberDetail;
  final VoidCallback onOpenMemory;
  final VoidCallback onClose;

  @override
  ConsumerState<AssistantActivitySidebar> createState() =>
      _AssistantActivitySidebarState();
}

class _AssistantActivitySidebarState
    extends ConsumerState<AssistantActivitySidebar> {
  AssistantTeamSnapshot _team = const AssistantTeamSnapshot();
  List<AssistantBackgroundCommand> _commands =
      const <AssistantBackgroundCommand>[];
  bool _loading = true;
  StreamSubscription<String>? _sub;
  StreamSubscription<AssistantTeamChange>? _teamSub;
  StreamSubscription<AssistantBackgroundCommandChange>? _commandSub;

  /// 每秒刷新一次，让后台命令/终端的耗时实时走动（否则只有状态变化才重建）。
  Timer? _clock;

  /// 变更驱动的重读去抖：运行/团队事件很密集（流式事件每帧都可能推送），
  /// 逐个事件重读快照会持续压住主线程。改为停顿后合并成一次重读。
  Timer? _reloadTimer;
  Timer? _commandReloadTimer;

  /// 重读代次：只采用最新一次的结果，避免早发起晚返回的旧快照覆盖新数据。
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load();
    _listenToRuns();
    _teamSub = widget.service.teamChanges.listen((change) {
      if (change.spaceId != widget.spaceId ||
          change.conversationId != widget.conversationId) {
        return;
      }
      _scheduleReload();
    });
    // 后台命令单独成流：命令开始/结束/停止时只刷新命令区，不重读目标与团队。
    // 带会话维度：同空间其它会话的命令变化不打断本会话的侧栏。
    _commandSub = widget.service.backgroundCommandChanges.listen((
      AssistantBackgroundCommandChange change,
    ) {
      if (!mounted || change.spaceId != widget.spaceId) return;
      if (change.conversationId != widget.conversationId) return;
      _scheduleCommandReload();
    });
    unawaited(_loadCommands());
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  /// 把一串运行/团队变更合并为停顿后的一次快照重读，降低密集事件下的主线程压力。
  void _scheduleReload() {
    if (!mounted) return;
    _reloadTimer?.cancel();
    _reloadTimer = Timer(const Duration(milliseconds: 120), () {
      if (mounted) unawaited(_load(silent: true));
    });
  }

  /// 后台命令变更同样合并去抖；[backgroundCommands] 会向 worker 拉一次最新状态。
  void _scheduleCommandReload() {
    if (!mounted) return;
    _commandReloadTimer?.cancel();
    _commandReloadTimer = Timer(const Duration(milliseconds: 120), () {
      if (mounted) unawaited(_loadCommands());
    });
  }

  void _listenToRuns() {
    _sub?.cancel();
    final registry = widget.service.subAgentRegistryFor(widget.spaceId);
    _sub = registry.summaryChanges.listen((id) {
      final owner = registry.conversationOf(id);
      if (owner != null && owner != widget.conversationId) return;
      _scheduleReload();
    });
  }

  @override
  void didUpdateWidget(covariant AssistantActivitySidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final spaceChanged =
        oldWidget.spaceId != widget.spaceId ||
        oldWidget.service != widget.service;
    if (spaceChanged) _listenToRuns();
    if (spaceChanged || oldWidget.conversationId != widget.conversationId) {
      _team = const AssistantTeamSnapshot();
      _commands = const [];
      _reloadTimer?.cancel();
      _commandReloadTimer?.cancel();
      _load();
      unawaited(_loadCommands());
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    _reloadTimer?.cancel();
    _commandReloadTimer?.cancel();
    _sub?.cancel();
    _teamSub?.cancel();
    _commandSub?.cancel();
    super.dispose();
  }

  /// 读取本会话的后台命令：仍在执行或仍有残留进程的命令都列出来。
  ///
  /// 命令归发起它的会话所有：只读本会话的，其它会话留下的常驻服务不会出现在
  /// 这里，也不能从这里停。
  Future<void> _loadCommands() async {
    List<AssistantBackgroundCommand> commands;
    try {
      commands = await widget.service.backgroundCommands(
        widget.spaceId,
        widget.conversationId,
      );
    } on Object {
      commands = const <AssistantBackgroundCommand>[];
    }
    if (!mounted) return;
    setState(() => _commands = commands);
  }

  /// 停止一条后台命令；失败时以提示条说明原因。
  Future<void> _stopCommand(AssistantBackgroundCommand command) async {
    try {
      await widget.service.stopBackgroundCommand(
        widget.spaceId,
        widget.conversationId,
        commandId: command.id,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已停止：${command.summary}')));
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('停止失败：$error')));
    }
    await _loadCommands();
  }

  /// 打开 AI 发起的后台终端：选中会话并切到终端页，左侧栏跟随到终端入口。
  void _openTerminal(TerminalSession session) {
    ref.read(terminalSessionsProvider.notifier).select(session.id);
    ref
        .read(desktopNavigationSectionProvider.notifier)
        .select(AppRoutes.terminal);
    context.go(AppRoutes.terminal);
  }

  /// 关闭一条由 AGENT 打开的后台终端；失败时以提示条说明原因。
  Future<void> _stopTerminal(TerminalSession session) async {
    if (!session.agentControlled) return;
    try {
      await ref
          .read(terminalSessionsProvider.notifier)
          .close(session.id, reason: TerminalEndReason.closedByUser);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已关闭后台终端：${session.title}')));
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('关闭失败：$error')));
    }
  }

  Future<void> _load({bool silent = false}) async {
    final int generation = ++_loadGeneration;
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final AssistantTeamSnapshot team = await widget.service.teamSnapshot(
        widget.spaceId,
        widget.conversationId,
      );
      // 只采用最新一次重读的结果，避免旧快照晚到覆盖新数据。
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _team = team;
        _loading = false;
      });
    } catch (_) {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;

    // AGENT 打开的后台终端：只列本会话的，仍运行或启动失败的会话。
    final List<TerminalSession> backgroundTerminals =
        <TerminalSession>[
          for (final TerminalSession session
              in ref.watch(terminalSessionsProvider).sessions)
            if (session.isAgentOwned &&
                session.ownerSpaceId == widget.spaceId &&
                session.ownerConversationId == widget.conversationId &&
                session.status != TerminalSessionStatus.exited)
              session,
        ]..sort((TerminalSession left, TerminalSession right) {
          final bool leftRunning = left.status == TerminalSessionStatus.running;
          final bool rightRunning =
              right.status == TerminalSessionStatus.running;
          if (leftRunning != rightRunning) {
            return leftRunning ? -1 : 1;
          }
          return left.startedAtMs.compareTo(right.startedAtMs);
        });
    final int budget = widget.config.effectiveContextBudget;
    // 当场占用只取最近一次请求的输入 token：累计值会随轮次膨胀，不代表此刻上下文。
    final int used = widget.contextTokens;
    final double ratio = budget <= 0 ? 0 : (used / budget).clamp(0, 1);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          height: 46,
          padding: const EdgeInsets.only(
            left: AppSpacing.md,
            right: AppSpacing.xs,
          ),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.8),
              ),
            ),
          ),
          child: Row(
            children: <Widget>[
              Container(width: 6, height: 6, color: scheme.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: <InlineSpan>[
                      TextSpan(
                        text: 'AGENT',
                        style:
                            PaneChrome.mono(
                              theme,
                              size: 9.5,
                              color: scheme.primary,
                            ).copyWith(
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.8,
                            ),
                      ),
                      TextSpan(
                        text: ' 状态',
                        style: PaneChrome.serif(theme, size: 17),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              AssistantPanelIconButton(
                icon: 'x',
                tooltip: '关闭侧栏',
                onPressed: widget.onClose,
                dimension: 24,
                size: 13,
              ),
            ],
          ),
        ),
        Flexible(
          child: NotemarkScrollbar(
            child: SingleChildScrollView(
              // 侧栏内容是可滚动面板：右侧留出滚动条间距。
              padding: const EdgeInsets.only(
                top: AppSpacing.xs,
                bottom: AppSpacing.xs,
                right: AppScrollbar.gap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _SideSection(
                    index: '01',
                    title: '环境',
                    children: <Widget>[
                      _SideRow(
                        icon: 'shield',
                        label: '权限',
                        value: widget.config.mode.wireName,
                      ),
                      _SideRow(
                        icon: 'database',
                        label: '数据空间',
                        value: widget.spaceName ?? '未选择',
                      ),
                    ],
                  ),
                  _SideSection(
                    index: '02',
                    title: '上下文',
                    trailing: AssistantPanelIconButton(
                      icon: 'brain',
                      tooltip: '记忆图谱设置',
                      onPressed: widget.onOpenMemory,
                      dimension: 22,
                      size: 12,
                    ),
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                NotemarkNumeric(
                                  _compactTokens(used),
                                  style: PaneChrome.serif(
                                    theme,
                                    size: 30,
                                    weight: FontWeight.w500,
                                  ).copyWith(height: 1, letterSpacing: -0.6),
                                ),
                                const SizedBox(width: AppSpacing.xs + 2),
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 3),
                                  child: NotemarkNumeric(
                                    '/ ${_compactTokens(budget)} tokens',
                                    style: PaneChrome.mono(theme),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            // 占用变化时进度条平滑过渡、颜色随占用升高变暖，
                            // 不再瞬时跳变：视觉上更顺。
                            TweenAnimationBuilder<double>(
                              tween: Tween<double>(end: ratio),
                              duration: AppMotion.of(
                                context,
                                AppDuration.normal,
                              ),
                              curve: AppDuration.easeStandard,
                              builder:
                                  (
                                    BuildContext context,
                                    double value,
                                    Widget? child,
                                  ) {
                                    final Color barColor = Color.lerp(
                                      scheme.primary,
                                      scheme.error,
                                      ((value - 0.5) / 0.5).clamp(0.0, 1.0) *
                                          0.85,
                                    )!;
                                    return ClipRRect(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.pill,
                                      ),
                                      child: LinearProgressIndicator(
                                        minHeight: 3,
                                        value: value,
                                        backgroundColor: scheme.onSurface
                                            .withValues(alpha: 0.08),
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                              barColor,
                                            ),
                                      ),
                                    );
                                  },
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Row(
                              children: <Widget>[
                                Text(
                                  '上下文占比',
                                  style: PaneChrome.mono(
                                    theme,
                                    color: scheme.onSurfaceVariant.withValues(
                                      alpha: 0.75,
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                NotemarkNumeric(
                                  formatCacheHitRate(
                                    used: used,
                                    cached: widget.cachedTokens,
                                  ),
                                  style: PaneChrome.mono(theme),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      _SideRow(
                        icon: 'save',
                        label: '记忆',
                        value: widget.config.runtimeMemoryEnabled ? '开启' : '关闭',
                      ),
                    ],
                  ),
                  _SideSection(
                    index: '03',
                    title: '后台任务',
                    trailing: TextButton(
                      onPressed: widget.onOpenSubAgent,
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.primary,
                        minimumSize: const Size(0, 24),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: PaneChrome.mono(theme, size: 10),
                      ),
                      child: const Text('查看'),
                    ),
                    children: <Widget>[
                      AssistantTaskTree(
                        service: widget.service,
                        spaceId: widget.spaceId,
                        conversationId: widget.conversationId,
                        onOpenSubAgent: widget.onOpenSubAgent,
                        onOpenTeam: widget.onOpenTeam,
                        onOpenAgentDetail: widget.onOpenAgentDetail,
                        onOpenMemberDetail: widget.onOpenMemberDetail,
                        teamMembers: _team.members,
                        teamName: _team.team?.name.isNotEmpty == true
                            ? _team.team!.name
                            : '团队协作',
                      ),
                      // 命令类工具的后台进程：命令本身可能已经返回，但它启动的
                      // 服务仍在运行，必须在这里可停。
                      //
                      // 这一类与下面两类来源不同（worker 内置 bash/powershell 留下的
                      // 残留进程，而不是 job_* 与 terminal_* 工具），单独成组，
                      // 避免与「后台任务」「后台终端」混为同一类。
                      if (_commands.isNotEmpty) ...<Widget>[
                        const _GroupLabel(label: '命令残留进程'),
                        for (final AssistantBackgroundCommand command
                            in _commands)
                          AssistantCommandRow(
                            command: command,
                            onStop: () => unawaited(_stopCommand(command)),
                          ),
                      ],
                      // 用户接管后只提供断开关联，进程由用户在终端页管理。
                      if (backgroundTerminals.isNotEmpty) ...<Widget>[
                        const _GroupLabel(label: '后台终端'),
                        for (final TerminalSession session
                            in backgroundTerminals)
                          AssistantTerminalRow(
                            session: session,
                            onOpen: () => _openTerminal(session),
                            onStop: () => unawaited(_stopTerminal(session)),
                          ),
                      ],
                      if (_jobs().isNotEmpty) ...<Widget>[
                        const _GroupLabel(label: '后台任务'),
                        for (final JobView job in _jobs())
                          AssistantJobRow(
                            job: job,
                            onStop: () => unawaited(
                              ref
                                  .read(jobRegistryProvider)
                                  .kill(job.id, reason: 'user'),
                            ),
                          ),
                      ],
                      const Divider(height: 1),
                      _SideRow(
                        icon: 'terminal',
                        label: '原始报文',
                        value: '查看请求记录',
                        onTap: widget.onOpenWire,
                        semanticsHint: '打开原始报文与调用记录',
                      ),
                    ],
                  ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(AppSpacing.md),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 本会话的后台任务快照；侧栏每秒重建，状态/耗时随之刷新。
  List<JobView> _jobs() => ref
      .read(jobRegistryProvider)
      .list(owner: '${widget.spaceId}\u0001${widget.conversationId}');

  static String _compactTokens(int value) {
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)}k';
    }
    return '$value';
  }
}

/// 后台任务区内的分组小标题。
///
/// 「命令残留进程」「后台终端」「后台任务」来源各不相同，并列在同一区里容易
/// 被读成同一类东西；小标题把它们分开，并说明空组不占位。
class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.md,
        2,
      ),
      child: Text(
        '— $label',
        style: PaneChrome.mono(
          theme,
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
        ),
      ),
    );
  }
}

/// 侧栏分组：顶部一条发丝分隔线，标题行由等宽序号、衬线分组名与折叠箭头组成。
///
/// 收起后子件仍挂在树上，展开不需要重建后台任务与上下文进度；
/// 收起只裁剪可视区域并暂停指针命中，标题与尾部操作保持可用。
class _SideSection extends StatefulWidget {
  const _SideSection({
    required this.index,
    required this.title,
    required this.children,
    this.trailing,
  });

  /// 两位序号，例如 `01`；像杂志栏目编号一样提供阅读节奏。
  final String index;
  final String title;
  final List<Widget> children;
  final Widget? trailing;

  @override
  State<_SideSection> createState() => _SideSectionState();
}

class _SideSectionState extends State<_SideSection> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            height: 1,
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
            ),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 10, 0, 6),
                child: Row(
                  children: <Widget>[
                    NotemarkNumeric(
                      widget.index,
                      style: PaneChrome.mono(
                        theme,
                        color: scheme.primary,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PaneChrome.serif(theme, size: 14.5),
                      ),
                    ),
                    ?widget.trailing,
                    const SizedBox(width: AppSpacing.xxs),
                    NotemarkChevron(
                      expanded: _expanded,
                      size: 11,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ],
                ),
              ),
            ),
          ),
          NotemarkAnimatedExpand(
            expanded: _expanded,
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.children,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 侧栏信息行：只读行直接展示，可点行整行热区并带右向 chevron 与悬浮反馈。
///
/// 可点行的底色、图标与文字颜色由 [NotemarkInteractive] 的 0→1 进度插值，
/// 悬停与按住不再瞬切；只读行不挂交互层，保持纯展示。
class _SideRow extends StatelessWidget {
  const _SideRow({
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
    this.semanticsHint,
  });

  final String icon;
  final String label;
  final String value;
  final VoidCallback? onTap;

  /// 读屏提示：让「点哪里、会发生什么」在无障碍层同样明确。
  final String? semanticsHint;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool tappable = onTap != null;

    Widget content(NotemarkInteractionState state) {
      // 悬停进度驱动强调色，按住再压一点底色，过渡由组件自己插值。
      final double hover = state.hover.clamp(0.0, 1.0);
      final double press = state.press.clamp(0.0, 1.0);
      final Color accent = Color.lerp(
        scheme.onSurfaceVariant,
        scheme.primary,
        hover,
      )!;
      final Color labelColor = Color.lerp(
        scheme.onSurface,
        scheme.primary,
        hover,
      )!;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.06 * hover + 0.04 * press),
          borderRadius: BorderRadius.circular(AppRadius.xs),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: 4,
          ),
          child: Row(
            children: <Widget>[
              IconTheme(
                data: IconThemeData(size: 12, color: accent),
                child: LucideIcon(icon),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    height: 1.35,
                    color: tappable ? labelColor : scheme.onSurface,
                    fontWeight: tappable ? FontWeight.w500 : FontWeight.w400,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: PaneChrome.mono(theme),
                ),
              ),
              if (tappable) ...<Widget>[
                const SizedBox(width: AppSpacing.xxs),
                // 右向箭头随悬停进度从次要色过渡到强调色。
                IconTheme(
                  data: IconThemeData(size: 12, color: accent),
                  child: Transform.translate(
                    offset: Offset(2 * hover, 0),
                    child: const LucideIcon('chevron-right'),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final Widget row = Padding(
      padding: EdgeInsets.symmetric(horizontal: tappable ? AppSpacing.xs : 0),
      child: tappable
          ? NotemarkInteractive(
              onTap: onTap,
              builder: (_, state) => content(state),
            )
          : content(const NotemarkInteractionState(hover: 0, press: 0)),
    );
    if (!tappable) return row;
    return Semantics(button: true, hint: semanticsHint, child: row);
  }
}

/// 后台任务耗时：运行中按当前时刻走，结算后固定在结束时刻，不再增长。
///
/// [nowMs] 仅测试注入；生产路径取系统时钟。
int _jobElapsedSeconds(JobView job, {int? nowMs}) {
  final int endMs =
      job.finishedAt ?? nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final int elapsedMs = endMs - job.startedAt;
  return elapsedMs <= 0 ? 0 : (elapsedMs / 1000).round();
}

/// 后台任务状态行的文案：状态 + 耗时（MM:SS）。
///
/// 已完成与已停止的任务同样显示耗时，但取结算时刻的固定值；
/// 只有运行中与停止中的任务随侧栏每秒重建继续计时。
String formatJobStatusLine(JobView job, {int? nowMs}) {
  final String statusLabel = switch (job.status) {
    JobStatus.running => '运行中',
    JobStatus.stopping => '停止中',
    JobStatus.completed => '已完成',
    JobStatus.killed => '已停止',
    JobStatus.failed => '失败',
  };
  final int seconds = _jobElapsedSeconds(job, nowMs: nowMs);
  final String elapsed =
      '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  return '$statusLabel · $elapsed';
}

/// 后台任务行：任务图标 + 命令首行 + `任务 · 状态 · 耗时`；运行中可停止。
///
/// 与后台终端行刻意分开：这里是一次命令的输出流任务，终端是持久 shell 会话。
class AssistantJobRow extends StatelessWidget {
  const AssistantJobRow({super.key, required this.job, required this.onStop});

  final JobView job;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool running = job.running;
    final Color statusColor = running
        ? scheme.primary
        : scheme.onSurfaceVariant;
    final String statusLine = formatJobStatusLine(job);
    final String detail = '任务 · $statusLine';
    return Semantics(
      label: '后台任务 ${job.label}，$statusLine${running ? '，可停止' : ''}',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
        child: Row(
          children: <Widget>[
            IconTheme(
              data: IconThemeData(size: 13, color: scheme.onSurfaceVariant),
              child: const LucideIcon('clipboard-list'),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    job.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFamily: 'Consolas',
                    ),
                  ),
                  NotemarkNumeric(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: statusColor,
                    ),
                  ),
                ],
              ),
            ),
            if (running)
              AssistantPanelIconButton(
                icon: 'square',
                tooltip: '结束后台任务',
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
