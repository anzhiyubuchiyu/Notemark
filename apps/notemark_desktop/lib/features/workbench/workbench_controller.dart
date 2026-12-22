import '../shell/desktop_destinations.dart';
import '../shell/desktop_navigation_controller.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

import 'workbench_layout_template_store.dart';
import 'workbench_session_store.dart';

/// 启动时注入的工作台初始会话；为空时创建一个只含工作台的默认会话。
final Provider<WorkbenchSession?> workbenchInitialSessionProvider =
    Provider<WorkbenchSession?>((Ref ref) => null);

/// 会话持久化目标；测试可覆盖。
final Provider<WorkbenchSessionStore?> workbenchSessionStoreProvider =
    Provider<WorkbenchSessionStore?>((Ref ref) => null);

/// 布局模板持久化目标；未注入时模板功能只在内存中可用。
final Provider<WorkbenchLayoutTemplateStore?>
workbenchLayoutTemplateStoreProvider = Provider<WorkbenchLayoutTemplateStore?>(
  (Ref ref) => null,
);

/// 退出时由主进程调用，确保最后一次标签变更已落盘。
class WorkbenchShutdownCoordinator {
  WorkbenchShutdownCoordinator._();

  static final WorkbenchShutdownCoordinator instance =
      WorkbenchShutdownCoordinator._();

  Future<void> Function()? _persist;
  Future<bool> Function()? _closeGuard;
  bool _confirmedForNextPersist = false;

  void registerCloseGuard(Future<bool> Function() guard) => _closeGuard = guard;

  void unregisterCloseGuard(Future<bool> Function() guard) {
    if (_closeGuard == guard) _closeGuard = null;
  }

  /// 菜单“退出应用”已确认未保存内容时，避免窗口关闭流程再次弹确认。
  void markConfirmedForNextPersist() => _confirmedForNextPersist = true;

  void clearConfirmedForNextPersist() => _confirmedForNextPersist = false;

  void register(Future<void> Function() persist) {
    _persist = persist;
  }

  void unregister() {
    _persist = null;
  }

  /// 退出时等待持久化与确认的最长时间；超时后按已确认处理，避免窗口卡住。
  static const Duration _shutdownTimeout = Duration(seconds: 5);

  Future<bool> persist() async {
    final bool alreadyConfirmed = _confirmedForNextPersist;
    _confirmedForNextPersist = false;
    final Future<bool> Function()? guard = _closeGuard;
    if (!alreadyConfirmed && guard != null) {
      try {
        if (!await guard().timeout(_shutdownTimeout)) return false;
      } on TimeoutException {
        // 确认流程超时视为已确认，避免退出被阻塞。
      }
    }
    final Future<void> Function()? callback = _persist;
    if (callback != null) {
      try {
        await callback().timeout(_shutdownTimeout);
      } on TimeoutException {
        // 会话落盘超时不阻塞退出。
      }
    }
    return true;
  }
}

/// 工作台标签会话控制器：分栏、标签、分组、布局模板与持久化。
class WorkbenchTabsController extends Notifier<WorkbenchSession> {
  Timer? _saveTimer;
  int _sequence = 0;
  final List<_ClosedTab> _closedTabs = <_ClosedTab>[];
  final Map<String, List<String>> _mru = <String, List<String>>{};

  bool get hasClosedTabs => _closedTabs.isNotEmpty;

  void _touchMru(String columnId, String tabId) {
    final List<String> recent = _mru.putIfAbsent(columnId, () => <String>[]);
    recent
      ..remove(tabId)
      ..insert(0, tabId);
    if (recent.length > 12) recent.removeLast();
  }

  void _rememberClosed(WorkbenchColumn column, WorkbenchTab tab, int index) {
    _closedTabs.add(_ClosedTab(tab: tab, columnId: column.id, index: index));
    if (_closedTabs.length > 20) _closedTabs.removeAt(0);
  }

  static const List<int> _groupColors = <int>[
    0xFF3B82F6,
    0xFF10B981,
    0xFFF59E0B,
    0xFF8B5CF6,
    0xFFEF4444,
    0xFF06B6D4,
  ];

  @override
  WorkbenchSession build() {
    ref.onDispose(() {
      _saveTimer?.cancel();
      WorkbenchShutdownCoordinator.instance.unregister();
    });
    WorkbenchShutdownCoordinator.instance.register(persistNow);
    final WorkbenchSession? initial = ref.watch(
      workbenchInitialSessionProvider,
    );
    if (initial != null) {
      try {
        return _withoutHubTabs(initial.normalized());
      } on FormatException {
        // 损坏的初始会话退回到默认工作台。
      }
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String columnId = _newId('column');
    final WorkbenchTab dashboard = WorkbenchTab(
      id: _newId('tab'),
      path: AppRoutes.dashboard,
      title: WorkbenchTabKind.dashboard.defaultTitle,
      kind: WorkbenchTabKind.dashboard,
      createdMs: now,
    );
    return WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: columnId,
          tabs: <WorkbenchTab>[dashboard],
          activeTabId: dashboard.id,
        ),
      ],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: columnId,
      savedMs: now,
    );
  }

  String _newId(String prefix) =>
      '$prefix-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';

  /// 恢复会话时移除仅属于左侧导航的根列表标签。
  ///
  /// 知识库、笔记与本地文件根列表只在左侧面板呈现；若旧会话把它们当作
  /// 全屏标签恢复，这里就地替换为工作台，其余标签与分栏结构保持不变。
  WorkbenchSession _withoutHubTabs(WorkbenchSession session) {
    bool changed = false;
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[];
    for (final WorkbenchColumn column in session.columns) {
      final List<WorkbenchTab> tabs = <WorkbenchTab>[];
      for (final WorkbenchTab tab in column.tabs) {
        if (DesktopDestinations.isHubLocation(tab.path)) {
          changed = true;
          continue;
        }
        tabs.add(tab);
      }
      String activeTabId = column.activeTabId;
      if (tabs.isEmpty && column.tabs.isEmpty) {
        if (activeTabId.isNotEmpty) {
          changed = true;
          activeTabId = '';
        }
        columns.add(
          column.copyWith(
            tabs: const <WorkbenchTab>[],
            activeTabId: activeTabId,
          ),
        );
        continue;
      }
      if (tabs.isEmpty) {
        changed = true;
        final int now = _now();
        final WorkbenchTab dashboard = WorkbenchTab(
          id: _newId('tab'),
          path: AppRoutes.dashboard,
          title: WorkbenchTabKind.dashboard.defaultTitle,
          kind: WorkbenchTabKind.dashboard,
          createdMs: now,
        );
        tabs.add(dashboard);
        activeTabId = dashboard.id;
      } else if (!tabs.any((WorkbenchTab tab) => tab.id == activeTabId)) {
        changed = true;
        activeTabId = tabs.first.id;
      }
      columns.add(column.copyWith(tabs: tabs, activeTabId: activeTabId));
    }
    if (!changed) return session;
    return session.copyWith(columns: columns);
  }

  int _now() => DateTime.now().millisecondsSinceEpoch;

  String _normalizePath(String path) {
    final String trimmed = path.trim();
    if (trimmed.isEmpty) {
      return AppRoutes.dashboard;
    }
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null || !trimmed.startsWith('/')) {
      return AppRoutes.dashboard;
    }
    final String pathOnly = uri.path.isEmpty ? AppRoutes.dashboard : uri.path;
    if (!uri.hasQuery || uri.query.isEmpty) return pathOnly;
    return '$pathOnly?${uri.query}';
  }

  WorkbenchColumn? _columnOrNull(String columnId) {
    for (final WorkbenchColumn column in state.columns) {
      if (column.id == columnId) {
        return column;
      }
    }
    return null;
  }

  void _commit(WorkbenchSession next) {
    state = next.normalized();
    _scheduleSave();
  }

  WorkbenchSession _withColumn(
    WorkbenchSession session,
    WorkbenchColumn column, {
    String? activeColumnId,
  }) {
    return session.copyWith(
      columns: <WorkbenchColumn>[
        for (final WorkbenchColumn item in session.columns)
          item.id == column.id ? column : item,
      ],
      activeColumnId: activeColumnId ?? session.activeColumnId,
    );
  }

  /// 在当前活动栏打开路径；任意栏已有同路径标签时激活该标签。
  ///
  /// 知识库、笔记与本地文件根列表属于左侧导航，只切换导航域，不生成标签；
  /// `/files?path=...` 这类具体文件内容仍然作为标签打开。终端与远程文件标签
  /// 打开或激活时，左侧栏跟随到各自入口。
  void openPath(String path, {String? title, String? groupId}) {
    final String normalized = _normalizePath(path);
    if (DesktopDestinations.isHubLocation(normalized)) {
      ref
          .read(desktopNavigationSectionProvider.notifier)
          .select(Uri.parse(normalized).path);
      return;
    }
    for (final WorkbenchColumn candidate in state.columns) {
      final int index = candidate.tabs.indexWhere(
        (WorkbenchTab tab) => tab.path == normalized,
      );
      if (index < 0) continue;
      final WorkbenchTab existing = candidate.tabs[index];
      final List<WorkbenchTab> tabs = <WorkbenchTab>[...candidate.tabs];
      if (title != null && title.isNotEmpty && title != existing.title) {
        tabs[index] = existing.copyWith(title: title);
      }
      _touchMru(candidate.id, existing.id);
      _commit(
        _withColumn(
          state,
          candidate.copyWith(tabs: tabs, activeTabId: existing.id),
          activeColumnId: candidate.id,
        ),
      );
      final WorkbenchTabKind kind = WorkbenchTabKind.fromPath(normalized);
      if (kind == WorkbenchTabKind.terminal ||
          kind == WorkbenchTabKind.remoteFiles) {
        ref
            .read(desktopNavigationSectionProvider.notifier)
            .select(DesktopDestinations.sectionFor(normalized));
      }
      return;
    }

    final WorkbenchColumn column = state.activeColumn ?? state.columns.first;

    final WorkbenchTabKind kind = WorkbenchTabKind.fromPath(normalized);
    final WorkbenchTab tab = WorkbenchTab(
      id: _newId('tab'),
      path: normalized,
      title:
          title ??
          DesktopDestinations.forPath(normalized)?.label ??
          kind.defaultTitle,
      kind: kind,
      groupId: groupId,
      createdMs: _now(),
    );
    final List<WorkbenchTab> tabs = <WorkbenchTab>[...column.tabs];
    int insertAt = tabs.length;
    if (groupId != null) {
      final int lastGrouped = tabs.lastIndexWhere(
        (WorkbenchTab item) => item.groupId == groupId,
      );
      if (lastGrouped >= 0) {
        insertAt = lastGrouped + 1;
      }
    } else {
      // 新标签插入到当前活动标签右侧；没有活动标签时追加到末尾。
      final int activeIndex = tabs.indexWhere(
        (WorkbenchTab item) => item.id == column.activeTabId,
      );
      if (activeIndex >= 0) insertAt = activeIndex + 1;
    }
    insertAt = math.max(
      insertAt,
      tabs.where((WorkbenchTab tab) => tab.pinned).length,
    );
    tabs.insert(insertAt, tab);
    _touchMru(column.id, tab.id);
    _commit(
      _withColumn(state, column.copyWith(tabs: tabs, activeTabId: tab.id)),
    );
    if (kind == WorkbenchTabKind.terminal ||
        kind == WorkbenchTabKind.remoteFiles) {
      ref
          .read(desktopNavigationSectionProvider.notifier)
          .select(DesktopDestinations.sectionFor(normalized));
    }
  }

  void activateTab(String tabId) {
    final WorkbenchColumn? column = state.columnOfTab(tabId);
    if (column == null) {
      return;
    }
    _touchMru(column.id, tabId);
    _commit(
      _withColumn(
        state,
        column.copyWith(activeTabId: tabId),
        activeColumnId: column.id,
      ),
    );
  }

  void activateColumn(String columnId) {
    if (_columnOrNull(columnId) == null || state.activeColumnId == columnId) {
      return;
    }
    _commit(state.copyWith(activeColumnId: columnId));
  }

  void closeTab(String tabId) {
    final WorkbenchColumn? column = state.columnOfTab(tabId);
    if (column == null) {
      return;
    }
    final int index = column.tabs.indexWhere(
      (WorkbenchTab tab) => tab.id == tabId,
    );
    if (index >= 0) {
      _rememberClosed(column, column.tabs[index], index);
      _mru[column.id]?.remove(tabId);
    }
    final List<WorkbenchTab> remaining = <WorkbenchTab>[
      for (final WorkbenchTab tab in column.tabs)
        if (tab.id != tabId) tab,
    ];

    if (remaining.isEmpty) {
      // 若整个会话已无内容标签（只剩左侧枢纽页或全空），关闭后落到首页：
      // 保留一个指向枢纽的标签再切到首页是两次跳转，关闭动作直接收敛为一次。
      if (_noContentTabsLeft(column.id)) {
        _commit(_sessionWithDashboard(column.id));
        return;
      }
      if (state.columns.length > 1) {
        final int columnIndex = state.columns.indexWhere(
          (WorkbenchColumn item) => item.id == column.id,
        );
        final int neighborIndex = columnIndex == 0 ? 1 : columnIndex - 1;
        final List<WorkbenchColumn> columns = <WorkbenchColumn>[
          for (final WorkbenchColumn item in state.columns)
            if (item.id != column.id) item,
        ];
        final int targetIndex = math.min(neighborIndex, columns.length - 1);
        if (!columns.any((WorkbenchColumn item) => item.tabs.isNotEmpty)) {
          final WorkbenchTab dashboard = WorkbenchTab(
            id: _newId('tab'),
            path: AppRoutes.dashboard,
            title: WorkbenchTabKind.dashboard.defaultTitle,
            kind: WorkbenchTabKind.dashboard,
            createdMs: _now(),
          );
          columns[targetIndex] = columns[targetIndex].copyWith(
            tabs: <WorkbenchTab>[dashboard],
            activeTabId: dashboard.id,
          );
        }
        _commit(
          state.copyWith(
            columns: columns,
            activeColumnId: columns[targetIndex].id,
          ),
        );
        return;
      }
      final WorkbenchTab dashboard = WorkbenchTab(
        id: _newId('tab'),
        path: AppRoutes.dashboard,
        title: WorkbenchTabKind.dashboard.defaultTitle,
        kind: WorkbenchTabKind.dashboard,
        createdMs: _now(),
      );
      _commit(
        _withColumn(
          state,
          column.copyWith(
            tabs: <WorkbenchTab>[dashboard],
            activeTabId: dashboard.id,
          ),
        ),
      );
      return;
    }

    final bool activeRemoved = column.activeTabId == tabId;
    String nextActive = column.activeTabId;
    if (activeRemoved) {
      String? recent;
      for (final String id in _mru[column.id] ?? const <String>[]) {
        if (remaining.any((WorkbenchTab tab) => tab.id == id)) {
          recent = id;
          break;
        }
      }
      nextActive =
          recent ??
          remaining[math.min(index < 0 ? 0 : index, remaining.length - 1)].id;
      _touchMru(column.id, nextActive);
    }
    _commit(
      _withColumn(
        state,
        column.copyWith(tabs: remaining, activeTabId: nextActive),
      ),
    );
  }

  /// 关闭 [closingTabId] 之后，整个会话是否已无内容标签（只剩左侧枢纽页）。
  ///
  /// 关闭动作尚未提交，因此这里按「排除该标签」计算。
  bool _noContentTabsLeft(String closingTabId) {
    for (final WorkbenchColumn column in state.columns) {
      for (final WorkbenchTab tab in column.tabs) {
        if (tab.id == closingTabId) continue;
        if (DesktopDestinations.isHubLocation(tab.path)) continue;
        return false;
      }
    }
    return true;
  }

  /// 把整个会话收敛为单栏单标签的首页，作为关闭最后一个内容标签后的落点。
  ///
  /// 与逐个关闭再补首页相比，这一次提交就让地址与活动标签同时落到首页，
  /// 不会出现「先切到枢纽路由、再切回首页」的两次跳转。
  WorkbenchSession _sessionWithDashboard(String columnId) {
    final int now = _now();
    final WorkbenchTab dashboard = WorkbenchTab(
      id: _newId('tab'),
      path: AppRoutes.dashboard,
      title: WorkbenchTabKind.dashboard.defaultTitle,
      kind: WorkbenchTabKind.dashboard,
      createdMs: now,
    );
    final WorkbenchColumn source =
        _columnOrNull(columnId) ?? state.activeColumn ?? state.columns.first;
    final WorkbenchColumn rebuilt = source.copyWith(
      tabs: <WorkbenchTab>[dashboard],
      activeTabId: dashboard.id,
    );
    _mru[rebuilt.id] = <String>[dashboard.id];
    return state.copyWith(
      columns: <WorkbenchColumn>[rebuilt],
      activeColumnId: rebuilt.id,
    );
  }

  /// 判断标签是否指向指定会话：`/conversations/<id>` 与 `/ai-remote/<id>`。
  ///
  /// 一条会话可以用对话页与远端页两种路径同时打开，两种下标都算同一个会话；
  /// 只比较路径首段与第二段，查询参数与后续片段不影响归属。
  static bool _tabTargetsConversation(WorkbenchTab tab, String conversationId) {
    if (conversationId.isEmpty) return false;
    final List<String> segments =
        Uri.tryParse(tab.path)?.pathSegments ?? const <String>[];
    if (segments.length < 2 || segments[1] != conversationId) return false;
    return segments.first == 'conversations' || segments.first == 'ai-remote';
  }

  /// 关闭所有指向该会话的标签，返回关闭的标签数。
  ///
  /// 会话被删除后调用：两种会话路径的标签一并关闭，避免留下打不开的标签。
  int closeConversationTabs(String conversationId) => closeTabsWhere(
    (WorkbenchTab tab) => _tabTargetsConversation(tab, conversationId),
  );

  /// 关闭所有指向该内容的标签（笔记、知识库条目），返回关闭的标签数。
  ///
  /// 内容被删除后调用；不关闭会留下一个指向已删内容的标签，点开即报找不到。
  /// 只比较路径段，查询参数与后续片段不影响归属。
  int closeContentTabs(String contentId) {
    if (contentId.isEmpty) return 0;
    return closeTabsWhere((WorkbenchTab tab) {
      final List<String> segments =
          Uri.tryParse(tab.path)?.pathSegments ?? const <String>[];
      return segments.length >= 2 &&
          segments.first == AppRoutes.documents.substring(1) &&
          segments[1] == contentId;
    });
  }

  /// 关闭所有匹配的标签，返回关闭的标签数。
  ///
  /// 内部逐个走 [closeTab]：活动标签回落到最近使用的同栏标签或邻居、空栏并入
  /// 相邻栏、已关闭标签栈与 MRU 清理都与单个关闭一致。先取标签快照再关闭，
  /// 因为关闭会改变栏内位置与活动标签。
  int closeTabsWhere(bool Function(WorkbenchTab tab) test) {
    final List<String> tabIds = <String>[
      for (final WorkbenchColumn column in state.columns)
        for (final WorkbenchTab tab in column.tabs)
          if (test(tab)) tab.id,
    ];
    int closed = 0;
    for (final String tabId in tabIds) {
      if (state.findTab(tabId) == null) continue;
      closeTab(tabId);
      closed++;
    }
    return closed;
  }

  /// 重新打开最近关闭的标签；优先复用已有同路径标签。
  bool reopenClosedTab() {
    while (_closedTabs.isNotEmpty) {
      final _ClosedTab closed = _closedTabs.removeLast();
      final WorkbenchSession session = state;
      for (final WorkbenchColumn candidate in session.columns) {
        final int index = candidate.tabs.indexWhere(
          (WorkbenchTab tab) => tab.path == closed.tab.path,
        );
        if (index < 0) continue;
        final WorkbenchTab existing = candidate.tabs[index];
        _touchMru(candidate.id, existing.id);
        _commit(
          _withColumn(
            session,
            candidate.copyWith(activeTabId: existing.id),
            activeColumnId: candidate.id,
          ),
        );
        return true;
      }
      final WorkbenchColumn? original = _columnOrNull(closed.columnId);
      final WorkbenchColumn column =
          original ?? session.activeColumn ?? session.columns.first;
      final List<WorkbenchTab> tabs = <WorkbenchTab>[...column.tabs];
      final int pinnedCount = tabs
          .where((WorkbenchTab item) => item.pinned)
          .length;
      final int requested = closed.index.clamp(0, tabs.length);
      final int insertAt = closed.tab.pinned
          ? requested.clamp(0, pinnedCount)
          : requested.clamp(pinnedCount, tabs.length);
      tabs.insert(insertAt, closed.tab);
      _touchMru(column.id, closed.tab.id);
      _commit(
        _withColumn(
          session,
          column.copyWith(tabs: tabs, activeTabId: closed.tab.id),
          activeColumnId: column.id,
        ),
      );
      return true;
    }
    return false;
  }

  void closeOtherTabs(String tabId) {
    final WorkbenchColumn? column = state.columnOfTab(tabId);
    if (column == null) {
      return;
    }
    final List<WorkbenchTab> kept = <WorkbenchTab>[
      for (final WorkbenchTab tab in column.tabs)
        if (tab.id == tabId || tab.pinned) tab,
    ];
    for (var index = 0; index < column.tabs.length; index++) {
      final WorkbenchTab tab = column.tabs[index];
      if (tab.id != tabId) _rememberClosed(column, tab, index);
    }
    _mru[column.id] = <String>[tabId];
    _commit(
      _withColumn(state, column.copyWith(tabs: kept, activeTabId: tabId)),
    );
  }

  /// 关闭所有分栏中的所有标签，保留当前分栏并回到默认工作台。
  ///
  /// 返回被关闭的标签，供界面释放对应的文档编辑器。
  List<WorkbenchTab> closeAllTabs() {
    final List<WorkbenchTab> all = <WorkbenchTab>[
      for (final WorkbenchColumn column in state.columns) ...column.tabs,
    ];
    if (all.isEmpty) {
      return const <WorkbenchTab>[];
    }
    for (final WorkbenchColumn column in state.columns) {
      for (var index = 0; index < column.tabs.length; index++) {
        _rememberClosed(column, column.tabs[index], index);
      }
    }
    _mru.clear();
    final String columnId = state.activeColumn?.id ?? state.columns.first.id;
    final int now = _now();
    final WorkbenchTab dashboard = WorkbenchTab(
      id: _newId('tab'),
      path: AppRoutes.dashboard,
      title: WorkbenchTabKind.dashboard.defaultTitle,
      kind: WorkbenchTabKind.dashboard,
      createdMs: now,
    );
    _commit(
      state.copyWith(
        columns: <WorkbenchColumn>[
          WorkbenchColumn(
            id: columnId,
            tabs: <WorkbenchTab>[dashboard],
            activeTabId: dashboard.id,
          ),
        ],
        groups: const <WorkbenchTabGroup>[],
        activeColumnId: columnId,
        clearLayout: true,
      ),
    );
    return all;
  }

  /// 栏内排序；[targetIndex] 为插入位置。拖动排序不改变活动标签。
  void reorderTab(String tabId, int targetIndex) {
    final WorkbenchColumn? column = state.columnOfTab(tabId);
    if (column == null) {
      return;
    }
    final int oldIndex = column.tabs.indexWhere(
      (WorkbenchTab tab) => tab.id == tabId,
    );
    if (oldIndex < 0) {
      return;
    }
    final List<WorkbenchTab> tabs = <WorkbenchTab>[...column.tabs];
    final WorkbenchTab tab = tabs.removeAt(oldIndex);
    final int pinnedCount = tabs
        .where((WorkbenchTab item) => item.pinned)
        .length;
    final int requested = targetIndex.clamp(0, tabs.length);
    final int insertAt = tab.pinned
        ? requested.clamp(0, pinnedCount)
        : requested.clamp(pinnedCount, tabs.length);
    tabs.insert(insertAt, tab);
    _commit(_withColumn(state, column.copyWith(tabs: tabs)));
  }

  /// 固定/取消固定标签；固定组始终排在栏内最左侧。
  void togglePinned(String tabId) {
    final WorkbenchColumn? column = state.columnOfTab(tabId);
    if (column == null) return;
    final int index = column.tabs.indexWhere(
      (WorkbenchTab tab) => tab.id == tabId,
    );
    if (index < 0) return;
    final WorkbenchTab tab = column.tabs[index];
    final bool pinned = !tab.pinned;
    final WorkbenchTab updated = tab.copyWith(
      pinned: pinned,
      clearGroup: pinned,
    );
    final List<WorkbenchTab> tabs = <WorkbenchTab>[...column.tabs]
      ..removeAt(index);
    final int pinnedCount = tabs
        .where((WorkbenchTab item) => item.pinned)
        .length;
    tabs.insert(pinnedCount.clamp(0, tabs.length), updated);
    _commit(
      _withColumn(state, column.copyWith(tabs: tabs, activeTabId: updated.id)),
    );
  }

  /// 跨栏移动标签。
  void moveTab(
    String tabId, {
    required String targetColumnId,
    required int targetIndex,
  }) {
    final WorkbenchColumn? source = state.columnOfTab(tabId);
    final WorkbenchColumn? target = _columnOrNull(targetColumnId);
    if (source == null || target == null) {
      return;
    }
    if (source.id == target.id) {
      final int oldIndex = source.tabs.indexWhere(
        (WorkbenchTab item) => item.id == tabId,
      );
      final int adjusted = oldIndex >= 0 && oldIndex < targetIndex
          ? targetIndex - 1
          : targetIndex;
      reorderTab(tabId, adjusted);
      return;
    }

    final WorkbenchTab tab = source.tabs.firstWhere(
      (WorkbenchTab item) => item.id == tabId,
    );
    final int sourceIndex = source.tabs.indexWhere(
      (WorkbenchTab item) => item.id == tabId,
    );
    final List<WorkbenchTab> sourceRemaining = <WorkbenchTab>[
      for (final WorkbenchTab item in source.tabs)
        if (item.id != tabId) item,
    ];
    final List<WorkbenchTab> targetTabs = <WorkbenchTab>[...target.tabs];
    final int targetPinnedCount = targetTabs
        .where((WorkbenchTab item) => item.pinned)
        .length;
    final int requested = targetIndex.clamp(0, targetTabs.length);
    final int insertAt = tab.pinned
        ? requested.clamp(0, targetPinnedCount)
        : requested.clamp(targetPinnedCount, targetTabs.length);
    targetTabs.insert(insertAt, tab);

    final String sourceActive = source.activeTabId == tabId
        ? (sourceRemaining.isEmpty
              ? ''
              : sourceRemaining[math.min(
                      sourceIndex,
                      sourceRemaining.length - 1,
                    )]
                    .id)
        : source.activeTabId;

    final List<WorkbenchColumn> columns = <WorkbenchColumn>[];
    for (final WorkbenchColumn column in state.columns) {
      if (column.id == source.id) {
        columns.add(
          column.copyWith(tabs: sourceRemaining, activeTabId: sourceActive),
        );
      } else if (column.id == target.id) {
        columns.add(column.copyWith(tabs: targetTabs, activeTabId: tabId));
      } else {
        columns.add(column);
      }
    }
    _commit(state.copyWith(columns: columns, activeColumnId: target.id));
    _touchMru(target.id, tabId);
    _mru[source.id]?.remove(tabId);
  }

  /// 在指定分栏的相邻方向新建空白分栏，原分栏的标签保持不动。
  ///
  /// 新分栏获得焦点，便于随后从左侧导航打开页面或拖入标签；达到最大分区
  /// 数时返回 false。
  bool splitColumnToNewColumn(
    String columnId, {
    WorkbenchSplitAxis axis = WorkbenchSplitAxis.horizontal,
  }) {
    if (state.columns.length >= WorkbenchSession.maxColumns) {
      return false;
    }
    final int sourceIndex = state.columns.indexWhere(
      (WorkbenchColumn column) => column.id == columnId,
    );
    if (sourceIndex < 0) {
      return false;
    }
    final WorkbenchColumn source = state.columns[sourceIndex];
    final WorkbenchColumn newColumn = WorkbenchColumn(
      id: _newId('column'),
      tabs: const <WorkbenchTab>[],
      activeTabId: '',
    );
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[...state.columns];
    columns.insert(sourceIndex + 1, newColumn);
    final WorkbenchLayoutNode layout = state.effectiveLayout.replaceColumn(
      source.id,
      WorkbenchLayoutNode.split(
        direction: axis,
        leading: WorkbenchLayoutNode.leaf(source.id),
        trailing: WorkbenchLayoutNode.leaf(newColumn.id),
      ),
    );
    _commit(
      state.copyWith(
        columns: columns,
        activeColumnId: newColumn.id,
        layout: layout,
      ),
    );
    return true;
  }

  /// 关闭分栏，把其中标签并入相邻栏。
  void closeColumn(String columnId) {
    if (state.columns.length <= 1) {
      return;
    }
    final int index = state.columns.indexWhere(
      (WorkbenchColumn column) => column.id == columnId,
    );
    if (index < 0) {
      return;
    }
    final WorkbenchColumn removed = state.columns[index];
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[
      for (final WorkbenchColumn column in state.columns)
        if (column.id != columnId) column,
    ];
    final int targetIndex = index == 0 ? 0 : index - 1;
    final WorkbenchColumn target = columns[targetIndex];
    final List<WorkbenchTab> merged = <WorkbenchTab>[
      ...target.tabs,
      ...removed.tabs,
    ];
    final String activeTabId = removed.activeTabId.isNotEmpty
        ? removed.activeTabId
        : (target.activeTabId.isNotEmpty
              ? target.activeTabId
              : (merged.isEmpty ? '' : merged.first.id));
    columns[targetIndex] = target.copyWith(
      tabs: merged,
      activeTabId: activeTabId,
    );
    _commit(
      state.copyWith(columns: columns, activeColumnId: columns[targetIndex].id),
    );
  }

  /// 合并为单栏，保留全部标签。
  void collapseToSingleColumn() {
    if (state.columns.length <= 1) {
      return;
    }
    final WorkbenchColumn first = state.columns.first;
    final List<WorkbenchTab> tabs = <WorkbenchTab>[
      for (final WorkbenchColumn column in state.columns) ...column.tabs,
    ];
    final String activeTabId = first.activeTabId.isNotEmpty
        ? first.activeTabId
        : (tabs.isEmpty ? '' : tabs.first.id);
    _commit(
      state.copyWith(
        columns: <WorkbenchColumn>[
          first.copyWith(tabs: tabs, activeTabId: activeTabId, flex: 1),
        ],
        activeColumnId: first.id,
      ),
    );
  }

  /// 调整一个分隔条的位置，路径只指向分区树的分支。
  void resizeSplit(List<int> path, double fraction) {
    _commit(
      state.copyWith(layout: state.effectiveLayout.resizeAt(path, fraction)),
    );
  }

  /// 调整相邻两栏的权重；正数加宽左栏。
  void resizeColumns(String leftId, String rightId, int delta) {
    final WorkbenchColumn? left = _columnOrNull(leftId);
    final WorkbenchColumn? right = _columnOrNull(rightId);
    if (left == null || right == null || delta == 0) {
      return;
    }
    final int nextLeft = (left.flex + delta).clamp(1, 6);
    final int nextRight = (right.flex - delta).clamp(1, 6);
    if (nextLeft == left.flex && nextRight == right.flex) {
      return;
    }
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[
      for (final WorkbenchColumn column in state.columns)
        if (column.id == left.id)
          column.copyWith(flex: nextLeft)
        else if (column.id == right.id)
          column.copyWith(flex: nextRight)
        else
          column,
    ];
    _commit(state.copyWith(columns: columns));
  }

  void setColumnFlex(String columnId, int flex) {
    final WorkbenchColumn? column = _columnOrNull(columnId);
    if (column == null) {
      return;
    }
    final int clamped = flex.clamp(1, 6);
    if (column.flex == clamped) {
      return;
    }
    _commit(_withColumn(state, column.copyWith(flex: clamped)));
  }

  /// 创建分组并收纳标签，返回分组 ID。
  String? createGroup(
    Iterable<String> tabIds, {
    String? name,
    int? colorValue,
  }) {
    final Set<String> selected = <String>{
      for (final String tabId in tabIds)
        if (state.findTab(tabId) != null) tabId,
    };
    if (selected.isEmpty) {
      return null;
    }
    final String groupId = _newId('group');
    final String trimmedName = name?.trim() ?? '';
    final WorkbenchTabGroup group = WorkbenchTabGroup(
      id: groupId,
      name: trimmedName.isEmpty ? '分组 ${state.groups.length + 1}' : trimmedName,
      colorValue:
          colorValue ?? _groupColors[state.groups.length % _groupColors.length],
    );
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[
      for (final WorkbenchColumn column in state.columns)
        column.copyWith(
          tabs: <WorkbenchTab>[
            for (final WorkbenchTab tab in column.tabs)
              selected.contains(tab.id) ? tab.copyWith(groupId: groupId) : tab,
          ],
        ),
    ];
    _commit(
      state.copyWith(
        columns: columns,
        groups: <WorkbenchTabGroup>[...state.groups, group],
      ),
    );
    return groupId;
  }

  void assignTabToGroup(String tabId, String? groupId) {
    final WorkbenchTab? target = state.findTab(tabId);
    if (target == null || target.pinned) return;
    if (groupId != null && state.groupById(groupId) == null) {
      return;
    }
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[
      for (final WorkbenchColumn column in state.columns)
        _assignInColumn(column, tabId, groupId),
    ];
    _commit(state.copyWith(columns: columns));
  }

  /// 把标签放进分组时同步移位，使同组标签在标签条上连续显示。
  WorkbenchColumn _assignInColumn(
    WorkbenchColumn column,
    String tabId,
    String? groupId,
  ) {
    final int index = column.tabs.indexWhere(
      (WorkbenchTab tab) => tab.id == tabId,
    );
    if (index < 0) {
      return column;
    }
    final WorkbenchTab tab = column.tabs[index];
    final WorkbenchTab updated = groupId == null
        ? tab.copyWith(clearGroup: true)
        : tab.copyWith(groupId: groupId);
    final List<WorkbenchTab> tabs = <WorkbenchTab>[...column.tabs];
    if (groupId == null) {
      tabs[index] = updated;
    } else {
      tabs.removeAt(index);
      final int lastGrouped = tabs.lastIndexWhere(
        (WorkbenchTab item) => item.groupId == groupId,
      );
      final int insertAt = lastGrouped >= 0 ? lastGrouped + 1 : tabs.length;
      tabs.insert(insertAt, updated);
    }
    return column.copyWith(tabs: tabs);
  }

  void renameGroup(String groupId, String name) {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _commit(
      state.copyWith(
        groups: <WorkbenchTabGroup>[
          for (final WorkbenchTabGroup group in state.groups)
            group.id == groupId ? group.copyWith(name: trimmed) : group,
        ],
      ),
    );
  }

  void toggleGroupCollapsed(String groupId) {
    _commit(
      state.copyWith(
        groups: <WorkbenchTabGroup>[
          for (final WorkbenchTabGroup group in state.groups)
            group.id == groupId
                ? group.copyWith(collapsed: !group.collapsed)
                : group,
        ],
      ),
    );
  }

  void removeGroup(String groupId) {
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[
      for (final WorkbenchColumn column in state.columns)
        column.copyWith(
          tabs: <WorkbenchTab>[
            for (final WorkbenchTab tab in column.tabs)
              tab.groupId == groupId ? tab.copyWith(clearGroup: true) : tab,
          ],
        ),
    ];
    _commit(
      state.copyWith(
        columns: columns,
        groups: <WorkbenchTabGroup>[
          for (final WorkbenchTabGroup group in state.groups)
            if (group.id != groupId) group,
        ],
      ),
    );
  }

  /// 把新建待办标签（`/todos/new`）换成刚创建的真实待办路径。
  ///
  /// 新建表单与详情页共用同一个标签位置：创建成功后原地换成 `/todos/<id>`，
  /// 不再多出一个指向新建页的标签。已有同路径标签时只切换路径与标题。
  void replaceTodoNewTab(String todoId, {String? title}) {
    if (todoId.isEmpty) return;
    final String nextPath = AppRoutes.todo(todoId);
    final WorkbenchTabKind nextKind = WorkbenchTabKind.fromPath(nextPath);
    bool changed = false;
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[];
    for (final WorkbenchColumn column in state.columns) {
      final List<WorkbenchTab> tabs = <WorkbenchTab>[];
      for (final WorkbenchTab tab in column.tabs) {
        if (tab.path == AppRoutes.todoNew) {
          changed = true;
          tabs.add(
            tab.copyWith(
              path: nextPath,
              kind: nextKind,
              title: (title == null || title.isEmpty)
                  ? nextKind.defaultTitle
                  : title,
            ),
          );
        } else {
          tabs.add(tab);
        }
      }
      columns.add(column.copyWith(tabs: tabs));
    }
    if (changed) {
      _commit(state.copyWith(columns: columns));
    }
  }

  /// 按路径批量同步文档标题（来自文档列表）。
  void updateTitles(Map<String, String> titlesByPath) {
    bool changed = false;
    final List<WorkbenchColumn> columns = <WorkbenchColumn>[];
    for (final WorkbenchColumn column in state.columns) {
      final List<WorkbenchTab> tabs = <WorkbenchTab>[];
      for (final WorkbenchTab tab in column.tabs) {
        final String? title = titlesByPath[tab.path];
        if (title != null && title.isNotEmpty && title != tab.title) {
          changed = true;
          tabs.add(tab.copyWith(title: title));
        } else {
          tabs.add(tab);
        }
      }
      columns.add(column.copyWith(tabs: tabs));
    }
    if (!changed) {
      return;
    }
    _commit(state.copyWith(columns: columns));
  }

  /// 应用布局模板：只调整分栏数量、权重与活动栏，不新增页面内容。
  bool applyLayoutTemplate(DesktopLayoutTemplate template) {
    final WorkbenchLayoutTemplatePayload payload;
    try {
      payload = WorkbenchLayoutTemplatePayload.decode(template.payload);
    } on FormatException {
      return false;
    }
    final int targetCount = payload.columnFlex.length.clamp(
      1,
      WorkbenchSession.maxColumns,
    );
    final List<WorkbenchColumn> columns;
    if (targetCount < state.columns.length) {
      final List<WorkbenchColumn> kept = state.columns
          .take(targetCount)
          .toList();
      final List<WorkbenchTab> overflowTabs = <WorkbenchTab>[
        for (final WorkbenchColumn column in state.columns.skip(targetCount))
          ...column.tabs,
      ];
      final WorkbenchColumn last = kept.last;
      final List<WorkbenchTab> merged = <WorkbenchTab>[
        ...last.tabs,
        ...overflowTabs,
      ];
      kept[kept.length - 1] = last.copyWith(
        tabs: merged,
        activeTabId: last.activeTabId.isNotEmpty
            ? last.activeTabId
            : (merged.isEmpty ? '' : merged.first.id),
      );
      columns = kept;
    } else {
      columns = <WorkbenchColumn>[...state.columns];
      while (columns.length < targetCount) {
        columns.add(
          WorkbenchColumn(
            id: _newId('column'),
            tabs: const <WorkbenchTab>[],
            activeTabId: '',
          ),
        );
      }
    }

    final List<WorkbenchColumn> weighted = <WorkbenchColumn>[
      for (int index = 0; index < columns.length; index += 1)
        columns[index].copyWith(flex: payload.columnFlex[index]),
    ];
    final int activeIndex = payload.activeColumnIndex.clamp(
      0,
      weighted.length - 1,
    );
    _commit(
      state.copyWith(
        columns: weighted,
        activeColumnId: weighted[activeIndex].id,
        clearLayout: payload.layout == null,
        layout: payload.layout
            ?.retainColumns(<String>{
              for (int index = 0; index < weighted.length; index++) '$index',
            })
            ?.mapColumnIds((String index) => weighted[int.parse(index)].id),
      ),
    );
    return true;
  }

  void _scheduleSave() {
    final WorkbenchSessionStore? store = ref.read(
      workbenchSessionStoreProvider,
    );
    if (store == null) {
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persist());
    });
  }

  /// 立即写入会话文件；退出与测试使用。
  Future<void> persistNow() async {
    _saveTimer?.cancel();
    await _persist();
  }

  Future<void> _persist() async {
    final WorkbenchSessionStore? store = ref.read(
      workbenchSessionStoreProvider,
    );
    if (store == null) {
      return;
    }
    final WorkbenchSession captured = state;
    final int now = DateTime.now().millisecondsSinceEpoch;
    await store.save(captured.copyWith(savedMs: now));
    if (identical(state, captured)) {
      state = state.copyWith(savedMs: now);
    }
  }
}

final NotifierProvider<WorkbenchTabsController, WorkbenchSession>
workbenchTabsProvider =
    NotifierProvider<WorkbenchTabsController, WorkbenchSession>(
      WorkbenchTabsController.new,
    );

/// 布局模板列表：最多保存 30 个。
class WorkbenchLayoutTemplatesController
    extends AsyncNotifier<List<DesktopLayoutTemplate>> {
  int _sequence = 0;

  @override
  Future<List<DesktopLayoutTemplate>> build() async {
    final WorkbenchLayoutTemplateStore? store = ref.watch(
      workbenchLayoutTemplateStoreProvider,
    );
    if (store == null) {
      return const <DesktopLayoutTemplate>[];
    }
    return store.load();
  }

  Future<DesktopLayoutTemplate?> saveCurrentLayout({String? name}) async {
    final WorkbenchLayoutTemplateStore? store = ref.read(
      workbenchLayoutTemplateStoreProvider,
    );
    if (store == null) {
      return null;
    }
    final List<DesktopLayoutTemplate> current = await future;
    if (current.length >= DesktopLayoutTemplate.maxTemplates) {
      return null;
    }
    final WorkbenchSession session = ref.read(workbenchTabsProvider);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String trimmed = name?.trim() ?? '';
    final DesktopLayoutTemplate template = DesktopLayoutTemplate(
      id: 'template-$now-${_sequence++}',
      name: trimmed.isEmpty ? '布局 ${current.length + 1}' : trimmed,
      payload: WorkbenchLayoutTemplatePayload.fromSession(session).encode(),
      createdMs: now,
      updatedMs: now,
    );
    final List<DesktopLayoutTemplate> next = <DesktopLayoutTemplate>[
      template,
      ...current,
    ];
    await store.save(next);
    state = AsyncData<List<DesktopLayoutTemplate>>(next);
    return template;
  }

  Future<void> deleteTemplate(String id) async {
    final WorkbenchLayoutTemplateStore? store = ref.read(
      workbenchLayoutTemplateStoreProvider,
    );
    final List<DesktopLayoutTemplate> current =
        state.value ?? const <DesktopLayoutTemplate>[];
    if (store == null) {
      return;
    }
    final List<DesktopLayoutTemplate> next = <DesktopLayoutTemplate>[
      for (final DesktopLayoutTemplate template in current)
        if (template.id != id) template,
    ];
    await store.save(next);
    state = AsyncData<List<DesktopLayoutTemplate>>(next);
  }

  Future<void> renameTemplate(String id, String name) async {
    final WorkbenchLayoutTemplateStore? store = ref.read(
      workbenchLayoutTemplateStoreProvider,
    );
    final List<DesktopLayoutTemplate> current =
        state.value ?? const <DesktopLayoutTemplate>[];
    final String trimmed = name.trim();
    if (store == null || trimmed.isEmpty) {
      return;
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    final List<DesktopLayoutTemplate> next = <DesktopLayoutTemplate>[
      for (final DesktopLayoutTemplate template in current)
        template.id == id
            ? DesktopLayoutTemplate(
                id: template.id,
                name: trimmed,
                payload: template.payload,
                createdMs: template.createdMs,
                updatedMs: now,
              )
            : template,
    ];
    await store.save(next);
    state = AsyncData<List<DesktopLayoutTemplate>>(next);
  }

  /// 应用模板并把结果写回当前会话。
  bool applyTemplate(DesktopLayoutTemplate template) {
    return ref
        .read(workbenchTabsProvider.notifier)
        .applyLayoutTemplate(template);
  }
}

final AsyncNotifierProvider<
  WorkbenchLayoutTemplatesController,
  List<DesktopLayoutTemplate>
>
workbenchLayoutTemplatesProvider =
    AsyncNotifierProvider<
      WorkbenchLayoutTemplatesController,
      List<DesktopLayoutTemplate>
    >(WorkbenchLayoutTemplatesController.new);

class _ClosedTab {
  const _ClosedTab({
    required this.tab,
    required this.columnId,
    required this.index,
  });

  final WorkbenchTab tab;
  final String columnId;
  final int index;
}
