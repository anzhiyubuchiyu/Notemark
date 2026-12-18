import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_agent_detail_view.dart';
import 'assistant_service.dart';
import 'assistant_task_tree.dart';

/// 统一的 Agent 运行详情面板。
///
/// 普通子代理与团队成员共用同一份运行列表和同一个只读详情视图：
/// 左侧按运行状态列出本会话的后台运行，右侧展示选中运行的完整历史与实时流。
class AssistantAgentRunsPanel extends StatefulWidget {
  const AssistantAgentRunsPanel({
    super.key,
    required this.service,
    required this.spaceId,
    required this.conversationId,
    this.initialRunId,
    this.title = 'Agent 运行详情',
    this.workspaceDirectory,
    this.attachmentsDirectory,
  });

  final AssistantService service;
  final String spaceId;
  final String conversationId;
  final String? initialRunId;
  final String title;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  @override
  State<AssistantAgentRunsPanel> createState() =>
      _AssistantAgentRunsPanelState();
}

class _AssistantAgentRunsPanelState extends State<AssistantAgentRunsPanel> {
  String? _selected;
  StreamSubscription<String>? _sub;

  /// 注册表变更合并后的刷新节流：流式 token 会高频触发变更，直接 setState 会让
  /// 整个对话框（列表+详情）在每个 token 上重建，表现为闪烁与卡顿。这里把变更
  /// 合并为低频刷新，且仅在可见内容真正变化时才重建。
  static const Duration _refreshThrottle = Duration(milliseconds: 160);
  Timer? _refreshTimer;
  bool _refreshPending = false;
  String _listSignature = '';

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(covariant AssistantAgentRunsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service ||
        oldWidget.spaceId != widget.spaceId ||
        oldWidget.conversationId != widget.conversationId) {
      _selected = null;
      _sub?.cancel();
      _listen();
    }
  }

  void _listen() {
    // 注册表里通常只有本进程内的运行；先恢复持久化记录，旧会话也有详情可看。
    unawaited(
      widget.service
          .restoreSubAgents(widget.spaceId, widget.conversationId)
          .then((_) {
            if (!mounted) return;
            _listSignature = _signatureOf(_entries());
            setState(() {});
          }),
    );
    _sub = widget.service
        .subAgentRegistryFor(widget.spaceId)
        .summaryChanges
        .listen((id) {
          final owner = widget.service
              .subAgentRegistryFor(widget.spaceId)
              .conversationOf(id);
          if (owner != null && owner != widget.conversationId) return;
          _scheduleRefresh();
        });
  }

  void _scheduleRefresh() {
    if (!mounted || _refreshPending) return;
    _refreshPending = true;
    _refreshTimer = Timer(_refreshThrottle, () {
      _refreshPending = false;
      if (!mounted) return;
      final String signature = _signatureOf(_entries());
      if (signature == _listSignature) return;
      _listSignature = signature;
      setState(() {});
    });
  }

  /// 列表可见内容签名：只取会改变行文案的字段，耗时按秒取整，避免每帧重建。
  String _signatureOf(List<_AgentRunEntry> entries) => entries
      .map(
        (_AgentRunEntry entry) => <Object?>[
          entry.id,
          entry.name,
          entry.kind,
          entry.status,
          entry.summary,
          entry.toolCalls,
          entry.elapsedMs ~/ 1000,
          entry.currentTool,
          entry.error,
        ].join(':'),
      )
      .join(';');

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  List<_AgentRunEntry> _entries() {
    final AssistantSubAgentRegistry registry = widget.service
        .subAgentRegistryFor(widget.spaceId);
    final List<_AgentRunEntry> entries = <_AgentRunEntry>[];
    for (final String id in registry.idsFor(
      conversationId: widget.conversationId,
    )) {
      final String? runId = registry.runIdOf(id);
      if (runId == null) continue;
      final info = registry.runInfo(runId);
      if (info == null) continue;
      entries.add(
        _AgentRunEntry(
          id: runId,
          agentId: id,
          name: info['name'] as String? ?? id,
          kind: registry.kindOf(id),
          status: AssistantTaskStatus.fromRun(info),
          toolCalls: info['tool_calls'] as int? ?? 0,
          elapsedMs: registry.status(id)['elapsedMs'] as int? ?? 0,
          currentTool: info['current_tool'] as String? ?? '',
          summary: info['summary'] as String? ?? '',
          error: info['error'] as String? ?? '',
        ),
      );
    }
    entries.sort((_AgentRunEntry a, _AgentRunEntry b) {
      if (a.status.active != b.status.active) return a.status.active ? -1 : 1;
      if (a.kind != b.kind) {
        return a.kind == AssistantSubAgentKind.team ? -1 : 1;
      }
      return a.name.compareTo(b.name);
    });
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<_AgentRunEntry> entries = _entries();
    // 选中优先级：用户已选 > 外部指定的 initialRunId > 第一条。不把回退结果
    // 写回 _selected：持久化历史异步恢复后，initialRunId 仍能重新命中，避免
    // 首帧 entries 尚未包含目标 run 时被草率地选成第一条。
    final String? initial = widget.initialRunId;
    final String? prefer =
        _selected ??
        (initial == null
            ? null
            : widget.service
                      .subAgentRegistryFor(widget.spaceId)
                      .runInfo(initial)?['agent_id']
                  as String?);
    _AgentRunEntry? selected;
    if (prefer != null) {
      for (final _AgentRunEntry entry in entries) {
        if (entry.agentId == prefer) {
          selected = entry;
          break;
        }
      }
    }
    selected ??= entries.isNotEmpty ? entries.first : null;
    return AlertDialog(
      title: Row(
        children: <Widget>[
          IconTheme(
            data: IconThemeData(size: 18, color: theme.colorScheme.primary),
            child: const LucideIcon('bot'),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(widget.title)),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
            icon: const LucideIcon('x', size: 16),
          ),
        ],
      ),
      content: SizedBox(
        width: 780,
        height: math.min(720, MediaQuery.sizeOf(context).height * 0.78),
        child: entries.isEmpty
            ? NotemarkEmptyState(
                compact: true,
                icon: const LucideIcon('bot'),
                title: '本会话暂无后台运行记录。',
                message: '子代理与团队成员的运行会出现在这里，选中一项查看其只读详情。',
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final list = RepaintBoundary(
                    child: _runList(theme, entries, selected!),
                  );
                  final detail = RepaintBoundary(
                    child: _runDetail(theme, selected),
                  );
                  if (constraints.maxWidth < 560) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: math.min(128, constraints.maxHeight * 0.27),
                          child: list,
                        ),
                        const Divider(height: 1),
                        Expanded(child: detail),
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SizedBox(width: 220, child: list),
                      const VerticalDivider(width: 1),
                      Expanded(child: detail),
                    ],
                  );
                },
              ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _runList(
    ThemeData theme,
    List<_AgentRunEntry> entries,
    _AgentRunEntry selected,
  ) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      itemCount: entries.length,
      itemBuilder: (BuildContext context, int index) {
        final _AgentRunEntry entry = entries[index];
        return _AgentRunRow(
          entry: entry,
          selected: entry.id == selected.id,
          onTap: () => setState(() => _selected = entry.agentId),
        );
      },
    );
  }

  Widget _runDetail(ThemeData theme, _AgentRunEntry entry) {
    final ColorScheme scheme = theme.colorScheme;
    final Color statusColor = entry.status.color(theme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            AppSpacing.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _KindChip(kind: entry.kind),
                ],
              ),
              Text(
                '最近运行：${entry.status.label} · ${entry.toolCalls} 次工具 · ${formatElapsed(entry.elapsedMs)}',
                style: theme.textTheme.labelSmall?.copyWith(color: statusColor),
              ),
              Tooltip(
                message: '成员 ID：${entry.agentId}\n运行 ID：${entry.id}',
                child: Text(
                  '运行 ID：${entry.id}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: AssistantAgentDetailView(
            // 每次运行的展开选择各自独立：换选中项时重建整个详情状态。
            key: ValueKey<String>('agent-detail-${entry.id}'),
            service: widget.service,
            conversationId: widget.conversationId,
            runId: entry.id,
            spaceId: widget.spaceId,
            compact: true,
            workspaceDirectory: widget.workspaceDirectory,
            attachmentsDirectory: widget.attachmentsDirectory,
          ),
        ),
      ],
    );
  }
}

/// 一次后台运行的列表快照。
class _AgentRunEntry {
  const _AgentRunEntry({
    required this.id,
    required this.name,
    required this.kind,
    required this.agentId,
    required this.status,
    required this.toolCalls,
    required this.elapsedMs,
    required this.currentTool,
    required this.summary,
    required this.error,
  });

  final String id;
  final String name;
  final AssistantSubAgentKind kind;
  final String agentId;
  final AssistantTaskStatus status;
  final int toolCalls;
  final int elapsedMs;
  final String currentTool;
  final String summary;
  final String error;

  String get subtitle {
    if (status == AssistantTaskStatus.running && currentTool.isNotEmpty) {
      return '正在调用 $currentTool';
    }
    final text = error.isEmpty ? summary : error;
    return text.isEmpty ? status.label : '${status.label} · $text';
  }
}

/// 左侧运行行：状态点 + 名称/类型 + 当前动作与用量。
class _AgentRunRow extends StatelessWidget {
  const _AgentRunRow({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final _AgentRunEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color statusColor = entry.status.color(theme);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      child: Material(
        color: selected
            ? AppSelectionStyle.rowBackground(context)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          side: BorderSide(
            color: selected
                ? AppSelectionStyle.rowBorder(context)
                : Colors.transparent,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs + 1,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: statusColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurface,
                              ),
                            ),
                          ),
                          _KindChip(kind: entry.kind, compact: true),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${entry.subtitle} · ${entry.toolCalls} 次工具',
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 运行类型标签：团队与普通子代理一眼可分。
class _KindChip extends StatelessWidget {
  const _KindChip({required this.kind, this.compact = false});

  final AssistantSubAgentKind kind;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool team = kind == AssistantSubAgentKind.team;
    final Color color = team
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Text(
        team ? '团队' : '子代理',
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontSize: compact ? 9 : 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
