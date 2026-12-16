import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_disclosure.dart';
import 'assistant_service.dart';

/// 输入框上方的只读工作清单，收起时仍显示当前步骤与完成数。
class AssistantWorklistCard extends StatefulWidget {
  /// 直接给定清单（用于测试与静态展示）。
  const AssistantWorklistCard({
    super.key,
    this.worklist,
    this.onOpen,
    this.service,
    this.spaceId,
    this.conversationId,
    this.refreshKey,
  });

  final AssistantWorklist? worklist;

  /// 独立打开「目标与工作清单」面板，标题始终在原地展开或收起。
  final VoidCallback? onOpen;

  /// 自加载所需参数：三者齐全时组件自行读取清单。
  final AssistantService? service;
  final String? spaceId;
  final String? conversationId;

  /// 变化时重新读取清单；通常传消息数或内容版本。
  final Object? refreshKey;

  @override
  State<AssistantWorklistCard> createState() => _AssistantWorklistCardState();
}

class _AssistantWorklistCardState extends State<AssistantWorklistCard> {
  bool _expanded = false;
  AssistantWorklist? _loaded;
  int _generation = 0;
  StreamSubscription<void>? _changes;
  final ScrollController _scroll = ScrollController();

  AssistantWorklist? get _effective =>
      widget.service != null ? _loaded : widget.worklist;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant AssistantWorklistCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service ||
        widget.spaceId != oldWidget.spaceId ||
        widget.conversationId != oldWidget.conversationId) {
      _generation++;
      _loaded = null;
      _expanded = false;
      _subscribe();
    } else if (widget.refreshKey != oldWidget.refreshKey) {
      _load();
    }
  }

  @override
  void dispose() {
    _changes?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _subscribe() {
    _changes?.cancel();
    final service = widget.service;
    final spaceId = widget.spaceId;
    final conversationId = widget.conversationId;
    if (service == null || spaceId == null || conversationId == null) return;
    _changes = service
        .worklistChanges(spaceId, conversationId)
        .listen((_) => _load());
    _load();
  }

  Future<void> _load() async {
    final AssistantService? service = widget.service;
    final String? spaceId = widget.spaceId;
    final String? conversationId = widget.conversationId;
    if (service == null || spaceId == null || conversationId == null) return;
    final int generation = ++_generation;
    try {
      final AssistantWorklist? worklist = await service.readWorklist(
        spaceId,
        conversationId,
      );
      if (!mounted || generation != _generation) return;
      setState(() => _loaded = worklist);
    } on Object {
      // 读取失败保持原样，不打断对话。
    }
  }

  Widget _header(TextStyle style, int done, int total, String? current) {
    final scheme = Theme.of(context).colorScheme;
    final count = '$done/$total';
    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: true,
            expanded: _expanded,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 5,
                ),
                child: Row(
                  children: [
                    _ProgressRing(done: done, total: total),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              '工作清单',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style.copyWith(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          NotemarkFadeSwitcher(
                            duration: AppDuration.fast,
                            slideOffset: 0.18,
                            child: Text(
                              count,
                              key: ValueKey(count),
                              style: style.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          if (!_expanded && current != null) ...[
                            const SizedBox(width: AppSpacing.sm),
                            Flexible(
                              flex: 2,
                              child: Text(
                                current,
                                style: style,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    NotemarkChevron(
                      expanded: _expanded,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.onOpen != null)
          IconButton(
            tooltip: '打开目标与工作清单',
            onPressed: widget.onOpen,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
            icon: LucideIcon(
              'external-link',
              size: 14,
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _effective?.items;
    if (items == null || items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final done = items
        .where((item) => item.status == AssistantWorkStatus.completed)
        .length;
    final active = items.indexWhere(
      (item) => item.status == AssistantWorkStatus.inProgress,
    );
    final current = active < 0 ? null : items[active].title;
    final style = (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontSize: AppTextSize.callout,
      height: 1.45,
      color: scheme.onSurfaceVariant,
    );

    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(3, 0, 3, 4),
        child: Material(
          color: _expanded ? context.surfaces.subtle : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(style, done, items.length, current),
                AssistantDisclosure(
                  expanded: _expanded,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.min(
                        168,
                        MediaQuery.sizeOf(context).height * 0.24,
                      ),
                    ),
                    child: NotemarkScrollbar(
                      controller: _scroll,
                      child: SingleChildScrollView(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.md,
                          0,
                          AppSpacing.lg,
                          AppSpacing.sm,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final item in items)
                              _StepRow(item: item, style: style),
                          ],
                        ),
                      ),
                    ),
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

class _ProgressRing extends StatelessWidget {
  const _ProgressRing({required this.done, required this.total});

  final int done;
  final int total;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: 16,
        child: TweenAnimationBuilder<double>(
          duration: AppMotion.of(context, AppDuration.slow),
          curve: AppDuration.easeStandard,
          tween: Tween<double>(end: done / total),
          builder: (context, value, child) => value == 1
              ? LucideIcon('circle-check', size: 16, color: scheme.tertiary)
              : CircularProgressIndicator(
                  value: value,
                  strokeWidth: 2,
                  strokeCap: StrokeCap.round,
                  color: scheme.primary,
                  backgroundColor: scheme.onSurface.withValues(alpha: 0.16),
                  padding: const EdgeInsets.all(1.5),
                ),
        ),
      ),
    );
  }
}

class _StepRow extends StatefulWidget {
  const _StepRow({required this.item, required this.style});

  final AssistantWorkItem item;
  final TextStyle style;

  @override
  State<_StepRow> createState() => _StepRowState();
}

class _StepRowState extends State<_StepRow> {
  bool get _active => widget.item.status == AssistantWorkStatus.inProgress;

  @override
  void initState() {
    super.initState();
    if (_active) _showActiveRow(animate: false);
  }

  @override
  void didUpdateWidget(covariant _StepRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_active && widget.item.status != oldWidget.item.status) {
      _showActiveRow(animate: true);
    }
  }

  // 只滚动清单内部，避免切换步骤时牵动外层聊天记录。
  void _showActiveRow({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_active) return;
      Scrollable.of(context).position.ensureVisible(
        context.findRenderObject()!,
        alignment: 0.5,
        duration: animate
            ? AppMotion.of(context, AppDuration.normal)
            : Duration.zero,
        curve: AppDuration.easeStandard,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final style = widget.style;
    final scheme = Theme.of(context).colorScheme;
    final status = switch (item.status) {
      AssistantWorkStatus.completed => '已完成',
      AssistantWorkStatus.inProgress => '进行中',
      AssistantWorkStatus.pending => '待处理',
    };
    final bool done = item.status == AssistantWorkStatus.completed;
    final color = _active ? scheme.onSurface : scheme.onSurfaceVariant;
    return Semantics(
      label: '$status，${item.title}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 16,
              height:
                  MediaQuery.textScalerOf(context).scale(style.fontSize!) *
                  style.height!,
              child: Center(
                child: NotemarkFadeSwitcher(
                  duration: AppDuration.fast,
                  alignment: Alignment.center,
                  child: Stack(
                    key: ValueKey(item.status),
                    alignment: Alignment.center,
                    children: [
                      LucideIcon(
                        done ? 'circle-check' : 'circle',
                        size: 15,
                        color: _active
                            ? color
                            : color.withValues(alpha: done ? 0.9 : 0.58),
                      ),
                      if (_active)
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AnimatedDefaultTextStyle(
                duration: AppMotion.of(context, AppDuration.normal),
                curve: AppDuration.easeStandard,
                style: style.copyWith(
                  color: color,
                  fontWeight: _active ? FontWeight.w500 : FontWeight.w400,
                  decoration: done
                      ? TextDecoration.lineThrough
                      : TextDecoration.none,
                  decorationColor: color.withValues(alpha: 0.58),
                ),
                child: Text(item.title),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
