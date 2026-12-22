import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/sidebar_chrome.dart';
import '../../shared/tag_selector_dialog.dart';
import '../knowledge/knowledge_providers.dart';
import '../workbench/workbench_controller.dart';

/// 新建待办的二级页面：独立表单页，不再在待办列表里就地输入。
///
/// 表单包含标题、所属项目、父任务与标签；创建成功后直接进入新待办的详情页。
/// 标题为空时禁用创建按钮并就地提示，不弹错误框。
class TodoNewPage extends ConsumerStatefulWidget {
  const TodoNewPage({super.key, this.initialProjectId});

  /// 预选的所属项目；为空表示未关联项目。
  final String? initialProjectId;

  @override
  ConsumerState<TodoNewPage> createState() => _TodoNewPageState();
}

class _TodoNewPageState extends ConsumerState<TodoNewPage> {
  final TextEditingController _title = TextEditingController();
  final FocusNode _titleFocus = FocusNode();
  String _projectId = 'default';
  String? _parentId;
  final Set<String> _tagIds = <String>{};
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final String? initial = widget.initialProjectId?.trim();
    if (initial != null && initial.isNotEmpty) {
      _projectId = initial;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_submitting) return;
    final String title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '待办标题不能为空。');
      _titleFocus.requestFocus();
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final TodoItem created = await ref
          .read(todosProvider.notifier)
          .add(title: title, projectId: _projectId, parentId: _parentId);
      if (_tagIds.isNotEmpty) {
        await ref.read(todosProvider.notifier).setTags(created.id, _tagIds);
      }
      ref.invalidate(knowledgeSnapshotProvider);
      if (!mounted) return;
      // 新建页与详情页共用一个标签位置：原地换成真实待办路径。
      ref
          .read(workbenchTabsProvider.notifier)
          .replaceTodoNewTab(created.id, title: created.title);
      NotemarkToast.show(
        context,
        '已添加「${created.title}」',
        tone: NotemarkTone.success,
      );
      context.go(AppRoutes.todo(created.id));
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '创建失败：$error';
          _submitting = false;
        });
      }
    }
  }

  Future<void> _pickTags(List<Tag> tags) async {
    await showTagSelectorDialog(
      context,
      tags: tags,
      selected: <String>{..._tagIds},
      onCreateTag: _createTag,
      onChanged: (Set<String> ids) async {
        if (!mounted) return;
        setState(() {
          _tagIds
            ..clear()
            ..addAll(ids);
        });
      },
    );
  }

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

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final AsyncValue<List<TodoItem>> todosValue = ref.watch(todosProvider);
    final KnowledgeSnapshot? knowledge = ref
        .watch(knowledgeSnapshotProvider)
        .value;
    final List<TodoItem> todos = todosValue.value ?? const <TodoItem>[];
    final List<ContentEntity> projects = <ContentEntity>[
      for (final ContentEntity item
          in knowledge?.contents ?? const <ContentEntity>[])
        if (item.kind == ContentKind.todoProject) item,
    ];
    final bool projectExists =
        _projectId == 'default' ||
        projects.any((ContentEntity project) => project.id == _projectId);
    final String effectiveProject = projectExists ? _projectId : 'default';
    final List<TodoItem> parents = <TodoItem>[
      for (final TodoItem item in todos)
        if (item.parentId == null &&
            item.projectId == effectiveProject &&
            item.id != _parentId)
          item,
    ];
    final String? effectiveParent =
        parents.any((TodoItem item) => item.id == _parentId) ? _parentId : null;
    final List<Tag> selectedTags = <Tag>[
      for (final Tag tag in knowledge?.tags ?? const <Tag>[])
        if (_tagIds.contains(tag.id)) tag,
    ];
    return NotemarkPage(
      maxWidth: AppLayout.compact,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              TextButton.icon(
                key: const ValueKey<String>('todo-new-back'),
                onPressed: _submitting
                    ? null
                    : () => context.go(AppRoutes.todos),
                icon: const LucideIcon('arrow-left', size: 14),
                label: const Text('待办'),
              ),
              const SizedBox(width: AppSpacing.xs),
              Container(width: 6, height: 6, color: colors.primary),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'NEW TASK · 新建待办',
                style: PaneChrome.mono(
                  theme,
                  size: 10,
                  color: colors.primary,
                ).copyWith(letterSpacing: 1.4, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '新建待办',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontFamily: NotemarkTheme.editorialFont,
              fontFamilyFallback: NotemarkTheme.editorialFallback,
              fontSize: 26,
              fontWeight: FontWeight.w600,
              height: 1.2,
              letterSpacing: 0.6,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '写下一件事，再选择所属项目、父任务与标签。创建后进入详情页继续补充。',
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.6,
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: colors.outlineVariant),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(
                top: AppSpacing.lg,
                right: AppScrollbar.gap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '标题',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  TextField(
                    key: const ValueKey<String>('todo-new-title'),
                    controller: _title,
                    focusNode: _titleFocus,
                    autofocus: true,
                    enabled: !_submitting,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.newline,
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                    },
                    style: theme.textTheme.bodyLarge?.copyWith(
                      height: 1.5,
                      color: colors.onSurface,
                    ),
                    decoration: InputDecoration(
                      hintText: '例如：整理本周的会议纪要',
                      errorText: _error,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.md,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: _FieldBlock(
                          label: '所属项目',
                          child: DropdownButtonFormField<String>(
                            key: ValueKey<String>(
                              'todo-new-project-$effectiveProject',
                            ),
                            initialValue: effectiveProject,
                            isExpanded: true,
                            items: <DropdownMenuItem<String>>[
                              const DropdownMenuItem(
                                value: 'default',
                                child: Text('未关联项目'),
                              ),
                              for (final ContentEntity project in projects)
                                DropdownMenuItem(
                                  value: project.id,
                                  child: Text(
                                    project.title,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _submitting
                                ? null
                                : (String? value) => setState(() {
                                    _projectId = value ?? 'default';
                                    _parentId = null;
                                  }),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: _FieldBlock(
                          label: '父任务',
                          hint: '可选',
                          child: DropdownButtonFormField<String>(
                            key: ValueKey<String>(
                              'todo-new-parent-$effectiveProject-${effectiveParent ?? ''}',
                            ),
                            initialValue: effectiveParent ?? '',
                            isExpanded: true,
                            items: <DropdownMenuItem<String>>[
                              const DropdownMenuItem(
                                value: '',
                                child: Text('顶层待办'),
                              ),
                              for (final TodoItem parent in parents)
                                DropdownMenuItem(
                                  value: parent.id,
                                  child: Text(
                                    parent.title,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _submitting
                                ? null
                                : (String? value) => setState(
                                    () => _parentId =
                                        (value == null || value.isEmpty)
                                        ? null
                                        : value,
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  _FieldBlock(
                    label: '标签',
                    hint: '可选',
                    child: Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        for (final Tag tag in selectedTags)
                          Chip(
                            label: Text(tag.name),
                            visualDensity: VisualDensity.compact,
                          ),
                        if (selectedTags.isEmpty)
                          Text(
                            '未添加标签',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ActionChip(
                          key: const ValueKey<String>('todo-new-tags'),
                          avatar: const LucideIcon('tag', size: 14),
                          label: const Text('选择标签'),
                          onPressed: _submitting
                              ? null
                              : () => unawaited(
                                  _pickTags(knowledge?.tags ?? const <Tag>[]),
                                ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: colors.outlineVariant),
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                Text(
                  '创建后进入详情页',
                  style: PaneChrome.mono(
                    theme,
                    size: 10.5,
                    color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _submitting
                      ? null
                      : () => context.go(AppRoutes.todos),
                  child: const Text('取消'),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton.icon(
                  key: const ValueKey<String>('todo-new-submit'),
                  onPressed: _submitting ? null : () => unawaited(_create()),
                  icon: _submitting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const LucideIcon('plus', size: 15),
                  label: const Text('创建待办'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 表单字段：等宽小标签 + 控件，可选字段带「可选」角标。
class _FieldBlock extends StatelessWidget {
  const _FieldBlock({required this.label, required this.child, this.hint});

  final String label;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: colors.onSurface,
              ),
            ),
            if (hint != null) ...<Widget>[
              const SizedBox(width: AppSpacing.xs),
              Text(
                hint!,
                style: PaneChrome.mono(
                  theme,
                  size: 10,
                  color: colors.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        child,
      ],
    );
  }
}
