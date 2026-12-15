import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../workbench/workbench_controller.dart';
import 'assistant_run_activity.dart';
import 'assistant_service.dart';

/// 独立会话导航的数据源；会话持久化变更后按当前空间更新。
final FutureProvider<List<AssistantConversation>>
assistantNavigationConversationsProvider =
    FutureProvider<List<AssistantConversation>>((Ref ref) async {
      final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
      if (space == null) return <AssistantConversation>[];
      final AssistantService service = ref.watch(assistantServiceProvider);
      final StreamSubscription<String> subscription = service
          .conversationChanges
          .listen((String spaceId) {
            if (spaceId == space.id) ref.invalidateSelf();
          });
      ref.onDispose(subscription.cancel);
      return service.listConversations(space.id, limit: -1);
    });

/// 会话导航的分组数据源：工作目录型项目登记。
///
/// 与记忆图谱的项目下拉同源。分组顺序就是登记先后，删除会话不改变它；
/// 组内会话删光后登记仍在，分组保留为空分组（计数 0）。
final FutureProvider<List<ProjectDescriptor>>
assistantNavigationWorkspaceProjectsProvider =
    FutureProvider<List<ProjectDescriptor>>((Ref ref) async {
      final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
      if (space == null) return const <ProjectDescriptor>[];
      final AssistantService service = ref.watch(assistantServiceProvider);
      final StreamSubscription<String> subscription = service.memoryChanges
          .listen((String spaceId) {
            if (spaceId == space.id) ref.invalidateSelf();
          });
      ref.onDispose(subscription.cancel);
      final List<ProjectDescriptor> projects = await service.listProjects(
        space.id,
      );
      return <ProjectDescriptor>[
        for (final ProjectDescriptor project in projects)
          if (project.id.startsWith(AssistantService.workspaceProjectPrefix) &&
              project.rootPath.trim().isNotEmpty)
            project,
      ];
    });

/// 工作目录未设置时在该分组下显示的标题。
const String _unsetWorkspaceLabel = '未指定工作目录';

/// 工作台聊天活动栏的独立会话导航，不依赖当前激活的内容标签。
class AssistantNavigationPane extends ConsumerStatefulWidget {
  const AssistantNavigationPane({
    required this.onOpenConversation,
    this.selectedConversationId,
    this.onOpenGraph,
    this.onOpenRecent,
    this.onOpenMessages,
    super.key,
  });

  final ValueChanged<String> onOpenConversation;
  final String? selectedConversationId;
  final VoidCallback? onOpenGraph;
  final VoidCallback? onOpenRecent;
  final VoidCallback? onOpenMessages;

  @override
  ConsumerState<AssistantNavigationPane> createState() =>
      _AssistantNavigationPaneState();
}

class _AssistantNavigationPaneState
    extends ConsumerState<AssistantNavigationPane> {
  final TextEditingController _search = TextEditingController();

  /// 菜单已打开的行 id：菜单期间即使鼠标离开也保留按钮，避免重建卸载导致 onSelected 丢失。
  String? _menuOpen;

  /// 已收起的工作目录分组；分组标题的箭头与内容展开都按该集合推导。
  final Set<String> _collapsedGroups = <String>{};

  String? _error;
  bool _creating = false;
  bool _expanded = true;
  int _visible = 50;

  /// 本次会话新建时选定的工作目录；为空表示沿用列表中的目录。
  String? _localWorkspace;

  /// 通过“添加工作目录”登记、但还没有会话的目录。
  ///
  /// 添加时同时把目录登记为项目，记忆图谱的项目下拉与这里的分组是同一目录的
  /// 两种视图；列表数据源只来自会话分组，这些额外目录作为空分组参与分组，
  /// 在其中创建首个会话后从集合移除，由真实会话分组接管。
  final Set<String> _extraWorkspaces = <String>{};

  /// 当前活动会话行的定位键：活动标签变化时把该行滚到可见。
  final GlobalKey _selectedRowKey = GlobalKey();

  String? _revealTarget;
  bool _revealDone = false;

  @override
  void initState() {
    super.initState();
    _revealTarget = widget.selectedConversationId;
    _revealDone = false;
  }

  @override
  void didUpdateWidget(covariant AssistantNavigationPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedConversationId != widget.selectedConversationId) {
      _revealTarget = widget.selectedConversationId;
      _revealDone = false;
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// 让列表定位到当前活动会话：先展开它所在的分组，再把它滚到可见。
  void _scheduleReveal() {
    final String? id = widget.selectedConversationId;
    if (id == null) {
      _revealTarget = null;
      _revealDone = false;
      return;
    }
    if (_revealTarget != id) {
      _revealTarget = id;
      _revealDone = false;
    }
    if (_revealDone) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _revealSelected(id);
    });
  }

  void _revealSelected(String id) {
    final List<AssistantConversation> all =
        ref.read(assistantNavigationConversationsProvider).value ??
        const <AssistantConversation>[];
    final AssistantConversation? conversation = all
        .where((AssistantConversation item) => item.id == id)
        .firstOrNull;
    if (conversation == null) return; // 数据未到，保留待定位状态
    if (_search.text.trim().isNotEmpty) {
      _revealDone = true;
      return;
    }
    final String groupKey = conversation.workspaceDirectory.isEmpty
        ? _unsetWorkspaceLabel
        : conversation.workspaceDirectory;
    if (_collapsedGroups.contains(groupKey)) {
      setState(() => _collapsedGroups.remove(groupKey));
      return; // 展开后下一帧再定位
    }
    final BuildContext? target = _selectedRowKey.currentContext;
    if (target == null) {
      // 被「加载更多」截断时先展开到完整列表，下一帧再定位。
      if (_visible < all.length) {
        setState(() => _visible = all.length);
        return;
      }
      _revealDone = true;
      return;
    }
    _revealDone = true;
    Scrollable.ensureVisible(
      target,
      alignment: 0.5,
      duration: AppMotion.of(target, AppDuration.fast),
      curve: AppDuration.easeStandard,
    );
  }

  Future<void> _create({String? workspace}) async {
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    if (space == null || _creating) return;
    // null 沿用旧逻辑；显式传值（含空串）表示目标分组就是空工作目录。
    final String target = workspace ?? _activeWorkspace;
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final AppDependencies dependencies = ref.read(appDependenciesProvider);
      final AssistantConversation conversation = await ref
          .read(assistantServiceProvider)
          .createConversation(
            space.id,
            id: dependencies.ids.newId(),
            nowMs: dependencies.clock.nowMs(),
            workspaceDirectory: target,
          );
      if (target.isNotEmpty && mounted) {
        setState(() => _extraWorkspaces.remove(target));
      }
      ref.invalidate(assistantNavigationConversationsProvider);
      if (!mounted) return;
      setState(() => _expanded = true);
      widget.onOpenConversation(conversation.id);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  /// 当前用于新建会话的工作目录：优先取本次选定值，其次取列表中已有目录。
  String get _activeWorkspace {
    final String? local = _localWorkspace;
    if (local != null && local.isNotEmpty) return local;
    final List<AssistantConversation> conversations =
        ref.read(assistantNavigationConversationsProvider).value ??
        const <AssistantConversation>[];
    for (final AssistantConversation conversation in conversations) {
      if (conversation.workspaceDirectory.isNotEmpty) {
        return conversation.workspaceDirectory;
      }
    }
    return '';
  }

  /// 添加工作目录：登记为项目后作为空分组出现在列表。
  ///
  /// 登记项目让已打开的记忆图谱页无需重开就能看到该目录；登记失败只降级为
  /// 本页空分组，原因写进 [_error]，不弹错误框，也不阻断添加。
  Future<void> _addWorkspace() async {
    final String? directory = await getDirectoryPath();
    if (directory == null || directory.isEmpty || !mounted) return;
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    String? failure;
    if (space != null) {
      try {
        await ref
            .read(assistantServiceProvider)
            .ensureWorkspaceProject(space.id, directory);
      } catch (error) {
        failure = '登记工作目录项目失败：$error';
      }
    }
    if (!mounted) return;
    setState(() {
      _localWorkspace = directory;
      _extraWorkspaces.add(directory);
      _expanded = true;
      _error = failure;
    });
  }

  Future<void> _rename(AssistantConversation conversation) async {
    final TextEditingController controller = TextEditingController(
      text: conversation.title,
    );
    final String? title = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
          onSubmitted: (String value) {
            if (value.trim().isNotEmpty) Navigator.pop(context, value.trim());
          },
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (controller.text.trim().isNotEmpty) {
                Navigator.pop(context, controller.text.trim());
              }
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    if (title == null || space == null) return;
    try {
      await ref
          .read(assistantServiceProvider)
          .rename(
            space.id,
            conversation.id,
            title,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
      ref.invalidate(assistantNavigationConversationsProvider);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  /// 从分组跳到记忆图谱：该分组的工作目录决定项目。
  ///
  /// 目录分组用登记后的项目 id，保证图谱的项目下拉与左侧分组是同一项目；
  /// 「未指定工作目录」分组按未关联项目（[ProjectDescriptor.defaultId]）打开。
  Future<void> _openWorkspaceInMemoryGraph(String workspace) async {
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    final AssistantService service = ref.read(assistantServiceProvider);
    String projectId = ProjectDescriptor.defaultId;
    if (workspace != _unsetWorkspaceLabel &&
        workspace.trim().isNotEmpty &&
        space != null) {
      try {
        projectId = await service.ensureWorkspaceProject(space.id, workspace);
      } catch (_) {
        // 登记失败时退回按目录派生的稳定 id，图谱仍能定位该项目。
        projectId = service.workspaceProjectId(workspace);
      }
    }
    if (!mounted) return;
    context.go(
      '${AppRoutes.assistantMemoryGraph}?projectId='
      '${Uri.encodeQueryComponent(projectId)}',
    );
  }

  Future<void> _delete(AssistantConversation conversation) async {
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    if (space == null) return;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除会话？'),
        content: Text(
          '将删除“${conversation.title}”及其消息、附件与原始报文。'
          '会话是彻底删除，不进入回收站，无法恢复。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      // 先取出标签控制器：删除后重建的导航面板会让旧 ref 失效，
      // 失效后再去关闭标签会抛异常，标签就留在编辑区里。
      final WorkbenchTabsController tabs = ref.read(
        workbenchTabsProvider.notifier,
      );
      final AssistantService service = ref.read(assistantServiceProvider);
      // 分组由目录登记派生：删掉最后一条会话前先登记目录，分组才会留下（计数 0）。
      final String directory = conversation.workspaceDirectory.trim();
      if (directory.isNotEmpty) {
        try {
          await service.ensureWorkspaceProject(space.id, directory);
        } on Object {
          // 登记失败照常删除：分组可能随之消失，但不阻断用户的删除意图。
        }
      }
      await service.delete(space.id, conversation.id);
      // 会话已删除，编辑区里指向它的标签同步关闭；若关掉的是活动标签，
      // 工作台外壳会把路由落到新的活动标签。
      ref.invalidate(assistantNavigationConversationsProvider);
      ref.invalidate(assistantNavigationWorkspaceProjectsProvider);
      tabs.closeConversationTabs(conversation.id);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
    // 运行态来自服务层上报的会话集合：多个会话并行时各自的行动效互不影响，
    // 页面标签是否在后台不影响这里的显示。
    final Set<String> runningConversationIds = ref.watch(
      assistantRunningConversationsProvider,
    );
    final AsyncValue<List<AssistantConversation>> data = ref.watch(
      assistantNavigationConversationsProvider,
    );
    // 分组来自工作目录项目登记：顺序与空分组都由它决定，不随删除会话重排。
    final List<ProjectDescriptor> workspaceProjects =
        ref.watch(assistantNavigationWorkspaceProjectsProvider).value ??
        const <ProjectDescriptor>[];
    return Material(
      color: context.surfaces.chrome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 50,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: SizedBox(
                      height: 30,
                      child: TextField(
                        key: const ValueKey<String>(
                          'assistant-navigation-search',
                        ),
                        controller: _search,
                        onChanged: (_) => setState(() => _visible = 50),
                        style: theme.textTheme.bodySmall,
                        decoration: InputDecoration(
                          hintText: '搜索…',
                          prefixIcon: const LucideIcon('search'),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 30,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(4),
                          ),
                          isDense: true,
                        ),
                      ),
                    ),
                  ),
                  _action(
                    '图谱',
                    const LucideIcon('git-branch'),
                    widget.onOpenGraph,
                  ),
                  _action('最近', const LucideIcon('clock'), widget.onOpenRecent),
                  _action(
                    '消息',
                    const LucideIcon('message-square'),
                    widget.onOpenMessages,
                  ),
                  _action(
                    '添加工作目录',
                    const LucideIcon('folder-plus'),
                    () => unawaited(_addWorkspace()),
                  ),
                ],
              ),
            ),
          ),
          if (space != null)
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: <Widget>[
                    // 折叠箭头旋转，目录图标在开/合之间淡入淡出。
                    NotemarkChevron(
                      expanded: _expanded,
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    IconTheme(
                      data: IconThemeData(
                        size: 17,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      child: NotemarkIconSwap(
                        name: _expanded ? 'folder-open' : 'folder',
                        size: 17,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        space.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          Expanded(
            child: data.when(
              loading: () => const Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
              error: (Object error, StackTrace stackTrace) => Center(
                child: TextButton(
                  onPressed: () =>
                      ref.invalidate(assistantNavigationConversationsProvider),
                  child: const Text('加载失败，重试'),
                ),
              ),
              data: (List<AssistantConversation> all) {
                if (!_expanded || space == null) return const SizedBox.shrink();
                final String query = _search.text.trim().toLowerCase();
                // 空查询显示所有会话，供额外空分组露出；有查询时只显示命中的目录。
                final bool showExtra = query.isEmpty;
                final List<AssistantConversation> matches = all
                    .where(
                      (AssistantConversation item) =>
                          query.isEmpty ||
                          item.title.toLowerCase().contains(query) ||
                          item.workspaceDirectory.toLowerCase().contains(query),
                    )
                    .toList();
                final Map<String, List<AssistantConversation>> groups =
                    _groupByWorkspace(
                      matches,
                      showExtra
                          ? workspaceProjects
                          : const <ProjectDescriptor>[],
                    );
                if (showExtra) {
                  for (final String workspace in _extraWorkspaces) {
                    groups.putIfAbsent(
                      workspace,
                      () => <AssistantConversation>[],
                    );
                  }
                  // 额外空分组排在「未指定工作目录」之前，兜底分组始终在最后。
                  final List<AssistantConversation>? unset = groups.remove(
                    _unsetWorkspaceLabel,
                  );
                  if (unset != null) groups[_unsetWorkspaceLabel] = unset;
                }
                if (groups.isEmpty) {
                  return Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 30,
                        vertical: 4,
                      ),
                      child: Text(
                        query.isEmpty ? '还没有会话' : '未找到会话',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  );
                }
                _scheduleReveal();
                return NotemarkScrollbar(
                  child: ListView(
                    // 会话目录是页面主列表：右侧留出滚动条间距，
                    // 会话行的悬停底色不会被拇指压住。
                    padding: const EdgeInsets.only(
                      left: 8,
                      right: AppScrollbar.gap,
                    ),
                    children: <Widget>[
                      for (final MapEntry<String, List<AssistantConversation>>
                          group
                          in groups.entries) ...<Widget>[
                        _workspaceHeader(theme, group.key, group.value.length),
                        // 分组内容保持挂载：收起只是裁剪与淡出，展开不重建会话行。
                        NotemarkAnimatedExpand(
                          expanded: !_collapsedGroups.contains(group.key),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              for (final AssistantConversation conversation
                                  in group.value.take(_visible))
                                KeyedSubtree(
                                  key:
                                      conversation.id ==
                                          widget.selectedConversationId
                                      ? _selectedRowKey
                                      : null,
                                  child: _conversationRow(
                                    theme,
                                    conversation,
                                    running: runningConversationIds.contains(
                                      conversation.id,
                                    ),
                                  ),
                                ),
                              if (group.value.length > _visible)
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _visible += 50),
                                  child: const Text('加载更多'),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 按工作目录分组：分组顺序来自工作目录项目登记的先后，
  /// 「未指定工作目录」固定排在最后。
  ///
  /// 删除会话只影响该组的会话行：组本身由登记决定，删光会话也不会消失，
  /// 其余组的先后也不变。会话里出现但清单没有的目录（存量会话）按首次
  /// 出现顺序补在后面。
  Map<String, List<AssistantConversation>> _groupByWorkspace(
    List<AssistantConversation> conversations,
    List<ProjectDescriptor> projects,
  ) {
    final Map<String, List<AssistantConversation>> byDirectory =
        <String, List<AssistantConversation>>{};
    for (final AssistantConversation conversation in conversations) {
      final String directory = conversation.workspaceDirectory.trim();
      final String key = directory.isEmpty ? _unsetWorkspaceLabel : directory;
      byDirectory
          .putIfAbsent(key, () => <AssistantConversation>[])
          .add(conversation);
    }
    final Map<String, List<AssistantConversation>> ordered =
        <String, List<AssistantConversation>>{};
    for (final ProjectDescriptor project in projects) {
      final String key = _directoryKey(byDirectory.keys, project.rootPath);
      ordered.putIfAbsent(
        key,
        () => byDirectory[key] ?? <AssistantConversation>[],
      );
    }
    for (final MapEntry<String, List<AssistantConversation>> entry
        in byDirectory.entries) {
      if (entry.key == _unsetWorkspaceLabel) continue;
      ordered.putIfAbsent(entry.key, () => entry.value);
    }
    final List<AssistantConversation>? unset =
        byDirectory[_unsetWorkspaceLabel];
    if (unset != null) ordered[_unsetWorkspaceLabel] = unset;
    return ordered;
  }

  /// 在已有分组键里找与登记目录同一路径的那个；没有就按登记目录新建键。
  String _directoryKey(Iterable<String> keys, String directory) {
    final String target = _normalizeDirectory(directory);
    for (final String key in keys) {
      if (key == _unsetWorkspaceLabel) continue;
      if (p.equals(_normalizeDirectory(key), target)) return key;
    }
    return directory.trim();
  }

  /// 目录归一化：比较与去重只看规范化路径，不因写法不同拆成两组。
  String _normalizeDirectory(String directory) {
    final String trimmed = directory.trim();
    if (trimmed.isEmpty) return '';
    try {
      return p.normalize(p.absolute(trimmed));
    } on Object {
      return trimmed;
    }
  }

  /// 分组标题：折叠箭头、目录名（完整路径作为悬停提示）、会话数与分组操作。
  ///
  /// 左侧「箭头 + 目录图标 + 名称 + 数量」整体是可点区域，点击切换该分组的
  /// 展开状态；右侧的新建与分组菜单保持独立，不会被折叠点击吞掉。
  Widget _workspaceHeader(ThemeData theme, String workspace, int count) {
    final bool removable = workspace != _unsetWorkspaceLabel;
    final String target = removable ? workspace : '';
    final bool expanded = !_collapsedGroups.contains(workspace);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 2, 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => setState(() {
                  if (expanded) {
                    _collapsedGroups.add(workspace);
                  } else {
                    _collapsedGroups.remove(workspace);
                  }
                }),
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
                  child: Row(
                    children: <Widget>[
                      NotemarkChevron(
                        expanded: expanded,
                        size: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      IconTheme(
                        data: IconThemeData(
                          size: 14,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        child: const LucideIcon('folder'),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Tooltip(
                          message: workspace,
                          child: Text(
                            _workspaceLabel(workspace),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
          SizedBox(
            width: 22,
            height: 22,
            child: IconButton(
              tooltip: '在此目录新建对话',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: _creating
                  ? null
                  : () => unawaited(_create(workspace: target)),
              icon: IconTheme(
                data: IconThemeData(
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                child: const LucideIcon('plus'),
              ),
            ),
          ),
          SizedBox(
            width: 22,
            height: 22,
            child: PopupMenuButton<String>(
              key: ValueKey<String>('workspace-menu-$workspace'),
              padding: EdgeInsets.zero,
              tooltip: '分组操作',
              iconSize: 14,
              onSelected: (String value) {
                switch (value) {
                  case 'graph':
                    unawaited(_openWorkspaceInMemoryGraph(workspace));
                  case 'remove':
                    unawaited(_removeGroup(workspace));
                }
              },
              itemBuilder: (_) => <PopupMenuEntry<String>>[
                const PopupMenuItem<String>(
                  value: 'graph',
                  child: Text('在记忆图谱查看'),
                ),
                if (removable)
                  const PopupMenuItem<String>(
                    value: 'remove',
                    child: Text('移除分组'),
                  ),
              ],
              icon: IconTheme(
                data: IconThemeData(
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                child: const LucideIcon('ellipsis'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 分组显示名：目录取路径末段，未设置目录时显示该分组的固定标题。
  String _workspaceLabel(String workspace) {
    if (workspace == _unsetWorkspaceLabel) return workspace;
    final List<String> parts = workspace
        .split(RegExp(r'[\\/]'))
        .where((String part) => part.isNotEmpty)
        .toList();
    return parts.isEmpty ? workspace : parts.last;
  }

  /// 移除分组：组内会话与分组一起删除，磁盘上的工作目录不动。
  ///
  /// 会话的级联删除（消息、记忆、团队、wire、附件、Pi 会话文件）由服务层
  /// 统一处理；这里在删除前记下组内会话 id，用于同步关闭它们的标签。
  Future<void> _removeGroup(String workspace) async {
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    if (space == null) return;
    final String label = _workspaceLabel(workspace);
    final String target = _normalizeDirectory(workspace);
    final List<AssistantConversation> conversations =
        ref.read(assistantNavigationConversationsProvider).value ??
        const <AssistantConversation>[];
    final List<AssistantConversation> grouped = <AssistantConversation>[
      for (final AssistantConversation item in conversations)
        if (_normalizeDirectory(item.workspaceDirectory) == target) item,
    ];
    final int count = grouped.length;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('移除分组？'),
        content: Text(
          count == 0
              ? '“$label”里还没有会话，移除后只从列表去掉这个分组，不删除磁盘文件。'
              : '“$label”中的 $count 个会话会连同消息一起删除，不可恢复；'
                    '磁盘上的工作目录不受影响。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      // 先取标签控制器：删除后面板可能重建，旧 ref 会失效。
      final WorkbenchTabsController tabs = ref.read(
        workbenchTabsProvider.notifier,
      );
      await ref
          .read(assistantServiceProvider)
          .removeWorkspaceGroup(space.id, workspace);
      // 组内会话已不存在：标签一并关闭，不留指向已删会话的标签页。
      for (final AssistantConversation conversation in grouped) {
        tabs.closeConversationTabs(conversation.id);
      }
      if (mounted) {
        setState(() {
          _extraWorkspaces.remove(workspace);
          _collapsedGroups.removeWhere(
            (String key) => _normalizeDirectory(key) == target,
          );
          if (_normalizeDirectory(_localWorkspace ?? '') == target) {
            _localWorkspace = null;
          }
        });
      }
      ref.invalidate(assistantNavigationConversationsProvider);
      ref.invalidate(assistantNavigationWorkspaceProjectsProvider);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Widget _conversationRow(
    ThemeData theme,
    AssistantConversation conversation, {
    required bool running,
  }) {
    // 选中态只由宿主按当前活动标签推导：关闭标签后活动会话变化，列表随之同步；
    // 活动标签不是会话页时宿主传空，列表不保留任何选中项。
    final bool selected = conversation.id == widget.selectedConversationId;
    final bool menuOpen = _menuOpen == conversation.id;
    return NotemarkInteractive(
      onTap: () => widget.onOpenConversation(conversation.id),
      builder: (BuildContext context, NotemarkInteractionState state) {
        // 悬停与按住进度由交互层插值：底色叠在选中底色之上，不改变行高。
        final double highlight = (state.hover * 0.7 + state.press * 0.3).clamp(
          0.0,
          1.0,
        );
        final Color tint = theme.colorScheme.primary.withValues(
          alpha: 0.09 * highlight,
        );
        return Container(
          key: ValueKey<String>('conversation-row-${conversation.id}'),
          height: 34,
          margin: const EdgeInsets.only(bottom: 2),
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: selected,
            hovered: false,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: <Widget>[
              // 选中项左侧墨条：会话行密集，只靠底色仍会与悬停混淆。
              if (selected)
                Positioned(
                  left: 0,
                  top: 4,
                  bottom: 4,
                  width: 3,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppSelectionStyle.indicator(context),
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(2),
                      ),
                    ),
                  ),
                ),
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  color: tint,
                ),
                child: _conversationRowContent(
                  theme,
                  conversation,
                  running: running,
                  selected: selected,
                  hover: state.hover,
                  menuOpen: menuOpen,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _conversationRowContent(
    ThemeData theme,
    AssistantConversation conversation, {
    required bool running,
    required bool selected,
    required double hover,
    required bool menuOpen,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Row(
        children: <Widget>[
          // 运行态指示占固定 34 宽：动效出现与消失都不改变行高，
          // 标题的起始位置与没有运行指示的会话保持一致。
          SizedBox(
            width: 34,
            height: double.infinity,
            child: Center(
              child: running
                  ? _ConversationRunIndicator(conversationId: conversation.id)
                  : null,
            ),
          ),
          Expanded(
            child: Text(
              conversation.title.isEmpty ? '新对话' : conversation.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: selected ? theme.colorScheme.primary : null,
                fontWeight: selected ? FontWeight.w600 : null,
              ),
            ),
          ),
          // 操作按钮随悬停淡入：进入布局就用完整点击区域，菜单打开期间常驻，
          // 避免卸载导致 onSelected 丢失。按住期间悬停态由拖拽隔离保留，
          // 按下不会把按钮卸掉。
          if (hover > 0.35 || menuOpen)
            SizedBox(
              width: 24,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: 1),
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeEnter,
                child: PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  tooltip: '会话操作',
                  iconSize: 16,
                  onOpened: () => setState(() => _menuOpen = conversation.id),
                  onCanceled: () => setState(() => _menuOpen = null),
                  onSelected: (String value) {
                    setState(() => _menuOpen = null);
                    switch (value) {
                      case 'rename':
                        unawaited(_rename(conversation));
                      default:
                        unawaited(_delete(conversation));
                    }
                  },
                  itemBuilder: (_) => const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
                    PopupMenuItem<String>(value: 'delete', child: Text('删除')),
                  ],
                ),
                builder: (BuildContext context, double value, Widget? child) =>
                    Opacity(opacity: value, child: child),
              ),
            ),
        ],
      ),
    );
  }

  Widget _action(String label, Widget icon, VoidCallback? callback) => SizedBox(
    width: 30,
    height: 30,
    child: IconButton(
      tooltip: label,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(),
      onPressed: callback,
      icon: IconTheme(data: const IconThemeData(size: 17), child: icon),
    ),
  );
}

/// 运行中的会话在列表行首的呼吸指示。
///
/// 尺寸固定、只改透明度，动效出现与消失都不改变列表行高；
/// 会话结束（包括后台标签页里的运行）后由页面从运行集合移除，指示随之消失。
class _ConversationRunIndicator extends StatefulWidget {
  const _ConversationRunIndicator({required this.conversationId});

  final String conversationId;

  @override
  State<_ConversationRunIndicator> createState() =>
      _ConversationRunIndicatorState();
}

class _ConversationRunIndicatorState extends State<_ConversationRunIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    // 呼吸周期由动效令牌组合而来，不另写毫秒数。
    duration: AppDuration.slow * 3,
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: .35,
    end: 1,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 减少动态效果时停在可见的静止状态，不持续重绘。
    if (AppMotion.reduced(context)) {
      _controller
        ..stop()
        ..value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget dot = Container(
      key: ValueKey<String>('conversation-running-${widget.conversationId}'),
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary,
        shape: BoxShape.circle,
      ),
    );
    return Semantics(
      label: '运行中',
      child: FadeTransition(
        opacity: _opacity,
        // 出现时淡入并轻微放大；尺寸固定，不改变列表行高。
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: 1),
          duration: AppMotion.of(context, AppDuration.normal),
          curve: AppDuration.easeEnter,
          builder: (BuildContext context, double t, Widget? child) => Opacity(
            opacity: t,
            child: Transform.scale(scale: 0.55 + 0.45 * t, child: child),
          ),
          child: dot,
        ),
      ),
    );
  }
}
