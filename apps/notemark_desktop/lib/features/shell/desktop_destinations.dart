import 'package:notemark_core/notemark_core.dart';

/// 所有可导航页面的名称、图标、层级和搜索别名。
class DesktopDestination {
  const DesktopDestination({
    required this.route,
    required this.label,
    required this.icon,
    required this.kind,
    this.parentRoute,
    this.keywords = const <String>[],
  });

  final String route;
  final String label;
  final String icon;
  final WorkbenchTabKind kind;
  final String? parentRoute;
  final List<String> keywords;

  String get id => route;

  bool matches(String query) {
    final String normalized = query.trim().toLowerCase();
    return normalized.isEmpty ||
        <String>[
          label,
          ...keywords,
        ].any((text) => text.toLowerCase().contains(normalized));
  }
}

abstract final class DesktopDestinations {
  static const List<DesktopDestination> all = <DesktopDestination>[
    DesktopDestination(
      route: AppRoutes.dashboard,
      label: '工作台',
      icon: 'layout-grid',
      kind: WorkbenchTabKind.dashboard,
    ),
    DesktopDestination(
      route: AppRoutes.conversations,
      label: 'AGENT',
      icon: 'message-circle',
      kind: WorkbenchTabKind.assistant,
      keywords: <String>['AGENT', 'AI 助手', 'AI', '助手'],
    ),
    DesktopDestination(
      route: AppRoutes.documents,
      label: '知识库',
      icon: 'library',
      kind: WorkbenchTabKind.documents,
      keywords: <String>['知识库', '文档', '目录', '内容'],
    ),
    DesktopDestination(
      route: AppRoutes.notes,
      label: '笔记',
      icon: 'square-pen',
      kind: WorkbenchTabKind.notes,
      keywords: <String>['笔记', '文字笔记', 'Markdown 笔记'],
    ),
    DesktopDestination(
      route: AppRoutes.files,
      label: '本地文件',
      icon: 'folder-open',
      kind: WorkbenchTabKind.files,
    ),
    DesktopDestination(
      route: AppRoutes.terminal,
      label: '终端',
      icon: 'terminal',
      kind: WorkbenchTabKind.terminal,
      keywords: <String>['终端', 'terminal', '命令行', 'SSH', 'ssh'],
    ),
    DesktopDestination(
      route: AppRoutes.remoteFiles,
      label: '远程文件',
      icon: 'network',
      kind: WorkbenchTabKind.remoteFiles,
      keywords: <String>['远程文件', 'SFTP', 'FTP', 'SMB', '共享文件夹'],
    ),
    DesktopDestination(
      route: AppRoutes.todos,
      label: '待办',
      icon: 'list-checks',
      kind: WorkbenchTabKind.todos,
    ),
    DesktopDestination(
      route: AppRoutes.search,
      label: '搜索',
      icon: 'search',
      kind: WorkbenchTabKind.search,
      keywords: <String>['全局搜索'],
    ),
    DesktopDestination(
      route: AppRoutes.spaces,
      label: '数据空间',
      icon: 'database',
      kind: WorkbenchTabKind.spaces,
    ),
    DesktopDestination(
      route: AppRoutes.settings,
      label: '设置',
      icon: 'settings',
      kind: WorkbenchTabKind.settings,
    ),
    DesktopDestination(
      route: AppRoutes.recentNotes,
      label: '最近打开',
      icon: 'history',
      kind: WorkbenchTabKind.recent,
      parentRoute: AppRoutes.documents,
      keywords: <String>['最近笔记'],
    ),
    DesktopDestination(
      route: AppRoutes.tagsManage,
      label: '全部标签',
      icon: 'tags',
      kind: WorkbenchTabKind.tags,
      parentRoute: AppRoutes.documents,
    ),
    DesktopDestination(
      route: AppRoutes.links,
      label: '链接集',
      icon: 'link',
      kind: WorkbenchTabKind.links,
      parentRoute: AppRoutes.documents,
    ),
    DesktopDestination(
      route: AppRoutes.noteGraph,
      label: '关系图谱',
      icon: 'workflow',
      kind: WorkbenchTabKind.noteGraph,
      parentRoute: AppRoutes.documents,
    ),
    DesktopDestination(
      route: AppRoutes.attachments,
      label: '附件管理',
      icon: 'paperclip',
      kind: WorkbenchTabKind.attachments,
      parentRoute: AppRoutes.documents,
    ),
    DesktopDestination(
      route: AppRoutes.trash,
      label: '回收站',
      icon: 'trash-2',
      kind: WorkbenchTabKind.trash,
      parentRoute: AppRoutes.documents,
      keywords: <String>['回收站', '已删除', '恢复'],
    ),
    DesktopDestination(
      route: AppRoutes.assistantMemoryGraph,
      label: 'AI 记忆图谱',
      icon: 'workflow',
      kind: WorkbenchTabKind.assistantMemoryGraph,
      parentRoute: AppRoutes.conversations,
    ),
    DesktopDestination(
      route: AppRoutes.recentMessages,
      label: '最近消息',
      icon: 'message-square',
      kind: WorkbenchTabKind.recentMessages,
      parentRoute: AppRoutes.conversations,
      keywords: <String>['最近消息', '消息', '待验收', '已验收'],
    ),
    DesktopDestination(
      route: AppRoutes.dataTransfer,
      label: '数据导入导出',
      icon: 'arrow-up-down',
      kind: WorkbenchTabKind.dataTransfer,
      parentRoute: AppRoutes.spaces,
    ),
    DesktopDestination(
      route: AppRoutes.library,
      label: '主题库',
      icon: 'palette',
      kind: WorkbenchTabKind.library,
      parentRoute: AppRoutes.settings,
      keywords: <String>['主题', '外观'],
    ),
  ];

  /// 由外壳左侧导航面板承载的入口。
  ///
  /// 这些入口由「活动栏 + 列表面板 + 编辑区」三列结构承载：点击活动栏只切换
  /// 左侧列表内容，编辑区保持当前标签。终端与远程文件的会话/连接列表在
  /// 左侧面板里，画面与目录浏览在编辑区标签里。
  static const Set<String> navigationRoutes = <String>{
    AppRoutes.conversations,
    AppRoutes.documents,
    AppRoutes.notes,
    AppRoutes.todos,
    AppRoutes.files,
    AppRoutes.terminal,
    AppRoutes.remoteFiles,
  };

  /// 左侧面板与编辑区联动的入口。
  ///
  /// 点击这些入口除了切换左侧列表，还要在当前分栏打开或激活它的标签：
  /// 终端画面与远端目录浏览都只存在于编辑区，只有左侧列表看不到工作内容。
  static const Set<String> workspaceRoutes = <String>{
    AppRoutes.terminal,
    AppRoutes.remoteFiles,
  };

  /// 左侧导航承载的枢纽路由：这些地址只切换左侧列表，不占工作台标签。
  ///
  /// `/files` 带非空 `path` 或 `view=editor` 时表示具体文件内容，仍按标签打开；
  /// 仅带 `projectId` 等目录筛选参数时仍是左侧导航。
  static const Set<String> hubRoutes = <String>{
    AppRoutes.documents,
    AppRoutes.notes,
    AppRoutes.files,
  };

  /// 该地址是否只是左侧导航枢纽（不含具体内容）。
  static bool isHubLocation(String location) {
    final Uri? uri = Uri.tryParse(location);
    if (uri == null) return false;
    if (!hubRoutes.contains(uri.path)) return false;
    if (uri.path != AppRoutes.files) return true;
    // 指向具体文件的编辑器内容：非空 `path`，或显式 `view=editor`。
    final String filePath = (uri.queryParameters['path'] ?? '').trim();
    if (filePath.isNotEmpty) return false;
    return uri.queryParameters['view'] != 'editor';
  }

  static List<DesktopDestination> get primary =>
      all.where((item) => item.parentRoute == null).toList();

  /// 活动栏默认呈现的一级入口：AI、笔记、知识库、待办、本地文件。
  ///
  /// 其余一级入口（工作台、搜索、数据空间、设置）不常驻活动栏，
  /// 通过「更多」菜单、新建标签菜单与标题栏菜单进入；数据空间与设置
  /// 另有标题栏菜单与设置面板，不进新建标签菜单。
  static List<DesktopDestination> get rail => <DesktopDestination>[
    for (final String route in railRoutes)
      ...all.where((item) => item.route == route),
  ];

  static const List<String> railRoutes = <String>[
    AppRoutes.conversations,
    AppRoutes.notes,
    AppRoutes.documents,
    AppRoutes.todos,
    AppRoutes.files,
    AppRoutes.terminal,
    AppRoutes.remoteFiles,
  ];

  /// 新建标签菜单不再重复列出的入口。
  ///
  /// 活动栏一级入口、数据空间、设置与主题库都已在活动栏、标题栏菜单或
  /// 设置面板里常驻可达，菜单只收需要临时开成标签的页面。
  static const Set<String> newTabHiddenRoutes = <String>{
    AppRoutes.conversations,
    AppRoutes.documents,
    AppRoutes.notes,
    AppRoutes.files,
    AppRoutes.terminal,
    AppRoutes.remoteFiles,
    AppRoutes.todos,
    AppRoutes.spaces,
    AppRoutes.settings,
    AppRoutes.library,
  };

  /// 新建标签菜单里的目的地：按定义顺序排除 [newTabHiddenRoutes]。
  static List<DesktopDestination> get newTabEntries => <DesktopDestination>[
    for (final DesktopDestination item in all)
      if (!newTabHiddenRoutes.contains(item.route)) item,
  ];

  static Iterable<DesktopDestination> childrenOf(String route) =>
      all.where((item) => item.parentRoute == route);

  static DesktopDestination? forPath(String path) {
    final String normalized = Uri.tryParse(path)?.path ?? path;
    return all.where((item) => item.route == normalized).firstOrNull;
  }

  static DesktopDestination? forKind(WorkbenchTabKind kind) =>
      all.where((item) => item.kind == kind).firstOrNull;

  /// 编辑器详情页与二级视图都归属各自的一级入口。
  static String sectionFor(String path) {
    final DesktopDestination? destination = forPath(path);
    if (destination != null) {
      return destination.parentRoute ?? destination.route;
    }
    return switch (WorkbenchTabKind.fromPath(path)) {
      WorkbenchTabKind.document => AppRoutes.documents,
      WorkbenchTabKind.todo => AppRoutes.todos,
      WorkbenchTabKind.assistant => AppRoutes.conversations,
      _ => AppRoutes.dashboard,
    };
  }
}
