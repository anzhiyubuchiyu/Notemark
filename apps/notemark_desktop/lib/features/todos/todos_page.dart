import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../knowledge/knowledge_providers.dart';

import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';

/// 待办：快速录入、筛选与就地编辑。
///
/// 输入框常驻在页头下方，回车连续添加；每条待办支持就地改名、
/// 勾选完成与撤销删除，因此单条维护不需要任何弹窗。
class TodosPage extends ConsumerStatefulWidget {
  const TodosPage({super.key, this.projectId, this.compact = false});
  final String? projectId;

  /// 左侧导航面板形态：只保留搜索、筛选与清单，底部固定快速添加。
  final bool compact;

  @override
  ConsumerState<TodosPage> createState() => _TodosPageState();
}

enum _TodoFilter { all, active, completed }

class _TodosPageState extends ConsumerState<TodosPage> {
  final TextEditingController _input = TextEditingController();
  final TextEditingController _search = TextEditingController();
  final ScrollController _listScroll = ScrollController();
  final FocusNode _inputFocus = FocusNode();
  _TodoFilter _filter = _TodoFilter.all;
  String _query = '';
  late String? _projectId = widget.projectId;
  String? _tagId;
  bool _adding = false;

  @override
  void dispose() {
    _inputFocus.dispose();
    _input.dispose();
    _search.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AsyncValue<List<TodoItem>> todosValue = ref.watch(todosProvider);
    final knowledge = ref.watch(knowledgeSnapshotProvider).value;
    final List<TodoItem> source = todosValue.value ?? const <TodoItem>[];
    final List<ContentEntity> projects =
        knowledge?.contents
            .where((item) => item.kind == ContentKind.todoProject)
            .toList() ??
        <ContentEntity>[];
    final project = projects.where((item) => item.id == _projectId).firstOrNull;
    final String? selectedProjectId = _projectId == 'default' || project != null
        ? _projectId
        : null;
    final String? selectedTagId =
        knowledge?.tags.any((tag) => tag.id == _tagId) ?? false ? _tagId : null;
    final List<TodoItem> all = source
        .where(
          (item) =>
              item.parentId == null &&
              (selectedProjectId == null ||
                  item.projectId == selectedProjectId) &&
              (selectedTagId == null ||
                  (knowledge?.entityTags[item.id]?.contains(selectedTagId) ??
                      false)),
        )
        .toList();
    final String query = _query.trim().toLowerCase();
    final List<TodoItem> searched = <TodoItem>[
      for (final TodoItem item in all)
        if (query.isEmpty || item.title.toLowerCase().contains(query)) item,
    ];
    final List<TodoItem> visible = switch (_filter) {
      _TodoFilter.all => searched,
      _TodoFilter.active => <TodoItem>[
        for (final TodoItem item in searched)
          if (!item.completed) item,
      ],
      _TodoFilter.completed => <TodoItem>[
        for (final TodoItem item in searched)
          if (item.completed) item,
      ],
    };
    final int activeCount = all
        .where((TodoItem item) => !item.completed)
        .length;
    final int completedCount = all.length - activeCount;
    final double progress = all.isEmpty ? 0 : completedCount / all.length;

    // 左侧导航面板形态：搜索、筛选与清单占满，快速录入固定在底部。
    if (widget.compact) {
      return _compactList(
        context,
        todosValue: todosValue,
        visible: visible,
        allCount: all.length,
        activeCount: activeCount,
        completedCount: completedCount,
        query: query,
      );
    }

    return NotemarkPage(
      maxWidth: AppLayout.standard,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool compact =
              constraints.maxHeight.isFinite && constraints.maxHeight < 620;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              NotemarkPageHeader(
                title: '待办',
                eyebrow: compact ? null : '资料 · 当前数据空间',
                description: compact
                    ? null
                    : all.isEmpty
                    ? '把下一件事记下来'
                    : '$activeCount 项未完成 · $completedCount 项已完成',
                actions: <Widget>[
                  if (completedCount > 0)
                    OutlinedButton.icon(
                      onPressed: () => setState(
                        () => _filter = _filter == _TodoFilter.completed
                            ? _TodoFilter.all
                            : _TodoFilter.completed,
                      ),
                      icon: IconTheme(
                        data: IconThemeData(size: 15),
                        child: _filter == _TodoFilter.completed
                            ? const LucideIcon('list')
                            : const LucideIcon('list-tree'),
                      ),
                      label: Text(
                        _filter == _TodoFilter.completed ? '看全部' : '看已完成',
                      ),
                    ),
                ],
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    DropdownButton<String>(
                      icon: const Padding(
                        padding: EdgeInsets.only(left: AppSpacing.xs),
                        child: LucideIcon('chevron-down', size: 14),
                      ),
                      isDense: true,
                      underline: const SizedBox.shrink(),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      style: Theme.of(context).textTheme.bodySmall,
                      value: selectedProjectId ?? '',
                      hint: const Text('全部项目'),
                      items: <DropdownMenuItem<String>>[
                        const DropdownMenuItem(value: '', child: Text('全部项目')),
                        const DropdownMenuItem(
                          value: 'default',
                          child: Text('未关联项目'),
                        ),
                        for (final project in projects)
                          DropdownMenuItem(
                            value: project.id,
                            child: Text(project.title),
                          ),
                      ],
                      onChanged: (id) =>
                          setState(() => _projectId = id == '' ? null : id),
                    ),
                    TextButton.icon(
                      onPressed: _createProject,
                      icon: const LucideIcon('folder-plus'),
                      label: const Text('新建项目'),
                    ),
                    if (project != null)
                      PopupMenuButton<String>(
                        tooltip: '项目操作',
                        icon: const LucideIcon('ellipsis-vertical'),
                        onSelected: (value) =>
                            _manageProject(project, value == 'delete'),
                        itemBuilder: (context) =>
                            const <PopupMenuEntry<String>>[
                              PopupMenuItem(
                                value: 'rename',
                                child: Text('重命名项目'),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text('删除项目'),
                              ),
                            ],
                      ),
                    if (knowledge != null)
                      DropdownButton<String>(
                        icon: const Padding(
                          padding: EdgeInsets.only(left: AppSpacing.xs),
                          child: LucideIcon('chevron-down', size: 14),
                        ),
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        style: Theme.of(context).textTheme.bodySmall,
                        value: selectedTagId ?? '',
                        items: <DropdownMenuItem<String>>[
                          const DropdownMenuItem(
                            value: '',
                            child: Text('全部标签'),
                          ),
                          for (final tag in knowledge.tags)
                            DropdownMenuItem(
                              value: tag.id,
                              child: Text(tag.name),
                            ),
                        ],
                        onChanged: (id) =>
                            setState(() => _tagId = id == '' ? null : id),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              _Composer(
                controller: _input,
                focusNode: _inputFocus,
                busy: _adding,
                onSubmit: _add,
              ),
              const SizedBox(height: AppSpacing.lg),
              _TodoToolbar(
                filter: _filter,
                allCount: all.length,
                activeCount: activeCount,
                completedCount: completedCount,
                query: _query,
                searchController: _search,
                showProgress: !compact,
                onFilterChanged: (value) => setState(() => _filter = value),
                onQueryChanged: (value) => setState(() => _query = value),
                progress: progress,
              ),
              const SizedBox(height: AppSpacing.md),
              Expanded(
                // 加载骨架、空态与清单按筛选签名交叉淡入；条数变化也走切换，
                // 但清单行本身不逐项加常驻动画。
                child: NotemarkFadeSwitcher(
                  duration: AppDuration.fast,
                  alignment: Alignment.topCenter,
                  child: KeyedSubtree(
                    key: ValueKey<String>(
                      'todos-body-${todosValue.isLoading
                          ? 'loading'
                          : visible.isEmpty
                          ? 'empty-${_filter.name}-$query'
                          : 'list-${_filter.name}-$query-${visible.length}'}',
                    ),
                    child: todosValue.isLoading
                        ? const NotemarkCard(
                            padding: EdgeInsets.symmetric(
                              vertical: AppSpacing.sm,
                              horizontal: AppSpacing.sm,
                            ),
                            child: NotemarkSkeletonList(rows: 6),
                          )
                        : visible.isEmpty
                        ? NotemarkEmptyState(
                            icon: switch (_filter) {
                              _TodoFilter.completed => const LucideIcon(
                                'list-tree',
                              ),
                              _TodoFilter.active => const LucideIcon(
                                'circle-check',
                              ),
                              _TodoFilter.all => const LucideIcon('list-tree'),
                            },
                            title: switch (_filter) {
                              _TodoFilter.completed => '还没有已完成的待办',
                              _TodoFilter.active => '没有未完成的待办',
                              _TodoFilter.all =>
                                query.isEmpty ? '暂无待办' : '没有匹配的待办',
                            },
                            message: _filter == _TodoFilter.all && query.isEmpty
                                ? '在上方输入框中写下一件事，按 Enter 确认。'
                                : '调整筛选条件，或换个关键词再试。',
                            action: _filter == _TodoFilter.all && query.isEmpty
                                ? null
                                : OutlinedButton.icon(
                                    onPressed: () => setState(() {
                                      _filter = _TodoFilter.all;
                                      _query = '';
                                    }),
                                    icon: const LucideIcon('filter', size: 15),
                                    label: const Text('清除筛选'),
                                  ),
                          )
                        : _TodoList(
                            items: visible,
                            controller: _listScroll,
                            onToggle: _toggle,
                            onRemove: _remove,
                            onRename: _rename,
                          ),
                  ),
                ),
              ),
              if (!compact && all.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: <Widget>[
                    Text(
                      '共 ${all.length} 项 · 未完成 $activeCount 项',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    const NotemarkKbd(label: 'Enter'),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      '连续添加',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  /// 左侧导航面板：搜索、筛选带计数与清单，底部固定快速录入。
  Widget _compactList(
    BuildContext context, {
    required AsyncValue<List<TodoItem>> todosValue,
    required List<TodoItem> visible,
    required int allCount,
    required int activeCount,
    required int completedCount,
    required String query,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.surfaces.chrome,
        border: Border(right: BorderSide(color: context.surfaces.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: SizedBox(
              height: AppControlHeight.listSearch,
              child: TextField(
                controller: _search,
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  hintText: '搜索任务',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                  prefixIcon: const LucideIcon('search', size: 15),
                  prefixIconConstraints: const BoxConstraints(minWidth: 30),
                  suffixIconConstraints: const BoxConstraints(minWidth: 28),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          padding: EdgeInsets.zero,
                          icon: const LucideIcon('x', size: 14),
                          onPressed: () {
                            _search.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 8, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      _CompactFilter(
                        label: '全部',
                        count: allCount,
                        selected: _filter == _TodoFilter.all,
                        onTap: () => setState(() => _filter = _TodoFilter.all),
                      ),
                      _CompactFilter(
                        label: '未完成',
                        count: activeCount,
                        selected: _filter == _TodoFilter.active,
                        onTap: () =>
                            setState(() => _filter = _TodoFilter.active),
                      ),
                      _CompactFilter(
                        label: '已完成',
                        count: completedCount,
                        selected: _filter == _TodoFilter.completed,
                        onTap: () =>
                            setState(() => _filter = _TodoFilter.completed),
                      ),
                    ],
                  ),
                ),
                IconTheme(
                  data: IconThemeData(size: 15, color: scheme.onSurfaceVariant),
                  child: const LucideIcon('funnel'),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            // 侧栏清单同样按状态与筛选签名交叉淡入。
            child: NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              alignment: Alignment.topCenter,
              child: KeyedSubtree(
                key: ValueKey<String>(
                  'todos-sidebar-${todosValue.isLoading
                      ? 'loading'
                      : visible.isEmpty
                      ? 'empty-${_filter.name}-$query'
                      : 'list-${_filter.name}-$query-${visible.length}'}',
                ),
                child: todosValue.isLoading
                    ? const Padding(
                        padding: EdgeInsets.all(AppSpacing.md),
                        child: NotemarkSkeletonList(rows: 5),
                      )
                    : visible.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.lg),
                          child: Text(
                            _filter == _TodoFilter.all
                                ? (query.isEmpty ? '暂无待办' : '没有匹配的待办')
                                : '没有符合条件的待办',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    : NotemarkScrollbar(
                        child: ListView(
                          controller: _listScroll,
                          // 紧凑列表是页面主滚动区：右侧留出滚动条间距。
                          padding: const EdgeInsets.only(
                            bottom: AppSpacing.sm,
                            right: AppScrollbar.gap,
                          ),
                          children: <Widget>[
                            for (final TodoItem item in visible)
                              _CompactTodoRow(
                                key: ValueKey<String>(
                                  'compact-todo-${item.id}',
                                ),
                                item: item,
                                onTap: () =>
                                    context.go(AppRoutes.todo(item.id)),
                                onToggle: () => _toggle(item),
                                onRemove: () => _remove(item),
                                onRename: (String value) =>
                                    _rename(item, value),
                              ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: SizedBox(
              height: AppControlHeight.regular,
              child: TextField(
                controller: _input,
                focusNode: _inputFocus,
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  hintText: '添加任务，按 Enter 确认',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                  prefixIcon: const LucideIcon('plus', size: 15),
                  prefixIconConstraints: const BoxConstraints(minWidth: 30),
                ),
                onSubmitted: _add,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _add(String value) async {
    if (_adding) {
      return;
    }
    final String title = value.trim();
    if (title.isEmpty) {
      return;
    }
    setState(() {
      _adding = true;
      _filter = _TodoFilter.all;
      _query = '';
      _search.clear();
    });
    try {
      final TodoItem created = await ref
          .read(todosProvider.notifier)
          .add(title: title, projectId: _projectId ?? 'default');
      if (!mounted) {
        return;
      }
      _input.clear();
      _inputFocus.requestFocus();
      _scrollToLatest();
      NotemarkToast.show(
        context,
        '已添加「${created.title}」',
        tone: NotemarkTone.success,
        actionLabel: '撤销',
        onAction: () => ref.read(todosProvider.notifier).remove(created.id),
      );
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '添加失败：$error');
        _inputFocus.requestFocus();
      }
    } finally {
      if (mounted) {
        setState(() => _adding = false);
      }
    }
  }

  void _toggle(TodoItem item) {
    _toggleTodo(item.id);
  }

  Future<void> _toggleTodo(String id) async {
    try {
      await ref.read(todosProvider.notifier).toggle(id);
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '更新失败：$error');
      }
    }
  }

  /// 新项按 order_index 排在末尾；列表出现后滚动到底部让它可见。
  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listScroll.hasClients) {
        return;
      }
      final ScrollPosition position = _listScroll.position;
      if (position.maxScrollExtent <= position.pixels) {
        return;
      }
      _listScroll.animateTo(
        position.maxScrollExtent,
        duration: AppDuration.normal,
        curve: AppDuration.easeStandard,
      );
    });
  }

  Future<void> _remove(TodoItem item) async {
    await ref.read(todosProvider.notifier).remove(item.id);
    if (!mounted) {
      return;
    }
    NotemarkToast.show(
      context,
      '已删除「${item.title}」',
      actionLabel: '撤销',
      onAction: () => ref.read(todosProvider.notifier).restore(item.id),
    );
  }

  Future<void> _createProject() async {
    final controller = TextEditingController();
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建待办项目'),
        content: TextField(autofocus: true, controller: controller),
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
            child: const Text('创建'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    try {
      final session = await ref.read(activeSpaceSessionProvider.future);
      if (session == null) throw StateError('当前没有打开数据空间。');
      final dependencies = ref.read(appDependenciesProvider);
      final int now = dependencies.clock.nowMs();
      final project = ContentEntity(
        id: dependencies.ids.newId(),
        kind: ContentKind.todoProject,
        title: name,
        createdMs: now,
        updatedMs: now,
      );
      await session.content.insert(project);
      ref.invalidate(knowledgeSnapshotProvider);
      if (mounted) setState(() => _projectId = project.id);
    } catch (error) {
      if (mounted) NotemarkToast.show(context, '新建项目失败：$error');
    }
  }

  Future<void> _manageProject(ContentEntity project, bool delete) async {
    final controller = TextEditingController(text: project.title);
    final result = await showNotemarkDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(delete ? '删除项目' : '重命名项目'),
        content: delete
            ? Text('删除「${project.title}」后，其中的待办和子任务会保留并转入未关联项目。')
            : TextField(controller: controller, autofocus: true),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (delete || controller.text.trim().isNotEmpty) {
                Navigator.pop(
                  context,
                  delete ? 'delete' : controller.text.trim(),
                );
              }
            },
            child: Text(delete ? '确认删除' : '保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;
    try {
      final now = ref.read(appDependenciesProvider).clock.nowMs();
      if (delete) {
        final store = await ref.read(knowledgeStoreProvider.future);
        if (store == null) throw StateError('当前没有打开数据空间。');
        store.deleteTodoProject(project.id, now);
        ref.invalidate(todosProvider);
        if (mounted) setState(() => _projectId = null);
      } else {
        final session = await ref.read(activeSpaceSessionProvider.future);
        if (session == null) throw StateError('当前没有打开数据空间。');
        await session.content.update(
          project.copyWith(title: result, updatedMs: now),
        );
      }
      ref.invalidate(knowledgeSnapshotProvider);
    } catch (error) {
      if (mounted) NotemarkToast.show(context, '$error');
    }
  }

  Future<void> _rename(TodoItem item, String value) async {
    final String title = value.trim();
    if (title.isEmpty || title == item.title) {
      return;
    }
    await ref.read(todosProvider.notifier).rename(item.id, title);
  }
}

/// 录入框：占据一整行，提示文案说明回车行为。
class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.busy,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool busy;
  final ValueChanged<String> onSubmit;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: context.surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.surfaces.line),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm + 2,
        AppSpacing.sm,
        AppSpacing.sm + 2,
      ),
      child: Row(
        children: <Widget>[
          LucideIcon('circle-plus', size: 18, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm + 2),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              decoration: InputDecoration(
                hintText: '添加一项待办，按 Enter 确认…',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintStyle: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
              style: theme.textTheme.bodyMedium,
              onSubmitted: busy ? null : onSubmit,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          FilledButton.icon(
            onPressed: busy ? null : () => onSubmit(controller.text),
            icon: const LucideIcon('plus', size: 15),
            label: const Text('添加'),
          ),
        ],
      ),
    );
  }
}

/// 筛选与进度：一行内完成「看什么」与「完成多少」。
class _TodoToolbar extends StatelessWidget {
  const _TodoToolbar({
    required this.filter,
    required this.allCount,
    required this.activeCount,
    required this.completedCount,
    required this.query,
    required this.searchController,
    required this.showProgress,
    required this.onFilterChanged,
    required this.onQueryChanged,
    required this.progress,
  });

  final _TodoFilter filter;
  final int allCount;
  final int activeCount;
  final int completedCount;
  final String query;
  final TextEditingController searchController;
  final bool showProgress;
  final ValueChanged<_TodoFilter> onFilterChanged;
  final ValueChanged<String> onQueryChanged;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget filters = NotemarkFilterBar<_TodoFilter>(
              options: _TodoFilter.values,
              selected: filter,
              onSelected: onFilterChanged,
              labelOf: (value) => switch (value) {
                _TodoFilter.all => '全部 $allCount',
                _TodoFilter.active => '未完成 $activeCount',
                _TodoFilter.completed => '已完成 $completedCount',
              },
            );
            final Widget search = SizedBox(
              width: constraints.maxWidth < 620 ? double.infinity : 240,
              child: TextField(
                controller: searchController,
                decoration: const InputDecoration(
                  hintText: '搜索待办…',
                  prefixIcon: LucideIcon('search', size: 15),
                  isDense: true,
                ),
                onChanged: onQueryChanged,
              ),
            );
            if (constraints.maxWidth < 620) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  filters,
                  const SizedBox(height: AppSpacing.sm),
                  search,
                ],
              );
            }
            return Row(children: <Widget>[filters, const Spacer(), search]);
          },
        ),
        if (showProgress && allCount > 0) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 4,
                    backgroundColor: scheme.outlineVariant.withValues(
                      alpha: 0.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Text(
                '${(progress * 100).round()}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 待办清单：整块分组，行内复选框、就地编辑与删除。
class _TodoList extends StatelessWidget {
  const _TodoList({
    required this.items,
    required this.controller,
    required this.onToggle,
    required this.onRemove,
    required this.onRename,
  });

  final List<TodoItem> items;
  final ScrollController controller;
  final ValueChanged<TodoItem> onToggle;
  final ValueChanged<TodoItem> onRemove;
  final void Function(TodoItem item, String value) onRename;

  @override
  Widget build(BuildContext context) {
    final Color line = Theme.of(context).colorScheme.outlineVariant;
    return NotemarkScrollbar(
      controller: controller,
      child: ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(0, 0, 20, AppSpacing.xl),
        children: <Widget>[
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: line),
            ),
            clipBehavior: Clip.antiAlias,
            padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.sm,
              horizontal: AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int index = 0; index < items.length; index += 1)
                  _TodoRow(
                    key: ValueKey<String>('todo-${items[index].id}'),
                    item: items[index],
                    order: index,
                    onToggle: onToggle,
                    onRemove: onRemove,
                    onRename: onRename,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TodoRow extends StatefulWidget {
  const _TodoRow({
    super.key,
    required this.item,
    required this.order,
    required this.onToggle,
    required this.onRemove,
    required this.onRename,
  });

  final TodoItem item;
  final int order;
  final ValueChanged<TodoItem> onToggle;
  final ValueChanged<TodoItem> onRemove;
  final void Function(TodoItem item, String value) onRename;

  @override
  State<_TodoRow> createState() => _TodoRowState();
}

class _TodoRowState extends State<_TodoRow> {
  bool _hovering = false;
  bool _editing = false;
  late final TextEditingController _title = TextEditingController(
    text: widget.item.title,
  );
  final FocusNode _titleFocus = FocusNode();

  @override
  void didUpdateWidget(covariant _TodoRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_editing && oldWidget.item.title != widget.item.title) {
      _title.text = widget.item.title;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  void _startEdit() {
    setState(() => _editing = true);
    _title.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _title.text.length,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _titleFocus.requestFocus();
      }
    });
  }

  void _commit() {
    if (!_editing) {
      return;
    }
    setState(() => _editing = false);
    widget.onRename(widget.item, _title.text);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TodoItem item = widget.item;

    return NotemarkReveal(
      order: widget.order,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          constraints: const BoxConstraints(
            minHeight: AppControlHeight.listRow,
          ),
          margin: const EdgeInsets.symmetric(vertical: 1),
          decoration: BoxDecoration(
            color: _hovering
                ? scheme.onSurface.withValues(alpha: 0.035)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xs,
            2,
            AppSpacing.xs,
            2,
          ),
          child: Row(
            children: <Widget>[
              _CheckCircle(
                completed: item.completed,
                onTap: () => widget.onToggle(item),
              ),
              const SizedBox(width: AppSpacing.sm + 2),
              Expanded(
                child: _editing
                    ? TextField(
                        controller: _title,
                        focusNode: _titleFocus,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.45,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.xs,
                          ),
                        ),
                        onSubmitted: (_) => _commit(),
                        onTapOutside: (_) => _commit(),
                      )
                    : GestureDetector(
                        onTap: () => context.go(
                          '/todos/${Uri.encodeComponent(item.id)}',
                        ),
                        onDoubleTap: _startEdit,
                        behavior: HitTestBehavior.opaque,
                        child: Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.45,
                            decoration: item.completed
                                ? TextDecoration.lineThrough
                                : null,
                            decorationColor: scheme.onSurfaceVariant,
                            color: item.completed
                                ? scheme.onSurfaceVariant
                                : scheme.onSurface,
                          ),
                        ),
                      ),
              ),
              AnimatedOpacity(
                duration: AppMotion.of(context, AppDuration.fast),
                opacity: _hovering || item.completed ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !(_hovering || item.completed),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        formatTimestamp(item.createdMs),
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      IconButton(
                        tooltip: '重命名',
                        onPressed: _startEdit,
                        iconSize: 14,
                        icon: const LucideIcon('pencil'),
                      ),
                      IconButton(
                        tooltip: '删除',
                        onPressed: () => widget.onRemove(item),
                        iconSize: 14,
                        icon: const LucideIcon('x'),
                      ),
                    ],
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

/// 圆形勾选：比 Material Checkbox 更轻，悬停时描边转为强调色。
class _CheckCircle extends StatefulWidget {
  const _CheckCircle({required this.completed, required this.onTap});

  final bool completed;
  final VoidCallback onTap;

  @override
  State<_CheckCircle> createState() => _CheckCircleState();
}

class _CheckCircleState extends State<_CheckCircle> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xs),
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppDuration.fast),
            curve: AppDuration.easeStandard,
            width: 17,
            height: 17,
            decoration: BoxDecoration(
              color: widget.completed ? scheme.primary : Colors.transparent,
              shape: BoxShape.circle,
              border: Border.all(
                color: widget.completed
                    ? scheme.primary
                    : (_hovering ? scheme.primary : scheme.outline),
                width: 1.5,
              ),
            ),
            child: widget.completed
                ? LucideIcon('check', size: 11, color: scheme.onPrimary)
                : null,
          ),
        ),
      ),
    );
  }
}

/// 左侧导航面板的筛选片：标题 + 计数。
class _CompactFilter extends StatelessWidget {
  const _CompactFilter({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 3,
          ),
          decoration: BoxDecoration(
            color: selected
                ? AppSelectionStyle.rowBackground(context)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
              Text(
                '$count',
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

/// 左侧导航面板的清单行：勾选框、标题与行内操作。
class _CompactTodoRow extends StatefulWidget {
  const _CompactTodoRow({
    super.key,
    required this.item,
    required this.onTap,
    required this.onToggle,
    required this.onRemove,
    required this.onRename,
  });

  final TodoItem item;
  final VoidCallback onTap;
  final VoidCallback onToggle;
  final VoidCallback onRemove;
  final ValueChanged<String> onRename;

  @override
  State<_CompactTodoRow> createState() => _CompactTodoRowState();
}

class _CompactTodoRowState extends State<_CompactTodoRow> {
  final TextEditingController _title = TextEditingController();
  final FocusNode _titleFocus = FocusNode();
  bool _hovering = false;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _title.text = widget.item.title;
  }

  @override
  void didUpdateWidget(covariant _CompactTodoRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_editing && oldWidget.item.title != widget.item.title) {
      _title.text = widget.item.title;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  void _commit() {
    if (!_editing) return;
    setState(() => _editing = false);
    widget.onRename(_title.text);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TodoItem item = widget.item;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onDoubleTap: () {
          setState(() => _editing = true);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _titleFocus.requestFocus();
          });
        },
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          padding: const EdgeInsets.fromLTRB(6, 7, 4, 7),
          decoration: BoxDecoration(
            color: _hovering
                ? scheme.onSurface.withValues(alpha: 0.04)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _CheckCircle(completed: item.completed, onTap: widget.onToggle),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _editing
                    ? TextField(
                        controller: _title,
                        focusNode: _titleFocus,
                        style: theme.textTheme.bodySmall,
                        decoration: const InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                        ),
                        onSubmitted: (_) => _commit(),
                        onTapOutside: (_) => _commit(),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                              decoration: item.completed
                                  ? TextDecoration.lineThrough
                                  : null,
                              decorationColor: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: <Widget>[
                              IconTheme(
                                data: IconThemeData(
                                  size: 11,
                                  color: scheme.onSurfaceVariant,
                                ),
                                child: const LucideIcon('calendar'),
                              ),
                              const SizedBox(width: 3),
                              Text(
                                formatTimestamp(item.updatedMs),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
              // 行内操作按钮按宽度展开，悬停时行宽平滑变化，不瞬切。
              NotemarkAnimatedExtent(
                visible: _hovering,
                extent: 30,
                axis: Axis.horizontal,
                alignment: Alignment.centerRight,
                duration: AppDuration.fast,
                child: PopupMenuButton<String>(
                  tooltip: '任务操作',
                  padding: EdgeInsets.zero,
                  onSelected: (String value) {
                    if (value == 'rename') {
                      setState(() => _editing = true);
                    } else if (value == 'delete') {
                      widget.onRemove();
                    }
                  },
                  itemBuilder: (_) => const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
                    PopupMenuItem<String>(value: 'delete', child: Text('删除')),
                  ],
                  child: const SizedBox(
                    width: 26,
                    height: 26,
                    child: Center(
                      child: LucideIcon('ellipsis-vertical', size: 15),
                    ),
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
