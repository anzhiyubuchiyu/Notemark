import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'editor_tab_strip.dart';
import 'workbench_controller.dart';
import 'workbench_page_keys.dart';
import 'workbench_page_registry.dart';

/// 工作台分区容器：左右、上下分区可嵌套，每个分区拥有独立标签和页面栈。
class EditorColumnsLayout extends ConsumerWidget {
  const EditorColumnsLayout({super.key, this.hasDocumentListPanel = false});

  final bool hasDocumentListPanel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final WorkbenchSession session = ref.watch(workbenchTabsProvider);
    // 关闭的标签不再保留页面 key，避免注册表随会话增长。
    ref.read(workbenchPageKeysProvider).retainOnly(<String>{
      for (final WorkbenchColumn column in session.columns)
        for (final WorkbenchTab tab in column.tabs) tab.id,
    });
    final WorkbenchLayoutNode root = session.effectiveLayout;
    final Widget panes = _SplitPane(
      node: root,
      path: const <int>[],
      hasDocumentListPanel: hasDocumentListPanel,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = math.max(
          constraints.maxWidth,
          _minimumExtent(root, Axis.horizontal),
        );
        final double height = math.max(
          constraints.maxHeight,
          _minimumExtent(root, Axis.vertical),
        );
        Widget result = SizedBox(width: width, height: height, child: panes);
        if (width > constraints.maxWidth) {
          result = SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: result,
          );
        }
        if (height > constraints.maxHeight) {
          // 纵向滚动区是最外层：贴边一条拇指，内容右侧让出滚动条间距，
          // 拇指不压住最右分区。
          result = NotemarkScrollbar(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(right: AppScrollbar.gap),
              child: result,
            ),
          );
        }
        return result;
      },
    );
  }
}

const double _splitHandleExtent = 7;

double _minimumExtent(WorkbenchLayoutNode node, Axis axis) {
  if (node.isLeaf) return axis == Axis.horizontal ? AppLayout.editorMin : 160;
  final double leading = _minimumExtent(node.first!, axis);
  final double trailing = _minimumExtent(node.second!, axis);
  final bool sameAxis =
      (axis == Axis.horizontal) == (node.axis == WorkbenchSplitAxis.horizontal);
  return sameAxis
      ? leading + trailing + _splitHandleExtent
      : math.max(leading, trailing);
}

class _SplitPane extends ConsumerStatefulWidget {
  const _SplitPane({
    required this.node,
    required this.path,
    required this.hasDocumentListPanel,
  });

  final WorkbenchLayoutNode node;
  final List<int> path;
  final bool hasDocumentListPanel;

  @override
  ConsumerState<_SplitPane> createState() => _SplitPaneState();
}

class _SplitPaneState extends ConsumerState<_SplitPane> {
  final ValueNotifier<double?> _preview = ValueNotifier<double?>(null);
  double _dragStartExtent = 0;

  @override
  void didUpdateWidget(covariant _SplitPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.node.fraction != widget.node.fraction ||
        oldWidget.node.axis != widget.node.axis ||
        oldWidget.node.columnIds.join('/') != widget.node.columnIds.join('/')) {
      _preview.value = null;
    }
  }

  @override
  void dispose() {
    _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final WorkbenchLayoutNode node = widget.node;
    if (node.isLeaf) {
      final WorkbenchColumn? column = ref.watch(
        workbenchTabsProvider.select((session) {
          for (final column in session.columns) {
            if (column.id == node.columnId) return column;
          }
          return null;
        }),
      );
      if (column == null) return const SizedBox.shrink();
      return WorkbenchColumnView(
        key: ValueKey<String>('workbench-region-${column.id}'),
        column: column,
        hasDocumentListPanel: widget.hasDocumentListPanel,
      );
    }
    final Axis axis = node.axis == WorkbenchSplitAxis.horizontal
        ? Axis.horizontal
        : Axis.vertical;
    final Widget first = _SplitPane(
      node: node.first!,
      path: <int>[...widget.path, 0],
      hasDocumentListPanel: widget.hasDocumentListPanel,
    );
    final Widget second = _SplitPane(
      node: node.second!,
      path: <int>[...widget.path, 1],
      hasDocumentListPanel: widget.hasDocumentListPanel,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double available = math.max(
          0,
          (axis == Axis.horizontal
                  ? constraints.maxWidth
                  : constraints.maxHeight) -
              _splitHandleExtent,
        );
        final double minimumLeading = math.min(
          available,
          _minimumExtent(node.first!, axis),
        );
        final double maximumLeading = math.max(
          minimumLeading,
          available - _minimumExtent(node.second!, axis),
        );
        return ValueListenableBuilder<double?>(
          valueListenable: _preview,
          builder: (context, preview, child) {
            final double leadingExtent =
                (available * (preview ?? node.fraction)).clamp(
                  minimumLeading,
                  maximumLeading,
                );
            return Flex(
              direction: axis,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  width: axis == Axis.horizontal ? leadingExtent : null,
                  height: axis == Axis.vertical ? leadingExtent : null,
                  child: first,
                ),
                NotemarkResizeHandle(
                  key: ValueKey<String>(
                    'workbench-divider-${widget.path.join('-')}',
                  ),
                  axis: axis,
                  onStart: () => _dragStartExtent = leadingExtent,
                  onUpdate: (double delta) {
                    if (available <= 0) return;
                    _preview.value =
                        ((_dragStartExtent + delta).clamp(
                                  minimumLeading,
                                  maximumLeading,
                                ) /
                                available)
                            .clamp(0.1, 0.9);
                  },
                  onEnd: () {
                    final double? fraction = _preview.value;
                    if (fraction != null && fraction != node.fraction) {
                      ref
                          .read(workbenchTabsProvider.notifier)
                          .resizeSplit(widget.path, fraction);
                    }
                    _preview.value = null;
                  },
                  onCancel: () => _preview.value = null,
                  onReset: () => ref
                      .read(workbenchTabsProvider.notifier)
                      .resizeSplit(widget.path, 0.5),
                ),
                Expanded(child: second),
              ],
            );
          },
        );
      },
    );
  }
}

class WorkbenchColumnView extends ConsumerWidget {
  const WorkbenchColumnView({
    super.key,
    required this.column,
    this.hasDocumentListPanel = false,
  });

  final bool hasDocumentListPanel;

  final WorkbenchColumn column;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final WorkbenchSession session = ref.watch(workbenchTabsProvider);
    final bool active = session.activeColumnId == column.id;
    final int activeIndex = column.tabs.indexWhere(
      (WorkbenchTab tab) => tab.id == column.activeTabId,
    );
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) =>
          ref.read(workbenchTabsProvider.notifier).activateColumn(column.id),
      // 焦点指示：活动分栏四周描边高亮、非活动分栏降噪压暗；
      // 切换活动分栏时脉冲一次，提示“焦点落到这里”。
      child: _ColumnFocus(
        active: active && session.columns.length > 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            WorkbenchTabStrip(column: column, columnActive: active),
            Expanded(
              child: _ContentSplitTarget(
                column: column,
                child: column.tabs.isEmpty
                    ? const _EmptyColumn()
                    : _TabPages(
                        column: column,
                        activeIndex: activeIndex,
                        hasDocumentListPanel: hasDocumentListPanel,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 分栏焦点指示：仅用一圈描边标出当前活动分栏，不做压暗与脉冲。
///
/// 用 Stack 叠层绘制，不改变内容布局与命中：描边是 `IgnorePointer`，
/// 点击仍由外层 [Listener] 落到对应的 `activateColumn`。
class _ColumnFocus extends StatelessWidget {
  const _ColumnFocus({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Duration motion = AppMotion.of(context, AppDuration.fast);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        child,
        // 选中框：仅活动分栏显示，随活动切换淡入淡出。
        IgnorePointer(
          child: AnimatedContainer(
            duration: motion,
            curve: AppDuration.easeStandard,
            decoration: BoxDecoration(
              border: Border.all(
                color: active
                    ? scheme.primary.withValues(alpha: 0.42)
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 分栏内的标签页面栈：页面按需挂载，隐藏后保留状态并暂停视觉动画。
///
/// 页面外层使用按 tabId 注册的 [GlobalKey]（见 [WorkbenchPageKeys]）：
/// 重排标签时子列表按 key 复用元素，跨栏移动时元素被搬到新分栏，
/// 进行中的流式回复、输入内容与滚动位置均随页面保留。
///
/// 隐藏页面冻结布局尺寸，重新显示时适配当前分栏；稳定 key 直接落在 Stack
/// 子节点上，子列表顺序变化时不会把页面元素错配到别的标签上。
///
/// 切换活动标签时旧页与新页同时留在栈里做等量交叉淡化（透明度互补），
/// 不会先露出背景再让新页淡入；过渡结束旧页转回 offstage，状态不丢。
class _TabPages extends ConsumerStatefulWidget {
  const _TabPages({
    required this.column,
    required this.activeIndex,
    required this.hasDocumentListPanel,
  });

  final WorkbenchColumn column;
  final int activeIndex;
  final bool hasDocumentListPanel;

  @override
  ConsumerState<_TabPages> createState() => _TabPagesState();
}

class _TabPagesState extends ConsumerState<_TabPages>
    with SingleTickerProviderStateMixin {
  late final AnimationController _crossfade = AnimationController(
    vsync: this,
    duration: AppDuration.fast,
    value: 1,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _crossfade,
    curve: AppDuration.easeEnter,
  );

  /// 新页的透明度：0 → 1。
  late final Animation<double> _incoming = _curve;

  /// 只对位于上层的页面做透明度插值，底层保持不透明，避免过渡中露出背景。
  late final Animation<double> _outgoing = ReverseAnimation(_curve);

  /// 正在淡出的标签 id；为空表示没有进行中的切换。
  String? _outgoingTabId;

  @override
  void initState() {
    super.initState();
    _crossfade.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || _outgoingTabId == null) return;
    setState(() => _outgoingTabId = null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _crossfade
        ..stop()
        ..duration = Duration.zero
        ..value = 1;
    } else if (_crossfade.duration == Duration.zero) {
      _crossfade.duration = AppDuration.fast;
    }
  }

  @override
  void didUpdateWidget(covariant _TabPages oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String previousId = oldWidget.column.activeTabId;
    final String currentId = widget.column.activeTabId;
    if (previousId == currentId) return;
    // 关闭/移出标签时旧页已经不在本栏，直接切换，不留淡出残影。
    final bool outgoingExists = widget.column.tabs.any(
      (WorkbenchTab tab) => tab.id == previousId,
    );
    if (!outgoingExists || AppMotion.reduced(context)) {
      _outgoingTabId = null;
      _crossfade.value = 1;
      return;
    }
    _outgoingTabId = previousId;
    _crossfade.forward(from: 0);
  }

  @override
  void dispose() {
    _curve.dispose();
    _crossfade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final WorkbenchPageKeys keys = ref.watch(workbenchPageKeysProvider);
    // 活动标签下标失效（会话尚未规整）时改为显示第一个标签。
    final int visibleIndex = widget.activeIndex < 0 ? 0 : widget.activeIndex;
    final int outgoingIndex = _outgoingTabId == null
        ? -1
        : widget.column.tabs.indexWhere((tab) => tab.id == _outgoingTabId);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        for (int index = 0; index < widget.column.tabs.length; index += 1)
          KeyedSubtree(
            key: keys.keyFor(widget.column.tabs[index].id),
            child: _buildPage(
              tab: widget.column.tabs[index],
              index: index,
              visibleIndex: visibleIndex,
              outgoingIndex: outgoingIndex,
            ),
          ),
      ],
    );
  }

  Widget _buildPage({
    required WorkbenchTab tab,
    required int index,
    required int visibleIndex,
    required int outgoingIndex,
  }) {
    final bool active = index == visibleIndex;
    final bool outgoing = !active && index == outgoingIndex;
    // 透明度包装层常驻，过渡结束只换动画值：增删包装层会重建页面子树，
    // 输入焦点与滚动位置会跟着丢。
    final Animation<double> opacity = active && outgoingIndex >= 0 && index > outgoingIndex
        ? _incoming
        : outgoing && index > visibleIndex
        ? _outgoing
        : const AlwaysStoppedAnimation<double>(1);
    final Widget page = WorkbenchPageRegistry.build(
      tab.path,
      hasDocumentListPanel: widget.hasDocumentListPanel,
    );
    return NotemarkRetainedPage(
      visible: active || outgoing,
      child: FadeTransition(
        opacity: opacity,
        child: IgnorePointer(
          ignoring: !active,
          child: ExcludeSemantics(
            excluding: !active,
            // 只有当前活动标签接收外部拖放：隐藏标签仍挂在树上，平台广播的
            // 拖入事件会照常命中它们，文件就会落进看不见的笔记页。
            child: ExcludeFocus(
              excluding: !active,
              child: ColoredBox(
                color: context.surfaces.canvas,
                child: NotemarkDropAcceptance(accepted: active, child: page),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyColumn extends StatelessWidget {
  const _EmptyColumn();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const LucideIcon('columns-3', size: 28),
          const SizedBox(height: AppSpacing.md),
          Text(
            '空栏',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '从其他分栏拖入标签，或使用标签栏的「新建标签」。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 拖标签到编辑器内容区：释放后把标签移入该分栏并激活。
///
/// 新建分栏由标签条的分栏按钮完成；内容区只承载已有分栏之间的移动，
/// 空白分栏同样可以作为落点。
class _ContentSplitTarget extends ConsumerStatefulWidget {
  const _ContentSplitTarget({required this.column, required this.child});

  final WorkbenchColumn column;
  final Widget child;

  @override
  ConsumerState<_ContentSplitTarget> createState() =>
      _ContentSplitTargetState();
}

class _ContentSplitTargetState extends ConsumerState<_ContentSplitTarget> {
  bool _active = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return DragTarget<String>(
      onWillAcceptWithDetails: (DragTargetDetails<String> details) {
        final WorkbenchColumn? source = ref
            .read(workbenchTabsProvider)
            .columnOfTab(details.data);
        return source != null && source.id != widget.column.id;
      },
      onMove: (_) {
        if (!_active) setState(() => _active = true);
      },
      onLeave: (_) {
        if (_active) setState(() => _active = false);
      },
      onAcceptWithDetails: (DragTargetDetails<String> details) {
        setState(() => _active = false);
        _move(details.data);
      },
      builder: (BuildContext context, List<String?> candidates, _) => Stack(
        fit: StackFit.expand,
        children: <Widget>[
          widget.child,
          // 拖放提示遮罩常驻但默认透明：命中完全交给下层 DragTarget，
          // 进入与离开只在透明度上过渡，不改变拖放判定区域。
          Positioned.fill(
            child: IgnorePointer(
              ignoring: true,
              child: AnimatedOpacity(
                opacity: candidates.isNotEmpty && _active ? 1 : 0,
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeStandard,
                child: Container(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.08),
                    border: Border.all(
                      color: theme.colorScheme.primary.withValues(alpha: 0.6),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    widget.column.tabs.isEmpty ? '移入空白分栏' : '移到此分栏',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _move(String tabId) {
    final WorkbenchSession session = ref.read(workbenchTabsProvider);
    final WorkbenchColumn? source = session.columnOfTab(tabId);
    if (source == null || source.id == widget.column.id) return;
    ref
        .read(workbenchTabsProvider.notifier)
        .moveTab(
          tabId,
          targetColumnId: widget.column.id,
          targetIndex: widget.column.tabs.length,
        );
  }
}
