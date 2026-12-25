import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/attachment_service.dart';
import '../../infrastructure/external_link_launcher.dart';
import '../../shared/format.dart';
import '../../shared/tag_selector_dialog.dart';
import '../knowledge/knowledge_providers.dart';
import '../search/search_page.dart';
import '../trash/trash_providers.dart';

final todoDetailsProvider = FutureProvider.family<TodoDetailsSnapshot?, String>(
  (Ref ref, String id) async {
    ref.watch(todosProvider);
    final KnowledgeStore? store = await ref.watch(
      knowledgeStoreProvider.future,
    );
    return store == null ? null : TodoDetailsStore(store.database).load(id);
  },
);

/// 单项待办：子树与关联资料均在详情维护，主列表仅显示顶层项。
///
/// 版面为「可编辑标题 + 更多菜单」，其下是六个标签页；
/// 信息页用双列表单卡片承载已有字段，其余标签页沿用统一列表行。
class TodoDetailPage extends ConsumerStatefulWidget {
  const TodoDetailPage({super.key, required this.todoId});
  final String todoId;
  @override
  ConsumerState<TodoDetailPage> createState() => _TodoDetailPageState();
}

class _TodoDetailPageState extends ConsumerState<TodoDetailPage> {
  bool _busy = false;
  String? _error;
  final TextEditingController _title = TextEditingController();
  final FocusNode _titleFocus = FocusNode();
  String? _syncedTitle;

  /// 标题防抖：输入停顿即落盘，关闭标签时不必依赖失焦事件。
  Timer? _titleDebounce;
  static const Duration _titleDebounceDelay = Duration(milliseconds: 400);

  /// 标题写入串行队列：与其它字段的保存互不阻塞，也不会互相覆盖。
  Future<void> _titleChain = Future<void>.value();

  /// 供 dispose 阶段使用：此时不能再读 ref，只手握已捕获的通知器。
  TodosController? _todosNotifier;
  String? _lastPersistedTitle;

  /// 关联文件的文件对象按 id 缓存；解绑后移除，避免重建时重复查库。
  final Map<String, Future<FileObject?>> _fileFutures =
      <String, Future<FileObject?>>{};

  int get _now => ref.read(appDependenciesProvider).clock.nowMs();

  @override
  void initState() {
    super.initState();
    _todosNotifier = ref.read(todosProvider.notifier);
    _titleFocus.addListener(() {
      if (!_titleFocus.hasFocus) {
        _flushTitle();
      }
    });
  }

  @override
  void dispose() {
    _titleDebounce?.cancel();
    // 关闭标签时 focusNode 直接被销毁，不会触发失焦回调，这里主动补一次落盘。
    _persistTitle(_title.text, fromDispose: true);
    _title.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  /// 标题输入与数据保持同步，但不覆盖用户正在编辑的内容。
  void _syncTitle(String title) {
    if (_syncedTitle == title) return;
    _syncedTitle = title;
    _lastPersistedTitle = title;
    if (_title.text == title) return;
    _title.value = TextEditingValue(
      text: title,
      selection: TextSelection.collapsed(offset: title.length),
    );
  }

  void _onTitleChanged(String value) {
    _titleDebounce?.cancel();
    _titleDebounce = Timer(_titleDebounceDelay, () => _flushTitle(value));
  }

  void _flushTitle([String? value]) {
    _titleDebounce?.cancel();
    _titleDebounce = null;
    _persistTitle(value ?? _title.text);
  }

  /// 标题写入按队列串行执行；空标题与未变化内容直接跳过。
  void _persistTitle(String raw, {bool fromDispose = false}) {
    final String text = raw.trim();
    final TodosController? notifier = _todosNotifier;
    if (notifier == null || text.isEmpty) return;
    if (text == _lastPersistedTitle) return;
    _lastPersistedTitle = text;
    final String id = widget.todoId;
    _titleChain = _titleChain.then((_) => notifier.rename(id, text)).catchError(
      (Object error) {
        _lastPersistedTitle = null;
        if (!fromDispose && mounted) {
          setState(() => _error = '标题保存失败：$error');
        }
      },
    );
  }

  Future<void> _commitTitle() async {
    _flushTitle();
    await _titleChain;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      ref.invalidate(todoDetailsProvider(widget.todoId));
      ref.invalidate(knowledgeSnapshotProvider);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<TodoDetailsStore> _store() async {
    final store = await ref.read(knowledgeStoreProvider.future);
    if (store == null) throw StateError('当前没有打开的数据空间。');
    return TodoDetailsStore(store.database);
  }

  @override
  Widget build(BuildContext context) {
    final todosValue = ref.watch(todosProvider);
    final List<TodoItem> todos = todosValue.value ?? <TodoItem>[];
    final TodoItem? item = todos
        .where((item) => item.id == widget.todoId)
        .firstOrNull;
    final knowledge = ref.watch(knowledgeSnapshotProvider).value;
    final detailsValue = ref.watch(todoDetailsProvider(widget.todoId));
    final details = detailsValue.value;
    if (todosValue.isLoading && item == null) {
      return const Center(child: NotemarkLoading());
    }
    if (item == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              todosValue.hasError ? '待办加载失败：${todosValue.error}' : '待办不存在或已删除',
            ),
            TextButton(
              onPressed: () => context.go('/todos'),
              child: const Text('返回待办列表'),
            ),
          ],
        ),
      );
    }
    _syncTitle(item.title);
    return DefaultTabController(
      length: 6,
      child: NotemarkPage(
        maxWidth: AppLayout.standard,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Row(
                children: <Widget>[
                  Expanded(child: _titleField(context, item)),
                  const SizedBox(width: AppSpacing.sm),
                  PopupMenuButton<String>(
                    tooltip: '更多',
                    icon: const LucideIcon('ellipsis-vertical'),
                    enabled: !_busy,
                    onSelected: (value) {
                      if (value == 'delete') _delete(item);
                    },
                    itemBuilder: (context) => const <PopupMenuEntry<String>>[
                      PopupMenuItem(value: 'delete', child: Text('删除待办及子任务')),
                    ],
                  ),
                ],
              ),
            ),
            // 加载进度与错误提示按状态展开，出现与消失都不跳行。
            NotemarkAnimatedExpand(
              expanded: _busy || detailsValue.isLoading,
              duration: AppDuration.fast,
              fade: false,
              child: const LinearProgressIndicator(minHeight: 2),
            ),
            NotemarkAnimatedExpand(
              expanded: _error != null || detailsValue.hasError,
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: NotemarkBanner(
                  tone: NotemarkTone.danger,
                  message: _error ?? '${detailsValue.error}',
                ),
              ),
            ),
            const _DetailTabBar(),
            Expanded(
              child: TabBarView(
                children: <Widget>[
                  _fadeTab(
                    'todo-info-${item.id}-${item.parentId}-${item.projectId}-${item.orderIndex}-${todos.length}',
                    _information(item, todos, knowledge),
                  ),
                  _fadeTab(
                    'todo-notes-${details?.noteIds.length ?? -1}',
                    _notes(item, details),
                  ),
                  _fadeTab(
                    'todo-files-${details?.fileIds.length ?? -1}',
                    _files(item, details),
                  ),
                  _fadeTab(
                    'todo-issues-${details?.issues.length ?? -1}',
                    _issues(item, details),
                  ),
                  _fadeTab(
                    'todo-links-${details?.links.length ?? -1}',
                    _links(item, details, knowledge),
                  ),
                  _fadeTab(
                    'todo-activity-${details?.activity.length ?? -1}',
                    _activity(details),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 分页内容按签名交叉淡入：异步明细到位、条目增减时不会瞬切。
  Widget _fadeTab(String signature, Widget child) {
    return NotemarkFadeSwitcher(
      duration: AppDuration.fast,
      alignment: Alignment.topCenter,
      child: KeyedSubtree(key: ValueKey<String>(signature), child: child),
    );
  }

  Widget _information(
    TodoItem item,
    List<TodoItem> todos,
    KnowledgeSnapshot? knowledge,
  ) {
    final Set<String> descendants = <String>{item.id};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final child in todos) {
        if (descendants.contains(child.parentId) && descendants.add(child.id)) {
          changed = true;
        }
      }
    }
    final List<ContentEntity> projects =
        knowledge?.contents
            .where((content) => content.kind == ContentKind.todoProject)
            .toList() ??
        <ContentEntity>[];
    Widget subtree(String parent, int depth) => Column(
      children: <Widget>[
        for (final child in todos.where((child) => child.parentId == parent))
          Padding(
            padding: EdgeInsets.only(
              left: (depth * 16).clamp(0, 160).toDouble(),
            ),
            child: Column(
              children: <Widget>[
                ListTile(
                  leading: Checkbox(
                    value: child.completed,
                    onChanged: _busy
                        ? null
                        : (_) => _run(
                            () => ref
                                .read(todosProvider.notifier)
                                .toggle(child.id),
                          ),
                  ),
                  title: Text(child.title),
                  onTap: () =>
                      context.go('/todos/${Uri.encodeComponent(child.id)}'),
                  trailing: IconButton(
                    tooltip: '添加子任务',
                    onPressed: _busy ? null : () => _addChild(child),
                    icon: const LucideIcon('plus'),
                  ),
                ),
                if (depth < 40) subtree(child.id, depth + 1),
              ],
            ),
          ),
      ],
    );
    final List<TodoItem> parents = todos
        .where(
          (candidate) =>
              candidate.projectId == item.projectId &&
              !descendants.contains(candidate.id),
        )
        .toList();
    final String parentValue =
        parents.any((parent) => parent.id == item.parentId)
        ? item.parentId!
        : '';
    final Set<String> tagged = knowledge?.entityTags[item.id] ?? <String>{};
    // 各分页签的内容列表都是页面主滚动区：右侧留出滚动条间距，
    // 内容与贴在页面外缘的拇指保持 AppScrollbar.gap。
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          0,
          AppSpacing.lg,
          AppScrollbar.gap,
          AppSpacing.lg,
        ),
        children: <Widget>[
          _SubtaskCard(
            item: item,
            descendants: descendants.length - 1,
            completed: todos
                .where(
                  (TodoItem child) =>
                      child.id != item.id &&
                      descendants.contains(child.id) &&
                      child.completed,
                )
                .length,
            onAdd: _busy ? null : () => _addChild(item),
            subtree: descendants.length > 1 ? subtree(item.id, 0) : null,
          ),
          const SizedBox(height: AppSpacing.lg),
          _DetailFieldGrid(
            children: <Widget>[
              _DetailField(
                label: '已完成',
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Switch(
                    value: item.completed,
                    onChanged: _busy
                        ? null
                        : (_) => _run(
                            () => ref
                                .read(todosProvider.notifier)
                                .toggle(item.id),
                          ),
                  ),
                ),
              ),
              _DetailField(
                label: '父任务',
                child: DropdownButtonFormField<String>(
                  key: ValueKey('parent-${item.id}-$parentValue'),
                  initialValue: parentValue,
                  isExpanded: true,
                  items: <DropdownMenuItem<String>>[
                    const DropdownMenuItem(value: '', child: Text('无父任务')),
                    for (final parent in parents)
                      DropdownMenuItem(
                        value: parent.id,
                        child: Text(
                          parent.title,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (id) => _run(
                          () => ref
                              .read(todosProvider.notifier)
                              .move(
                                item.id,
                                projectId: item.projectId,
                                parentId: id == '' ? null : id,
                              ),
                        ),
                ),
              ),
              _DetailField(
                label: '关联项目',
                hint: '可选',
                child: DropdownButtonFormField<String>(
                  key: ValueKey('project-${item.id}-${item.projectId}'),
                  initialValue:
                      projects.any((project) => project.id == item.projectId)
                      ? item.projectId
                      : 'default',
                  isExpanded: true,
                  items: <DropdownMenuItem<String>>[
                    const DropdownMenuItem(
                      value: 'default',
                      child: Text('未关联项目'),
                    ),
                    for (final project in projects)
                      DropdownMenuItem(
                        value: project.id,
                        child: Text(
                          project.title,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (id) => _run(
                          () => ref
                              .read(todosProvider.notifier)
                              .move(item.id, projectId: id!, parentId: null),
                        ),
                ),
              ),
              _DetailField(
                label: '同级顺序',
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Container(
                        height: AppControlHeight.regular,
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                        ),
                        decoration: BoxDecoration(
                          color: context.surfaces.subtle,
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Theme.of(context).brightness ==
                                  Brightness.light
                              ? Border.all(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withValues(alpha: 0.06),
                                )
                              : null,
                        ),
                        child: NotemarkNumeric(
                          '${item.orderIndex + 1}',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    IconButton(
                      tooltip: '上移',
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => ref
                                  .read(todosProvider.notifier)
                                  .reorder(item.id, -1),
                            ),
                      icon: const LucideIcon('arrow-up', size: 16),
                    ),
                    IconButton(
                      tooltip: '下移',
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => ref
                                  .read(todosProvider.notifier)
                                  .reorder(item.id, 1),
                            ),
                      icon: const LucideIcon('arrow-down', size: 16),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _DetailField(
            label: '标签',
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                for (final Tag tag in (knowledge?.tags ?? <Tag>[]).where(
                  (Tag tag) => tagged.contains(tag.id),
                ))
                  Chip(
                    label: Text(tag.name),
                    visualDensity: VisualDensity.compact,
                  ),
                if (tagged.isEmpty)
                  Text(
                    '未添加标签',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ActionChip(
                  avatar: const LucideIcon('tag', size: 14),
                  label: const Text('选择标签'),
                  onPressed: _busy
                      ? null
                      : () => _editTodoTags(item, knowledge),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            '创建于 ${formatTimestamp(item.createdMs)} · 更新于 ${formatTimestamp(item.updatedMs)}',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  /// 可编辑标题：回车或失焦提交，空标题不生效。
  Widget _titleField(BuildContext context, TodoItem item) {
    return TextField(
      controller: _title,
      focusNode: _titleFocus,
      enabled: !_busy,
      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
        fontSize: AppTextSize.sectionTitle,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurface,
      ),
      decoration: const InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      ),
      textInputAction: TextInputAction.done,
      onChanged: _onTitleChanged,
      onSubmitted: (_) => unawaited(_commitTitle()),
      onTapOutside: (_) => _flushTitle(),
    );
  }

  Widget _activity(TodoDetailsSnapshot? details) {
    final List<Map<String, Object?>> events =
        details?.activity ?? <Map<String, Object?>>[];
    if (events.isEmpty) {
      return const NotemarkEmptyState(
        icon: LucideIcon('history'),
        title: '暂无记录。',
        message: '重命名、移动、关联资料等操作会记录在这里。',
        compact: true,
      );
    }
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          0,
          AppSpacing.lg,
          AppScrollbar.gap,
          AppSpacing.lg,
        ),
        children: <Widget>[
          NotemarkPanel(
            children: <Widget>[
              for (final Map<String, Object?> event in events)
                NotemarkListRow(
                  icon: const LucideIcon('history'),
                  tone: AppTone.gray,
                  title: '${event['action']}',
                  subtitle: '${event['payload']}',
                  meta: formatTimestamp(event['createdMs'] as int? ?? 0),
                  dense: true,
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 笔记分两类：随待办创建、只在当前待办内维护的附属笔记，以及从知识库
  /// 关联过来的既有笔记与文档。前者不出现在列表、标签与搜索中，后者本来就是
  /// 独立内容，这里只记一条关联。
  Widget _notes(TodoItem item, TodoDetailsSnapshot? details) =>
      NotemarkScrollbar(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            0,
            AppSpacing.lg,
            AppScrollbar.gap,
            AppSpacing.lg,
          ),
          children: <Widget>[
            Row(
              children: <Widget>[
                TextButton.icon(
                  onPressed: _busy ? null : () => _newNote(item),
                  icon: const LucideIcon('file-plus'),
                  label: const Text('新建笔记'),
                ),
                const SizedBox(width: AppSpacing.xs),
                TextButton.icon(
                  onPressed: _busy ? null : () => _linkNote(item),
                  icon: const LucideIcon('link'),
                  label: const Text('关联笔记'),
                ),
                const Spacer(),
                Text(
                  '仅属于本条待办',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: context.surfaces.subtle,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(
                children: <Widget>[
                  LucideIcon(
                    'info',
                    size: 15,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '待办笔记独立于知识库维护，不会出现在笔记列表、标签、搜索与双链图谱中。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            for (final id in details?.noteIds ?? <String>[])
              _noteRow(item, details!, id),
            if (details?.noteIds.isEmpty ?? true)
              const NotemarkEmptyState(
                icon: LucideIcon('square-pen'),
                title: '还没有笔记',
                message: '新建一份只属于这条待办的笔记，或关联一篇已有的笔记与文档。',
                compact: true,
              ),
          ],
        ),
      );

  /// 附属笔记可删除（随待办一起消失），关联来的既有内容只解除关联。
  Widget _noteRow(TodoItem item, TodoDetailsSnapshot details, String id) {
    final String title = details.noteTitles[id] ?? '';
    final bool owned = details.noteKinds[id] == 'todoNote';
    final bool alive = title.isNotEmpty;
    return NotemarkListRow(
      icon: const LucideIcon('square-pen'),
      tone: AppTone.gray,
      title: alive ? title : '笔记已删除',
      subtitle: owned
          ? '待办笔记'
          : switch (details.noteKinds[id]) {
              'document' => '已关联的知识库文档',
              'note' => '已关联的笔记',
              _ => '已关联的内容',
            },
      showChevron: alive,
      onTap: alive
          ? () => context.go('/documents/${Uri.encodeComponent(id)}')
          : null,
      actions: <Widget>[
        IconButton(
          tooltip: owned ? '删除笔记' : '解除关联',
          onPressed: _busy
              ? null
              : () => owned
                    ? _deleteNote(item, id)
                    : _unlinkNote(item, id, title),
          icon: LucideIcon(owned ? 'trash-2' : 'unlink', size: 15),
        ),
      ],
    );
  }

  /// 用全局搜索浮层挑一篇已有笔记或文档关联到这条待办。
  Future<void> _linkNote(TodoItem item) async {
    final ContentEntity? selected = await pickNotemarkContent(context);
    if (selected == null || !mounted) return;
    if (selected.kind == ContentKind.folder ||
        selected.kind == ContentKind.todoProject ||
        selected.kind == ContentKind.todoNote) {
      NotemarkToast.show(
        context,
        '只能关联笔记或文档。',
        tone: NotemarkTone.warning,
      );
      return;
    }
    final TodoDetailsSnapshot? details = ref
        .read(todoDetailsProvider(widget.todoId))
        .value;
    if (details?.noteIds.contains(selected.id) ?? false) {
      NotemarkToast.show(
        context,
        '「${selected.title}」已经关联过了。',
        tone: NotemarkTone.warning,
      );
      return;
    }
    await _run(() async {
      (await _store()).attach(item.id, 'note', selected.id, _now);
    });
    if (mounted) {
      NotemarkToast.show(context, '已关联「${selected.title}」', tone: NotemarkTone.success);
    }
  }

  Future<void> _unlinkNote(TodoItem item, String noteId, String title) async {
    await _run(() async {
      (await _store()).detach(item.id, 'note', noteId, _now);
    });
    if (mounted) NotemarkToast.show(context, '已解除关联「$title」');
  }

  /// 关联文件的文件对象；缺失或已删除时为 null，由界面显示占位。
  Widget _files(
    TodoItem item,
    TodoDetailsSnapshot? details,
  ) => NotemarkScrollbar(
    child: ListView(
      padding: const EdgeInsets.fromLTRB(
        0,
        AppSpacing.lg,
        AppScrollbar.gap,
        AppSpacing.lg,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _addFile(item),
            icon: const LucideIcon('paperclip'),
            label: const Text('添加文件'),
          ),
        ),
        for (final id in details?.fileIds ?? <String>[])
          _fileRow(item, id),
        if (details?.fileIds.isEmpty ?? true)
          const NotemarkEmptyState(
            icon: LucideIcon('paperclip'),
            title: '尚未关联文件',
            message: '把与这件事相关的文件挂在这里，方便随时打开。',
            compact: true,
          ),
      ],
    ),
  );

  /// 单行关联文件：文件对象异步读取，结果缓存在状态里避免重建时重复查库。
  Widget _fileRow(TodoItem item, String id) {
    return FutureBuilder<FileObject?>(
      key: ValueKey<String>('todo-file-$id'),
      future: _fileFutures.putIfAbsent(
        id,
        () => ref
            .read(activeSpaceSessionProvider.future)
            .then((session) => session?.files.findById(id)),
      ),
      builder: (context, value) {
        final file = value.data;
        final bool exists =
            file?.localPath != null && File(file!.localPath!).existsSync();
        return NotemarkListRow(
          icon: exists
              ? const LucideIcon('paperclip')
              : const LucideIcon('triangle-alert'),
          tone: exists ? AppTone.gray : AppTone.red,
          title: file?.localPath?.split(RegExp(r'[/\\]')).last ?? '附件已移除',
          subtitle: exists ? '${file.byteSize ?? 0} 字节' : '文件缺失',
          showChevron: exists,
          onTap: exists
              ? () => _run(
                  () => ExternalLinkLauncher().open(Uri.file(file.localPath!)),
                )
              : null,
          actions: <Widget>[
            IconButton(
              tooltip: '解除关联',
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      (await _store()).detach(item.id, 'file', id, _now);
                      _fileFutures.remove(id);
                    }),
              icon: const LucideIcon('unlink', size: 15),
            ),
          ],
        );
      },
    );
  }

  Widget _issues(
    TodoItem item,
    TodoDetailsSnapshot? details,
  ) => NotemarkScrollbar(
    child: ListView(
      padding: const EdgeInsets.fromLTRB(
        0,
        AppSpacing.lg,
        AppScrollbar.gap,
        AppSpacing.lg,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _editIssue(item),
            icon: const LucideIcon('plus'),
            label: const Text('记录问题'),
          ),
        ),
        for (final issue in details?.issues ?? <TaskNodeIssue>[])
          NotemarkListRow(
            icon: issue.severity == 'warning'
                ? const LucideIcon('triangle-alert')
                : const LucideIcon('circle-alert'),
            tone: issue.severity == 'warning' ? AppTone.orange : AppTone.red,
            title: issue.message,
            subtitle: issue.severity,
            showChevron: true,
            onTap: () => _editIssue(item, issue),
            actions: <Widget>[
              IconButton(
                tooltip: '删除问题',
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        (await _store()).deleteIssue(item.id, issue.id, _now);
                      }),
                icon: const LucideIcon('trash-2', size: 15),
              ),
            ],
          ),
        if (details?.issues.isEmpty ?? true)
          const NotemarkEmptyState(
            icon: LucideIcon('circle-alert'),
            title: '暂无问题',
            message: '把阻塞或待确认的点记下来，处理完再删除。',
            compact: true,
            tone: AppTone.gray,
          ),
      ],
    ),
  );

  Widget _links(
    TodoItem item,
    TodoDetailsSnapshot? details,
    KnowledgeSnapshot? knowledge,
  ) => NotemarkScrollbar(
    child: ListView(
      padding: const EdgeInsets.fromLTRB(
        0,
        AppSpacing.lg,
        AppScrollbar.gap,
        AppSpacing.lg,
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _addLink(item),
            icon: const LucideIcon('link'),
            label: const Text('添加链接'),
          ),
        ),
        for (final link in details?.links ?? <String>[])
          NotemarkListRow(
            icon: const LucideIcon('link'),
            tone: AppTone.gray,
            title:
                knowledge?.contents
                    .where((content) => content.id == link)
                    .firstOrNull
                    ?.title ??
                link,
            showChevron: true,
            onTap: () => _run(() async {
              if (knowledge?.contents.any((content) => content.id == link) ??
                  false) {
                if (mounted) {
                  context.go(AppRoutes.document(link));
                }
              } else {
                await ExternalLinkLauncher().open(Uri.parse(link));
              }
            }),
            actions: <Widget>[
              IconButton(
                tooltip: '解除关联',
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        (await _store()).detach(item.id, 'link', link, _now);
                      }),
                icon: const LucideIcon('unlink', size: 15),
              ),
            ],
          ),
        if (details?.links.isEmpty ?? true)
          const NotemarkEmptyState(
            icon: LucideIcon('link'),
            title: '暂无链接。',
            message: '可以挂站内内容，也可以挂 http / https / mailto 链接。',
            compact: true,
          ),
      ],
    ),
  );

  Future<String?> _text(String title, {String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    return showNotemarkDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          autofocus: true,
          controller: controller,
          onSubmitted: (value) {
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
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirm(String text) async =>
      await showNotemarkDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(text),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确定'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _addChild(TodoItem item) async {
    final text = await _text('添加子任务');
    if (text != null) {
      await _run(
        () => ref
            .read(todosProvider.notifier)
            .add(title: text, projectId: item.projectId, parentId: item.id),
      );
    }
  }

  Future<void> _delete(TodoItem item) async {
    final confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除待办及子任务'),
        content: const Text(
          '这条待办、它的子任务与附属笔记会一起移入回收站，可在那里恢复；'
          '关联来的笔记与文档本身不受影响。',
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
    await _run(() async {
      await ref.read(todosProvider.notifier).remove(item.id);
      if (mounted) context.go(AppRoutes.todos);
    });
    if (mounted) {
      NotemarkToast.show(
        context,
        '已移入回收站「${item.title}」',
        actionLabel: '撤销',
        onAction: () => ref.read(todosProvider.notifier).restore(item.id),
      );
    }
  }

  Future<void> _newNote(TodoItem item) async {
    final title = await _text('新建笔记', initial: '${item.title} · 笔记');
    if (title == null) return;
    await _run(() async {
      final session = await ref.read(activeSpaceSessionProvider.future);
      if (session == null) return;
      final String id = ref.read(appDependenciesProvider).ids.newId();
      final int now = _now;
      await session.content.insert(
        ContentEntity(
          id: id,
          kind: ContentKind.todoNote,
          title: title,
          createdMs: now,
          updatedMs: now,
        ),
        body: ContentBody(contentId: id, body: '', updatedMs: now),
      );
      (await _store()).attach(item.id, 'note', id, now);
      if (mounted) context.go(AppRoutes.document(id));
    });
  }

  /// 附属笔记删除后仍保留关联行：它不在列表与搜索里，解除关联就再也找不回来。
  Future<void> _deleteNote(TodoItem item, String noteId) async {
    final TodoDetailsSnapshot? details = ref
        .read(todoDetailsProvider(widget.todoId))
        .value;
    final String title = details?.noteTitles[noteId] ?? '';
    if (!await _confirm('把这条待办笔记移入回收站？可在回收站里恢复。')) return;
    await _run(() async {
      final session = await ref.read(activeSpaceSessionProvider.future);
      await session?.content.softDelete(noteId, deletedAtMs: _now);
    });
    if (mounted) {
      NotemarkToast.show(
        context,
        '已移入回收站${title.isEmpty ? '' : '「$title」'}',
        actionLabel: '撤销',
        onAction: () => ref
            .read(trashControllerProvider.notifier)
            .restoreContent(noteId),
      );
    }
  }

  /// 统一的标签选择器：勾选即时写入待办标签，并记录一条活动。
  Future<void> _editTodoTags(
    TodoItem item,
    KnowledgeSnapshot? knowledge,
  ) async {
    await showTagSelectorDialog(
      context,
      tags: knowledge?.tags ?? <Tag>[],
      selected: <String>{...?knowledge?.entityTags[item.id]},
      onCreateTag: _createTag,
      onChanged: (Set<String> ids) async {
        await _run(() async {
          await ref.read(todosProvider.notifier).setTags(item.id, ids);
          (await _store()).log(item.id, '更新标签', _now, <String, Object?>{
            'tags': ids.toList(),
          });
          ref.invalidate(knowledgeSnapshotProvider);
        });
        // 写入失败由 _run 写入 _error 横幅；这里不向外抛，避免选择器再报一次。
      },
    );
  }

  /// 标签选择器里输入新名称时落成真实标签；同名标签直接复用。
  Future<Tag> _createTag(String name) async {
    final store = await ref.read(knowledgeStoreProvider.future);
    if (store == null) throw StateError('当前没有打开的数据空间。');
    final KnowledgeSnapshot? snapshot = await ref.read(
      knowledgeSnapshotProvider.future,
    );
    final Tag? existing = snapshot?.tags
        .where((Tag tag) => tag.name == name)
        .firstOrNull;
    if (existing != null) return existing;
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final Tag tag = Tag(
      id: dependencies.ids.newId(),
      name: name,
      createdMs: dependencies.clock.nowMs(),
    );
    store.saveTag(tag);
    ref.invalidate(knowledgeSnapshotProvider);
    return tag;
  }

  Future<void> _addFile(TodoItem item) async {
    final XFile? file = await openFile();
    if (file == null) return;
    await _run(() async {
      final session = await ref.read(activeSpaceSessionProvider.future);
      if (session == null) return;
      final reference = await const AttachmentService().importFile(
        sourcePath: file.path,
        attachmentsDir: ref
            .read(appDependenciesProvider)
            .paths
            .attachmentsDir(session.space.id),
        files: session.files,
        entityId: item.id,
        entityType: 'todo',
      );
      (await _store()).attach(item.id, 'file', reference.fileId, _now);
      _fileFutures.remove(reference.fileId);
    });
  }

  Future<void> _editIssue(TodoItem item, [TaskNodeIssue? issue]) async {
    final text = await _text('问题描述', initial: issue?.message ?? '');
    if (text == null) return;
    await _run(() async {
      final int now = _now;
      (await _store()).saveIssue(
        TaskNodeIssue(
          id: issue?.id ?? ref.read(appDependenciesProvider).ids.newId(),
          taskNodeId: item.id,
          message: text,
          severity: issue?.severity ?? 'warning',
          createdMs: issue?.createdMs ?? now,
          updatedMs: now,
        ),
      );
    });
  }

  Future<void> _addLink(TodoItem item) async {
    final text = await _text('网页链接或内容 ID');
    if (text == null) return;
    await _run(() async {
      final session = await ref.read(activeSpaceSessionProvider.future);
      final bool content = await session?.content.findById(text) != null;
      final Uri? uri = Uri.tryParse(text);
      if (!content &&
          (uri == null ||
              !<String>{'http', 'https', 'mailto'}.contains(uri.scheme))) {
        throw ArgumentError('请输入已有内容 ID 或 http/https/mailto 链接。');
      }
      (await _store()).attach(item.id, 'link', text, _now);
    });
  }
}

/// 详情页标签条：下划线跟随当前分区，与内容区左对齐。
class _DetailTabBar extends StatelessWidget {
  const _DetailTabBar();

  @override
  Widget build(BuildContext context) {
    return const NotemarkTabBar(
      labelPadding: EdgeInsets.symmetric(horizontal: AppSpacing.lg - 2),
      tabs: <Widget>[
        Tab(height: 40, text: '信息'),
        Tab(height: 40, text: '笔记'),
        Tab(height: 40, text: '文件'),
        Tab(height: 40, text: '问题'),
        Tab(height: 40, text: '链接'),
        Tab(height: 40, text: '记录'),
      ],
    );
  }
}

/// 子任务卡：标题行、完成进度、说明与子树。
///
/// 标题行可点击收起/展开子树：箭头旋转、高度与透明度一起过渡，
/// 子树在收起后仍保持挂载，新增子任务不会丢掉展开状态。
class _SubtaskCard extends StatefulWidget {
  const _SubtaskCard({
    required this.item,
    required this.descendants,
    required this.completed,
    required this.onAdd,
    this.subtree,
  });

  final TodoItem item;
  final int descendants;
  final int completed;
  final VoidCallback? onAdd;
  final Widget? subtree;

  @override
  State<_SubtaskCard> createState() => _SubtaskCardState();
}

class _SubtaskCardState extends State<_SubtaskCard> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool collapsible = widget.subtree != null;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: theme.brightness == Brightness.light
            ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: collapsible
                  ? () => setState(() => _expanded = !_expanded)
                  : null,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Row(
                children: <Widget>[
                  NotemarkChevron(
                    expanded: _expanded,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  LucideIcon(
                    'list-tree',
                    size: 17,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '子任务树',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontSize: AppTextSize.cardTitle,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  NotemarkNumeric(
                    widget.descendants == 0
                        ? '暂无子任务'
                        : '${widget.descendants} 个子任务',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      child: LinearProgressIndicator(
                        value: widget.descendants == 0
                            ? 0
                            : widget.completed / widget.descendants,
                        minHeight: 4,
                        backgroundColor: scheme.onSurface.withValues(
                          alpha: 0.08,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  TextButton.icon(
                    onPressed: widget.onAdd,
                    icon: const LucideIcon('plus', size: 15),
                    label: const Text('添加子任务'),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 25, bottom: AppSpacing.sm),
            child: Text(
              '在这里拆分任务步骤，子任务不会出现在主列表中。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (collapsible)
            NotemarkAnimatedExpand(expanded: _expanded, child: widget.subtree!),
        ],
      ),
    );
  }
}

/// 详情表单字段：上方标签，下方控件。
class _DetailField extends StatelessWidget {
  const _DetailField({required this.label, required this.child, this.hint});

  final String label;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (hint != null) ...<Widget>[
              const Spacer(),
              Text(
                hint!,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.8,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.xs + 1),
        child,
      ],
    );
  }
}

/// 双列表单：宽窗口并排两列，窄窗口退为单列。
class _DetailFieldGrid extends StatelessWidget {
  const _DetailFieldGrid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns = constraints.maxWidth >= 520 ? 2 : 1;
        const double gap = AppSpacing.lg;
        final double width =
            (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: AppSpacing.lg,
          children: <Widget>[
            for (final Widget child in children)
              SizedBox(width: width, child: child),
          ],
        );
      },
    );
  }
}
