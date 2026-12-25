import '../shell/desktop_destinations.dart';
import '../shell/desktop_navigation_controller.dart';
import 'dart:async';
import 'package:flutter/scheduler.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../files/local_file_providers.dart';
import '../assistant/assistant_run_activity.dart';

import 'unsaved_document_guard.dart';
import 'workbench_controller.dart';
import 'workbench_page_registry.dart';

/// 单个分栏顶部的标签条：分组、拖拽排序与跨栏移动。
class WorkbenchTabStrip extends ConsumerStatefulWidget {
  const WorkbenchTabStrip({
    super.key,
    required this.column,
    this.columnActive = true,
  });

  final WorkbenchColumn column;

  /// 本栏是否为当前聚焦分栏；非聚焦分栏的“本栏活动标签”只做弱提示。
  final bool columnActive;

  @override
  ConsumerState<WorkbenchTabStrip> createState() => _WorkbenchTabStripState();
}

final _tabDragPositionProvider = Provider<ValueNotifier<Offset?>>((ref) {
  final position = ValueNotifier<Offset?>(null);
  ref.onDispose(position.dispose);
  return position;
});

class _WorkbenchTabStripState extends ConsumerState<WorkbenchTabStrip>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();
  final Map<String, GlobalKey> _tabKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _groupKeys = <String, GlobalKey>{};
  late final ValueNotifier<Offset?> _dragPosition;
  late final Ticker _edgeScroll;
  Duration _lastTick = Duration.zero;
  double _scrollSpeed = 0;
  bool _canScrollBackward = false;
  bool _canScrollForward = false;

  @override
  void initState() {
    super.initState();
    _dragPosition = ref.read(_tabDragPositionProvider)
      ..addListener(_updateEdgeScroll);
    _edgeScroll = createTicker(_scrollAtEdge);
    _scrollController.addListener(_updateScrollButtons);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollButtons());
  }

  void _updateScrollButtons() {
    if (!mounted || !_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    final bool backward = position.pixels > position.minScrollExtent + 1;
    final bool forward = position.pixels < position.maxScrollExtent - 1;
    if (backward == _canScrollBackward && forward == _canScrollForward) {
      return;
    }
    setState(() {
      _canScrollBackward = backward;
      _canScrollForward = forward;
    });
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    final double target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    unawaited(
      _scrollController.animateTo(
        target,
        duration: AppMotion.of(context, AppDuration.normal),
        curve: AppDuration.easeStandard,
      ),
    );
  }

  /// 标签宽度在 120–232 之间按可用空间压缩；固定标签收缩为图标宽度。
  double _tabWidthFor(List<WorkbenchTab> tabs) {
    if (tabs.isEmpty) return 232;
    final int pinned = tabs.where((WorkbenchTab tab) => tab.pinned).length;
    final int flexible = tabs.length - pinned;
    if (flexible <= 0) return 232;
    final double window = MediaQuery.sizeOf(context).width;
    final double columns = ref
        .read(workbenchTabsProvider)
        .columns
        .length
        .clamp(1, WorkbenchSession.maxColumns)
        .toDouble();
    final double estimated = (window - 460) / columns;
    final double usable = estimated - pinned * 44;
    return (usable / flexible).clamp(120, 232).toDouble();
  }

  void _updateEdgeScroll() {
    final Offset? pointer = _dragPosition.value;
    final RenderBox? box =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    _scrollSpeed = 0;
    if (pointer != null &&
        box != null &&
        box.hasSize &&
        _scrollController.hasClients) {
      final Offset local = box.globalToLocal(pointer);
      if (local.dy >= -24 &&
          local.dy <= box.size.height + 24 &&
          local.dx >= -24 &&
          local.dx <= box.size.width + 24) {
        const double edge = 48;
        if (local.dx < edge) {
          _scrollSpeed = -600 * ((edge - local.dx) / edge).clamp(0, 1);
        } else if (local.dx > box.size.width - edge) {
          _scrollSpeed =
              600 * ((local.dx - box.size.width + edge) / edge).clamp(0, 1);
        }
      }
    }
    if (_scrollSpeed != 0 && !_edgeScroll.isActive) {
      _lastTick = Duration.zero;
      _edgeScroll.start();
    } else if (_scrollSpeed == 0) {
      _edgeScroll.stop();
    }
  }

  void _scrollAtEdge(Duration elapsed) {
    final double seconds = ((elapsed - _lastTick).inMicroseconds / 1000000)
        .clamp(0, .05);
    _lastTick = elapsed;
    if (!_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    final double next = (position.pixels + _scrollSpeed * seconds).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels && seconds > 0) {
      _edgeScroll.stop();
    } else if (next != position.pixels) {
      _scrollController.jumpTo(next);
    }
  }

  /// 释放时按当前布局求落点，边缘滚动后仍使用指针下的新标签位置。
  void _acceptTab(DragTargetDetails<String> details) {
    final controller = ref.read(workbenchTabsProvider.notifier);
    final session = ref.read(workbenchTabsProvider);
    for (final group in session.groups) {
      final box =
          _groupKeys[group.id]?.currentContext?.findRenderObject()
              as RenderBox?;
      if (box != null &&
          box.hasSize &&
          (box.localToGlobal(Offset.zero) & box.size).contains(
            details.offset,
          )) {
        controller.assignTabToGroup(details.data, group.id);
        return;
      }
    }
    int index = widget.column.tabs.length;
    for (int i = 0; i < widget.column.tabs.length; i++) {
      final box =
          _tabKeys[widget.column.tabs[i].id]?.currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (details.offset.dx < rect.center.dx) {
        index = i;
        break;
      }
    }
    controller.moveTab(
      details.data,
      targetColumnId: widget.column.id,
      targetIndex: index,
    );
  }

  @override
  void dispose() {
    _dragPosition.removeListener(_updateEdgeScroll);
    _scrollController.removeListener(_updateScrollButtons);
    _edgeScroll.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 纵向滚轮驱动横向标签滚动，与桌面编辑器的习惯一致。
  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) {
      return;
    }
    final ScrollPosition position = _scrollController.position;
    if (position.maxScrollExtent <= 0) {
      return;
    }
    final double delta = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    final double target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target != position.pixels) {
      _scrollController.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final WorkbenchSession session = ref.watch(workbenchTabsProvider);
    final WorkbenchColumn column = widget.column;
    final List<Widget> children = <Widget>[];
    final Set<String> renderedGroups = <String>{};
    final double tabWidth = _tabWidthFor(column.tabs);

    for (int index = 0; index < column.tabs.length; index += 1) {
      final WorkbenchTab tab = column.tabs[index];
      final WorkbenchTabGroup? group = session.groupById(tab.groupId);
      if (group != null) {
        if (!renderedGroups.contains(group.id)) {
          renderedGroups.add(group.id);
          children.add(
            _GroupHeader(
              key: _groupKeys.putIfAbsent(group.id, GlobalKey.new),
              onDrop: _acceptTab,
              group: group,
              count: column.tabs
                  .where((WorkbenchTab item) => item.groupId == group.id)
                  .length,
            ),
          );
        }
        if (group.collapsed && column.activeTabId != tab.id) {
          continue;
        }
      }
      children.add(_DropZone(onDrop: _acceptTab));
      children.add(
        KeyedSubtree(
          key: _tabKeys.putIfAbsent(tab.id, GlobalKey.new),
          child: _TabChip(
            key: ValueKey<String>('workbench-tab-${tab.id}'),
            onDrop: _acceptTab,
            tab: tab,
            index: index,
            columnId: column.id,
            width: tab.pinned ? 44 : tabWidth,
            // 本栏活动标签始终可辨；只有聚焦分栏的活动标签用强高亮，
            // 非聚焦分栏的活动标签退为弱提示，避免多栏都“看起来被选中”。
            active: column.activeTabId == tab.id,
            columnActive: widget.columnActive,
            groupColor: group == null ? null : Color(group.colorValue),
          ),
        ),
      );
    }
    children.add(_DropZone(onDrop: _acceptTab));

    // 单一首页标签时标签条退化为空白工具行：只保留右侧动作，不加分割线。
    final bool bareStrip =
        column.tabs.length == 1 &&
        column.tabs.single.kind == WorkbenchTabKind.dashboard;

    return Container(
      height: AppControlHeight.tabStrip,
      decoration: BoxDecoration(
        color: context.surfaces.canvas,
        border: bareStrip
            ? null
            : Border(
                bottom: BorderSide(
                  color: theme.colorScheme.onSurface.withValues(
                    alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
                  ),
                ),
              ),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: bareStrip
                ? const SizedBox.shrink()
                : Row(
                    children: <Widget>[
                      _ScrollArrowSlot(
                        visible: _canScrollBackward,
                        child: _ScrollArrow(
                          key: const ValueKey<String>('tab-scroll-left'),
                          icon: 'chevron-left',
                          tooltip: '向左滚动标签',
                          onTap: () => _scrollBy(-220),
                        ),
                      ),
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onSecondaryTapDown: (TapDownDetails details) =>
                              _showStripMenu(
                                context,
                                details.globalPosition,
                                column,
                              ),
                          child: Listener(
                            key: _viewportKey,
                            onPointerSignal: _handlePointerSignal,
                            child:
                                NotificationListener<ScrollMetricsNotification>(
                                  onNotification:
                                      (ScrollMetricsNotification notification) {
                                        WidgetsBinding.instance
                                            .addPostFrameCallback(
                                              (_) => _updateScrollButtons(),
                                            );
                                        return false;
                                      },
                                  child: SingleChildScrollView(
                                    controller: _scrollController,
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.sm,
                                    ),
                                    child: Row(children: children),
                                  ),
                                ),
                          ),
                        ),
                      ),
                      _ScrollArrowSlot(
                        visible: _canScrollForward,
                        child: _ScrollArrow(
                          key: const ValueKey<String>('tab-scroll-right'),
                          icon: 'chevron-right',
                          tooltip: '向右滚动标签',
                          onTap: () => _scrollBy(220),
                        ),
                      ),
                    ],
                  ),
          ),
          const SizedBox(width: AppSpacing.xs),
          if (!bareStrip) const _NewTabButton(),
          _StripAction(
            tooltip: '向右拆分',
            icon: 'panel-right',
            onPressed: session.columns.length < WorkbenchSession.maxColumns
                ? () => ref
                      .read(workbenchTabsProvider.notifier)
                      .splitColumnToNewColumn(column.id)
                : null,
          ),
          _StripAction(
            tooltip: '向下拆分',
            icon: 'rows-3',
            onPressed: session.columns.length < WorkbenchSession.maxColumns
                ? () => ref
                      .read(workbenchTabsProvider.notifier)
                      .splitColumnToNewColumn(
                        column.id,
                        axis: WorkbenchSplitAxis.vertical,
                      )
                : null,
          ),
          if (session.columns.length > 1)
            _StripAction(
              tooltip: '关闭当前分栏',
              icon: 'panel-right-close',
              onPressed: () => ref
                  .read(workbenchTabsProvider.notifier)
                  .closeColumn(column.id),
            ),
          if (!bareStrip)
            _StripAction(
              tooltip: '关闭全部标签',
              icon: 'trash-2',
              onPressed: () => _closeAllTabs(context, ref),
            ),
          const SizedBox(width: AppSpacing.xs),
        ],
      ),
    );
  }

  /// 标签条空白处的菜单：关闭范围与分栏操作。
  Future<void> _showStripMenu(
    BuildContext context,
    Offset position,
    WorkbenchColumn column,
  ) async {
    final WorkbenchSession session = ref.read(workbenchTabsProvider);
    final bool canSplit = session.columns.length < WorkbenchSession.maxColumns;
    final String? selected = await _showPopupMenu<String>(
      context,
      position,
      <PopupMenuEntry<String>>[
        const PopupMenuItem<String>(value: 'newTab', child: Text('新建工作台标签')),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'closeColumnTabs',
          enabled: column.tabs.isNotEmpty,
          child: const Text('关闭当前分栏全部标签'),
        ),
        PopupMenuItem<String>(
          value: 'closeAll',
          enabled: session.tabCount > 0,
          child: const Text('关闭全部标签'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'splitRight',
          enabled: canSplit,
          child: const Text('在右侧新建分栏'),
        ),
        PopupMenuItem<String>(
          value: 'splitDown',
          enabled: canSplit,
          child: const Text('在下方新建分栏'),
        ),
        if (session.columns.length > 1)
          const PopupMenuItem<String>(
            value: 'closeColumn',
            child: Text('关闭当前分栏'),
          ),
      ],
    );
    if (!context.mounted || selected == null) {
      return;
    }
    final WorkbenchTabsController controller = ref.read(
      workbenchTabsProvider.notifier,
    );
    if (selected == 'newTab') {
      _openPath(context, ref, AppRoutes.dashboard);
      return;
    }
    if (selected == 'closeColumnTabs') {
      await _closeTabs(context, ref, column.tabs);
      return;
    }
    if (selected == 'closeAll') {
      await _closeAllTabs(context, ref);
      return;
    }
    if (selected == 'splitRight' || selected == 'splitDown') {
      final bool created = controller.splitColumnToNewColumn(
        column.id,
        axis: selected == 'splitDown'
            ? WorkbenchSplitAxis.vertical
            : WorkbenchSplitAxis.horizontal,
      );
      if (!created) {
        _showMessage(context, '最多只能分三栏。');
      }
      return;
    }
    if (selected == 'closeColumn') {
      controller.closeColumn(column.id);
    }
  }
}

/// 关闭标签条上的全部标签：先确认未保存内容，再回到单栏工作台。
Future<void> _closeAllTabs(BuildContext context, WidgetRef ref) async {
  final WorkbenchSession session = ref.read(workbenchTabsProvider);
  final List<WorkbenchTab> all = <WorkbenchTab>[
    for (final WorkbenchColumn column in session.columns) ...column.tabs,
  ];
  if (all.isEmpty) {
    return;
  }
  if (!await confirmClosingDocuments(context, ref, all) || !context.mounted) {
    return;
  }
  ref.read(workbenchTabsProvider.notifier).closeAllTabs();
  releaseClosedDocumentEditors(ref, all);
  _navigateToActive(context, ref);
}

Future<void> _closeTabs(
  BuildContext context,
  WidgetRef ref,
  List<WorkbenchTab> tabs,
) async {
  if (tabs.isEmpty) {
    return;
  }
  if (!await confirmClosingDocuments(context, ref, tabs) || !context.mounted) {
    return;
  }
  final WorkbenchTabsController controller = ref.read(
    workbenchTabsProvider.notifier,
  );
  for (final WorkbenchTab tab in tabs) {
    controller.closeTab(tab.id);
  }
  releaseClosedDocumentEditors(ref, tabs);
  _navigateToActive(context, ref);
}

void _openPath(BuildContext context, WidgetRef ref, String path) {
  ref.read(workbenchTabsProvider.notifier).openPath(path);
  final GoRouter? router = GoRouter.maybeOf(context);
  if (router != null && router.state.uri.path != path) {
    router.go(path);
  }
}

void _navigateToActive(BuildContext context, WidgetRef ref) {
  final String? path = ref
      .read(workbenchTabsProvider)
      .activeColumn
      ?.activeTab
      ?.path;
  final GoRouter? router = GoRouter.maybeOf(context);
  if (path != null && router != null && router.state.uri.path != path) {
    router.go(path);
  }
}

Future<T?> _showPopupMenu<T>(
  BuildContext context,
  Offset position,
  List<PopupMenuEntry<T>> items,
) async {
  final RenderBox? overlay =
      Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) {
    return null;
  }
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromLTRB(
      position.dx,
      position.dy,
      overlay.size.width - position.dx,
      overlay.size.height - position.dy,
    ),
    items: items,
  );
}

class _StripAction extends StatelessWidget {
  const _StripAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final String icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
      onPressed: onPressed,
      icon: LucideIcon(icon, size: 15),
    );
  }
}

class _DropZone extends ConsumerWidget {
  const _DropZone({required this.onDrop});

  final DragTargetAcceptWithDetails<String> onDrop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    return DragTarget<String>(
      onWillAcceptWithDetails: (DragTargetDetails<String> details) =>
          details.data.isNotEmpty,
      onAcceptWithDetails: onDrop,
      builder:
          (
            BuildContext context,
            List<String?> candidates,
            List<dynamic> rejected,
          ) {
            final bool hovering = candidates.isNotEmpty;
            return AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              width: 4,
              height: AppControlHeight.sidebarRow,
              margin: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                color: hovering
                    ? theme.colorScheme.primary.withValues(alpha: 0.35)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(2),
              ),
            );
          },
    );
  }
}

/// 整个标签都可接收拖放，插入线覆盖绘制，不改变标签布局。
class _TabDropTarget extends ConsumerStatefulWidget {
  const _TabDropTarget({
    required this.onDrop,
    required this.columnId,
    required this.index,
    required this.tabId,
    required this.child,
  });
  final DragTargetAcceptWithDetails<String> onDrop;
  final String columnId, tabId;
  final int index;
  final Widget child;

  @override
  ConsumerState<_TabDropTarget> createState() => _TabDropTargetState();
}

class _TabDropTargetState extends ConsumerState<_TabDropTarget> {
  bool _after = false;

  bool _isAfter(Offset pointer) {
    final RenderBox box = context.findRenderObject()! as RenderBox;
    return box.globalToLocal(pointer).dx >= box.size.width / 2;
  }

  @override
  Widget build(BuildContext context) => DragTarget<String>(
    onWillAcceptWithDetails: (details) {
      _after = _isAfter(details.offset);
      return details.data != widget.tabId &&
          ref.read(workbenchTabsProvider).findTab(details.data) != null;
    },
    onMove: (details) {
      final bool after = _isAfter(details.offset);
      if (after != _after) setState(() => _after = after);
    },
    onAcceptWithDetails: widget.onDrop,
    builder: (context, candidates, rejected) => Stack(
      children: <Widget>[
        widget.child,
        if (candidates.isNotEmpty)
          Positioned(
            left: _after ? null : 0,
            right: _after ? 0 : null,
            top: 3,
            bottom: 3,
            // 落点线淡入并轻微伸缩，拖动经过时不硬切闪烁；用 AnimatedAlign
            // 让左右落点切换时平滑滑向新侧。
            child: IgnorePointer(
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: 1),
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeEnter,
                builder: (BuildContext context, double value, Widget? child) =>
                    Align(
                      alignment: Alignment.center,
                      child: FractionallySizedBox(
                        heightFactor: value,
                        child: Container(
                          width: 2,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary,
                            borderRadius: BorderRadius.circular(1),
                          ),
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

class _TabChip extends ConsumerWidget {
  const _TabChip({
    super.key,
    required this.onDrop,
    required this.index,
    required this.tab,
    required this.columnId,
    required this.width,
    required this.active,
    required this.columnActive,
    this.groupColor,
  });

  final DragTargetAcceptWithDetails<String> onDrop;
  final int index;
  final WorkbenchTab tab;
  final String columnId;
  final double width;
  final bool active;
  final bool columnActive;
  final Color? groupColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool dirty = _dirtyOf(ref);
    final Widget chip = _TabSurface(
      tab: tab,
      width: width,
      active: active,
      columnActive: columnActive,
      dirty: dirty,
      groupColor: groupColor,
      onTap: () => _activate(context, ref),
      onClose: () => _closeTabs(context, ref, <WorkbenchTab>[tab]),
      onMenu: (Offset position) => _showMenu(context, ref, position),
    );
    return _TabDropTarget(
      onDrop: onDrop,
      columnId: columnId,
      index: index,
      tabId: tab.id,
      child: _TabDraggable(
        data: tab.id,
        maxSimultaneousDrags: 1,
        rootOverlay: true,
        onDragStarted: NotemarkDragSession.beginDrag,
        onDragUpdate: (details) =>
            ref.read(_tabDragPositionProvider).value = details.globalPosition,
        onDragEnd: (_) {
          // 先清掉拖拽位置再结束会话：悬停区在会话结束时补发进入时，
          // _TabSurface 依据该位置判断自己是否仍处于拖拽中。
          ref.read(_tabDragPositionProvider).value = null;
          NotemarkDragSession.endDrag();
        },
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: Material(
          color: Colors.transparent,
          elevation: 0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: _TabSurface(
              tab: tab,
              width: width,
              active: true,
              columnActive: true,
              dirty: dirty,
              groupColor: groupColor,
              onTap: null,
              onClose: null,
              onMenu: null,
            ),
          ),
        ),
        childWhenDragging: Opacity(opacity: 0.35, child: chip),
        child: chip,
      ),
    );
  }

  bool _dirtyOf(WidgetRef ref) {
    final Uri? uri = Uri.tryParse(tab.path);
    if (uri == null) return false;
    final String path = uri.path;
    if (path.startsWith('${AppRoutes.documents}/')) {
      final List<String> segments = path
          .split('/')
          .where((String part) => part.isNotEmpty)
          .toList();
      if (segments.length >= 2) {
        // 只订阅「脏标记」本身：编辑器每次光标/内容变化都刷新标签会在输入时
        // 反复重建整条标签栏，切换与滚动随之发卡。
        return ref.watch(
          documentEditorProvider(
            segments[1],
          ).select((value) => value.value?.dirty == true),
        );
      }
    }
    if (path == '/files') {
      final String filePath = uri.queryParameters['path'] ?? '';
      if (filePath.isEmpty) return false;
      return ref.watch(
        localFilesControllerProvider.select(
          (LocalFilesState files) => files.files.any(
            (LocalFileBuffer buffer) =>
                buffer.path == filePath && (buffer.dirty || buffer.saving),
          ),
        ),
      );
    }
    return false;
  }

  void _activate(BuildContext context, WidgetRef ref) {
    ref.read(workbenchTabsProvider.notifier).activateTab(tab.id);
    // 终端与远程文件标签激活时左侧栏跟随到各自入口；笔记、知识库、待办、
    // 本地文件等内容标签不驱动左侧导航域。
    if (tab.kind == WorkbenchTabKind.terminal ||
        tab.kind == WorkbenchTabKind.remoteFiles) {
      ref
          .read(desktopNavigationSectionProvider.notifier)
          .select(DesktopDestinations.sectionFor(tab.path));
    }
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null && _locationOf(router.state.uri) != tab.path) {
      router.go(tab.path);
    }
  }

  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
  ) async {
    final WorkbenchSession session = ref.read(workbenchTabsProvider);
    final WorkbenchColumn? owner = session.columnOfTab(tab.id);
    if (owner == null) {
      return;
    }
    final WorkbenchTabGroup? group = session.groupById(tab.groupId);
    final int columnIndex = session.columns.indexWhere(
      (WorkbenchColumn item) => item.id == owner.id,
    );
    final int tabIndex = owner.tabs.indexWhere(
      (WorkbenchTab item) => item.id == tab.id,
    );
    final bool canSplit = session.columns.length < WorkbenchSession.maxColumns;
    final bool hasNextColumn =
        columnIndex >= 0 && columnIndex < session.columns.length - 1;
    final bool hasOthers = owner.tabs.length > 1;
    final bool hasLeft = tabIndex > 0;
    final bool hasRight = tabIndex >= 0 && tabIndex < owner.tabs.length - 1;
    final String? selected = await _showPopupMenu<String>(
      context,
      position,
      <PopupMenuEntry<String>>[
        const PopupMenuItem<String>(value: 'close', child: Text('关闭标签')),
        PopupMenuItem<String>(
          value: 'pin',
          child: Text(tab.pinned ? '取消固定标签' : '固定标签'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'closeOthers',
          enabled: hasOthers,
          child: const Text('关闭其他标签'),
        ),
        PopupMenuItem<String>(
          value: 'closeLeft',
          enabled: hasLeft,
          child: const Text('关闭左侧标签'),
        ),
        PopupMenuItem<String>(
          value: 'closeRight',
          enabled: hasRight,
          child: const Text('关闭右侧标签'),
        ),
        const PopupMenuItem<String>(value: 'closeAll', child: Text('关闭全部标签')),
        PopupMenuItem<String>(
          value: 'reopen',
          enabled: ref.read(workbenchTabsProvider.notifier).hasClosedTabs,
          child: const Text('重新打开已关闭标签'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'split',
          enabled: canSplit,
          child: const Text('在右侧新建分栏'),
        ),
        PopupMenuItem<String>(
          value: 'moveNext',
          enabled: hasNextColumn,
          child: const Text('移到右侧栏'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'newGroup',
          enabled: !tab.pinned,
          child: const Text('新建分组并加入'),
        ),
        for (final WorkbenchTabGroup item in session.groups)
          PopupMenuItem<String>(
            value: 'group:${item.id}',
            enabled: !tab.pinned && item.id != tab.groupId,
            child: Text('加入分组：${item.name}'),
          ),
        if (group != null) ...<PopupMenuEntry<String>>[
          const PopupMenuItem<String>(value: 'ungroup', child: Text('移出分组')),
          PopupMenuItem<String>(
            value: 'collapseGroup',
            child: Text(
              group.collapsed ? '展开分组：${group.name}' : '折叠分组：${group.name}',
            ),
          ),
          PopupMenuItem<String>(
            value: 'renameGroup',
            child: Text('重命名分组：${group.name}'),
          ),
          PopupMenuItem<String>(
            value: 'deleteGroup',
            child: Text('删除分组：${group.name}'),
          ),
        ],
      ],
    );
    if (!context.mounted || selected == null) {
      return;
    }

    final WorkbenchTabsController controller = ref.read(
      workbenchTabsProvider.notifier,
    );
    if (selected == 'close') {
      await _closeTabs(context, ref, <WorkbenchTab>[tab]);
      return;
    }
    if (selected == 'pin') {
      controller.togglePinned(tab.id);
      return;
    }
    if (selected == 'closeOthers') {
      final List<WorkbenchTab> removed = <WorkbenchTab>[
        for (final WorkbenchTab item in owner.tabs)
          if (item.id != tab.id && !item.pinned) item,
      ];
      await _closeTabs(context, ref, removed);
      return;
    }
    if (selected == 'closeLeft') {
      await _closeTabs(
        context,
        ref,
        owner.tabs
            .sublist(0, tabIndex)
            .where((WorkbenchTab item) => !item.pinned)
            .toList(),
      );
      return;
    }
    if (selected == 'closeRight') {
      await _closeTabs(
        context,
        ref,
        owner.tabs
            .sublist(tabIndex + 1)
            .where((WorkbenchTab item) => !item.pinned)
            .toList(),
      );
      return;
    }
    if (selected == 'closeAll') {
      await _closeAllTabs(context, ref);
      return;
    }
    if (selected == 'reopen') {
      if (controller.reopenClosedTab()) {
        final WorkbenchTab? reopened = ref
            .read(workbenchTabsProvider)
            .activeColumn
            ?.activeTab;
        final GoRouter? router = GoRouter.maybeOf(context);
        if (reopened != null &&
            router != null &&
            _locationOf(router.state.uri) != reopened.path) {
          router.go(reopened.path);
        }
      }
      return;
    }
    if (selected == 'split') {
      if (!controller.splitColumnToNewColumn(owner.id)) {
        _showMessage(context, '最多只能分三栏。');
      }
      return;
    }
    if (selected == 'moveNext') {
      final WorkbenchSession current = ref.read(workbenchTabsProvider);
      final int index = current.columns.indexWhere(
        (WorkbenchColumn item) => item.id == owner.id,
      );
      if (index >= 0 && index < current.columns.length - 1) {
        final WorkbenchColumn next = current.columns[index + 1];
        controller.moveTab(
          tab.id,
          targetColumnId: next.id,
          targetIndex: next.tabs.length,
        );
      }
      return;
    }
    if (selected == 'newGroup') {
      controller.createGroup(<String>[tab.id]);
      return;
    }
    if (selected == 'ungroup') {
      controller.assignTabToGroup(tab.id, null);
      return;
    }
    if (selected == 'collapseGroup') {
      if (group != null) {
        controller.toggleGroupCollapsed(group.id);
      }
      return;
    }
    if (selected == 'renameGroup') {
      if (group != null) {
        final String? name = await _promptName(
          context,
          title: '重命名分组',
          initial: group.name,
        );
        if (name != null && context.mounted) {
          controller.renameGroup(group.id, name);
        }
      }
      return;
    }
    if (selected == 'deleteGroup') {
      if (group != null) {
        controller.removeGroup(group.id);
      }
      return;
    }

    if (selected.startsWith('group:')) {
      controller.assignTabToGroup(tab.id, selected.substring('group:'.length));
    }
  }
}

class _TabSurface extends ConsumerStatefulWidget {
  const _TabSurface({
    required this.tab,
    required this.width,
    required this.active,
    required this.columnActive,
    required this.dirty,
    required this.groupColor,
    required this.onTap,
    required this.onClose,
    required this.onMenu,
  });

  final WorkbenchTab tab;
  final double width;
  final bool active;
  final bool columnActive;
  final bool dirty;
  final Color? groupColor;
  final VoidCallback? onTap;
  final VoidCallback? onClose;
  final ValueChanged<Offset>? onMenu;

  @override
  ConsumerState<_TabSurface> createState() => _TabSurfaceState();
}

class _TabSurfaceState extends ConsumerState<_TabSurface> {
  bool _hovered = false;
  Size? _windowSize;

  /// 固定标签用图标右上角的小圆点表示未保存；与尾部槽位共用同一套保持节流，
  /// 保存完成后再亮一小会儿才收起，标签栏不会逐次保存闪灭。
  late final _DirtyDotHold _pinnedDot = _DirtyDotHold(dirty: widget.dirty);

  @override
  void didUpdateWidget(covariant _TabSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPinnedDot();
  }

  /// 把脏标记同步给圆点的保持节流。
  ///
  /// 放在构建期也调一次：`dirty` 经 provider 订阅与若干层 ConsumerWidget
  /// 传下来，某些路径上只在 build 里拿到新值，`didUpdateWidget` 不一定会
  /// 带着新参数被调用。`update` 是幂等的，重复调用不会重置计时。
  void _syncPinnedDot() {
    _pinnedDot.update(widget.dirty, () {
      if (mounted) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    // 初始就是未保存：让保持节流从「点亮」状态开始计时基线。
    _syncPinnedDot();
  }

  @override
  void dispose() {
    _pinnedDot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _syncPinnedDot();
    final Size windowSize = MediaQuery.sizeOf(context);
    final bool resizing = _windowSize != null && _windowSize != windowSize;
    _windowSize = windowSize;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color? accent = widget.groupColor;
    final bool active = widget.active;
    final bool columnFocused = widget.columnActive;
    final bool interactive = widget.onTap != null;
    // 纯扁平标签：没有背景块、圆角、投影或缩放。选中只靠文字与图标变主题色、
    // 加底部一条指示线；悬停只把文字提亮一档。非聚焦分栏的活动标签取弱化
    // 的主题色，可辨识又不与聚焦分栏抢焦点。全部取值统一由 [AppTabStyle] 给出。
    final bool focusedActive = active && columnFocused;
    final bool hovered = _hovered && interactive;
    final bool highlighted = focusedActive || hovered;
    final Color labelColor = AppTabStyle.labelColor(
      context,
      active: active,
      focused: columnFocused,
      hovered: hovered,
      accent: accent,
    );
    final Duration widthMotion = resizing
        ? Duration.zero
        : AppMotion.of(context, AppDuration.normal);
    final Duration colorMotion = AppMotion.of(context, AppDuration.fast);
    return NotemarkHoverRegion(
      cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: GestureDetector(
        onTap: widget.onTap,
        onTertiaryTapUp: widget.onClose == null
            ? null
            : (_) => widget.onClose!(),
        onSecondaryTapDown: widget.onMenu == null
            ? null
            : (TapDownDetails details) =>
                  widget.onMenu!(details.globalPosition),
        child: AnimatedContainer(
          duration: widthMotion,
          curve: AppDuration.easeStandard,
          width: widget.width,
          height: AppControlHeight.tabPill,
          // 只有底部一条线表达“当前标签”：没有背景色、没有圆角、没有阴影。
          decoration: AppTabStyle.decoration(
            context,
            active: active,
            focused: columnFocused,
            accent: accent,
          ),
          padding: const EdgeInsets.only(left: 8, right: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (accent != null) ...<Widget>[
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (widget.tab.pinned)
                Expanded(
                  child: Tooltip(
                    message: widget.tab.title,
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        _AnimatedTabIcon(
                          tab: widget.tab,
                          active: active,
                          focused: columnFocused,
                          accent: accent,
                          size: 13,
                        ),
                        if (_pinnedDot.visible)
                          Positioned(
                            right: 2,
                            top: 5,
                            child: _DirtyDot(
                              key: ValueKey<String>(
                                'tab-dirty-${widget.tab.id}',
                              ),
                              color: scheme.onSurface,
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              else ...<Widget>[
                _AnimatedTabIcon(
                  tab: widget.tab,
                  active: active,
                  focused: columnFocused,
                  accent: accent,
                  size: 13,
                ),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: colorMotion,
                    curve: AppDuration.easeStandard,
                    style: theme.textTheme.bodySmall!.copyWith(
                      fontSize: AppTextSize.callout,
                      color: labelColor,
                    ),
                    child: Text(
                      widget.tab.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                _TabTrailingSlot(
                  tabId: widget.tab.id,
                  showDot: _pinnedDot.visible,
                  hovered: _hovered,
                  highlighted: highlighted,
                  onClose: widget.onClose,
                  color: scheme.onSurface,
                ),
                const SizedBox(width: 4),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _setHovered(bool value) {
    // 拖动标签期间指针会掠过其它标签，此时不点亮任何 hover 态。
    if (value && ref.read(_tabDragPositionProvider).value != null) {
      value = false;
    }
    if (_hovered == value) {
      return;
    }
    setState(() => _hovered = value);
  }
}

/// 未保存圆点的显示节流：保存完成后再亮一小会儿才收起。
///
/// 即时保存会在每次停顿后把 `dirty` 翻回 false，连续输入时圆点跟着反复
/// 亮灭，整条标签栏一直在闪。这里把「变成未保存」做成立即点亮、「变成已保存」
/// 延后收起，连续输入期间圆点常亮，只在真正停下后消失一次。
class _DirtyDotHold {
  _DirtyDotHold({required bool dirty}) : _visible = dirty;

  /// 圆点在「已保存」之后再亮这么久才收起。
  static const Duration hold = Duration(milliseconds: 400);

  Timer? _timer;
  bool _visible;

  /// 当前是否应当画出圆点。
  bool get visible => _visible;

  /// 同步脏标记；显示状态发生翻转时调用 [onChanged]。
  ///
  /// 在 `build` 里调用而不仅在 `didUpdateWidget` 里：`dirty` 来自
  /// provider 的 select 订阅，中间可能隔着若干层重建，父级不一定每次都
  /// 把新值传成 widget 参数，靠构建期的幂等同步更稳。
  void update(bool dirty, VoidCallback onChanged) {
    if (dirty) {
      // 又变成未保存：立刻点亮，并取消上一次的收起计时。
      _timer?.cancel();
      _timer = null;
      if (_visible) return;
      _visible = true;
      onChanged();
      return;
    }
    // 已经是收起状态，或已经在等待收起。
    if (!_visible || _timer != null) return;
    _timer = Timer(hold, () {
      _timer = null;
      if (!_visible) return;
      _visible = false;
      onChanged();
    });
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// 标签尾部固定槽位：关闭按钮与未保存圆点共用同一块 22px 占位。
///
/// 两件内容交替出现时交叉淡入，标签宽度与标题可占宽度都不随悬停或保存
/// 状态跳变；未悬停的脏标签显示圆点，悬停或选中时让位给关闭按钮。
///
/// 圆点是否显示由外层的 [_DirtyDotHold] 决定并作为 [showDot] 传入：这一格
/// 会随内容变化被交叉淡入替换、State 反复重建，自己存计时器会丢。
class _TabTrailingSlot extends StatelessWidget {
  const _TabTrailingSlot({
    required this.tabId,
    required this.showDot,
    required this.hovered,
    required this.highlighted,
    required this.onClose,
    required this.color,
  });

  final String tabId;
  final bool showDot;
  final bool hovered;
  final bool highlighted;
  final VoidCallback? onClose;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (showDot && !hovered) {
      content = KeyedSubtree(
        key: const ValueKey<String>('tab-trailing-dirty'),
        child: _DirtyDot(
          key: ValueKey<String>('tab-dirty-$tabId'),
          color: color,
        ),
      );
    } else if (onClose != null && highlighted) {
      content = KeyedSubtree(
        key: const ValueKey<String>('tab-trailing-close'),
        child: Tooltip(
          message: '关闭标签（鼠标中键）',
          child: InkWell(
            onTap: onClose,
            borderRadius: BorderRadius.circular(AppRadius.xs),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 6),
              child: LucideIcon('x', size: 12, color: color),
            ),
          ),
        ),
      );
    } else {
      content = const SizedBox.shrink(
        key: ValueKey<String>('tab-trailing-empty'),
      );
    }
    return SizedBox(
      width: 22,
      child: Center(
        child: NotemarkFadeSwitcher(duration: AppDuration.fast, child: content),
      ),
    );
  }
}

class _GroupHeader extends ConsumerWidget {
  const _GroupHeader({
    super.key,
    required this.onDrop,
    required this.group,
    required this.count,
  });

  final DragTargetAcceptWithDetails<String> onDrop;

  final WorkbenchTabGroup group;
  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color color = Color(group.colorValue);
    return DragTarget<String>(
      onWillAcceptWithDetails: (DragTargetDetails<String> details) {
        final WorkbenchTab? tab = ref
            .read(workbenchTabsProvider)
            .findTab(details.data);
        return tab != null && tab.groupId != group.id;
      },
      onAcceptWithDetails: onDrop,
      builder:
          (
            BuildContext context,
            List<String?> candidates,
            List<dynamic> rejected,
          ) {
            final bool hovering = candidates.isNotEmpty;
            return GestureDetector(
              onSecondaryTapDown: (TapDownDetails details) =>
                  _showMenu(context, ref, details.globalPosition),
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeStandard,
                height: 28,
                margin: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
                padding: const EdgeInsets.only(left: AppSpacing.sm, right: 2),
                decoration: BoxDecoration(
                  color: hovering
                      ? scheme.primary.withValues(alpha: 0.16)
                      : color.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppRadius.xs),
                  border: Border.all(
                    color: hovering
                        ? scheme.primary
                        : color.withValues(alpha: 0.16),
                    width: hovering ? 1.4 : 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      group.name,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(width: 5),
                    NotemarkNumeric(
                      hovering ? '松开以加入' : '$count',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    IconButton(
                      tooltip: group.collapsed ? '展开分组' : '折叠分组',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 20,
                        minHeight: 20,
                      ),
                      iconSize: 13,
                      onPressed: () => ref
                          .read(workbenchTabsProvider.notifier)
                          .toggleGroupCollapsed(group.id),
                      // 折叠箭头方向由展开状态驱动，旋转过渡统一走设计系统。
                      icon: NotemarkChevron(
                        expanded: !group.collapsed,
                        size: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
    );
  }

  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
  ) async {
    final String? selected = await _showPopupMenu<String>(
      context,
      position,
      <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'rename',
          child: Text('重命名分组：${group.name}'),
        ),
        PopupMenuItem<String>(
          value: 'toggle',
          child: Text(group.collapsed ? '展开分组' : '折叠分组'),
        ),
        const PopupMenuItem<String>(value: 'delete', child: Text('删除分组')),
      ],
    );
    if (!context.mounted || selected == null) {
      return;
    }
    final WorkbenchTabsController controller = ref.read(
      workbenchTabsProvider.notifier,
    );
    if (selected == 'rename') {
      final String? name = await _promptName(
        context,
        title: '重命名分组',
        initial: group.name,
      );
      if (name != null && context.mounted) {
        controller.renameGroup(group.id, name);
      }
      return;
    }
    if (selected == 'toggle') {
      controller.toggleGroupCollapsed(group.id);
      return;
    }
    if (selected == 'delete') {
      controller.removeGroup(group.id);
    }
  }
}

class _NewTabButton extends ConsumerWidget {
  const _NewTabButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      tooltip: '新建标签',
      padding: EdgeInsets.zero,
      onSelected: (String route) {
        _openPath(context, ref, route);
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        for (final String route in WorkbenchPageRegistry.newTabRoutes)
          PopupMenuItem<String>(
            value: route,
            child: Row(
              children: <Widget>[
                IconTheme(
                  data: const IconThemeData(size: 17),
                  child: WorkbenchPageRegistry.iconFor(
                    WorkbenchTabKind.fromPath(route),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(DesktopDestinations.forPath(route)!.label),
              ],
            ),
          ),
      ],
      icon: const LucideIcon('plus', size: 15),
    );
  }
}

Future<String?> _promptName(
  BuildContext context, {
  required String title,
  required String initial,
}) async {
  final TextEditingController controller = TextEditingController(text: initial);
  final String? value = await showNotemarkDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: '名称'),
        onSubmitted: (String text) => Navigator.of(dialogContext).pop(text),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(controller.text),
          child: const Text('确定'),
        ),
      ],
    ),
  );
  controller.dispose();
  final String trimmed = value?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

void _showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

String _locationOf(Uri uri) {
  final String base = uri.path.isEmpty ? AppRoutes.dashboard : uri.path;
  return uri.hasQuery && uri.query.isNotEmpty ? '$base?${uri.query}' : base;
}

/// 滚动箭头槽位：宽度常驻、箭头本身淡入淡出。
///
/// 槽位始终占 22 像素，滚动到两端时标签视口不会被瞬时顶动（这是滚动时
/// 一闪一闪的来源）；箭头未出现时子件不进控件树，不参与命中与悬停。
class _ScrollArrowSlot extends StatelessWidget {
  const _ScrollArrowSlot({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return SizedBox(width: 22, child: visible ? child : null);
    }
    return SizedBox(
      width: 22,
      child: AnimatedSwitcher(
        duration: AppMotion.of(context, AppDuration.fast),
        reverseDuration: AppMotion.of(
          context,
          AppMotion.exitOf(AppDuration.fast),
        ),
        switchInCurve: AppDuration.easeEnter,
        switchOutCurve: AppDuration.easeExit,
        layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) =>
            Stack(
              alignment: Alignment.center,
              children: <Widget>[...previousChildren, ?currentChild],
            ),
        child: visible ? child : const SizedBox.shrink(),
      ),
    );
  }
}

class _ScrollArrow extends StatelessWidget {
  const _ScrollArrow({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final String icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 22,
          height: AppControlHeight.tabPill,
          child: Center(
            child: LucideIcon(icon, size: 14, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}

class _DirtyDot extends StatelessWidget {
  const _DirtyDot({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 6,
    height: 6,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.72),
      shape: BoxShape.circle,
    ),
  );
}

/// 标签图标：助手会话运行时用旋转环替换静态图标，给出运行中的动效提示。
class _AnimatedTabIcon extends ConsumerStatefulWidget {
  const _AnimatedTabIcon({
    required this.tab,
    required this.active,
    required this.focused,
    this.accent,
    this.size = 13,
  });

  final WorkbenchTab tab;

  /// 当前标签是否为所在分栏的活动标签。
  final bool active;

  /// 所在分栏是否聚焦；非聚焦分栏的活动标签取弱化的主题色。
  final bool focused;

  /// 分组色：给当前页图标着色时用，覆盖主题色。
  final Color? accent;

  final double size;

  @override
  ConsumerState<_AnimatedTabIcon> createState() => _AnimatedTabIconState();
}

class _AnimatedTabIconState extends ConsumerState<_AnimatedTabIcon>
    with SingleTickerProviderStateMixin {
  /// 只在会话处于运行态时创建旋转控制器，标签重建时随 State 一起释放。
  AnimationController? _spin;

  @override
  void dispose() {
    _spin?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool running = ref
        .watch(assistantRunningConversationsProvider)
        .contains(_conversationId);
    // 图标颜色只由统一令牌给出：聚焦活动标签与运行中着主题色，非聚焦分栏的
    // 活动标签弱化主题色，其余为次级色；悬停不改图标颜色，避免出现第三种
    // “假选中”。provider 整体替换 Set 会即时重建到这里。
    final Color tintColor = AppTabStyle.iconColor(
      context,
      active: widget.active,
      focused: widget.focused,
      running: running,
      accent: widget.accent,
    );
    final Widget icon = running
        ? const LucideIcon('loader-circle')
        : WorkbenchPageRegistry.iconFor(widget.tab.kind);
    final Widget tintedIcon = _IconTint(
      color: tintColor,
      size: widget.size,
      child: icon,
    );
    final AnimationController? existing = _spin;
    if (!running) {
      if (existing != null && existing.isAnimating) {
        existing.stop();
        existing.reset();
      }
      return tintedIcon;
    }
    final AnimationController spin = _spin ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    if (!spin.isAnimating) {
      spin.repeat();
    }
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: RotationTransition(turns: spin, child: tintedIcon),
    );
  }

  String get _conversationId {
    final Uri? uri = Uri.tryParse(widget.tab.path);
    final List<String> segments = uri?.pathSegments ?? const <String>[];
    if (segments.isEmpty ||
        (segments.first != 'conversations' && segments.first != 'ai-remote')) {
      return '';
    }
    return segments.length > 1 ? segments[1] : '';
  }
}

/// 标签图标着色：颜色由父级直接给定，传入即最终色，不经任何补间动画。
///
/// 主题色只来自「当前页」与「运行中」，其余为灰色；状态切换时颜色即时落定，
/// 不保留动画中间态，避免悬停或标签重建后图标停在旧颜色。
class _IconTint extends StatelessWidget {
  const _IconTint({
    required this.color,
    required this.size,
    required this.child,
  });

  final Color color;
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) => IconTheme(
    data: IconThemeData(size: size, color: color),
    child: child,
  );
}

/// 标签拖拽：鼠标点击时的轻微抖动不进入拖拽，移动超过阈值才起拖。
///
/// [Draggable] 默认的立即拖拽识别器在指针设备上使用 `kPrecisePointerHitSlop`
/// （1 逻辑像素），真实鼠标点击的 1–3px 抖动就会被当成拖动，抬手后只剩一次
/// 没有发生过的点击。这里换成自定义识别器，把鼠标阈值提高到 8px；触摸仍用
/// 框架的 18px，手指不会因为阈值过小而误起拖。
class _TabDraggable extends Draggable<String> {
  const _TabDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
    super.maxSimultaneousDrags,
    super.onDragStarted,
    super.onDragUpdate,
    super.onDragEnd,
    super.rootOverlay,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => _TabDragRecognizer(onStart: onStart);
}

class _TabDragRecognizer extends ImmediateMultiDragGestureRecognizer {
  _TabDragRecognizer({required GestureMultiDragStartCallback onStart}) {
    this.onStart = onStart;
  }

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _TabDragPointerState(event.position, event.kind, gestureSettings);
}

class _TabDragPointerState extends MultiDragPointerState {
  _TabDragPointerState(
    super.initialPosition,
    super.kind,
    super.gestureSettings,
  );

  @override
  void checkForResolutionAfterMove() {
    final Offset? delta = pendingDelta;
    if (delta == null) return;
    final double slop = kind == PointerDeviceKind.mouse ? 8 : 18;
    if (delta.distance > slop) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    starter(initialPosition);
  }
}
