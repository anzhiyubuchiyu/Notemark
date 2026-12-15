import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

class AssistantGoalPanel extends StatefulWidget {
  const AssistantGoalPanel({
    required this.service,
    required this.spaceId,
    required this.conversationId,
    this.running = false,
    super.key,
  });
  final AssistantService service;
  final String spaceId;
  final String conversationId;
  final bool running;

  @override
  State<AssistantGoalPanel> createState() => _AssistantGoalPanelState();
}

class _AssistantGoalPanelState extends State<AssistantGoalPanel> {
  final TextEditingController _title = TextEditingController();
  final TextEditingController _description = TextEditingController();
  List<AssistantGoal> _goals = <AssistantGoal>[];
  AssistantWorklist? _worklist;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final List<AssistantGoal> goals = await widget.service.listGoals(
        widget.spaceId,
        widget.conversationId,
      );
      final AssistantWorklist? worklist = await widget.service.readWorklist(
        widget.spaceId,
        widget.conversationId,
      );
      if (mounted) {
        setState(() {
          _goals = goals;
          _worklist = worklist;
          _loading = false;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _create() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.service.createUserGoal(
        widget.spaceId,
        widget.conversationId,
        _title.text,
        _description.text,
      );
      _title.clear();
      _description.clear();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _status(AssistantGoal goal, AssistantGoalStatus status) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.service.setGoalStatus(
        widget.spaceId,
        widget.conversationId,
        goal.id,
        status,
      );
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _activation(
    AssistantGoal goal,
    AssistantGoalActivation activation,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.service.setGoalActivation(
        widget.spaceId,
        widget.conversationId,
        activation,
      );
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('目标与工作清单'),
    content: SizedBox(
      width: 620,
      height: 500,
      // 读取中与内容之间交叉淡入，切换到有数据时不整块瞬换。
      child: NotemarkFadeSwitcher(
        alignment: Alignment.topCenter,
        child: KeyedSubtree(
          key: ValueKey<String>(_loading ? 'goal-loading' : 'goal-content'),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : NotemarkScrollbar(
                  child: SingleChildScrollView(
                    // 内容与滚动区外缘留出滚动条间距，拇指贴在外缘绘制。
                    padding: const EdgeInsets.only(right: AppScrollbar.gap),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        // 错误提示按行展开收起，重试后不留残余高度。
                        NotemarkAnimatedExpand(
                          expanded: _error != null,
                          duration: AppDuration.fast,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              _error ?? '',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        ),
                        if (_worklist != null) ...<Widget>[
                          Text(
                            '当前工作清单',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          for (final AssistantWorkItem step in _worklist!.items)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: switch (step.status) {
                                AssistantWorkStatus.completed =>
                                  const LucideIcon('circle-check'),
                                AssistantWorkStatus.inProgress =>
                                  const LucideIcon('clock'),
                                AssistantWorkStatus.pending => const LucideIcon(
                                  'circle',
                                ),
                              },
                              title: Text(step.title),
                              subtitle: Text(switch (step.status) {
                                AssistantWorkStatus.completed => '已完成',
                                AssistantWorkStatus.inProgress => '进行中',
                                AssistantWorkStatus.pending => '待处理',
                              }),
                            ),
                          const Divider(),
                        ],
                        for (final AssistantGoal goal in _goals)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Text(
                                    goal.title,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleSmall,
                                  ),
                                  if (goal.description.isNotEmpty)
                                    Text(goal.description),
                                  Text(switch (goal.status) {
                                    AssistantGoalStatus.active => '进行中',
                                    AssistantGoalStatus.paused => '已暂停',
                                    AssistantGoalStatus.blocked => '已阻塞',
                                    AssistantGoalStatus.completed => '已完成',
                                    AssistantGoalStatus.abandoned => '已放弃',
                                  }),
                                  Text(
                                    '自动续轮：${goal.isArmed ? '已开启' : '已暂停'}'
                                    ' · 轮次 ${goal.roundsStarted}/${goal.maxGoalRounds}',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                  if (goal.blockedReason.isNotEmpty)
                                    Text(
                                      goal.blockedReason,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.error,
                                          ),
                                    ),
                                  if (goal.status ==
                                          AssistantGoalStatus.active ||
                                      goal.status ==
                                          AssistantGoalStatus.paused ||
                                      goal.status ==
                                          AssistantGoalStatus.blocked)
                                    Wrap(
                                      spacing: 8,
                                      children: <Widget>[
                                        TextButton(
                                          onPressed: _busy
                                              ? null
                                              : () => _status(
                                                  goal,
                                                  goal.isActive
                                                      ? AssistantGoalStatus
                                                            .paused
                                                      : AssistantGoalStatus
                                                            .active,
                                                ),
                                          child: Text(
                                            goal.isActive ? '暂停' : '恢复',
                                          ),
                                        ),
                                        if (goal.isActive)
                                          TextButton(
                                            key: ValueKey<String>(
                                              'goal-activation-${goal.id}',
                                            ),
                                            onPressed: _busy
                                                ? null
                                                : () => _activation(
                                                    goal,
                                                    goal.isArmed
                                                        ? AssistantGoalActivation
                                                              .disarmed
                                                        : AssistantGoalActivation
                                                              .armed,
                                                  ),
                                            child: Text(
                                              goal.isArmed
                                                  ? '暂停自动续轮'
                                                  : '恢复自动续轮',
                                            ),
                                          ),
                                        if (goal.isActive)
                                          TextButton(
                                            onPressed: _busy || widget.running
                                                ? null
                                                : () => Navigator.pop(
                                                    context,
                                                    true,
                                                  ),
                                            child: const Text('继续执行'),
                                          ),
                                        TextButton(
                                          onPressed: _busy
                                              ? null
                                              : () => _status(
                                                  goal,
                                                  AssistantGoalStatus.completed,
                                                ),
                                          child: const Text('标记完成'),
                                        ),
                                        TextButton(
                                          onPressed: _busy
                                              ? null
                                              : () => _status(
                                                  goal,
                                                  AssistantGoalStatus.abandoned,
                                                ),
                                          child: const Text('放弃'),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                          ),
                        if (!_goals.any(
                          (AssistantGoal goal) => goal.isActive,
                        )) ...<Widget>[
                          const SizedBox(height: 12),
                          TextField(
                            controller: _title,
                            decoration: const InputDecoration(
                              labelText: '新目标标题',
                            ),
                          ),
                          const SizedBox(height: 8),
                          NotemarkTextArea(
                            controller: _description,
                            maxLines: 3,
                            decoration: const InputDecoration(
                              labelText: '完成要求（可选）',
                            ),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: FilledButton.tonal(
                              onPressed: _busy ? null : _create,
                              child: const Text('创建目标'),
                            ),
                          ),
                        ],
                        if (_worklist == null && _goals.isEmpty)
                          const Padding(
                            padding: EdgeInsets.only(top: 12),
                            child: Text('暂无目标或计划。普通对话不会自动开启目标。'),
                          ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    ),
    actions: <Widget>[
      TextButton(onPressed: _busy ? null : _load, child: const Text('刷新')),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}
