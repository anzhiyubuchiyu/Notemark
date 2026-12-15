import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/desktop_window_frame.dart';
import '../documents/documents_page.dart';
import '../assistant/assistant_navigation_pane.dart';
import '../files/files_page.dart';
import '../knowledge/knowledge_providers.dart';
import '../remote_files/remote_files_navigation_pane.dart';
import '../settings/settings_page.dart';
import '../terminal/terminal_navigation_pane.dart';
import '../todos/todos_page.dart';
import '../workbench/unsaved_document_guard.dart';
import '../workbench/editor_columns_layout.dart';
import '../workbench/workbench_controller.dart';

import 'desktop_activity_bar.dart';
import 'desktop_destinations.dart';
import 'desktop_navigation_controller.dart';
import 'resizable_navigation_pane.dart';

export 'desktop_navigation_controller.dart';

double _minimumLayoutWidth(WorkbenchLayoutNode? node) {
  if (node == null || node.isLeaf) return AppLayout.editorMin;
  final double first = _minimumLayoutWidth(node.first);
  final double second = _minimumLayoutWidth(node.second);
  return node.axis == WorkbenchSplitAxis.horizontal
      ? first + second + 7
      : math.max(first, second);
}

/// 标签身份使用 path + query，避免 `/files?projectId=...` 这类页面丢参。
String _locationOf(Uri uri) {
  final String base = uri.path.isEmpty ? AppRoutes.dashboard : uri.path;
  return uri.hasQuery && uri.query.isNotEmpty ? '$base?${uri.query}' : base;
}

/// 工作台外壳：活动栏、独立内容导航、多标签分区与状态栏。
class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key, required this.child});

  /// GoRouter 生成的当前路由页面。工作台按标签重建页面，故不直接渲染该子树。
  final Widget child;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  String? _lastRoutedPath;
  String? _pendingRoutePath;
  String? _navigatingTo;
  String? _titleSignature;

  bool _initialized = false;

  static const List<LogicalKeyboardKey> _tabIndexKeys = <LogicalKeyboardKey>[
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  @override
  void initState() {
    super.initState();
    WorkbenchShutdownCoordinator.instance.registerCloseGuard(
      _confirmWindowClose,
    );
  }

  @override
  void dispose() {
    WorkbenchShutdownCoordinator.instance.unregisterCloseGuard(
      _confirmWindowClose,
    );
    super.dispose();
  }

  Future<bool> _confirmWindowClose() async {
    if (!mounted) return false;
    final WorkbenchSession session = ref.read(workbenchTabsProvider);
    return confirmClosingDocuments(context, ref, <WorkbenchTab>[
      for (final WorkbenchColumn column in session.columns) ...column.tabs,
    ], closeLocalFiles: false);
  }

  /// 快捷键关闭当前活动标签；未保存内容先走统一确认流程。
  Future<void> _closeActiveTab() async {
    final WorkbenchTab? tab = ref
        .read(workbenchTabsProvider)
        .activeColumn
        ?.activeTab;
    if (tab == null) return;
    if (!await confirmClosingDocuments(context, ref, <WorkbenchTab>[tab]) ||
        !mounted) {
      return;
    }
    ref.read(workbenchTabsProvider.notifier).closeTab(tab.id);
    releaseClosedDocumentEditors(ref, <WorkbenchTab>[tab]);
  }

  void _cycleTab(int delta) {
    final WorkbenchColumn? column = ref
        .read(workbenchTabsProvider)
        .activeColumn;
    if (column == null || column.tabs.isEmpty) return;
    final int current = column.tabs.indexWhere(
      (WorkbenchTab tab) => tab.id == column.activeTabId,
    );
    final int length = column.tabs.length;
    final int next = ((current < 0 ? 0 : current) + delta) % length;
    _activateTab(column.tabs[next < 0 ? next + length : next]);
  }

  void _activateTabAt(int index) {
    final WorkbenchColumn? column = ref
        .read(workbenchTabsProvider)
        .activeColumn;
    if (column == null || index < 0 || index >= column.tabs.length) return;
    _activateTab(column.tabs[index]);
  }

  void _activateTab(WorkbenchTab tab) {
    ref.read(workbenchTabsProvider.notifier).activateTab(tab.id);
    // 与标签条一致：键盘/快捷键切换标签时立即同步左侧活动栏入口。
    // 文档详情按内容类型区分，交给外壳统一解析。
    if (tab.kind != WorkbenchTabKind.document) {
      ref
          .read(desktopNavigationSectionProvider.notifier)
          .select(DesktopDestinations.sectionFor(tab.path));
    }
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null && _locationOf(router.state.uri) != tab.path) {
      router.go(tab.path);
    }
  }

  void _reopenClosedTab() {
    if (!ref.read(workbenchTabsProvider.notifier).reopenClosedTab()) {
      return;
    }
    final WorkbenchTab? tab = ref
        .read(workbenchTabsProvider)
        .activeColumn
        ?.activeTab;
    if (tab == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_locationOf(GoRouterState.of(context).uri) != tab.path) {
        context.go(tab.path);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool panelVisible = ref.watch(desktopSidebarExpandedProvider);
    final GoRouterState routeState = GoRouterState.of(context);
    final String path = routeState.uri.path;
    final String location = _locationOf(routeState.uri);
    final WorkbenchSession session = ref.watch(workbenchTabsProvider);
    final WorkbenchTab? activeTab = session.activeColumn?.activeTab;
    final String navigationSection = ref.watch(
      desktopNavigationSectionProvider,
    );
    final AppSettings? settings = ref.watch(appSettingsProvider).value;
    final double savedListWidth =
        (settings?.extra['listPanelWidth'] as num?)?.toDouble() ??
        AppLayout.listPanel;
    final String navigationPane = DesktopDestinations.sectionFor(
      navigationSection,
    );
    final bool hasNavigation = DesktopDestinations.navigationRoutes.contains(
      navigationPane,
    );
    final AsyncValue<List<ContentEntity>> documents = ref.watch(
      documentsProvider,
    );

    // 首次构建信任已恢复的会话；后续路由变化才映射为新标签。
    if (_initialized) {
      _syncRouteIntoSession(location);
    } else {
      _initialized = true;
      _lastRoutedPath = location;
    }
    _syncActiveTabIntoRouter(session, location);
    _resolveDocumentTabSection(session, location);
    _syncTabTitles(session, <String, String>{
      for (final destination in DesktopDestinations.all)
        destination.route: destination.label,
      for (final ContentEntity content in <ContentEntity>[
        ...?documents.value,
        ...?ref.watch(knowledgeSnapshotProvider).value?.contents,
      ])
        AppRoutes.document(content.id): content.title.isEmpty
            ? '未命名笔记'
            : content.title,
      for (final todo in ref.watch(todosProvider).value ?? const <TodoItem>[])
        AppRoutes.todo(todo.id): todo.title,
      for (final conversation
          in ref.watch(assistantNavigationConversationsProvider).value ??
              const [])
        AppRoutes.assistantConversation(conversation.id): conversation.title,
      for (final conversation
          in ref.watch(assistantNavigationConversationsProvider).value ??
              const [])
        '${AppRoutes.aiRemote}/${conversation.id}': conversation.title,
    });

    final Widget sidebar = _Sidebar(
      currentPath: path,
      onOpenCommandPalette: _openCommandPalette,
    );
    final Widget navigation = Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 非当前面板停掉 ticker：隐藏的列表与加载动画不应持续调度帧。
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.conversations,
          child: AssistantNavigationPane(
            selectedConversationId:
                activeTab?.kind == WorkbenchTabKind.assistant &&
                    Uri.parse(activeTab!.path).pathSegments.length > 1
                ? Uri.parse(activeTab.path).pathSegments[1]
                : null,
            onOpenConversation: (String id) =>
                context.go(AppRoutes.assistantConversation(id)),
            onOpenGraph: () {
              ref
                  .read(desktopNavigationSectionProvider.notifier)
                  .select(AppRoutes.assistantMemoryGraph);
              context.go(AppRoutes.assistantMemoryGraph);
            },
            onOpenRecent: () {
              ref
                  .read(desktopNavigationSectionProvider.notifier)
                  .select(AppRoutes.recentNotes);
              context.go(AppRoutes.recentNotes);
            },
            onOpenMessages: () {
              ref
                  .read(desktopNavigationSectionProvider.notifier)
                  .select(AppRoutes.recentMessages);
              context.go(AppRoutes.recentMessages);
            },
          ),
        ),
        // 知识库与笔记各自保留列表状态：搜索词、面包屑互不串扰。
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.documents,
          child: DocumentsPage(
            compact: true,
            initialKind: ContentKind.document,
            selectedDocumentId: activeTab == null
                ? null
                : documentIdForTab(activeTab),
          ),
        ),
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.notes,
          child: DocumentsPage(
            compact: true,
            initialKind: ContentKind.note,
            selectedDocumentId: activeTab == null
                ? null
                : documentIdForTab(activeTab),
          ),
        ),
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.todos,
          child: const TodosPage(compact: true),
        ),
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.files,
          child: const FilesPage(compact: true),
        ),
        // 终端与远程文件的列表常驻：切走再切回不重建，会话与连接状态都在
        // 全局 provider 里，面板只负责选会话、选连接与新建。
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.terminal,
          child: const TerminalNavigationPane(),
        ),
        NotemarkRetainedPage(
          visible: navigationPane == AppRoutes.remoteFiles,
          child: const RemoteFilesNavigationPane(),
        ),
      ],
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openCommandPalette,
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () =>
            unawaited(_closeActiveTab()),
        const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
            _cycleTab(1),
        const SingleActivator(
          LogicalKeyboardKey.tab,
          control: true,
          shift: true,
        ): () =>
            _cycleTab(-1),
        const SingleActivator(
          LogicalKeyboardKey.keyT,
          control: true,
          shift: true,
        ): _reopenClosedTab,
        for (int index = 0; index < _tabIndexKeys.length; index++)
          SingleActivator(_tabIndexKeys[index], control: true): () =>
              _activateTabAt(index),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: context.surfaces.canvas,
          body: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double listBudget =
                  constraints.maxWidth -
                  AppLayout.sidebarCollapsed -
                  _minimumLayoutWidth(session.effectiveLayout);
              // 面板被收起、或当前入口没有独立列表时，编辑区占满整行。
              final bool showList =
                  panelVisible &&
                  hasNavigation &&
                  listBudget >= AppLayout.listPanelMin;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  sidebar,
                  _NavigationPanelSlot(
                    visible: showList,
                    savedWidth: savedListWidth,
                    maximumWidth: listBudget,
                    onCommit: (double width) {
                      final AppSettings? current = ref
                          .read(appSettingsProvider)
                          .value;
                      if (current == null) return;
                      unawaited(
                        ref
                            .read(appSettingsProvider.notifier)
                            .saveSettings(
                              current.copyWith(
                                extra: <String, dynamic>{
                                  ...current.extra,
                                  'listPanelWidth': width,
                                },
                              ),
                            ),
                      );
                    },
                    child: navigation,
                  ),
                  Expanded(
                    child: NotemarkBlueprintBackdrop(
                      child: showList
                          ? const EditorColumnsLayout(
                              hasDocumentListPanel: true,
                            )
                          : const EditorColumnsLayout(),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _openCommandPalette() {
    showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) => const _CommandPalette(),
    );
  }

  /// 当前停留在左侧枢纽路由（编辑区仍显示原标签），用于避免反向导航把地址拉回。
  String? _hubRoutePath;

  /// 已经按内容类型纠正过导航域的「标签类型:文档 id」；同一标签只纠正一次。
  String? _resolvedDocumentSection;

  void _syncRouteIntoSession(String path) {
    if (path.isEmpty || _lastRoutedPath == path) {
      return;
    }
    _lastRoutedPath = path;
    _pendingRoutePath = path;
    final Uri uri = Uri.parse(path);
    final bool hub = DesktopDestinations.isHubLocation(path);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      try {
        if (hub) {
          // 枢纽路由只改变左侧列表内容，编辑区保持当前标签。
          _hubRoutePath = path;
          ref.read(desktopNavigationSectionProvider.notifier).select(uri.path);
          if (ref.read(workbenchTabsProvider).tabCount == 0) {
            // 冷启动没有任何标签时补一个工作台，避免编辑区空白。
            ref
                .read(workbenchTabsProvider.notifier)
                .openPath(AppRoutes.dashboard);
          }
          return;
        }
        _hubRoutePath = null;
        // 内容标签（笔记、知识库文档、待办、会话、终端、远程文件）激活时，
        // 左侧列表跟随到它所属的入口；二级视图与普通页面保持当前导航域。
        final String? section = _navigationSectionForPath(uri.path);
        if (section != null) {
          ref.read(desktopNavigationSectionProvider.notifier).select(section);
        }
        ref.read(workbenchTabsProvider.notifier).openPath(path);
      } finally {
        if (_pendingRoutePath == path) {
          _pendingRoutePath = null;
        }
      }
    });
  }

  /// 内容标签所属的左侧导航入口。
  ///
  /// 笔记与知识库文档共用 `/documents/:id`，只能按内容类型区分；其它二级视图
  /// 返回 null，由调用方保持当前导航域不变。
  String? _navigationSectionForPath(String path) {
    final List<String> segments = Uri.parse(path).pathSegments;
    if (segments.isEmpty) return null;
    if (segments.length < 2) {
      return switch (segments.first) {
        'terminal' => AppRoutes.terminal,
        'remote-files' => AppRoutes.remoteFiles,
        _ => null,
      };
    }
    return switch (segments.first) {
      'documents' =>
        _contentKindOf(segments[1]) == ContentKind.note
            ? AppRoutes.notes
            : AppRoutes.documents,
      'conversations' || 'ai-remote' => AppRoutes.conversations,
      _ => null,
    };
  }

  /// 按 id 读取内容类型：笔记与知识库文档的详情路由相同，靠类型区分左侧入口。
  ContentKind? _contentKindOf(String id) {
    for (final ContentEntity item
        in ref.read(knowledgeSnapshotProvider).value?.contents ??
            const <ContentEntity>[]) {
      if (item.id == id) return item.kind;
    }
    for (final ContentEntity item
        in ref.read(documentIndexProvider).value ?? const <ContentEntity>[]) {
      if (item.id == id) return item.kind;
    }
    return null;
  }

  /// 文档详情标签的内容类型可能晩于路由到达：先按知识库落位，类型确认是笔记
  /// 后再把左侧导航域纠正到笔记。仅在当前导航域停在两个内容入口之间时纠正，
  /// 不覆盖用户手动选择的其它入口。
  ///
  /// 只在「当前内容标签换了」时纠正一次：本方法每帧都会跑，若每次都按标签类型
  /// 重设导航域，用户刚点过的笔记/知识库枢纽入口会被立刻改回去，活动栏选中项跳走。
  void _resolveDocumentTabSection(WorkbenchSession session, String location) {
    final WorkbenchTab? tab = session.activeColumn?.activeTab;
    if (tab == null || tab.kind != WorkbenchTabKind.document) return;
    if (location != tab.path) return;
    final String? id = documentIdForTab(tab);
    if (id == null) return;
    final ContentKind? kind = _contentKindOf(id);
    if (kind == null) return;
    final String desired = kind == ContentKind.note
        ? AppRoutes.notes
        : AppRoutes.documents;
    // 同一标签已纠正过就不再重复：用户之后的入口选择优先。
    final String resolved = '$desired:$id';
    if (_resolvedDocumentSection == resolved) return;
    final String current = ref.read(desktopNavigationSectionProvider);
    if (current == desired) {
      _resolvedDocumentSection = resolved;
      return;
    }
    if (current != AppRoutes.documents && current != AppRoutes.notes) return;
    _resolvedDocumentSection = resolved;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final String now = ref.read(desktopNavigationSectionProvider);
      if (now != AppRoutes.documents && now != AppRoutes.notes) return;
      ref.read(desktopNavigationSectionProvider.notifier).select(desired);
    });
  }

  void _syncActiveTabIntoRouter(WorkbenchSession session, String path) {
    // 路由刚刚变化时，标签会话尚未应用新路由；此时反向导航会与标签更新互相拉扯。
    if (_pendingRoutePath != null) {
      return;
    }
    final String? activePath = session.activeColumn?.activeTab?.path;
    if (activePath == null ||
        activePath == path ||
        _navigatingTo == activePath) {
      return;
    }
    if (_hubRoutePath == path) {
      // 地址停在左侧枢纽路由上属于预期状态，不把地址拉回活动标签。
      return;
    }
    _navigatingTo = activePath;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _navigatingTo = null;
        return;
      }
      if (_locationOf(GoRouterState.of(context).uri) != activePath) {
        context.go(activePath);
      }
      _navigatingTo = null;
    });
  }

  void _syncTabTitles(WorkbenchSession session, Map<String, String> titles) {
    final String tabs = session.columns
        .expand((column) => column.tabs)
        .map((tab) => '${tab.id}:${tab.path}')
        .join('|');
    final String signature =
        '$tabs|${titles.entries.map((entry) => '${entry.key}=${entry.value}').join('|')}';
    if (signature == _titleSignature) {
      return;
    }
    _titleSignature = signature;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(workbenchTabsProvider.notifier).updateTitles(titles);
      }
    });
  }
}

/// 列表面板槽位：宽度在 0 与终态像素之间过渡，拖动预览时换成指针宽度。
///
/// 终态宽度只随「显示与否」「窗口预算」「拖动预览」变化，窗口连续缩放只重算
/// 终态像素，不会每帧启动新的宽度动画。收起动画结束后内容退出绘制与命中，
/// 但仍挂在树上，列表状态与滚动位置随下次展开恢复。
class _NavigationPanelSlot extends StatefulWidget {
  const _NavigationPanelSlot({
    required this.visible,
    required this.savedWidth,
    required this.maximumWidth,
    required this.onCommit,
    required this.child,
  });

  final bool visible;
  final double savedWidth;

  /// 当前窗口给列表留下的宽度预算；收起后可能小于最小宽度。
  final double maximumWidth;

  final ValueChanged<double> onCommit;
  final Widget child;

  @override
  State<_NavigationPanelSlot> createState() => _NavigationPanelSlotState();
}

class _NavigationPanelSlotState extends State<_NavigationPanelSlot> {
  /// 拖动中的宽度预览；为空时使用已保存宽度。
  double? _previewWidth;

  /// 收起后冻结的导航子树：隐藏期间沿用最后一次可见的内容，
  /// 导航域与窗口变化不会在面板不可见时重建列表。
  Widget? _frozenChild;

  @override
  void didUpdateWidget(covariant _NavigationPanelSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 保存宽度变化说明拖动结果已经落盘（或外部重置），预览让位给存储值。
    if (oldWidget.savedWidth != widget.savedWidth) _previewWidth = null;
  }

  /// 面板宽度上限：展开时用窗口预算，收起时回到稳定的拖动上限。
  ///
  /// 隐藏状态下预算常小于已保存宽度，继续用它会把子件宽度钳到最小宽度，
  /// 展开时会先按错误宽度布局一帧。
  double get _widthLimit => widget.visible
      ? math.min(
          math.max(widget.maximumWidth, AppLayout.listPanelMin),
          AppLayout.listPanelMax,
        )
      : AppLayout.listPanelMax;

  double get _extent {
    final double requested = _previewWidth ?? widget.savedWidth;
    return requested.clamp(AppLayout.listPanelMin, _widthLimit);
  }

  @override
  Widget build(BuildContext context) {
    final Widget navigation;
    if (widget.visible) {
      _frozenChild = widget.child;
      navigation = widget.child;
    } else {
      navigation = _frozenChild ?? widget.child;
    }
    // 收起的列表面板仍然挂载：它上面的拖放目标必须一起停用，否则把文件拖
    // 到面板原位置会被看不见的列表当成拖入。
    final Widget slotted = NotemarkDropAcceptance(
      accepted: widget.visible,
      child: navigation,
    );
    final Duration enter = AppDuration.normal;
    return NotemarkAnimatedExtent(
      visible: widget.visible,
      extent: _extent,
      duration: widget.visible ? enter : AppMotion.exitOf(enter),
      alignment: Alignment.topLeft,
      child: _PanelDismissSlot(
        visible: widget.visible,
        dismissAfter: AppMotion.of(context, AppMotion.exitOf(enter)),
        child: ResizableNavigationPane(
          savedWidth: widget.savedWidth,
          maximumWidth: _widthLimit,
          onPreview: (double? width) => setState(() => _previewWidth = width),
          onCommit: widget.onCommit,
          child: slotted,
        ),
      ),
    );
  }
}

/// 面板收起收尾：宽度动画结束后再把内容移出绘制、语义与命中。
///
/// 收起过程中内容跟随裁剪区一起消失，动画结束后转成 [Offstage]，
/// 既保留列表的挂载状态，也不让隐藏面板继续参与命中测试。
class _PanelDismissSlot extends StatefulWidget {
  const _PanelDismissSlot({
    required this.visible,
    required this.dismissAfter,
    required this.child,
  });

  final bool visible;

  /// 收起动画的时长；到点后内容转入隐藏。
  final Duration dismissAfter;

  final Widget child;

  @override
  State<_PanelDismissSlot> createState() => _PanelDismissSlotState();
}

class _PanelDismissSlotState extends State<_PanelDismissSlot> {
  late bool _hidden = !widget.visible;
  Timer? _dismissTimer;

  @override
  void didUpdateWidget(covariant _PanelDismissSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    _dismissTimer?.cancel();
    if (widget.visible) {
      // 展开时立刻恢复绘制与命中，宽度动画从 0 开始。
      _hidden = false;
      return;
    }
    _dismissTimer = Timer(widget.dismissAfter, () {
      if (!mounted) return;
      setState(() => _hidden = true);
    });
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Offstage(offstage: _hidden, child: widget.child);
}

/// 活动栏：一级内容入口与底部设置。
///
/// 活动栏是固定 52px 的图标条，名称只在悬停提示里出现；二级导航面板
/// 是否展开由 [desktopSidebarExpandedProvider] 决定，两者互不影响。
/// 只切换左侧列表的入口（AGENT、知识库、笔记、待办、本地文件）不动编辑区；
/// 终端与远程文件的列表只是工作内容的入口，切换列表的同时在当前分栏打开
/// 或激活对应标签。
class _Sidebar extends ConsumerWidget {
  const _Sidebar({
    required this.currentPath,
    required this.onOpenCommandPalette,
  });

  final String currentPath;
  final VoidCallback onOpenCommandPalette;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String section = DesktopDestinations.sectionFor(
      ref.watch(desktopNavigationSectionProvider),
    );
    ref.watch(desktopActivityBarProvider);
    final destinations = ref
        .read(desktopActivityBarProvider.notifier)
        .ordered(DesktopDestinations.rail);

    /// 点击活动栏入口。
    ///
    /// 有独立左侧导航列表的入口只切换导航域并展开该面板，编辑区当前标签
    /// 保持不变；终端与远程文件的列表只是工作内容的入口，切列表的同时
    /// 打开或激活它们的标签，否则编辑区会停在无关的页面上。
    void open(String route) {
      ref.read(desktopNavigationSectionProvider.notifier).select(route);
      if (DesktopDestinations.navigationRoutes.contains(route)) {
        // 面板已被收起时，点击入口把它重新展开，否则界面上看不到任何变化。
        ref.read(desktopActivityBarProvider.notifier).setPanelVisible(true);
        if (!DesktopDestinations.workspaceRoutes.contains(route)) {
          return;
        }
      }
      context.go(route);
    }

    return AnimatedContainer(
      key: const ValueKey<String>('desktop-sidebar'),
      duration: AppDuration.fast,
      width: AppLayout.sidebarCollapsed,
      decoration: BoxDecoration(
        color: context.surfaces.chrome,
        border: Border(right: BorderSide(color: context.surfaces.line)),
      ),
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: AppLayout.sidebarCollapsed,
          maxWidth: AppLayout.sidebarCollapsed,
          child: Column(
            children: <Widget>[
              Expanded(
                child: NotemarkScrollbar(
                  child: ReorderableListView.builder(
                    padding: EdgeInsets.zero,
                    buildDefaultDragHandles: false,
                    itemCount: destinations.length,
                    onReorderItem: (int oldIndex, int newIndex) {
                      ref
                          .read(desktopActivityBarProvider.notifier)
                          .reorder(destinations[oldIndex].route, newIndex);
                    },
                    itemBuilder: (BuildContext context, int index) {
                      final DesktopDestination item = destinations[index];
                      // 整个入口既是点击目标也是拖拽排序的把手：必须用「长按
                      // 才起拖」的监听器。立即起拖的识别器在鼠标 1px 抖动时就会
                      // 抢走点击，导致切换入口时要点两次。
                      return ReorderableDelayedDragStartListener(
                        key: ValueKey<String>('desktop-activity-${item.route}'),
                        index: index,
                        child: _ActivityItem(
                          icon: LucideIcon(item.icon),
                          label: item.label,
                          selected: section == item.route,
                          onTap: () => open(item.route),
                        ),
                      );
                    },
                  ),
                ),
              ),
              // 底部固定入口：设置直接打开模态，不占用工作台标签。
              KeyedSubtree(
                key: const ValueKey<String>('desktop-activity-/settings'),
                child: _ActivityItem(
                  icon: const LucideIcon('settings'),
                  label: '设置',
                  selected: false,
                  onTap: () => unawaited(showNotemarkSettingsDialog(context)),
                ),
              ),
              PopupMenuButton<String>(
                key: const ValueKey<String>('desktop-navigation-more'),
                tooltip: '更多',
                onSelected: (String route) {
                  if (route == 'commands') {
                    onOpenCommandPalette();
                  } else if (route == 'settings') {
                    unawaited(showNotemarkSettingsDialog(context));
                  } else if (route == 'navigation-panel') {
                    ref.read(desktopActivityBarProvider.notifier).togglePanel();
                  } else {
                    open(route);
                  }
                },
                itemBuilder: (BuildContext context) {
                  final Set<String> visibleRoutes = <String>{
                    for (final DesktopDestination item in destinations)
                      item.route,
                  };
                  final bool panelVisible = ref.watch(
                    desktopSidebarExpandedProvider,
                  );
                  return <PopupMenuEntry<String>>[
                    for (final DesktopDestination item
                        in DesktopDestinations.all)
                      if (!visibleRoutes.contains(item.route) &&
                          item.route != AppRoutes.settings &&
                          item.route != AppRoutes.noteGraph &&
                          item.route != AppRoutes.assistantMemoryGraph &&
                          item.route != AppRoutes.library)
                        PopupMenuItem<String>(
                          value: item.route,
                          child: Row(
                            children: <Widget>[
                              IconTheme(
                                data: const IconThemeData(size: 16),
                                child: LucideIcon(item.icon),
                              ),
                              const SizedBox(width: 10),
                              Text(item.label),
                            ],
                          ),
                        ),
                    const PopupMenuDivider(),
                    PopupMenuItem<String>(
                      value: 'navigation-panel',
                      child: Text(panelVisible ? '收起列表面板' : '展开列表面板'),
                    ),
                    const PopupMenuItem<String>(
                      value: 'commands',
                      child: Text('命令面板'),
                    ),
                  ];
                },
                // 工具提示直接放在按钮上：子件不带 Tooltip，避免命中被遮挡。
                child: NotemarkInteractive(
                  // 点击由外层 PopupMenuButton 的 InkWell 负责，这里只提供
                  // 悬停与按下的过渡，不注册手势识别器。
                  builder:
                      (BuildContext context, NotemarkInteractionState state) =>
                          _RailEntrySurface(
                            icon: const LucideIcon('more-horizontal'),
                            selected: false,
                            hover: state.hover,
                            press: state.press,
                            focused: state.focused,
                          ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 活动栏入口：自绘交互区，悬停、按住与选中都用同一套过渡值插值。
///
/// 拖拽排序时 [NotemarkInteractive] 会随全局拖拽会话抑制悬停，
/// 指针划过其它入口不会误点亮。
class _ActivityItem extends StatelessWidget {
  const _ActivityItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final Widget icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 420),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: NotemarkInteractive(
          onTap: onTap,
          builder: (BuildContext context, NotemarkInteractionState state) =>
              _RailEntrySurface(
                icon: icon,
                selected: selected,
                hover: state.hover,
                press: state.press,
                focused: state.focused,
              ),
        ),
      ),
    );
  }
}

/// 活动栏图标的可视层：底色、图标色、按住缩放、焦点环与选中指示条。
///
/// 悬停与按住的进度来自 [NotemarkInteractive]，选中变化由
/// [TweenAnimationBuilder] 与 [AnimatedContainer] 补上 120ms 过渡；
/// 指示条高度随选中状态伸缩，不改变图标的命中位置。
class _RailEntrySurface extends StatelessWidget {
  const _RailEntrySurface({
    required this.icon,
    required this.selected,
    required this.hover,
    required this.press,
    this.focused = false,
  });

  final Widget icon;
  final bool selected;
  final double hover;
  final double press;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 选中底色：品牌色浅淡叠层；表面色只差一档时，图标条窄得几乎看不出选中。
    final Color selectedBackground =
        context.surfaces.railSelected ??
        AppSelectionStyle.rowBackground(context);
    final Color hoverBackground = AppSelectionStyle.hoverBackground(context);
    final Duration motion = AppMotion.of(context, AppDuration.fast);
    final bool active = selected || hover > 0 || press > 0;
    return Transform.scale(
      scale: 1 - 0.04 * press,
      child: AnimatedContainer(
        duration: motion,
        curve: AppDuration.easeStandard,
        height: AppControlHeight.sidebarRow + 16,
        margin: const EdgeInsets.symmetric(vertical: 1, horizontal: 6),
        decoration: BoxDecoration(
          color: selected
              ? selectedBackground
              : active
              ? hoverBackground
              : Colors.transparent,
          // 选中项额外描一圈品牌色边框：图标条本身没有文字，只靠底色时
          // 与悬停态差异很小；描边把「当前分区」的边界画出来。
          // 键盘焦点与指针悬停分开表达：焦点用一圈弱强调描边。
          border: Border.all(
            color: focused
                ? scheme.primary.withValues(alpha: 0.55)
                : selected
                ? AppSelectionStyle.rowBorder(context)
                : Colors.transparent,
          ),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: AnimatedContainer(
                duration: motion,
                curve: AppDuration.easeStandard,
                width: 3,
                height: selected ? 18 : 6,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: selected ? 1 : 0),
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(1.5),
                  ),
                ),
              ),
            ),
            Center(
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: selected ? 1 : 0),
                duration: motion,
                curve: AppDuration.easeStandard,
                builder:
                    (
                      BuildContext context,
                      double selectedTone,
                      Widget? iconChild,
                    ) {
                      // 悬停用中性提亮，只有选中才用品牌色。两者若都用主色，
                      // 悬停中的入口会跟当前选中入口一样亮，用户分不清哪个
                      // 才是真正激活的分区。悬停只提亮到中性前景色的一半，
                      // 保证它弱于选中态的品牌色强调。
                      final Color hovered = Color.lerp(
                        scheme.onSurfaceVariant,
                        scheme.onSurface,
                        selected ? 0.0 : hover * 0.6,
                      )!;
                      final Color color = Color.lerp(
                        hovered,
                        scheme.primary,
                        selectedTone,
                      )!;
                      return Transform.scale(
                        scale: 1 + 0.06 * selectedTone,
                        child: IconTheme(
                          data: IconThemeData(size: 20, color: color),
                          child: iconChild ?? const SizedBox.shrink(),
                        ),
                      );
                    },
                child: icon,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 命令面板
// ═══════════════════════════════════════════════════════════════════════════

/// 命令面板：一处跳转到任意页面或文档。
///
/// 输入即过滤，`↑ ↓` 移动、`Enter` 打开、`Esc` 关闭；
/// 空查询时优先展示导航入口与最近文档。
class _CommandPalette extends ConsumerStatefulWidget {
  const _CommandPalette();

  @override
  ConsumerState<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends ConsumerState<_CommandPalette> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _fieldFocus = FocusNode();
  int _highlighted = 0;

  @override
  void dispose() {
    _controller.dispose();
    _fieldFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<ContentEntity> documents =
        ref
            .watch(documentIndexProvider)
            .value
            ?.where(
              (item) => <ContentKind>{
                ContentKind.document,
                ContentKind.note,
              }.contains(item.kind),
            )
            .toList() ??
        const <ContentEntity>[];
    final String query = _controller.text.trim().toLowerCase();

    final List<DesktopDestination> nav = DesktopDestinations.all
        .where((item) => item.matches(query))
        .toList();
    final List<ContentEntity> docs =
        <ContentEntity>[
          for (final ContentEntity document in documents)
            if (query.isEmpty || document.title.toLowerCase().contains(query))
              document,
        ]..sort(
          (ContentEntity a, ContentEntity b) =>
              b.updatedMs.compareTo(a.updatedMs),
        );

    final List<ContentEntity> visibleDocs = docs
        .take(query.isEmpty ? 5 : 12)
        .toList();
    final int total = nav.length + visibleDocs.length;
    final int highlighted = total == 0 ? 0 : _highlighted.clamp(0, total - 1);

    void activate(int index) {
      if (index < nav.length) {
        Navigator.of(context).pop();
        ref
            .read(desktopNavigationSectionProvider.notifier)
            .select(nav[index].route);
        context.go(nav[index].route);
        return;
      }
      final ContentEntity document = visibleDocs[index - nav.length];
      Navigator.of(context).pop();
      ref
          .read(desktopNavigationSectionProvider.notifier)
          .select(AppRoutes.documents);
      context.go(AppRoutes.document(document.id));
    }

    return Dialog(
      insetPadding: const EdgeInsets.only(
        top: 96,
        left: 24,
        right: 24,
        bottom: 24,
      ),
      alignment: Alignment.topCenter,
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Material(
          color: scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: context.surfaces.line),
              boxShadow: AppElevation.popover,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.sm,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: TextField(
                    controller: _controller,
                    focusNode: _fieldFocus,
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: '跳转到页面或打开内容…',
                      prefixIcon: LucideIcon('search', size: 17),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                    onChanged: (_) => setState(() => _highlighted = 0),
                    onSubmitted: (_) {
                      if (total > 0) {
                        activate(highlighted);
                      }
                    },
                  ),
                ),
                Divider(height: 1, color: context.surfaces.line),
                // 空态与结果列表共用同一块弹性区域：内容切换时交叉淡入，
                // 列表在查询变化时保持同一个子件，行内选中动效不被重置。
                Flexible(
                  child: NotemarkFadeSwitcher(
                    duration: AppDuration.fast,
                    alignment: Alignment.topCenter,
                    child: KeyedSubtree(
                      key: ValueKey<bool>(total == 0),
                      child: total == 0
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: AppSpacing.xxl,
                              ),
                              child: Text(
                                '没有匹配的页面或内容',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            )
                          : NotemarkScrollbar(
                              child: SingleChildScrollView(
                                // 命令列表是弹层主滚动区：右侧留出滚动条间距。
                                padding: const EdgeInsets.fromLTRB(
                                  0,
                                  AppSpacing.xs,
                                  AppScrollbar.gap,
                                  AppSpacing.xs,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    if (nav.isNotEmpty)
                                      const _PaletteGroup(label: '页面'),
                                    for (
                                      int index = 0;
                                      index < nav.length;
                                      index += 1
                                    )
                                      _PaletteRow(
                                        icon: LucideIcon(nav[index].icon),
                                        title: nav[index].label,
                                        subtitle: nav[index].parentRoute == null
                                            ? null
                                            : DesktopDestinations.forPath(
                                                nav[index].parentRoute!,
                                              )?.label,
                                        selected: index == highlighted,
                                        onTap: () => activate(index),
                                        onHover: () => setState(
                                          () => _highlighted = index,
                                        ),
                                      ),
                                    if (visibleDocs.isNotEmpty)
                                      const _PaletteGroup(label: '最近内容'),
                                    for (
                                      int index = 0;
                                      index < visibleDocs.length;
                                      index += 1
                                    )
                                      _PaletteRow(
                                        icon: const LucideIcon('file-text'),
                                        title: visibleDocs[index].title.isEmpty
                                            ? '未命名文档'
                                            : visibleDocs[index].title,
                                        subtitle:
                                            '修改于 ${_relativeTime(visibleDocs[index].updatedMs)}',
                                        selected:
                                            nav.length + index == highlighted,
                                        onTap: () =>
                                            activate(nav.length + index),
                                        onHover: () => setState(
                                          () =>
                                              _highlighted = nav.length + index,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
                Divider(height: 1, color: context.surfaces.line),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: Row(
                    children: <Widget>[
                      const NotemarkKbd(label: '↑ ↓'),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        '选择',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      const NotemarkKbd(label: 'Enter'),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        '打开',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      const NotemarkKbd(label: 'Esc'),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        '关闭',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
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

  static String _relativeTime(int milliseconds) {
    if (milliseconds <= 0) {
      return '—';
    }
    final Duration diff = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(milliseconds),
    );
    if (diff.inMinutes < 1) {
      return '刚刚';
    }
    if (diff.inHours < 1) {
      return '${diff.inMinutes} 分钟前';
    }
    if (diff.inDays < 1) {
      return '${diff.inHours} 小时前';
    }
    return '${diff.inDays} 天前';
  }
}

class _PaletteGroup extends StatelessWidget {
  const _PaletteGroup({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _PaletteRow extends StatelessWidget {
  const _PaletteRow({
    required this.icon,
    required this.title,
    required this.selected,
    required this.onTap,
    required this.onHover,
    this.subtitle,
  });

  final Widget icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return MouseRegion(
      onEnter: (_) => onHover(),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          margin: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 1,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm + 2,
            vertical: AppSpacing.sm,
          ),
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: selected,
            hovered: false,
            radius: AppRadius.sm,
          ),
          child: Row(
            children: <Widget>[
              IconTheme(
                data: IconThemeData(
                  size: 15,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                child: icon,
              ),
              const SizedBox(width: AppSpacing.sm + 2),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: AppTextSize.body - 0.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
