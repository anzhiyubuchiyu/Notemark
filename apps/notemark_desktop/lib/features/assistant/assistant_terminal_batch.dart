part of 'assistant_analysis_group.dart';

/// 终端批次默认展开：每条输入、执行状态、原始输出与读屏结果都留在子行里。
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
  final _scroll = ScrollController();
  final _rows = <int, _AssistantAnalysisStep>{};
  bool _localExpanded = true;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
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
    final expansion = AssistantAnalysisExpansionScope.maybeOf(context);
    final expanded = expansion?.expandedOf(widget.batchKey) ?? _localExpanded;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SelectionContainer.disabled(
          child: _AnalysisNavRow(
            onTap: () => setState(() {
              _localExpanded = !expanded;
              expansion?.record(widget.batchKey, expanded: !expanded);
            }),
            child: SizedBox(
              height: AppControlHeight.small,
              child: Row(
                children: <Widget>[
                  LucideIcon(
                    expanded ? 'chevron-down' : 'chevron-right',
                    size: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  LucideIcon('terminal', size: 13, color: scheme.onSurface),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      '终端批次 · ${widget.steps.length} 条命令',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.md),
            // 批次共用一个有界视口。追加分块不再把整个消息列表不断向下推。
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: Scrollbar(
                controller: _scroll,
                child: ListView.builder(
                  controller: _scroll,
                  primary: false,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: widget.steps.length,
                  itemBuilder: _row,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
