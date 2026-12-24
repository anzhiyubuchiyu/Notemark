part of 'assistant_analysis_group.dart';

/// 终端批次：与「查看图片」同款的摘要行，默认折叠。
///
/// 摘要行只说明这一批有多少条终端命令；展开后交给子行展示每条输入、
/// 执行状态与读屏结果。批次不建立自己的滚动视口，内容随消息列表滚动，
/// 避免正文右侧同时出现多个滑动条。
class _TerminalBatch extends StatefulWidget {
  const _TerminalBatch({
    super.key,
    required this.batchKey,
    required this.steps,
  });

  final String batchKey;
  final List<AssistantTimelineEntry> steps;

  @override
  State<_TerminalBatch> createState() => _TerminalBatchState();
}

class _TerminalBatchState extends State<_TerminalBatch> {
  /// 单次展开最多构建的步骤数。终端批次可能由 codemode 脚本产生上百条
  /// 子命令，全部交给 Column 构建会把一次展开变成漫长的布局与绘制。
  /// 首批只构建这么多，其余按同样数量分批追加。
  static const int _pageSize = 50;

  final _rows = <int, _AssistantAnalysisStep>{};
  bool _localExpanded = false;
  int _visibleCount = _pageSize;

  /// 会话级展开状态表；没有作用域时为 null。
  AssistantAnalysisExpansion? _expansion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _expansion = AssistantAnalysisExpansionScope.maybeOf(context);
  }

  @override
  void didUpdateWidget(covariant _TerminalBatch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.batchKey != widget.batchKey) {
      _rows.clear();
      _visibleCount = _pageSize;
    } else if (_visibleCount > widget.steps.length) {
      _visibleCount = widget.steps.length;
    }
  }

  void _toggleExpanded() {
    final bool expanded =
        _expansion?.expandedOf(widget.batchKey) ?? _localExpanded;
    final bool next = !expanded;
    setState(() {
      _localExpanded = next;
      if (!next) {
        _visibleCount = _pageSize;
        _rows.clear();
      }
    });
    _expansion?.record(widget.batchKey, expanded: next);
  }

  Widget _row(BuildContext context, int index) {
    final step = widget.steps[index];
    final old = _rows[index];
    if (old != null && identical(old.entry, step)) return old;
    final key = '${widget.batchKey}:${step.activity!.toolCallId}';
    return _rows[index] = _AssistantAnalysisStep(
      key: ValueKey(key),
      entry: step,
      stepKey: key,
      batchIndex: index + 1,
    );
  }

  @override
  Widget build(BuildContext context) {
    final expanded = _expansion?.expandedOf(widget.batchKey) ?? _localExpanded;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextStyle style = (theme.textTheme.bodyMedium ?? const TextStyle())
        .copyWith(
          fontSize: AppBodyFontSize.maybeOf(context) ?? AppTextSize.body,
          height: 1.35,
          color: scheme.onSurface,
        );
    final int visible = _visibleCount < widget.steps.length
        ? _visibleCount
        : widget.steps.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SelectionContainer.disabled(
          child: Semantics(
            expanded: expanded,
            button: true,
            child: NotemarkInteractive(
              onTap: _toggleExpanded,
              builder: (context, state) {
                final color = Color.lerp(
                  scheme.onSurfaceVariant,
                  scheme.onSurface,
                  expanded || state.focused ? 1 : state.hover,
                )!;
                return Container(
                  constraints: const BoxConstraints(
                    minHeight: AppControlHeight.regular,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(
                      alpha: 0.055 * state.press,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    border: state.focused
                        ? Border.all(
                            color: scheme.primary,
                            strokeAlign: BorderSide.strokeAlignOutside,
                          )
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      LucideIcon('terminal', size: 15, color: color),
                      const SizedBox(width: AppSpacing.xs + 2),
                      Flexible(
                        child: Text(
                          '终端批次 · ${widget.steps.length} 条命令',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style.copyWith(color: color),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      NotemarkChevron(
                        expanded: expanded,
                        size: 14,
                        color: color,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        AssistantDisclosure(
          expanded: expanded,
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              top: AppSpacing.xs,
            ),
            // 批次只负责分组，不再套第二层滚动视口：展开后的终端步骤
            // 跟随消息列表一起滚动，避免正文右侧出现并列的滑动条。
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (int index = 0; index < visible; index++)
                  _row(context, index),
                if (visible < widget.steps.length)
                  _AnalysisNavRow(
                    onTap: () => setState(() => _visibleCount += _pageSize),
                    child: SizedBox(
                      height: AppControlHeight.small,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        child: Row(
                          children: <Widget>[
                            LucideIcon(
                              'chevron-down',
                              size: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Text(
                              '加载更多 · 剩余 ${widget.steps.length - visible} 条',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
