import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';
import 'assistant_task_tree.dart';
import 'assistant_team_conversation_view.dart';

/// 团队面板所需的 service 能力子集。
///
/// [AssistantService] 通过 [AssistantTeamServiceAdapter] 适配；测试可用纯 Dart
/// 实现，无需触碰数据层。面板不直接读写任何持久化。
abstract class AssistantTeamServicePort {
  Stream<AssistantTeamChange> get teamChanges;
  Stream<String> get runChanges;
  Map<String, dynamic>? latestRun(String memberId);
  Future<AssistantTeamMember> setTeamMemberEnabled({
    required String spaceId,
    required String teamId,
    required String memberId,
    required bool enabled,
  });
  Future<AssistantTeamTask> createTeamTask({
    required String spaceId,
    required String teamId,
    required String actorMemberId,
    required String title,
    required String description,
    required String assignedTo,
    bool notify = false,
  });
  Future<AssistantTeamTask> updateTeamTask({
    required String spaceId,
    required String teamId,
    required String actorMemberId,
    required String taskId,
    required int expectedRevision,
    required AssistantTeamTaskStatus status,
  });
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
  const AssistantTeamServiceAdapter(this._service, this._spaceId);
  final String _spaceId;

  final AssistantService _service;

  @override
  Stream<AssistantTeamChange> get teamChanges => _service.teamChanges;

  @override
  Stream<String> get runChanges =>
      _service.subAgentRegistryFor(_spaceId).summaryChanges;

  @override
  Map<String, dynamic>? latestRun(String memberId) {
    final registry = _service.subAgentRegistryFor(_spaceId);
    final String? runId = registry.runIdOf(memberId);
    return runId == null ? null : registry.runInfo(runId);
  }

  @override
  Future<AssistantTeamMember> setTeamMemberEnabled({
    required String spaceId,
    required String teamId,
    required String memberId,
    required bool enabled,
  }) => _service.setTeamMemberEnabled(
    spaceId: spaceId,
    teamId: teamId,
    memberId: memberId,
    enabled: enabled,
  );

  @override
  Future<AssistantTeamTask> createTeamTask({
    required String spaceId,
    required String teamId,
    required String actorMemberId,
    required String title,
    required String description,
    required String assignedTo,
    bool notify = false,
  }) => _service.createTeamTask(
    spaceId: spaceId,
    teamId: teamId,
    actorMemberId: actorMemberId,
    title: title,
    description: description,
    assignedTo: assignedTo,
    notify: notify,
  );

  @override
  Future<AssistantTeamTask> updateTeamTask({
    required String spaceId,
    required String teamId,
    required String actorMemberId,
    required String taskId,
    required int expectedRevision,
    required AssistantTeamTaskStatus status,
  }) => _service.updateTeamTask(
    spaceId: spaceId,
    teamId: teamId,
    actorMemberId: actorMemberId,
    taskId: taskId,
    expectedRevision: expectedRevision,
    status: status,
  );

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

/// 团队协作面板。主会话可管理成员和任务，成员身份从会话对应的快照派生。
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

  bool _creatingTask = false;
  String _recipient = '';
  StreamSubscription<AssistantTeamChange>? _changes;
  StreamSubscription<String>? _runChanges;

  /// 团队变更驱动的重读去抖：一次团队动作会连发多条成员/任务/目标变更，
  /// 逐个事件重读快照会把主线程压满。改为停顿后合并成一次重读。
  Timer? _reloadTimer;

  /// 重读代次：只采用最新一次结果，避免旧快照晚到覆盖新数据。
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _listen();
    unawaited(_load());
  }

  void _listen() {
    _changes?.cancel();
    _runChanges?.cancel();
    _changes = widget.port.teamChanges.listen(_onTeamChange);
    _runChanges = widget.port.runChanges.listen((String id) {
      if (_snapshot.members.any((member) => member.id == id)) {
        _scheduleReload();
      }
    });
  }

  @override
  void didUpdateWidget(covariant AssistantTeamPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.port != widget.port ||
        oldWidget.spaceId != widget.spaceId ||
        oldWidget.conversationId != widget.conversationId) {
      _reloadTimer?.cancel();
      _listen();
      _creatingTask = false;
      _recipient = '';
      _snapshot = const AssistantTeamSnapshot();
      _loading = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _reloadTimer?.cancel();
    _changes?.cancel();
    _runChanges?.cancel();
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

  /// 收件人必须是当前可用的其他成员，默认优先选主代理。
  void _syncRecipient() {
    final recipients = teamRecipients(_snapshot.members, _currentMember?.id);
    if (recipients.any((member) => member.id == _recipient)) return;
    _recipient =
        recipients.where((member) => member.isLead).firstOrNull?.id ??
        recipients.firstOrNull?.id ??
        '';
  }

  bool get _isLead => _currentMember?.isLead == true;
  bool get _canManage => _isLead && _snapshot.team?.isActive == true;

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
    // 全屏二级页，管理区和成员对话共用团队快照。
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
                  ? const Center(child: NotemarkLoading())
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
            '在主对话中让主代理创建团队并添加成员，即可在这里查看分工、派发和验收任务。',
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
        if (_isLead && team.status != AssistantTeamStatus.completed)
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

  Future<void> _toggleMember(AssistantTeamMember member) async {
    if (!_canManage || member.isLead) return;
    await _act(() async {
      await widget.port.setTeamMemberEnabled(
        spaceId: widget.spaceId,
        teamId: member.teamId,
        memberId: member.id,
        enabled: member.status == AssistantTeamMemberStatus.disabled,
      );
    });
  }

  /// 成员身份独立于最近一次运行结果。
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
              run: member.isLead ? null : widget.port.latestRun(member.id),
              onOpenDetail: member.isLead || widget.onOpenMemberDetail == null
                  ? null
                  : () => widget.onOpenMemberDetail!(member),
              canManage: _canManage && !member.isLead,
              onToggle: _busy ? null : () => unawaited(_toggleMember(member)),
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
      busy: _busy || _snapshot.team?.isActive != true,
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

  Future<void> _createTask(
    String title,
    String description,
    String owner,
    bool notify,
  ) async {
    if (!_canManage) return;
    await _act(() async {
      await widget.port.createTeamTask(
        spaceId: widget.spaceId,
        teamId: _snapshot.team!.id,
        actorMemberId: _currentMember!.id,
        title: title,
        description: description,
        assignedTo: owner,
        notify: notify,
      );
      if (mounted) setState(() => _creatingTask = false);
    });
  }

  Future<void> _reviewTask(
    AssistantTeamTask task,
    AssistantTeamTaskStatus status,
  ) async {
    if (!_canManage) return;
    await _act(() async {
      await widget.port.updateTeamTask(
        spaceId: widget.spaceId,
        teamId: task.teamId,
        actorMemberId: _currentMember!.id,
        taskId: task.id,
        expectedRevision: task.revision,
        status: status,
      );
    });
  }

  Widget _buildTasks(ThemeData theme) {
    return _section(
      theme,
      title: '共享任务板（${_snapshot.tasks.length}）',
      icon: 'list-checks',
      trailing: _canManage
          ? TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() => _creatingTask = !_creatingTask),
              child: Text(_creatingTask ? '取消' : '新建任务'),
            )
          : null,
      children: <Widget>[
        if (_canManage && _creatingTask)
          _TaskComposer(
            key: ValueKey(_snapshot.team!.id),
            members: teamRecipients(_snapshot.members, _currentMember?.id),
            busy: _busy,
            onCreate: _createTask,
          ),
        if (_snapshot.tasks.isEmpty && !_creatingTask)
          const _Hint('暂无任务。')
        else
          for (final AssistantTeamTask task in _snapshot.tasks)
            _TaskRow(
              key: ValueKey('team-task-${task.id}'),
              task: task,
              members: _snapshot.members,
              canManage: _canManage,
              onReview: _busy
                  ? null
                  : (status) => unawaited(_reviewTask(task, status)),
            ),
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
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: theme.brightness == Brightness.light
            ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
            : null,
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
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

/// 右侧开关管理成员，点击左侧身份和运行摘要查看详情。
class _MemberRow extends StatelessWidget {
  const _MemberRow({
    super.key,
    required this.member,
    required this.current,
    required this.run,
    required this.canManage,
    required this.onOpenDetail,
    required this.onToggle,
  });

  final AssistantTeamMember member;
  final bool current;
  final Map<String, dynamic>? run;
  final bool canManage;
  final VoidCallback? onOpenDetail;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = AssistantTaskStatus.fromMember(member.status);
    final latest = AssistantTaskStatus.fromRun(run);
    final summary = '${run?['summary'] ?? ''}'.trim();
    final bool tappable = onOpenDetail != null && !current && run != null;
    final caption = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: tappable ? onOpenDetail : null,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xs),
                  child: Row(
                    children: <Widget>[
                      status.dot(theme),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    '${member.name}${current ? '（我）' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: tappable
                                          ? scheme.primary
                                          : scheme.onSurface,
                                    ),
                                  ),
                                ),
                                Text(
                                  status.label,
                                  style: caption?.copyWith(
                                    color: status.color(theme),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              member.isLead
                                  ? 'lead · 主代理（主对话）'
                                  : '成员 · ${member.id}',
                              style: caption,
                            ),
                            if (member.duties.isNotEmpty)
                              Text('职责：${member.duties}', style: caption),
                            if (member.writeScopes.isNotEmpty)
                              Text(
                                '写入范围：${member.writeScopes.join('、')}',
                                style: caption,
                              ),
                            if (!member.isLead)
                              Text(
                                run == null
                                    ? '暂无运行记录'
                                    : '最近运行：${latest.label}${summary.isEmpty ? '' : ' · $summary'}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: caption?.copyWith(
                                  color: latest.color(theme),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (tappable) const LucideIcon('chevron-right', size: 12),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (canManage)
            TextButton(
              key: ValueKey<String>('team-toggle-${member.id}'),
              onPressed: onToggle,
              child: Text(status == AssistantTaskStatus.disabled ? '恢复' : '停用'),
            ),
        ],
      ),
    );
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

/// 新建任务时显式选择是否通知负责人。
class _TaskComposer extends StatefulWidget {
  const _TaskComposer({
    super.key,
    required this.members,
    required this.busy,
    required this.onCreate,
  });

  final List<AssistantTeamMember> members;
  final bool busy;
  final Future<void> Function(
    String title,
    String description,
    String owner,
    bool notify,
  )
  onCreate;

  @override
  State<_TaskComposer> createState() => _TaskComposerState();
}

class _TaskComposerState extends State<_TaskComposer> {
  String _title = '';
  String _description = '';
  String _owner = '';
  bool _notify = false;

  @override
  void didUpdateWidget(covariant _TaskComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.members.any((member) => member.id == _owner)) {
      _owner = '';
      _notify = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            enabled: !widget.busy,
            decoration: const InputDecoration(labelText: '任务标题'),
            onChanged: (value) => setState(() => _title = value.trim()),
          ),
          TextField(
            enabled: !widget.busy,
            decoration: const InputDecoration(labelText: '任务说明（可选）'),
            maxLines: 3,
            minLines: 1,
            onChanged: (value) => _description = value.trim(),
          ),
          DropdownButtonFormField<String>(
            key: const ValueKey('team-task-owner'),
            isExpanded: true,
            initialValue: _owner,
            decoration: const InputDecoration(labelText: '负责人'),
            items: [
              const DropdownMenuItem(value: '', child: Text('暂不指派')),
              for (final member in widget.members)
                DropdownMenuItem(
                  value: member.id,
                  child: Text(
                    member.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: widget.busy
                ? null
                : (value) => setState(() {
                    _owner = value ?? '';
                    _notify = false;
                  }),
          ),
          Material(
            type: MaterialType.transparency,
            child: CheckboxListTile(
              value: _notify,
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('通知负责人'),
              onChanged: widget.busy || _owner.isEmpty
                  ? null
                  : (value) => setState(() => _notify = value == true),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: widget.busy || _title.isEmpty
                  ? null
                  : () => unawaited(
                      widget.onCreate(_title, _description, _owner, _notify),
                    ),
              child: const Text('创建任务'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 共享任务行。成员提交后由主代理验收，已提交和已验收的任务都可重开。
class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.task,
    required this.members,
    required this.canManage,
    required this.onReview,
  });

  final AssistantTeamTask task;
  final List<AssistantTeamMember> members;
  final bool canManage;
  final ValueChanged<AssistantTeamTaskStatus>? onReview;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String ownerName = _memberName(task.ownerMemberId);
    final bool submitted = task.status == AssistantTeamTaskStatus.submitted;
    final bool completed = task.status == AssistantTeamTaskStatus.completed;
    final notification = switch (task.notification) {
      'waiting' => '通知待投递',
      'queued' => '通知已入队',
      _ => '未通知',
    };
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
              NotemarkPill(
                label: _statusLabel(task.status),
                toned: submitted || completed,
                tone: submitted
                    ? scheme.primary
                    : completed
                    ? AppToneColor.of(AppTone.green, theme.brightness)
                    : null,
              ),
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
              '负责人：${ownerName.isEmpty ? '未认领' : ownerName} · $notification'
              '${task.dependsOn.isEmpty ? '' : ' · 依赖：${task.dependsOn.join('、')}'}'
              '${task.writeScopes.isEmpty ? '' : ' · 写入范围：${task.writeScopes.join('、')}'}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (canManage && (submitted || completed))
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              children: <Widget>[
                TextButton(
                  onPressed: onReview == null
                      ? null
                      : () => onReview!(AssistantTeamTaskStatus.pending),
                  child: const Text('重开'),
                ),
                if (submitted)
                  OutlinedButton(
                    onPressed: onReview == null
                        ? null
                        : () => onReview!(AssistantTeamTaskStatus.completed),
                    child: const Text('验收'),
                  ),
              ],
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
        AssistantTeamTaskStatus.claimed => '已认领',
        AssistantTeamTaskStatus.inProgress => '进行中',
        AssistantTeamTaskStatus.blocked => '受阻',
        AssistantTeamTaskStatus.submitted => '待验收',
        AssistantTeamTaskStatus.completed => '已验收',
      };
}
