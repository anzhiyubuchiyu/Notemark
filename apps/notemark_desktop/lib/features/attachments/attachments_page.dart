import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/external_link_launcher.dart';
import '../knowledge/knowledge_providers.dart';
import '../assistant/active_editor_bridge.dart';

Future<Map<String, List<String>>> _pendingAttachmentBodies(
  KnowledgeStore store,
  SpaceSessionHandle session,
  DocumentDraftStore drafts,
) async {
  final bodies = <String, List<String>>{};
  for (final row in store.database.select(
    'SELECT id FROM content_rows WHERE deleted_at IS NULL',
  )) {
    final id = row['id'] as String;
    final draft = await drafts.read(session.space.id, id);
    final active = activeEditorBridge.read(session.space.id, id);
    if (draft != null || active != null) {
      bodies[id] = [
        if (draft != null) draft.text,
        if (active != null) active.body,
      ];
    }
  }
  return bodies;
}

final attachmentInventoryProvider =
    FutureProvider<List<AttachmentInventoryItem>>((Ref ref) async {
      final store = await ref.watch(knowledgeStoreProvider.future);
      final session = await ref.watch(activeSpaceSessionProvider.future);
      if (store == null || session == null || !ref.mounted) return [];
      final pending = await _pendingAttachmentBodies(
        store,
        session,
        ref.watch(documentDraftStoreProvider),
      );
      if (!ref.mounted) return [];
      return AttachmentInventory(
        store.database,
      ).scan(additionalBodies: pending);
    });

class AttachmentsPage extends ConsumerStatefulWidget {
  const AttachmentsPage({super.key});
  @override
  ConsumerState<AttachmentsPage> createState() => _AttachmentsPageState();
}

class _AttachmentsPageState extends ConsumerState<AttachmentsPage> {
  final _search = TextEditingController();
  final _selected = <String>{};
  String _filter = 'all';
  String _sort = 'recent';
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool refresh = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted && refresh) ref.invalidate(attachmentInventoryProvider);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _name(AttachmentInventoryItem item) {
    final name = p.basename(item.file.localPath ?? item.file.id);
    final prefix = '${item.file.id}-';
    return name.startsWith(prefix) ? name.substring(prefix.length) : name;
  }

  String _size(int? bytes) {
    if (bytes == null) return '大小未知';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  bool _isImage(AttachmentInventoryItem item) =>
      item.file.mimeType?.startsWith('image/') == true ||
      const {
        '.png',
        '.jpg',
        '.jpeg',
        '.gif',
        '.webp',
        '.bmp',
        '.svg',
      }.contains(p.extension(_name(item)).toLowerCase());

  bool _matches(AttachmentInventoryItem item) => switch (_filter) {
    'missing' => item.missing,
    'unused' => item.unreferenced,
    'image' => _isImage(item),
    'file' => !_isImage(item),
    _ => true,
  };

  String _kind(AttachmentInventoryItem item, String id, String type) {
    if (type == 'todo') return '待办引用';
    return '${switch (item.entityKinds[id]) {
      'document' => '知识库',
      'note' => '笔记',
      'todoProject' => '待办',
      _ => '内容',
    }}引用';
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(attachmentInventoryProvider);
    final items = value.value ?? <AttachmentInventoryItem>[];
    final query = _search.text.trim().toLowerCase();
    final visible = items
        .where(
          (item) =>
              _matches(item) &&
              [
                _name(item),
                item.file.localPath ?? '',
                item.file.mimeType ?? '',
                for (final usage in item.references)
                  item.entityTitles[usage.entityId] ?? usage.entityId,
              ].any((text) => text.toLowerCase().contains(query)),
        )
        .toList();
    visible.sort(
      (a, b) => switch (_sort) {
        'name' => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()),
        'size' => (b.file.byteSize ?? -1).compareTo(a.file.byteSize ?? -1),
        _ => b.file.createdMs.compareTo(a.file.createdMs),
      },
    );
    final unused = visible.where((item) => item.unreferenced).toList();
    final selected = items
        .where((item) => item.unreferenced && _selected.contains(item.file.id))
        .toList();
    final disabled = _busy || value.isLoading || value.hasError;
    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NotemarkPageHeader(
            title: '附件管理',
            eyebrow: '当前数据空间',
            description:
                '共 ${items.length} 个 · ${_size(items.fold<int>(0, (sum, item) => sum + (item.file.byteSize ?? 0)))} · 缺失 ${items.where((item) => item.missing).length} 个',
            actions: [
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => ref.invalidate(attachmentInventoryProvider),
                icon: const LucideIcon('refresh-cw', size: 15),
                label: const Text('扫描引用'),
              ),
              FilledButton.icon(
                onPressed: disabled || unused.isEmpty
                    ? null
                    : () => _clean(unused),
                icon: const LucideIcon('eraser', size: 15),
                label: Text('清理当前结果（${unused.length}）'),
              ),
            ],
          ),
          NotemarkAnimatedExpand(
            expanded: value.isLoading || _busy,
            duration: AppDuration.fast,
            fade: false,
            child: const LinearProgressIndicator(minHeight: 2),
          ),
          NotemarkAnimatedExpand(
            expanded: _error != null || value.hasError,
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: NotemarkBanner(
                tone: NotemarkTone.danger,
                message: _error ?? '${value.error}',
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '按引用来源查找附件。清理仅包含当前筛选结果中的未引用文件，删除前会重新核对引用。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final entry in <String, String>{
                'all': '全部 ${items.length}',
                'image': '图片 ${items.where(_isImage).length}',
                'file': '文件 ${items.where((item) => !_isImage(item)).length}',
                'missing': '缺失 ${items.where((item) => item.missing).length}',
                'unused':
                    '未引用 ${items.where((item) => item.unreferenced).length}',
              }.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: _filter == entry.key,
                  onSelected: (_) => setState(() => _filter = entry.key),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 340,
                child: TextField(
                  controller: _search,
                  decoration: InputDecoration(
                    prefixIcon: const LucideIcon('search', size: 17),
                    hintText: '搜索文件名、路径或引用来源',
                    isDense: true,
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜索',
                            icon: const LucideIcon('x', size: 15),
                            onPressed: () => setState(_search.clear),
                          ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              Container(
                height: AppControlHeight.large,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.onSurface.withValues(
                      alpha: Theme.of(context).brightness == Brightness.light
                          ? 0.08
                          : 0.1,
                    ),
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _sort,
                    isDense: true,
                    icon: const Padding(
                      padding: EdgeInsets.only(left: AppSpacing.xs),
                      child: LucideIcon('chevron-down', size: 15),
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                    onChanged: (value) =>
                        setState(() => _sort = value ?? 'recent'),
                    items: const [
                      DropdownMenuItem(value: 'recent', child: Text('最近添加')),
                      DropdownMenuItem(value: 'name', child: Text('按名称')),
                      DropdownMenuItem(value: 'size', child: Text('按大小')),
                    ],
                  ),
                ),
              ),
              if (unused.isNotEmpty)
                TextButton(
                  onPressed: disabled
                      ? null
                      : () => setState(
                          () => _selected.addAll(
                            unused.map((item) => item.file.id),
                          ),
                        ),
                  child: const Text('选择当前未引用附件'),
                ),
              if (selected.isNotEmpty) ...[
                TextButton(
                  onPressed: _busy ? null : () => setState(_selected.clear),
                  child: const Text('取消选择'),
                ),
                OutlinedButton.icon(
                  onPressed: disabled ? null : () => _clean(selected),
                  icon: const LucideIcon('trash-2', size: 15),
                  label: Text('删除已选（${selected.length}）'),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          NotemarkNumeric(
            '显示 ${visible.length} 个附件 · 当前可清理 ${unused.length} 个（${_size(unused.fold<int>(0, (sum, item) => sum + (item.file.byteSize ?? 0)))}）',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          // 筛选、搜索、加载与空态之间交叉淡入，长列表不逐项加常驻动画。
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                'attachments-${value.isLoading
                    ? 'loading'
                    : value.hasError
                    ? 'error'
                    : visible.isEmpty
                    ? 'empty-$_filter-$query'
                    : 'list-$_filter-$query-${visible.length}'}',
              ),
              child: !value.isLoading && !value.hasError && visible.isEmpty
                  ? NotemarkEmptyState(
                      icon: const LucideIcon('paperclip'),
                      title: items.isEmpty ? '还没有附件' : '没有匹配的附件',
                      message: items.isEmpty
                          ? '在文档中插入图片、粘贴截图或拖入文件后，会在这里显示。'
                          : '试试文件名或引用文档的标题。',
                      compact: true,
                    )
                  : NotemarkPanel(
                      children: <Widget>[
                        for (final item in visible) _item(item, disabled),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(AttachmentInventoryItem item, bool disabled) {
    final path = item.file.localPath;
    return _AttachmentItemTile(
      key: ValueKey(item.file.id),
      leading: Checkbox(
        key: ValueKey('select:${item.file.id}'),
        value: _selected.contains(item.file.id),
        onChanged: disabled || !item.unreferenced
            ? null
            : (selected) => setState(() {
                if (selected == true) {
                  _selected.add(item.file.id);
                } else {
                  _selected.remove(item.file.id);
                }
              }),
      ),
      title: Row(
        children: [
          LucideIcon(
            attachmentIconName(_name(item), mimeType: item.file.mimeType),
            size: 18,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              _name(item),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      trailingMeta: NotemarkNumeric(
        _size(item.file.byteSize),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      subtitle: NotemarkNumeric(
        '${item.references.map((usage) => '${usage.entityType}:${usage.entityId}').toSet().length} 个引用${item.missing
            ? ' · 文件缺失'
            : item.unreferenced
            ? ' · 未引用'
            : ''}',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      detail: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xxl + AppSpacing.md,
          0,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                if (_isImage(item))
                  OutlinedButton.icon(
                    onPressed: disabled || item.missing
                        ? null
                        : () => _preview(item),
                    icon: const LucideIcon('image', size: 15),
                    label: const Text('预览图片'),
                  ),
                OutlinedButton.icon(
                  onPressed: disabled || item.missing || path == null
                      ? null
                      : () => _run(
                          () => ExternalLinkLauncher().open(Uri.file(path)),
                        ),
                  icon: const LucideIcon('external-link', size: 15),
                  label: const Text('打开附件'),
                ),
                OutlinedButton.icon(
                  onPressed: disabled || item.missing || path == null
                      ? null
                      : () => _save(item),
                  icon: const LucideIcon('download', size: 15),
                  label: const Text('另存文件'),
                ),
                Tooltip(
                  message: item.unreferenced ? '删除未引用附件' : '附件仍有引用',
                  child: OutlinedButton.icon(
                    onPressed: disabled || !item.unreferenced
                        ? null
                        : () => _clean([item]),
                    icon: const LucideIcon('trash-2', size: 15),
                    label: Text(item.missing ? '移除缺失记录' : '删除附件'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            AppSelectableText(
              path ?? '无本地文件路径',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (item.missing)
              const Padding(
                padding: EdgeInsets.only(top: AppSpacing.sm),
                child: Text('文件已不在原位置。引用信息仍保留，可通过下方来源检查文档。'),
              ),
            if (item.references.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: AppSpacing.md),
                child: Text('未发现引用'),
              ),
            for (final usage in item.references)
              Material(
                color: Colors.transparent,
                child: ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                  ),
                  leading: const LucideIcon('link', size: 15),
                  title: Text(
                    item.entityTitles[usage.entityId] ?? usage.entityId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    _kind(item, usage.entityId, usage.entityType),
                  ),
                  onTap: () => context.go(
                    '/${usage.entityType == 'todo' ? 'todos' : 'documents'}/${Uri.encodeComponent(usage.entityId)}',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _preview(AttachmentInventoryItem item) =>
      showNotemarkDialog<void>(
        context: context,
        builder: (context) => Dialog(
          child: SizedBox(
            width: 960,
            height: 680,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _name(item),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭预览',
                        onPressed: () => Navigator.pop(context),
                        icon: const LucideIcon('x'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: InteractiveViewer(
                    minScale: .1,
                    maxScale: 8,
                    child: Image.file(
                      File(item.file.localPath!),
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Padding(
                        padding: EdgeInsets.all(AppSpacing.xl),
                        child: Text('此图片格式无法预览，请使用“打开附件”。'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Future<void> _save(AttachmentInventoryItem item) async {
    final location = await getSaveLocation(suggestedName: _name(item));
    if (location == null || !mounted) return;
    await _run(() async {
      final source = p.normalize(p.absolute(item.file.localPath!));
      if (p.equals(source, p.normalize(p.absolute(location.path)))) return;
      await File(source).copy(location.path);
    });
  }

  Future<void> _clean(List<AttachmentInventoryItem> items) async {
    final spaceId = ref.read(activeSpaceSessionProvider).value?.space.id;
    final confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除 ${items.length} 个未引用附件？'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '共 ${_size(items.fold<int>(0, (sum, item) => sum + (item.file.byteSize ?? 0)))}。现存文件会从附件目录删除，缺失文件仅移除登记。',
              ),
              const SizedBox(height: AppSpacing.md),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: NotemarkScrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(right: AppScrollbar.gap),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [for (final item in items) Text(_name(item))],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              const Text('执行前会重新扫描引用；仍被引用的附件会保留。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      final store = await ref.read(knowledgeStoreProvider.future);
      final session = await ref.read(activeSpaceSessionProvider.future);
      if (!mounted || session?.space.id != spaceId) {
        throw StateError('空间已切换，请重新选择附件。');
      }
      if (store == null || session == null) throw StateError('当前空间不可用，请重新扫描。');
      final dependencies = ref.read(appDependenciesProvider);
      final inventory = AttachmentInventory(store.database);
      final failures = <String>[];
      var deleted = 0;
      for (final item in items) {
        if (!mounted ||
            ref.read(activeSpaceSessionProvider).value?.space.id != spaceId) {
          failures.add('空间已切换，已停止清理。');
          break;
        }
        try {
          final pending = await _pendingAttachmentBodies(
            store,
            session,
            ref.read(documentDraftStoreProvider),
          );
          if (!mounted ||
              !identical(ref.read(activeSpaceSessionProvider).value, session)) {
            throw StateError('空间已切换，已停止清理。');
          }
          await inventory.deleteUnreferenced(
            item.file.id,
            attachmentsDir: dependencies.paths.attachmentsDir(session.space.id),
            now: dependencies.clock.nowMs(),
            additionalBodies: pending,
          );
          _selected.remove(item.file.id);
          deleted++;
        } catch (error) {
          failures.add('${_name(item)}：$error');
        }
      }
      if (mounted) {
        ref.invalidate(attachmentInventoryProvider);
        NotemarkToast.show(
          context,
          '已清理 $deleted 个附件${failures.isEmpty ? '' : '，保留 ${failures.length} 项'}',
        );
      }
      if (failures.isNotEmpty) throw StateError(failures.join('\n'));
    });
  }
}

/// 附件行：头部悬停底色插值，详情区展开收起时高度与透明度一起过渡。
///
/// 详情内容始终挂载，收起后不重建、不丢选择状态；头部整行可点击切换。
class _AttachmentItemTile extends StatefulWidget {
  const _AttachmentItemTile({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.trailingMeta,
    required this.detail,
  });

  final Widget leading;
  final Widget title;
  final Widget subtitle;
  final Widget trailingMeta;
  final Widget detail;

  @override
  State<_AttachmentItemTile> createState() => _AttachmentItemTileState();
}

class _AttachmentItemTileState extends State<_AttachmentItemTile> {
  bool _hovering = false;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      decoration: BoxDecoration(
        color: _hovering
            ? scheme.onSurface.withValues(alpha: 0.03)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          NotemarkHoverRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovering = true),
            onExit: (_) => setState(() => _hovering = false),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                borderRadius: BorderRadius.circular(AppRadius.md),
                hoverColor: Colors.transparent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                    vertical: AppSpacing.sm,
                  ),
                  child: Row(
                    children: <Widget>[
                      widget.leading,
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[widget.title, widget.subtitle],
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      widget.trailingMeta,
                      const SizedBox(width: AppSpacing.sm),
                      NotemarkChevron(
                        expanded: _expanded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          NotemarkAnimatedExpand(expanded: _expanded, child: widget.detail),
        ],
      ),
    );
  }
}
