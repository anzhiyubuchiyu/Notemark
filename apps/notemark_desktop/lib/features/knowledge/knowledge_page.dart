import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import '../../shared/tag_selector_dialog.dart';
import '../recent_notes/recent_notes_page.dart';
import 'knowledge_providers.dart';

/// 知识组织视图：链接集、标签与最近打开。
enum KnowledgeMode { links, tags, recent }

/// 内容工作区中的知识组织工具。
class KnowledgePage extends ConsumerStatefulWidget {
  const KnowledgePage({super.key, this.mode = KnowledgeMode.links});

  final KnowledgeMode mode;

  @override
  ConsumerState<KnowledgePage> createState() => _KnowledgePageState();
}

class _KnowledgePageState extends ConsumerState<KnowledgePage> {
  String _query = '';
  String? _selected;
  String? _setId;
  String? _tagId;
  String? _error;
  bool _working = false;

  String get _title => switch (widget.mode) {
    KnowledgeMode.links => '链接集',
    KnowledgeMode.tags => '全部标签',
    KnowledgeMode.recent => '最近打开',
  };

  String get _description => switch (widget.mode) {
    KnowledgeMode.links => '链接集把相关笔记组织在一起，关系图谱 / 反向链接展示出入链。',
    KnowledgeMode.tags => '标签可用于笔记、文档与待办；此处尚未关联内容的标签不会显示。',
    KnowledgeMode.recent => '按最近打开时间排序，最近浏览过的笔记与文档排在最前。',
  };

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await action();
      ref.invalidate(knowledgeSnapshotProvider);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.mode == KnowledgeMode.recent) {
      return const RecentNotesPage();
    }
    final AsyncValue<KnowledgeSnapshot?> value = ref.watch(
      knowledgeSnapshotProvider,
    );
    final KnowledgeSnapshot? snapshot = value.value;

    final List<ContentEntity> contents =
        (snapshot?.contents ?? <ContentEntity>[])
            .where(
              (ContentEntity item) => <ContentKind>{
                ContentKind.document,
                ContentKind.note,
              }.contains(item.kind),
            )
            .toList();

    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          NotemarkPageHeader(
            title: _title,
            eyebrow: '当前数据空间',
            description: _description,
            actions: <Widget>[
              if (widget.mode == KnowledgeMode.tags)
                FilledButton.icon(
                  onPressed: _working ? null : () => _editTag(),
                  icon: const LucideIcon('plus', size: 16),
                  label: const Text('新建标签'),
                ),
              if (widget.mode == KnowledgeMode.links) ...<Widget>[
                OutlinedButton.icon(
                  onPressed: _working
                      ? null
                      : () => _run(() async {
                          final KnowledgeStore? store = await ref.read(
                            knowledgeStoreProvider.future,
                          );
                          await store?.rebuildLinks();
                        }),
                  icon: const LucideIcon('scan', size: 15),
                  label: const Text('扫描正文双链'),
                ),
                FilledButton.icon(
                  onPressed: _working ? null : () => _editSet(),
                  icon: const LucideIcon('plus', size: 16),
                  label: const Text('新建链接集'),
                ),
              ],
              IconButton(
                tooltip: '刷新',
                onPressed: _working
                    ? null
                    : () => ref.invalidate(knowledgeSnapshotProvider),
                icon: const LucideIcon('refresh-cw'),
              ),
            ],
          ),
          // 进度与错误提示按状态纵向展开，出现与消失都不跳行。
          NotemarkAnimatedExpand(
            expanded: _working || value.isLoading,
            duration: AppDuration.fast,
            fade: false,
            child: const LinearProgressIndicator(minHeight: 2),
          ),
          NotemarkAnimatedExpand(
            expanded: _error != null || value.hasError,
            child: NotemarkBanner(
              tone: NotemarkTone.danger,
              message: _error ?? '${value.error}',
            ),
          ),
          if (widget.mode == KnowledgeMode.tags)
            NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              child: KeyedSubtree(
                key: ValueKey<String>(
                  'knowledge-tags-${snapshot == null ? 'loading' : '${snapshot.tags.length}'}',
                ),
                child: _tagsSection(snapshot),
              ),
            ),
          if (widget.mode == KnowledgeMode.links) ...<Widget>[
            _setsSection(snapshot),
            const SizedBox(height: AppSpacing.md),
            _linksSection(snapshot, contents),
          ],
          if (widget.mode == KnowledgeMode.links) _linkPanel(snapshot),
        ],
      ),
    );
  }

  // ── 全部标签 ──────────────────────────────────────────────────────────

  Widget _tagsSection(KnowledgeSnapshot? snapshot) {
    if (snapshot == null) return const SizedBox.shrink();
    final List<Tag> tags = snapshot.tags;
    if (tags.isEmpty) {
      return NotemarkEmptyState(
        icon: const LucideIcon('tag'),
        title: '还没有标签',
        message: '新建标签后，可关联笔记、文档和待办。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '全部标签',
          subtitle: '共 ${tags.length} 个标签',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (_tagId != null)
                TextButton(
                  onPressed: () => setState(() => _tagId = null),
                  child: const Text('显示全部'),
                ),
            ],
          ),
        ),
        NotemarkPanel(
          children: <Widget>[
            for (final Tag tag in tags)
              NotemarkListRow(
                title: tag.name,
                subtitle: '${_tagUsage(snapshot, tag.id)} 个关联项目',
                icon: const LucideIcon('tag'),
                selected: _tagId == tag.id,
                trailing: NotemarkChevron(
                  expanded: _tagId == tag.id,
                  size: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                onTap: () =>
                    setState(() => _tagId = _tagId == tag.id ? null : tag.id),
                actions: <Widget>[
                  IconButton(
                    tooltip: '编辑标签',
                    onPressed: _working ? null : () => _editTag(tag),
                    icon: const LucideIcon('pencil', size: 15),
                  ),
                  IconButton(
                    tooltip: '删除标签',
                    onPressed: _working ? null : () => _deleteTag(tag),
                    icon: const LucideIcon('trash-2', size: 15),
                  ),
                ],
              ),
          ],
        ),
        if (_tagId != null) ...<Widget>[
          // 选中标签的关联内容按高度展开，收起时整体收缩。
          _TagContentTransition(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.md),
              child: _tagContentSection(snapshot, _tagId!),
            ),
          ),
        ],
      ],
    );
  }

  int _tagUsage(KnowledgeSnapshot snapshot, String tagId) => snapshot
      .entityTags
      .values
      .where((Set<String> ids) => ids.contains(tagId))
      .length;

  /// 选中标签后展示其关联的内容（含待办）。
  Widget _tagContentSection(KnowledgeSnapshot snapshot, String tagId) {
    final List<ContentEntity> tagged = <ContentEntity>[
      for (final ContentEntity item in snapshot.contents)
        if ((snapshot.entityTags[item.id] ?? <String>{}).contains(tagId)) item,
    ];
    final List<MapEntry<String, String>> taggedTodos = <MapEntry<String, String>>[
      for (final MapEntry<String, String> entry in snapshot.todoTitles.entries)
        if ((snapshot.entityTags[entry.key] ?? <String>{}).contains(tagId))
          entry,
    ];
    final int total = tagged.length + taggedTodos.length;
    final Tag? tag = snapshot.tags
        .where((Tag item) => item.id == tagId)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: tag?.name ?? '标签',
          subtitle: '共 $total 个关联内容',
          compact: true,
          trailing: TextButton(
            onPressed: () => setState(() => _tagId = null),
            child: const Text('显示全部'),
          ),
        ),
        if (total == 0)
          const NotemarkEmptyState(
            icon: LucideIcon('tag'),
            title: '此标签尚未关联内容。',
            compact: true,
            tone: AppTone.blue,
          )
        else
          NotemarkPanel(
            children: <Widget>[
              for (final ContentEntity item in tagged)
                NotemarkListRow(
                  title: item.title.isEmpty ? '未命名笔记' : item.title,
                  subtitle: formatTimestamp(item.updatedMs),
                  icon: _iconFor(item.kind),
                  showChevron: true,
                  onTap: () => _open(item),
                ),
              for (final MapEntry<String, String> entry in taggedTodos)
                NotemarkListRow(
                  title: entry.value.isEmpty ? '未命名待办' : entry.value,
                  subtitle: '待办',
                  icon: const LucideIcon('list-checks'),
                  showChevron: true,
                  onTap: () => context.go(AppRoutes.todo(entry.key)),
                ),
            ],
          ),
      ],
    );
  }

  // ── 链接集 ────────────────────────────────────────────────────────────

  Widget _setsSection(KnowledgeSnapshot? snapshot) {
    if (snapshot == null) return const SizedBox.shrink();
    final List<LinkSet> sets = snapshot.sets;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '链接集',
          subtitle: sets.isEmpty ? '还没有链接集' : '共 ${sets.length} 个链接集',
        ),
        if (sets.isEmpty)
          NotemarkEmptyState(
            icon: const LucideIcon('link'),
            title: '这个链接集还是空的',
            message: '新建链接集，把相关笔记组织在一起。',
            compact: true,
          )
        else
          NotemarkPanel(
            children: <Widget>[
              NotemarkListRow(
                title: '全部内容',
                subtitle: '${snapshot.contents.length} 个内容',
                icon: const LucideIcon('layout-grid'),
                selected: _setId == null,
                onTap: () => setState(() => _setId = null),
              ),
              for (final LinkSet set in sets)
                NotemarkListRow(
                  title: set.name,
                  subtitle: '${snapshot.members[set.id]?.length ?? 0} 个成员',
                  icon: const LucideIcon('link'),
                  selected: _setId == set.id,
                  onTap: () => setState(() => _setId = set.id),
                  actions: <Widget>[
                    IconButton(
                      tooltip: '重命名链接集',
                      onPressed: _working ? null : () => _editSet(set),
                      icon: const LucideIcon('pencil', size: 15),
                    ),
                    IconButton(
                      tooltip: '删除链接集',
                      onPressed: _working ? null : () => _deleteSet(set),
                      icon: const LucideIcon('trash-2', size: 15),
                    ),
                  ],
                ),
            ],
          ),
      ],
    );
  }

  // ── 链接集内容 ────────────────────────────────────────────────────────

  Widget _linksSection(
    KnowledgeSnapshot? snapshot,
    List<ContentEntity> contents,
  ) {
    if (snapshot == null) return const SizedBox.shrink();
    final List<ContentEntity> members = <ContentEntity>[
      for (final ContentEntity item in contents)
        if ((_setId == null ||
                (snapshot.members[_setId]?.contains(item.id) ?? false)) &&
            item.title.toLowerCase().contains(_query.trim().toLowerCase()))
          item,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '链接集内容',
          subtitle: '共 ${members.length} 个内容',
          trailing: Wrap(
            spacing: AppSpacing.sm,
            children: <Widget>[
              if (_setId != null)
                TextButton.icon(
                  onPressed: _working ? null : () => _editMembers(snapshot),
                  icon: const LucideIcon('sliders-horizontal', size: 15),
                  label: const Text('管理链接集成员'),
                ),
              OutlinedButton.icon(
                onPressed: _working || contents.length < 2
                    ? null
                    : () => _addLink(contents),
                icon: const LucideIcon('link', size: 15),
                label: const Text('添加内容链接'),
              ),
            ],
          ),
        ),
        NotemarkCard(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: LucideIcon('search', size: 17),
              hintText: '按标题筛选',
              isDense: true,
            ),
            onChanged: (String text) => setState(() => _query = text),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        // 筛选命中、空态与内容列表之间整体交叉淡入；输入框在切换区之外。
        NotemarkFadeSwitcher(
          duration: AppDuration.fast,
          alignment: Alignment.topCenter,
          child: KeyedSubtree(
            key: ValueKey<String>(
              'knowledge-links-${_setId ?? 'all'}-$_query-${members.length}',
            ),
            child: members.isEmpty
                ? NotemarkEmptyState(
                    icon: const LucideIcon('link'),
                    title: '这个链接集还是空的',
                    message: '添加内容链接，或在「管理链接集成员」中批量选择。',
                    compact: true,
                  )
                : NotemarkPanel(
                    children: <Widget>[
                      for (final ContentEntity item in members)
                        NotemarkListRow(
                          title: item.title.isEmpty ? '未命名笔记' : item.title,
                          subtitle:
                              '${formatTimestamp(item.updatedMs)} · ${_tagNames(snapshot, item.id)}',
                          icon: _iconFor(item.kind),
                          selected: _selected == item.id,
                          onTap: () => setState(() => _selected = item.id),
                          actions: <Widget>[
                            IconButton(
                              tooltip: '管理内容标签',
                              onPressed: _working
                                  ? null
                                  : () => _editEntityTags(snapshot, item),
                              icon: const LucideIcon('tag', size: 15),
                            ),
                            IconButton(
                              tooltip: '打开内容',
                              onPressed: () => _open(item),
                              icon: const LucideIcon('external-link', size: 15),
                            ),
                          ],
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  // ── 反向链接面板 ──────────────────────────────────────────────────────

  Widget _linkPanel(KnowledgeSnapshot? snapshot) {
    if (snapshot == null) return const SizedBox.shrink();
    final ContentEntity? selected = snapshot.contents
        .where((ContentEntity item) => item.id == _selected)
        .firstOrNull;
    if (selected == null) return const SizedBox.shrink();
    final List<ContentLink> outgoing = snapshot.links
        .where((ContentLink link) => link.sourceId == selected.id)
        .toList();
    final List<ContentLink> incoming = snapshot.links
        .where((ContentLink link) => link.targetId == selected.id)
        .toList();

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.lg),
      child: NotemarkSectionCard(
        title: '关系图谱 / 反向链接',
        subtitle: selected.title.isEmpty ? '未命名笔记' : selected.title,
        trailing: IconButton(
          tooltip: '关闭',
          onPressed: () => setState(() => _selected = null),
          icon: const LucideIcon('x', size: 15),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            NotemarkSectionHeader(
              title: '出链',
              subtitle: '共 ${outgoing.length} 条',
              compact: true,
            ),
            if (outgoing.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: Text('还没有指向其他内容。'),
              )
            else
              NotemarkPanel(
                children: <Widget>[
                  for (final ContentLink link in outgoing)
                    _linkRow(snapshot, link, false),
                ],
              ),
            const SizedBox(height: AppSpacing.md),
            NotemarkSectionHeader(
              title: '反向链接',
              subtitle: '共 ${incoming.length} 条',
              compact: true,
            ),
            if (incoming.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: Text('暂无其他内容指向它。'),
              )
            else
              NotemarkPanel(
                children: <Widget>[
                  for (final ContentLink link in incoming)
                    _linkRow(snapshot, link, true),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _linkRow(KnowledgeSnapshot snapshot, ContentLink link, bool back) {
    final ContentEntity? target = snapshot.contents
        .where(
          (ContentEntity item) =>
              item.id == (back ? link.sourceId : link.targetId),
        )
        .firstOrNull;
    return NotemarkListRow(
      title: target?.title ?? '已删除内容',
      subtitle: link.kind == 'body' ? '正文双链' : (link.label ?? '手工链接'),
      icon: const LucideIcon('link'),
      dense: true,
      showChevron: target != null,
      onTap: target == null ? null : () => _open(target),
      actions: <Widget>[
        if (link.kind != 'body')
          IconButton(
            tooltip: '删除链接',
            onPressed: _working
                ? null
                : () => _run(() async {
                    final SpaceSessionHandle? session = await ref.read(
                      activeSpaceSessionProvider.future,
                    );
                    await session?.links.removeLink(
                      link.sourceId,
                      link.targetId,
                    );
                  }),
            icon: const LucideIcon('unlink', size: 15),
          ),
      ],
    );
  }

  String _tagNames(KnowledgeSnapshot? snapshot, String entityId) {
    final List<String> names = <String>[
      for (final Tag tag in snapshot?.tags ?? <Tag>[])
        if ((snapshot?.entityTags[entityId] ?? <String>{}).contains(tag.id))
          tag.name,
    ];
    if (names.isEmpty) return '无标签';
    return names.join('、');
  }

  Widget _iconFor(ContentKind kind) => switch (kind) {
    ContentKind.note => const LucideIcon('square-pen'),
    ContentKind.document => const LucideIcon('file-text'),
    _ => const LucideIcon('file-text'),
  };

  Future<void> _open(ContentEntity item) async {
    final KnowledgeStore? store = await ref.read(knowledgeStoreProvider.future);
    store?.recordOpened(
      item.id,
      ref.read(appDependenciesProvider).clock.nowMs(),
    );
    ref.invalidate(knowledgeSnapshotProvider);
    if (mounted) context.go(AppRoutes.document(item.id));
  }

  Future<String?> _text(String title, {String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final result = await showNotemarkDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          autofocus: true,
          controller: controller,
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
            child: const Text('确定'),
          ),
        ],
      ),
    );
    // 对话框退出动画期间 TextField 仍使用控制器。
    await Future<void>.delayed(const Duration(milliseconds: 250));
    controller.dispose();
    return result;
  }

  Future<void> _editTag([Tag? tag]) async {
    final String? name = await _text(
      tag == null ? '新建标签' : '编辑标签',
      initial: tag?.name ?? '',
    );
    if (name == null) return;
    await _run(() async {
      final KnowledgeStore? store = await ref.read(
        knowledgeStoreProvider.future,
      );
      final AppDependencies dependencies = ref.read(appDependenciesProvider);
      store?.saveTag(
        Tag(
          id: tag?.id ?? dependencies.ids.newId(),
          name: name,
          createdMs: tag?.createdMs ?? dependencies.clock.nowMs(),
          color: tag?.color,
        ),
      );
    });
  }

  Future<void> _deleteTag(Tag tag) async {
    if (!await _confirm('删除标签「${tag.name}」及其关联？内容本身会保留。')) {
      return;
    }
    await _run(() async {
      (await ref.read(knowledgeStoreProvider.future))?.deleteTag(tag.id);
      if (_tagId == tag.id) _tagId = null;
    });
  }

  Future<void> _editSet([LinkSet? set]) async {
    final String? name = await _text(
      set == null ? '新建链接集' : '重命名链接集',
      initial: set?.name ?? '',
    );
    if (name == null) return;
    await _run(() async {
      final KnowledgeStore? store = await ref.read(
        knowledgeStoreProvider.future,
      );
      final AppDependencies dependencies = ref.read(appDependenciesProvider);
      store?.saveSet(
        LinkSet(
          id: set?.id ?? dependencies.ids.newId(),
          name: name,
          createdMs: set?.createdMs ?? dependencies.clock.nowMs(),
          description: set?.description,
        ),
      );
    });
  }

  Future<void> _deleteSet(LinkSet set) async {
    if (!await _confirm('删除链接集「${set.name}」？内容本身会保留。')) return;
    await _run(() async {
      (await ref.read(knowledgeStoreProvider.future))?.deleteSet(set.id);
      if (_setId == set.id) _setId = null;
    });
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

  Future<Set<String>?> _select(
    String title,
    Map<String, String> choices,
    Set<String> initial,
  ) async {
    final selected = <String>{...initial};
    return showNotemarkDialog<Set<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            height: 320,
            child: NotemarkScrollbar(
              child: ListView(
                // 内容右侧留出滚动条间距，拇指不压住勾选框与文字。
                padding: const EdgeInsets.only(right: AppScrollbar.gap),
                children: <Widget>[
                  for (final MapEntry<String, String> entry in choices.entries)
                    CheckboxListTile(
                      title: Text(entry.value),
                      value: selected.contains(entry.key),
                      onChanged: (bool? value) => setDialogState(() {
                        if (value == true) {
                          selected.add(entry.key);
                        } else {
                          selected.remove(entry.key);
                        }
                      }),
                    ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, selected),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editMembers(KnowledgeSnapshot snapshot) async {
    final String id = _setId!;
    final selected = await _select('链接集成员', <String, String>{
      for (final ContentEntity item in snapshot.contents)
        item.id: item.title.isEmpty ? '未命名笔记' : item.title,
    }, snapshot.members[id] ?? <String>{});
    if (selected == null) return;
    await _run(() async {
      (await ref.read(knowledgeStoreProvider.future))?.setMembers(
        id,
        selected,
        ref.read(appDependenciesProvider).clock.nowMs(),
      );
    });
  }

  Future<void> _editEntityTags(
    KnowledgeSnapshot snapshot,
    ContentEntity item,
  ) async {
    await showTagSelectorDialog(
      context,
      tags: snapshot.tags,
      selected: <String>{...?snapshot.entityTags[item.id]},
      onCreateTag: _createTag,
      onChanged: (Set<String> ids) async {
        final KnowledgeStore? store = await ref.read(
          knowledgeStoreProvider.future,
        );
        if (!mounted || store == null) return;
        store.setTags(
          item.id,
          ids,
          ref.read(appDependenciesProvider).clock.nowMs(),
        );
        ref.invalidate(knowledgeSnapshotProvider);
      },
    );
  }

  /// 标签选择器里输入新名称时落成真实标签；同名标签直接复用。
  Future<Tag> _createTag(String name) async {
    final KnowledgeStore? store = await ref.read(knowledgeStoreProvider.future);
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

  Future<void> _addLink(List<ContentEntity> contents) async {
    String source = _selected ?? contents.first.id;
    String target = contents
        .firstWhere((ContentEntity item) => item.id != source)
        .id;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('添加内容链接'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              DropdownButtonFormField<String>(
                initialValue: source,
                decoration: const InputDecoration(labelText: '来源'),
                items: <DropdownMenuItem<String>>[
                  for (final ContentEntity item in contents)
                    DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        item.title.isEmpty ? '未命名笔记' : item.title,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (String? id) => setDialogState(() => source = id!),
              ),
              DropdownButtonFormField<String>(
                initialValue: target,
                decoration: const InputDecoration(labelText: '目标'),
                items: <DropdownMenuItem<String>>[
                  for (final ContentEntity item in contents)
                    DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        item.title.isEmpty ? '未命名笔记' : item.title,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (String? id) => setDialogState(() => target = id!),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: source == target
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      final SpaceSessionHandle? session = await ref.read(
        activeSpaceSessionProvider.future,
      );
      await session?.links.addLink(
        ContentLink(
          sourceId: source,
          targetId: target,
          createdMs: ref.read(appDependenciesProvider).clock.nowMs(),
        ),
      );
      _selected = source;
    });
  }
}

/// 标签关联内容的高度过渡：减少动态效果时直接摆放子件。
///
/// 零时长下 [AnimatedSize] 会在自身布局里重新标脏，因此该模式下不用它。
class _TagContentTransition extends StatelessWidget {
  const _TagContentTransition({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return child;
    }
    return AnimatedSize(
      duration: AppMotion.of(context, AppDuration.normal),
      curve: AppDuration.easeStandard,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}
