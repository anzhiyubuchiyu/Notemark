import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';
import 'assistant_team_conversation_view.dart';

/// 团队面板所需的 service 能力子集。
///
/// [AssistantService] 通过 [AssistantTeamServiceAdapter] 适配；测试可用纯 Dart
/// 实现，无需触碰数据层。面板不直接读写任何持久化。
abstract class AssistantTeamServicePort {
  Stream<AssistantTeamChange> get teamChanges;
  Future<AssistantTeamSnapshot> teamSnapshot(
    String spaceId,
    String conversationId,
  );
  Future<AssistantTeamMessage> sendTeamMessage({
    required String spaceId,
    required String teamId,
    required String fromMemberId,
    required String toMemberId,
    required String body,
    AssistantTeamMessageKind kind = AssistantTeamMessageKind.text,
  });
  Future<AssistantTeam> pauseTeam(String spaceId, String teamId);
  Future<AssistantTeam> resumeTeam(
    String spaceId,
    String teamId, {
    AiProviderConfig? config,
  });
  Future<AssistantTeam> completeTeam(String spaceId, String teamId);
}

/// 把现有 [AssistantService] 的方法原样暴露给面板。
class AssistantTeamServiceAdapter implements AssistantTeamServicePort {
  const AssistantTeamServiceAdapter(this._service);

  final AssistantService _service;

  @override
  Stream<AssistantTeamChange> get teamChanges => _service.teamChanges;

  @override
  Future<AssistantTeamSnapshot> teamSnapshot(
    String spaceId,
    String conversationId,
  ) => _service.teamSnapshot(spaceId, conversationId);

  @override
  Future<AssistantTeamMessage> sendTeamMessage({
    required String spaceId,
    required String teamId,
    required String fromMemberId,
    required String toMemberId,
    required String body,
    AssistantTeamMessageKind kind = AssistantTeamMessageKind.text,
  }) => _service.sendTeamMessage(
    spaceId: spaceId,
    teamId: teamId,
    fromMemberId: fromMemberId,
    toMemberId: toMemberId,
    body: body,
    kind: kind,
  );

  @override
  Future<AssistantTeam> pauseTeam(String spaceId, String teamId) =>
      _service.pauseTeam(spaceId, teamId);

  @override
  Future<AssistantTeam> resumeTeam(
    String spaceId,
    String teamId, {
    AiProviderConfig? config,
  }) => _service.resumeTeam(spaceId, teamId, config: config);

  @override
  Future<AssistantTeam> completeTeam(String spaceId, String teamId) =>
      _service.completeTeam(spaceId, teamId);
}

/// 团队协作面板：只读查看共享目标、成员与任务板，并与成员互发消息。
///
/// 建团、加成员、派发任务与状态推进由主 agent（lead）通过团队工具完成；
/// 面板不提供任何手工管理入口。身份由后端依据 [conversationId] 注入，
/// 面板只从快照派生「当前成员」，不伪造身份。
class AssistantTeamPanel extends StatefulWidget {
  const AssistantTeamPanel({
    super.key,
    required this.port,
    required this.spaceId,
    required this.conversationId,
    this.projectId,
    this.spaceName,
    this.config,
    this.onOpenMemberDetail,
  });

  final AssistantTeamServicePort port;
  final String spaceId;
  final String conversationId;
  final String? projectId;
  final String? spaceName;

  /// 当前运行配置，仅本次运行用于绑定 lead 会话，不持久化密钥。
  final AiProviderConfig? config;

  /// 点击成员查看其自身运行详情；lead 是主 agent，不进入子代理详情。
  final void Function(AssistantTeamMember member)? onOpenMemberDetail;

  @override
  State<AssistantTeamPanel> createState() => _AssistantTeamPanelState();
}

class _AssistantTeamPanelState extends State<AssistantTeamPanel> {
  AssistantTeamSnapshot _snapshot = const AssistantTeamSnapshot();
  bool _loading = true;
  bool _busy = false;
  String? _error;

  String _recipient = '';
  StreamSubscription<AssistantTeamChange>? _changes;

  /// 团队变更驱动的重读去抖：一次团队动作会连发多条成员/任务/目标变更，
  /// 逐个事件重读快照会把主线程压满。改为停顿后合并成一次重读。
  Timer? _reloadTimer;

  /// 重读代次：只采用最新一次结果，避免旧快照晚到覆盖新数据。
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _changes = widget.port.teamChanges.listen(_onTeamChange);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant AssistantTeamPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.port != widget.port ||
        oldWidget.spaceId != widget.spaceId ||
        oldWidget.conversationId != widget.conversationId) {
      _reloadTimer?.cancel();
      _changes?.cancel();
      _changes = widget.port.teamChanges.listen(_onTeamChange);
      _snapshot = const AssistantTeamSnapshot();
      _loading = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _reloadTimer?.cancel();
    _changes?.cancel();
    super.dispose();
  }

  void _scheduleReload() {
    if (!mounted) return;
    _reloadTimer?.cancel();
    _reloadTimer = Timer(const Duration(milliseconds: 120), () {
      if (mounted) unawaited(_load(silent: true));
    });
  }

  void _onTeamChange(AssistantTeamChange change) {
    if (change.spaceId != widget.spaceId) return;
    // 团队级事件（conversationId 为空）也刷新；会话级事件只关心本会话。
    if (change.conversationId != null &&
        change.conversationId != widget.conversationId) {
      return;
    }
    if (!mounted) return;
    _scheduleReload();
  }

  Future<void> _load({bool silent = false}) async {
    final int generation = ++_loadGeneration;
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final AssistantTeamSnapshot snapshot = await widget.port.teamSnapshot(
        widget.spaceId,
        widget.conversationId,
      );
      // 只采用最新一次重读的结果，避免旧快照晚到覆盖新数据。
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
        _error = null;
        _syncRecipient();
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        if (!silent) _error = '$error';
      });
    }
  }

  /// 接收人默认取 lead 的真实 memberId；成员变化后回退到仍存在的成员。
  void _syncRecipient() {
    if (_snapshot.team == null) {
      _recipient = '';
      return;
    }
    final AssistantTeamMember? me = _currentMember;
    String leadId = '';
    for (final AssistantTeamMember member in _snapshot.members) {
      if (member.role == AssistantTeamRole.lead && member.id != me?.id) {
        leadId = member.id;
        break;
      }
    }
    final bool exists = _snapshot.members.any(
      (AssistantTeamMember member) => member.id == _recipient,
    );
    if (_recipient.isNotEmpty && exists) return;
    _recipient = leadId.isNotEmpty
        ? leadId
        : _snapshot.members
              .firstWhere(
                (AssistantTeamMember member) => member.id != me?.id,
                orElse: () => const AssistantTeamMember(
                  id: '',
                  teamId: '',
                  name: '',
                  role: AssistantTeamRole.lead,
                  conversationId: '',
                  status: AssistantTeamMemberStatus.idle,
                  lastActiveMs: 0,
                  revision: 0,
                ),
              )
              .id;
  }

  AssistantTeamMember? get _currentMember {
    final String conversationId = widget.conversationId;
    for (final AssistantTeamMember member in _snapshot.members) {
      if (member.conversationId == conversationId) return member;
    }
    final AssistantTeam? team = _snapshot.team;
    if (team != null && team.leadConversationId == conversationId) {
      for (final AssistantTeamMember member in _snapshot.members) {
        if (member.role == AssistantTeamRole.lead) return member;
      }
    }
    return null;
  }

  Future<void> _act(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load(silent: true);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _lifecycle(
    Future<AssistantTeam> Function(String, String) call,
  ) async {
    final String? teamId = _snapshot.team?.id;
    if (teamId == null) return;
    await _act(() async {
      await call(widget.spaceId, teamId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AssistantTeam? team = _snapshot.team;
    // 全屏二级页：左侧只读团队视图，右侧对话；对话复用主对话的输入与消息排版。
    return Dialog.fullscreen(
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: scheme.outlineVariant),
                ),
              ),
              child: Row(
                children: <Widget>[
                  const LucideIcon('users-round', size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      team == null ? '团队协作' : '团队协作 · ${team.name}',
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _busy ? null : () => unawaited(_load()),
                    icon: const LucideIcon('refresh-cw', size: 16),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const LucideIcon('x', size: 16),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.xl,
                              AppSpacing.sm,
                              AppSpacing.xl,
                              0,
                            ),
                            child: Text(
                              _error!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.error,
                              ),
                            ),
                          ),
                        Expanded(
                          child: team == null
                              ? Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 520,
                                    ),
                                    child: _buildNoTeam(theme),
                                  ),
                                )
                              : LayoutBuilder(
                                  builder:
                                      (
                                        BuildContext context,
                                        BoxConstraints constraints,
                                      ) {
                                        final Widget
                                        management = NotemarkScrollbar(
                                          child: SingleChildScrollView(
                                            // 管理视图是可滚动面板：右侧留出滚动条间距。
                                            padding: EdgeInsets.fromLTRB(
                                              AppSpacing.xl,
                                              AppSpacing.xl,
                                              AppSpacing.xl + AppScrollbar.gap,
                                              AppSpacing.xl,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: <Widget>[
                                                _buildTeamHeader(theme, team),
                                                const SizedBox(
                                                  height: AppSpacing.md,
                                                ),
                                                _buildGoals(theme),
                                                const SizedBox(
                                                  height: AppSpacing.md,
                                                ),
                                                _buildMembers(theme),
                                                const SizedBox(
                                                  height: AppSpacing.md,
                                                ),
                                                _buildTasks(theme),
                                              ],
                                            ),
                                          ),
                                        );
                                        // 宽屏左右分栏；窄屏上下堆叠，避免挤压溢出。
                                        if (constraints.maxWidth < 720) {
                                          return Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: <Widget>[
                                              Expanded(
                                                flex: 5,
                                                child: management,
                                              ),
                                              const Divider(height: 1),
                                              Expanded(
                                                flex: 4,
                                                child: _buildConversation(
                                                  theme,
                                                ),
                                              ),
                                            ],
                                          );
                                        }
                                        return Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: <Widget>[
                                            Expanded(
                                              flex: 5,
                                              child: management,
                                            ),
                                            const VerticalDivider(width: 1),
                                            Expanded(
                                              flex: 4,
                                              child: _buildConversation(theme),
                                            ),
                                          ],
                                        );
                                      },
                                ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 无团队时只说明由谁建团，不提供手工建团/加成员入口。
  Widget _buildNoTeam(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          IconTheme(
            data: IconThemeData(
              size: 32,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            child: const LucideIcon('users-round'),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            '当前会话尚未加入团队',
            style: theme.textTheme.titleSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '团队由主 agent 创建和推进：在对话中让主 agent 建立团队、添加成员并派发任务。'
            '这里只用于查看共享目标、成员与任务板，并与成员互发消息。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.6,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildTeamHeader(ThemeData theme, AssistantTeam team) {
    final String statusLabel = switch (team.status) {
      AssistantTeamStatus.active => '进行中',
      AssistantTeamStatus.paused => '已暂停',
      AssistantTeamStatus.completed => '已结束',
    };
    return _section(
      theme,
      title: team.name,
      icon: 'users-round',
      trailing: _TeamStatusChip(label: statusLabel, status: team.status),
      children: <Widget>[
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            if (team.status == AssistantTeamStatus.active)
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => unawaited(
                        _lifecycle(
                          (String spaceId, String teamId) =>
                              widget.port.pauseTeam(spaceId, teamId),
                        ),
                      ),
                icon: const LucideIcon('pause', size: 14),
                label: const Text('暂停'),
              ),
            if (team.status == AssistantTeamStatus.paused)
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => unawaited(
                        _lifecycle(
                          (String spaceId, String teamId) =>
                              widget.port.resumeTeam(
                                spaceId,
                                teamId,
                                config: widget.config,
                              ),
                        ),
                      ),
                icon: const LucideIcon('play', size: 14),
                label: const Text('继续'),
              ),
            if (team.status != AssistantTeamStatus.completed)
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => unawaited(
                        _lifecycle(
                          (String spaceId, String teamId) =>
                              widget.port.completeTeam(spaceId, teamId),
                        ),
                      ),
                icon: const LucideIcon('circle-check', size: 14),
                label: const Text('结束'),
              ),
          ],
        ),
      ],
    );
  }

  /// 共享目标只读展示；目标由主 agent 通过团队工具维护。
  Widget _buildGoals(ThemeData theme) {
    return _section(
      theme,
      title: '共享目标',
      icon: 'target',
      children: <Widget>[
        if (_snapshot.goals.isEmpty)
          const _Hint('暂无共享目标。')
        else
          for (final AssistantTeamGoal goal in _snapshot.goals)
            _GoalRow(goal: goal),
      ],
    );
  }

  /// 成员只读展示；点击非 lead 成员进入其自身运行详情。
  Widget _buildMembers(ThemeData theme) {
    return _section(
      theme,
      title: '成员（${_snapshot.members.length}）',
      icon: 'users',
      children: <Widget>[
        if (_snapshot.members.isEmpty)
          const _Hint('暂无成员。')
        else
          for (final AssistantTeamMember member in _snapshot.members)
            _MemberRow(
              key: ValueKey<String>('team-member-${member.id}'),
              member: member,
              current: member.id == _currentMember?.id,
              detailAvailable:
                  member.role != AssistantTeamRole.lead &&
                  widget.onOpenMemberDetail != null,
              onOpenDetail: () => widget.onOpenMemberDetail?.call(member),
            ),
      ],
    );
  }

  /// 团队对话区：复用主对话的输入框与 Markdown 消息排版。
  Widget _buildConversation(ThemeData theme) {
    return AssistantTeamConversationView(
      members: _snapshot.members,
      messages: _snapshot.messages,
      currentMemberId: _currentMember?.id,
      recipient: _recipient,
      onRecipientChanged: (String value) => setState(() => _recipient = value),
      busy: _busy,
      onSend: _sendTeamMessage,
      onOpenMember: widget.onOpenMemberDetail,
    );
  }

  /// 发送团队消息；发送后由父级快照刷新驱动列表更新。
  Future<void> _sendTeamMessage(String body, String toMemberId) async {
    final String? teamId = _snapshot.team?.id;
    final String? from = _currentMember?.id;
    if (teamId == null || from == null) return;
    await _act(() async {
      await widget.port.sendTeamMessage(
        spaceId: widget.spaceId,
        teamId: teamId,
        fromMemberId: from,
        toMemberId: toMemberId,
        body: body,
      );
    });
  }

  /// 共享任务板只读展示；任务由主 agent 创建、认领与推进。
  Widget _buildTasks(ThemeData theme) {
    return _section(
      theme,
      title: '共享任务板（${_snapshot.tasks.length}）',
      icon: 'list-checks',
      children: <Widget>[
        if (_snapshot.tasks.isEmpty)
          const _Hint('暂无任务。')
        else
          for (final AssistantTeamTask task in _snapshot.tasks)
            _TaskRow(task: task, members: _snapshot.members),
      ],
    );
  }

  Widget _section(
    ThemeData theme, {
    required String title,
    required String icon,
    Widget? trailing,
    required List<Widget> children,
  }) {
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.sm,
              AppSpacing.xs,
            ),
            child: Row(
              children: <Widget>[
                IconTheme(
                  data: IconThemeData(size: 15, color: scheme.onSurfaceVariant),
                  child: LucideIcon(icon),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          ...children,
          const SizedBox(height: AppSpacing.sm),
        ],
      ),
    );
  }
}

class _TeamStatusChip extends StatelessWidget {
  const _TeamStatusChip({required this.label, required this.status});

  final String label;
  final AssistantTeamStatus status;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color color = switch (status) {
      AssistantTeamStatus.active => theme.colorScheme.primary,
      AssistantTeamStatus.paused => AppToneColor.of(
        AppTone.orange,
        theme.brightness,
      ),
      AssistantTeamStatus.completed => theme.colorScheme.onSurfaceVariant,
    };
    return NotemarkPill(label: label, tone: color, toned: true);
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.xs,
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

/// 成员行：展示角色、状态与权限；非 lead 成员整行可点进入自身详情。
class _MemberRow extends StatefulWidget {
  const _MemberRow({
    super.key,
    required this.member,
    required this.current,
    required this.detailAvailable,
    required this.onOpenDetail,
  });

  final AssistantTeamMember member;
  final bool current;
  final bool detailAvailable;
  final VoidCallback onOpenDetail;

  @override
  State<_MemberRow> createState() => _MemberRowState();
}

class _MemberRowState extends State<_MemberRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _syncAnimation();
  }

  /// 只有运行中的成员才播放脉冲；空闲/失败成员保持静止，
  /// 否则永续动画会让界面永不“稳定”，也会让测试的 pumpAndSettle 超时。
  void _syncAnimation() {
    final bool busy = widget.member.status == AssistantTeamMemberStatus.busy;
    if (busy) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else if (_pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void didUpdateWidget(covariant _MemberRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool failed =
        widget.member.status == AssistantTeamMemberStatus.failed;
    final bool busy = widget.member.status == AssistantTeamMemberStatus.busy;
    final String statusLabel = failed
        ? '失败'
        : busy
        ? '运行中'
        : '空闲';
    // 成员不再有独立写权限：统一继承主 agent 当前权限。
    const String permissionLabel = '继承主权限';
    final Color statusColor = failed
        ? scheme.error
        : busy
        ? AppToneColor.of(AppTone.blue, theme.brightness)
        : Colors.green.shade600;
    final bool tappable = widget.detailAvailable && !widget.current;
    final Widget content = Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Row(
        children: <Widget>[
          _teamStatusDot(statusColor, busy),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '${widget.member.name}${widget.current ? '（我）' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tappable ? scheme.primary : scheme.onSurface,
                  ),
                ),
                Text(
                  widget.member.role == AssistantTeamRole.lead
                      ? 'lead · 主 agent（主对话）'
                      : '成员',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontSize: 10,
                  ),
                ),
                if (failed && (widget.member.error ?? '').isNotEmpty)
                  Text(
                    widget.member.error!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.error,
                      fontSize: 10,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            permissionLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontSize: 10,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            statusLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: statusColor,
              fontSize: 10,
            ),
          ),
          if (tappable) ...<Widget>[
            const SizedBox(width: 4),
            IconTheme(
              data: IconThemeData(size: 12, color: scheme.primary),
              child: const LucideIcon('chevron-right'),
            ),
          ],
        ],
      ),
    );
    if (!tappable) {
      return Material(color: Colors.transparent, child: content);
    }
    return Semantics(
      button: true,
      hint: '查看 ${widget.member.name} 的运行详情',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onOpenDetail,
          borderRadius: BorderRadius.circular(6),
          child: content,
        ),
      ),
    );
  }

  Widget _teamStatusDot(Color color, bool busy) {
    if (!busy) {
      return Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
    }
    return AnimatedBuilder(
      animation: _pulse,
      builder: (BuildContext context, Widget? child) {
        final double scale = 0.75 + 0.25 * _teamSin(_pulse.value * 6.283);
        return Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.25),
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Transform.scale(
              scale: scale,
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            ),
          ),
        );
      },
    );
  }

  double _teamSin(double value) {
    double x = value % 6.283185307179586;
    if (x > 3.141592653589793) x -= 6.283185307179586;
    return x - (x * x * x) / 6 + (x * x * x * x * x) / 120;
  }
}

/// 共享目标行：只读标题、说明与状态。
class _GoalRow extends StatelessWidget {
  const _GoalRow({required this.goal});

  final AssistantTeamGoal goal;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  goal.title.isEmpty ? '（未命名目标）' : goal.title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              NotemarkPill(label: _statusLabel(goal.status)),
            ],
          ),
          if (goal.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                goal.description,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _statusLabel(AssistantGoalStatus status) => switch (status) {
    AssistantGoalStatus.active => '进行中',
    AssistantGoalStatus.paused => '已暂停',
    AssistantGoalStatus.blocked => '已阻塞',
    AssistantGoalStatus.completed => '已完成',
    AssistantGoalStatus.abandoned => '已放弃',
  };
}

/// 共享任务行：只读标题、状态、负责人与依赖。
class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task, required this.members});

  final AssistantTeamTask task;
  final List<AssistantTeamMember> members;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String ownerName = _memberName(task.ownerMemberId);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  task.title.isEmpty ? '（未命名任务）' : task.title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              NotemarkPill(label: _statusLabel(task.status)),
            ],
          ),
          if (task.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                task.description,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '负责人：${ownerName.isEmpty ? '未认领' : ownerName}'
              '${task.dependsOn.isEmpty ? '' : ' · 依赖：${task.dependsOn.join(', ')}'}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _memberName(String id) {
    for (final AssistantTeamMember member in members) {
      if (member.id == id) return member.name;
    }
    return id;
  }

  static String _statusLabel(AssistantTeamTaskStatus status) =>
      switch (status) {
        AssistantTeamTaskStatus.pending => '待处理',
        AssistantTeamTaskStatus.inProgress => '进行中',
        AssistantTeamTaskStatus.completed => '已完成',
        AssistantTeamTaskStatus.blocked => '受阻',
      };
}
