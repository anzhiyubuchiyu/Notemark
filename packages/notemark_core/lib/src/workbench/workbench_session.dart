import 'dart:convert';

import 'package:meta/meta.dart';

import 'workbench_layout.dart';

/// 工作台标签页对应的页面类型。
///
/// 类型只用于图标与默认标题；页面实体由桌面端注册表按路径构建。
enum WorkbenchTabKind {
  dashboard('dashboard'),
  documents('documents'),
  document('document'),
  notes('notes'),
  links('links'),
  tags('tags'),
  recent('recent-notes'),
  attachments('attachments'),
  trash('trash'),
  dataTransfer('data-transfer'),

  todo('todo'),
  todos('todos'),
  search('search'),
  spaces('spaces'),

  settings('settings'),
  assistant('assistant'),
  assistantMemoryGraph('ai-memory-graph'),
  recentMessages('recent-messages'),
  library('library'),
  files('files'),
  terminal('terminal'),
  remoteFiles('remote-files'),
  noteGraph('note-graph'),
  unknown('unknown');

  const WorkbenchTabKind(this.id);

  final String id;

  /// 未显式提供标题时使用的默认标题。
  String get defaultTitle {
    return switch (this) {
      WorkbenchTabKind.dashboard => '工作台',
      WorkbenchTabKind.documents => '知识库',
      WorkbenchTabKind.document => '文档',
      WorkbenchTabKind.todos => '待办列表',
      WorkbenchTabKind.todo => '新待办',
      WorkbenchTabKind.notes => '笔记',
      WorkbenchTabKind.links => '链接集',
      WorkbenchTabKind.tags => '全部标签',
      WorkbenchTabKind.recent => '最近笔记',
      WorkbenchTabKind.attachments => '附件',
      WorkbenchTabKind.trash => '回收站',
      WorkbenchTabKind.dataTransfer => '数据导入导出',
      WorkbenchTabKind.search => '搜索',
      WorkbenchTabKind.spaces => '数据空间',
      WorkbenchTabKind.settings => '设置',
      WorkbenchTabKind.assistant => 'AGENT',
      WorkbenchTabKind.assistantMemoryGraph => 'AI 记忆图谱',
      WorkbenchTabKind.recentMessages => '最近消息',
      WorkbenchTabKind.library => '主题库',
      WorkbenchTabKind.files => '本地文件',
      WorkbenchTabKind.terminal => '终端',
      WorkbenchTabKind.remoteFiles => '远程文件',
      WorkbenchTabKind.noteGraph => '双链图谱',
      WorkbenchTabKind.unknown => '新标签',
    };
  }

  static WorkbenchTabKind fromId(String? id) {
    if (id == null) {
      return WorkbenchTabKind.unknown;
    }
    for (final WorkbenchTabKind kind in values) {
      if (kind.id == id) {
        return kind;
      }
    }
    return WorkbenchTabKind.unknown;
  }

  /// 按路由路径推断页面类型。
  static WorkbenchTabKind fromPath(String path) {
    final String normalized = Uri.tryParse(path)?.path ?? path;
    if (normalized.isEmpty || normalized == '/') {
      return WorkbenchTabKind.dashboard;
    }
    final List<String> segments = normalized
        .split('/')
        .where((String part) => part.isNotEmpty)
        .toList();
    if (segments.isEmpty) {
      return WorkbenchTabKind.dashboard;
    }
    return switch (segments.first) {
      'documents' =>
        segments.length > 1
            ? WorkbenchTabKind.document
            : WorkbenchTabKind.documents,
      'todos' =>
        segments.length > 1 ? WorkbenchTabKind.todo : WorkbenchTabKind.todos,
      'notes' => WorkbenchTabKind.notes,
      'links' => WorkbenchTabKind.links,
      'tags' => WorkbenchTabKind.tags,
      'recent-notes' => WorkbenchTabKind.recent,
      'attachments' => WorkbenchTabKind.attachments,
      'trash' => WorkbenchTabKind.trash,
      'data-transfer' => WorkbenchTabKind.dataTransfer,
      'search' => WorkbenchTabKind.search,
      'spaces' => WorkbenchTabKind.spaces,
      'settings' => WorkbenchTabKind.settings,
      'conversations' || 'ai-remote' => WorkbenchTabKind.assistant,
      'ai-memory-graph' => WorkbenchTabKind.assistantMemoryGraph,
      'recent-messages' => WorkbenchTabKind.recentMessages,
      'library' => WorkbenchTabKind.library,
      'files' => WorkbenchTabKind.files,
      'terminal' => WorkbenchTabKind.terminal,
      'remote-files' => WorkbenchTabKind.remoteFiles,
      'note-graph' => WorkbenchTabKind.noteGraph,
      _ => WorkbenchTabKind.unknown,
    };
  }
}

/// 工作台中的一个标签页。
@immutable
class WorkbenchTab {
  WorkbenchTab({
    required this.id,
    required this.path,
    required this.title,
    WorkbenchTabKind? kind,
    this.groupId,
    this.pinned = false,
    this.createdMs = 0,
  }) : kind = kind ?? WorkbenchTabKind.fromPath(path);

  final String id;

  /// 标签对应的路由路径，例如 `/documents/123`。
  final String path;

  final String title;

  final WorkbenchTabKind kind;

  /// 所属分组；不在分组中时为 null。
  final String? groupId;

  /// 固定标签常驻标签栏最左侧，并以图标形式展示。
  final bool pinned;

  final int createdMs;

  WorkbenchTab copyWith({
    String? id,
    String? path,
    String? title,
    WorkbenchTabKind? kind,
    String? groupId,
    bool? pinned,
    bool clearGroup = false,
    int? createdMs,
  }) {
    return WorkbenchTab(
      id: id ?? this.id,
      path: path ?? this.path,
      title: title ?? this.title,
      kind: kind ?? this.kind,
      groupId: clearGroup ? null : (groupId ?? this.groupId),
      pinned: pinned ?? this.pinned,
      createdMs: createdMs ?? this.createdMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'path': path,
    'title': title,
    'kind': kind.id,
    'groupId': groupId,
    'pinned': pinned,
    'createdMs': createdMs,
  };

  factory WorkbenchTab.fromJson(Map<String, dynamic> json) {
    final String path = json['path'] is String ? json['path'] as String : '';
    return WorkbenchTab(
      id: json['id'] is String ? json['id'] as String : '',
      path: path,
      title: json['title'] is String ? json['title'] as String : '',
      kind: WorkbenchTabKind.fromId(
        json['kind'] is String ? json['kind'] as String : null,
      ),
      groupId: json['groupId'] is String ? json['groupId'] as String : null,
      pinned: json['pinned'] == true,
      createdMs: json['createdMs'] is int ? json['createdMs'] as int : 0,
    );
  }
}

/// 标签分组。分组只影响标签栏的视觉聚集与折叠，不改变页面内容。
@immutable
class WorkbenchTabGroup {
  const WorkbenchTabGroup({
    required this.id,
    required this.name,
    required this.colorValue,
    this.collapsed = false,
  });

  final String id;
  final String name;

  /// ARGB 颜色值。
  final int colorValue;

  final bool collapsed;

  WorkbenchTabGroup copyWith({
    String? name,
    int? colorValue,
    bool? collapsed,
  }) => WorkbenchTabGroup(
    id: id,
    name: name ?? this.name,
    colorValue: colorValue ?? this.colorValue,
    collapsed: collapsed ?? this.collapsed,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'colorValue': colorValue,
    'collapsed': collapsed,
  };

  factory WorkbenchTabGroup.fromJson(Map<String, dynamic> json) =>
      WorkbenchTabGroup(
        id: json['id'] is String ? json['id'] as String : '',
        name: json['name'] is String ? json['name'] as String : '',
        colorValue: json['colorValue'] is int
            ? json['colorValue'] as int
            : 0xFF3B82F6,
        collapsed: json['collapsed'] == true,
      );
}

/// 一个分栏。每栏拥有独立的标签集合与活动标签。
@immutable
class WorkbenchColumn {
  const WorkbenchColumn({
    required this.id,
    required this.tabs,
    required this.activeTabId,
    this.flex = 1,
  });

  final String id;
  final List<WorkbenchTab> tabs;
  final String activeTabId;

  /// 栏宽权重，范围 1–6。
  final int flex;

  WorkbenchTab? get activeTab {
    for (final WorkbenchTab tab in tabs) {
      if (tab.id == activeTabId) {
        return tab;
      }
    }
    return tabs.isEmpty ? null : tabs.first;
  }

  WorkbenchColumn copyWith({
    String? id,
    List<WorkbenchTab>? tabs,
    String? activeTabId,
    int? flex,
  }) => WorkbenchColumn(
    id: id ?? this.id,
    tabs: tabs ?? this.tabs,
    activeTabId: activeTabId ?? this.activeTabId,
    flex: flex ?? this.flex,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'tabs': tabs.map((WorkbenchTab tab) => tab.toJson()).toList(),
    'activeTabId': activeTabId,
    'flex': flex,
  };

  factory WorkbenchColumn.fromJson(Map<String, dynamic> json) =>
      WorkbenchColumn(
        id: json['id'] is String ? json['id'] as String : '',
        tabs: (json['tabs'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .map(WorkbenchTab.fromJson)
            .toList(),
        activeTabId: json['activeTabId'] is String
            ? json['activeTabId'] as String
            : '',
        flex: (json['flex'] as num?)?.toInt() ?? 1,
      );
}

/// 工作台会话：分栏、标签、分组与活动栏的完整快照。
@immutable
class WorkbenchSession {
  const WorkbenchSession({
    this.version = WorkbenchTabsSessionCodec.currentVersion,
    required this.columns,
    required this.groups,
    required this.activeColumnId,
    this.layout,
    this.savedMs = 0,
  });

  final int version;
  final List<WorkbenchColumn> columns;
  final List<WorkbenchTabGroup> groups;
  final String activeColumnId;
  final WorkbenchLayoutNode? layout;
  final int savedMs;

  /// 缺少布局树的会话按原分栏权重展开；新增、关闭分区不会遗失标签。
  WorkbenchLayoutNode get effectiveLayout {
    if (columns.isEmpty) throw const FormatException('工作台缺少分区');
    final Set<String> valid = columns
        .map((WorkbenchColumn column) => column.id)
        .toSet();
    WorkbenchLayoutNode? result = layout?.retainColumns(valid);
    final Set<String> placed = result?.columnIds.toSet() ?? <String>{};
    int weight = columns
        .where((WorkbenchColumn column) => placed.contains(column.id))
        .fold<int>(0, (int sum, WorkbenchColumn column) => sum + column.flex);
    for (final WorkbenchColumn column in columns) {
      if (placed.contains(column.id)) continue;
      final WorkbenchLayoutNode leaf = WorkbenchLayoutNode.leaf(column.id);
      result = result == null
          ? leaf
          : WorkbenchLayoutNode.split(
              direction: WorkbenchSplitAxis.horizontal,
              leading: result,
              trailing: leaf,
              fraction: weight / (weight + column.flex),
            );
      weight += column.flex;
    }
    return result!;
  }

  static const int maxColumns = 3;

  WorkbenchColumn? get activeColumn {
    for (final WorkbenchColumn column in columns) {
      if (column.id == activeColumnId) {
        return column;
      }
    }
    return columns.isEmpty ? null : columns.first;
  }

  int get tabCount => columns.fold<int>(
    0,
    (int sum, WorkbenchColumn column) => sum + column.tabs.length,
  );

  WorkbenchTab? findTab(String tabId) {
    for (final WorkbenchColumn column in columns) {
      for (final WorkbenchTab tab in column.tabs) {
        if (tab.id == tabId) {
          return tab;
        }
      }
    }
    return null;
  }

  WorkbenchColumn? columnOfTab(String tabId) {
    for (final WorkbenchColumn column in columns) {
      if (column.tabs.any((WorkbenchTab tab) => tab.id == tabId)) {
        return column;
      }
    }
    return null;
  }

  WorkbenchTabGroup? groupById(String? groupId) {
    if (groupId == null) {
      return null;
    }
    for (final WorkbenchTabGroup group in groups) {
      if (group.id == groupId) {
        return group;
      }
    }
    return null;
  }

  WorkbenchSession copyWith({
    int? version,
    List<WorkbenchColumn>? columns,
    List<WorkbenchTabGroup>? groups,
    String? activeColumnId,
    WorkbenchLayoutNode? layout,
    bool clearLayout = false,
    int? savedMs,
  }) {
    return WorkbenchSession(
      version: version ?? this.version,
      columns: columns ?? this.columns,
      groups: groups ?? this.groups,
      activeColumnId: activeColumnId ?? this.activeColumnId,
      layout: clearLayout ? null : (layout ?? this.layout),
      savedMs: savedMs ?? this.savedMs,
    );
  }

  /// 修正非法引用、重复 ID 与越界权重。
  ///
  /// 无法得到至少一个含标签的栏时抛出 [FormatException]。
  WorkbenchSession normalized() {
    final Map<String, WorkbenchTabGroup> validGroups =
        <String, WorkbenchTabGroup>{};
    for (final WorkbenchTabGroup group in groups) {
      if (group.id.isEmpty || validGroups.containsKey(group.id)) {
        continue;
      }
      validGroups[group.id] = group.copyWith(
        name: group.name.isEmpty ? '未命名分组' : group.name,
      );
    }

    final Set<String> seenTabIds = <String>{};
    final Set<String> seenColumnIds = <String>{};
    final List<WorkbenchColumn> nextColumns = <WorkbenchColumn>[];
    for (final WorkbenchColumn column in columns) {
      final List<WorkbenchTab> tabs = <WorkbenchTab>[];
      for (final WorkbenchTab tab in column.tabs) {
        if (tab.id.isEmpty || tab.path.isEmpty || !seenTabIds.add(tab.id)) {
          continue;
        }
        final bool groupExists =
            tab.groupId != null && validGroups.containsKey(tab.groupId);
        final String title = tab.title.isEmpty
            ? tab.kind.defaultTitle
            : tab.title;
        tabs.add(
          tab.copyWith(
            title: title,
            pinned: tab.pinned,
            clearGroup: tab.pinned || !groupExists,
          ),
        );
      }
      final List<WorkbenchTab> orderedTabs = <WorkbenchTab>[
        for (final WorkbenchTab tab in tabs)
          if (tab.pinned) tab,
        for (final WorkbenchTab tab in tabs)
          if (!tab.pinned) tab,
      ];
      String columnId = column.id.isEmpty
          ? 'column-${nextColumns.length + 1}'
          : column.id;
      if (!seenColumnIds.add(columnId)) {
        columnId = 'column-${nextColumns.length + 1}';
        while (!seenColumnIds.add(columnId)) {
          columnId = '$columnId-dup';
        }
      }
      final bool activeExists = orderedTabs.any(
        (WorkbenchTab tab) => tab.id == column.activeTabId,
      );
      nextColumns.add(
        WorkbenchColumn(
          id: columnId,
          tabs: orderedTabs,
          activeTabId: activeExists
              ? column.activeTabId
              : (orderedTabs.isEmpty ? '' : orderedTabs.first.id),
          flex: column.flex.clamp(1, 6),
        ),
      );
    }

    if (seenTabIds.isEmpty) {
      throw const FormatException('工作台会话缺少有效标签');
    }
    final bool activeColumnExists = nextColumns.any(
      (WorkbenchColumn column) => column.id == activeColumnId,
    );
    return WorkbenchSession(
      version: WorkbenchTabsSessionCodec.currentVersion,
      layout: layout?.retainColumns(
        nextColumns.map((WorkbenchColumn column) => column.id).toSet(),
      ),
      columns: nextColumns,
      groups: validGroups.values.toList(growable: false),
      activeColumnId: activeColumnExists
          ? activeColumnId
          : nextColumns.first.id,
      savedMs: savedMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'columns': columns
        .map((WorkbenchColumn column) => column.toJson())
        .toList(),
    'groups': groups.map((WorkbenchTabGroup group) => group.toJson()).toList(),
    'activeColumnId': activeColumnId,
    if (layout != null) 'layout': effectiveLayout.toJson(),
    'savedMs': savedMs,
  };

  factory WorkbenchSession.fromJson(Map<String, dynamic> json) =>
      WorkbenchSession(
        version: json['version'] is int
            ? json['version'] as int
            : WorkbenchTabsSessionCodec.currentVersion,
        columns: (json['columns'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .map(WorkbenchColumn.fromJson)
            .toList(),
        groups: (json['groups'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .map(WorkbenchTabGroup.fromJson)
            .toList(),
        activeColumnId: json['activeColumnId'] is String
            ? json['activeColumnId'] as String
            : '',
        savedMs: json['savedMs'] is int ? json['savedMs'] as int : 0,
        layout: json['layout'] is Map<String, dynamic>
            ? WorkbenchLayoutNode.fromJson(
                json['layout'] as Map<String, dynamic>,
              )
            : null,
      );
}

/// 工作台标签会话编解码：JSON 单文档，版本化。
abstract final class WorkbenchTabsSessionCodec {
  static const int currentVersion = 2;

  static String encode(WorkbenchSession session) =>
      jsonEncode(session.normalized().toJson());

  static WorkbenchSession decode(String source) {
    final Object? decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('工作台会话必须是 JSON 对象');
    }
    final int version = decoded['version'] is int
        ? decoded['version'] as int
        : currentVersion;
    if (version > currentVersion) {
      throw FormatException('不支持的工作台会话版本：$version');
    }
    return WorkbenchSession.fromJson(decoded).normalized();
  }

  static WorkbenchSession? decodeOrNull(String source) {
    try {
      return decode(source);
    } on FormatException {
      return null;
    }
  }
}

/// 布局模板载荷：只记录分栏结构与权重，不记录标签内容。
@immutable
class WorkbenchLayoutTemplatePayload {
  const WorkbenchLayoutTemplatePayload({
    required this.columnFlex,
    required this.activeColumnIndex,
    this.layout,
  });

  final List<int> columnFlex;
  final int activeColumnIndex;

  /// 叶子仅记录分区序号，不保存内容标识和路由。
  final WorkbenchLayoutNode? layout;

  String encode() => jsonEncode(<String, dynamic>{
    'columnFlex': columnFlex,
    'activeColumnIndex': activeColumnIndex,
    if (layout != null) 'layout': layout!.toJson(),
  });

  factory WorkbenchLayoutTemplatePayload.decode(String source) {
    final Object? decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('布局模板载荷必须是 JSON 对象');
    }
    final List<dynamic> rawFlex =
        decoded['columnFlex'] as List<dynamic>? ?? const <dynamic>[];
    final List<int> flex = <int>[
      for (final Object? value in rawFlex)
        if (value is num) value.toInt().clamp(1, 6),
    ];
    if (flex.isEmpty) {
      throw const FormatException('布局模板缺少分栏权重');
    }
    final int active = (decoded['activeColumnIndex'] as num?)?.toInt() ?? 0;
    return WorkbenchLayoutTemplatePayload(
      columnFlex: flex
          .take(WorkbenchSession.maxColumns)
          .toList(growable: false),
      activeColumnIndex: active.clamp(
        0,
        flex.take(WorkbenchSession.maxColumns).length - 1,
      ),
      layout: decoded['layout'] is Map<String, dynamic>
          ? WorkbenchLayoutNode.fromJson(
              decoded['layout'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  factory WorkbenchLayoutTemplatePayload.fromSession(WorkbenchSession session) {
    final int activeIndex = session.columns.indexWhere(
      (WorkbenchColumn column) => column.id == session.activeColumnId,
    );
    return WorkbenchLayoutTemplatePayload(
      columnFlex: session.columns
          .map((WorkbenchColumn column) => column.flex.clamp(1, 6))
          .toList(growable: false),
      activeColumnIndex: activeIndex < 0 ? 0 : activeIndex,
      layout: session.effectiveLayout.mapColumnIds(
        (String id) => session.columns
            .indexWhere((WorkbenchColumn column) => column.id == id)
            .toString(),
      ),
    );
  }
}
