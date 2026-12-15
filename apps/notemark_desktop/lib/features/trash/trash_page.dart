import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import 'trash_providers.dart';

/// 回收站：列出软删除的内容与待办，提供恢复与彻底删除。
///
/// 删除只写 `deleted_at`，正文与附件引用都留在库里，所以恢复是原地回滚；
/// 「彻底删除」才真正移除行，之后的磁盘与隐私清理由附件管理另行负责。
class TrashPage extends ConsumerStatefulWidget {
  const TrashPage({super.key});

  @override
  ConsumerState<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends ConsumerState<TrashPage> {
  final TextEditingController _search = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) NotemarkToast.show(context, success);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('trash-2', size: 22),
        title: Text(title),
        content: Text(message),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _restore(TrashEntry entry) => _run(() async {
    await ref.read(trashControllerProvider.notifier).restore(entry);
  }, '已恢复「${_titleOf(entry)}」');

  Future<void> _purge(TrashEntry entry) async {
    final bool confirmed = await _confirm(
      title: '彻底删除「${_titleOf(entry)}」',
      message: entry.count > 1
          ? '这条${entry.label}连同其中的 ${entry.count - 1} 项内容会从数据库永久移除，无法恢复。'
          : '这条${entry.label}会从数据库永久移除，无法恢复。',
      confirmLabel: '彻底删除',
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      await ref.read(trashControllerProvider.notifier).purge(entry);
    }, '已彻底删除「${_titleOf(entry)}」');
  }

  Future<void> _empty(List<TrashEntry> entries) async {
    final bool confirmed = await _confirm(
      title: '清空回收站',
      message: '回收站里的 ${entries.length} 项内容会被永久移除，无法恢复。',
      confirmLabel: '清空回收站',
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      await ref.read(trashControllerProvider.notifier).empty();
    }, '已清空回收站');
  }

  static String _titleOf(TrashEntry entry) =>
      entry.title.trim().isEmpty ? '未命名${entry.label}' : entry.title;

  static String _labelOf(TrashEntry entry) =>
      entry.title.trim().isEmpty ? '未命名${entry.label}' : entry.title;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AsyncValue<List<TrashEntry>> value = ref.watch(trashEntriesProvider);
    final List<TrashEntry> entries = value.value ?? const <TrashEntry>[];
    final String query = _search.text.trim().toLowerCase();
    final List<TrashEntry> visible = <TrashEntry>[
      for (final TrashEntry entry in entries)
        if (query.isEmpty ||
            entry.title.toLowerCase().contains(query) ||
            entry.label.toLowerCase().contains(query))
          entry,
    ];
    final bool disabled = _busy || value.isLoading || value.hasError;

    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          NotemarkPageHeader(
            title: '回收站',
            eyebrow: '当前数据空间',
            description: '删除的笔记、知识库内容与待办都在这里。恢复会放回原位置，彻底删除才真正清除。',
            actions: <Widget>[
              OutlinedButton.icon(
                key: const ValueKey<String>('trash-empty'),
                onPressed: disabled || entries.isEmpty
                    ? null
                    : () => _empty(entries),
                icon: const LucideIcon('trash-2', size: 15),
                label: const Text('清空回收站'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: '按标题或类型筛选',
                    prefixIcon: const LucideIcon('search', size: 18),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              IconButton(
                tooltip: '刷新',
                onPressed: () => ref.invalidate(trashEntriesProvider),
                icon: const LucideIcon('refresh-cw'),
              ),
            ],
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            NotemarkBanner(tone: NotemarkTone.danger, message: _error!),
          ],
          const SizedBox(height: AppSpacing.md),
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                value.isLoading
                    ? 'loading'
                    : value.hasError
                    ? 'error'
                    : visible.isEmpty
                    ? 'empty-$query'
                    : 'list-$query-${visible.length}',
              ),
              child: value.isLoading
                  ? const NotemarkCard(
                      padding: EdgeInsets.symmetric(
                        vertical: AppSpacing.sm,
                        horizontal: AppSpacing.sm,
                      ),
                      child: NotemarkSkeletonList(rows: 4),
                    )
                  : value.hasError
                  ? NotemarkEmptyState(
                      icon: const LucideIcon('circle-alert'),
                      title: '回收站读取失败',
                      message: '${value.error}',
                      tone: AppTone.red,
                    )
                  : visible.isEmpty
                  ? NotemarkEmptyState(
                      icon: const LucideIcon('trash-2'),
                      title: entries.isEmpty ? '回收站是空的' : '没有匹配的内容',
                      message: entries.isEmpty
                          ? '删除的笔记、知识库内容与待办会先放到这里，确认不再需要后再彻底删除。'
                          : '换个关键词，或清空筛选。',
                      action: entries.isEmpty
                          ? null
                          : OutlinedButton(
                              onPressed: () {
                                _search.clear();
                                setState(() {});
                              },
                              child: const Text('清空筛选'),
                            ),
                    )
                  : NotemarkCard(
                      padding: const EdgeInsets.all(AppSpacing.xs),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (int index = 0; index < visible.length; index += 1)
                            NotemarkListRow(
                              key: ValueKey<String>(
                                'trash-${visible[index].id}',
                              ),
                              order: index,
                              icon: _iconFor(visible[index]),
                              tone: _toneFor(visible[index]),
                              title: _labelOf(visible[index]),
                              subtitle:
                                  '${visible[index].label} · 删除于 ${formatTimestamp(visible[index].deletedAtMs)}'
                                  '${visible[index].count > 1 ? ' · 含 ${visible[index].count} 项' : ''}',
                              meta: _countLabel(visible[index]),
                              actions: <Widget>[
                                TextButton.icon(
                                  key: ValueKey<String>(
                                    'trash-restore-${visible[index].id}',
                                  ),
                                  onPressed: disabled
                                      ? null
                                      : () => _restore(visible[index]),
                                  icon: const LucideIcon('undo-2', size: 15),
                                  label: const Text('恢复'),
                                ),
                                IconButton(
                                  key: ValueKey<String>(
                                    'trash-purge-${visible[index].id}',
                                  ),
                                  tooltip: '彻底删除',
                                  onPressed: disabled
                                      ? null
                                      : () => _purge(visible[index]),
                                  icon: const LucideIcon('trash-2', size: 15),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
            ),
          ),
          if (entries.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '共 ${entries.length} 项',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _countLabel(TrashEntry entry) =>
      entry.count > 1 ? '${entry.count} 项' : '';

  static Widget _iconFor(TrashEntry entry) => switch (entry.label) {
    '待办' => const LucideIcon('list-checks'),
    '文件夹' => const LucideIcon('folder'),
    '待办笔记' => const LucideIcon('square-pen'),
    '待办项目' => const LucideIcon('list-tree'),
    _ => const LucideIcon('file-text'),
  };

  static AppTone _toneFor(TrashEntry entry) => switch (entry.label) {
    '待办' => AppTone.orange,
    '文件夹' => AppTone.orange,
    '笔记' => AppTone.green,
    '待办笔记' => AppTone.green,
    _ => AppTone.blue,
  };
}
