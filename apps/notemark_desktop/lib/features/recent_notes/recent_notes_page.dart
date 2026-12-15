import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import '../knowledge/knowledge_providers.dart';

/// 最近打开：按最近打开时间排序列出当前空间的内容。
///
/// 排序以「最近打开」为主，未打开过的内容按更新时间由近到远补齐。
class RecentNotesPage extends ConsumerStatefulWidget {
  const RecentNotesPage({super.key, this.limit = 60});

  /// 最多展示的条数。
  final int limit;

  @override
  ConsumerState<RecentNotesPage> createState() => _RecentNotesPageState();
}

class _RecentNotesPageState extends ConsumerState<RecentNotesPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final AsyncValue<KnowledgeSnapshot?> value = ref.watch(
      knowledgeSnapshotProvider,
    );
    final KnowledgeSnapshot? snapshot = value.value;
    final List<String> recent = snapshot?.recentIds ?? <String>[];

    final List<ContentEntity> contents = <ContentEntity>[
      for (final ContentEntity item in snapshot?.contents ?? <ContentEntity>[])
        if (<ContentKind>{
          ContentKind.document,
          ContentKind.note,
        }.contains(item.kind))
          item,
    ];
    contents.sort((ContentEntity a, ContentEntity b) {
      final int ai = recent.indexOf(a.id);
      final int bi = recent.indexOf(b.id);
      if (ai >= 0 || bi >= 0) {
        return (ai < 0 ? recent.length : ai).compareTo(
          bi < 0 ? recent.length : bi,
        );
      }
      return b.updatedMs.compareTo(a.updatedMs);
    });

    final List<ContentEntity> visible = contents
        .where(
          (ContentEntity item) =>
              item.title.toLowerCase().contains(_query.toLowerCase()),
        )
        .take(widget.limit)
        .toList();

    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          NotemarkPageHeader(
            title: '最近打开',
            eyebrow: '当前数据空间',
            description: '按最近打开时间排序，最近浏览过的笔记与文档排在最前。',
            actions: <Widget>[
              IconButton(
                tooltip: '刷新',
                onPressed: () => ref.invalidate(knowledgeSnapshotProvider),
                icon: const LucideIcon('refresh-cw'),
              ),
            ],
          ),
          if (value.isLoading)
            const NotemarkCard(
              padding: EdgeInsets.symmetric(
                vertical: AppSpacing.sm,
                horizontal: AppSpacing.sm,
              ),
              child: NotemarkSkeletonList(rows: 5),
            ),
          if (value.hasError)
            NotemarkEmptyState(
              icon: const LucideIcon('circle-alert'),
              title: '最近打开加载失败',
              message: '${value.error}',
              tone: AppTone.red,
              action: FilledButton.tonalIcon(
                onPressed: () => ref.invalidate(knowledgeSnapshotProvider),
                icon: const LucideIcon('refresh-cw', size: 15),
                label: const Text('重试'),
              ),
            ),
          if (snapshot != null &&
              !value.isLoading &&
              !value.hasError) ...<Widget>[
            NotemarkCard(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      decoration: const InputDecoration(
                        prefixIcon: LucideIcon('search', size: 17),
                        hintText: '按标题筛选',
                        isDense: true,
                      ),
                      onChanged: (String text) => setState(() => _query = text),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  NotemarkPill(
                    label: '${contents.length} 个内容',
                    icon: const LucideIcon('file-text', size: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            // 搜索命中、无匹配与列表之间整体交叉淡入，输入框本身不参与切换。
            NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              alignment: Alignment.topCenter,
              child: KeyedSubtree(
                key: ValueKey<String>(
                  'recent-results-${visible.isEmpty ? 'empty' : 'list'}-$_query-${visible.length}',
                ),
                child: visible.isEmpty
                    ? NotemarkEmptyState(
                        icon: const LucideIcon('history'),
                        title: '还没有最近打开',
                        message: _query.isEmpty
                            ? '打开过的笔记和文档会出现在这里。'
                            : '没有匹配的内容。',
                        tone: AppTone.blue,
                        action: _query.isEmpty
                            ? FilledButton.tonalIcon(
                                onPressed: () =>
                                    context.go(AppRoutes.documents),
                                icon: const LucideIcon('file-text', size: 15),
                                label: const Text('打开文档'),
                              )
                            : null,
                      )
                    : NotemarkPanel(
                        children: <Widget>[
                          for (final ContentEntity item in visible)
                            NotemarkListRow(
                              title: item.title.isEmpty ? '未命名笔记' : item.title,
                              subtitle: _subtitle(item, snapshot),
                              meta: formatTimestamp(item.updatedMs),
                              icon: _iconFor(item.kind),
                              showChevron: true,
                              onTap: () => _open(item),
                            ),
                        ],
                      ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _subtitle(ContentEntity item, KnowledgeSnapshot? snapshot) {
    final List<String> tags = <String>[
      for (final Tag tag in snapshot?.tags ?? <Tag>[])
        if ((snapshot?.entityTags[item.id] ?? <String>{}).contains(tag.id))
          tag.name,
    ];
    final String kind = switch (item.kind) {
      ContentKind.document => '知识库',
      ContentKind.note => '笔记',
      _ => '内容',
    };
    if (tags.isEmpty) return kind;
    return '$kind · ${tags.join('、')}';
  }

  Widget _iconFor(ContentKind kind) => switch (kind) {
    ContentKind.document => const LucideIcon('file-text'),
    ContentKind.note => const LucideIcon('square-pen'),
    _ => const LucideIcon('file-text'),
  };

  Future<void> _open(ContentEntity item) async {
    final KnowledgeStore? store = await ref.read(knowledgeStoreProvider.future);
    store?.recordOpened(
      item.id,
      ref.read(appDependenciesProvider).clock.nowMs(),
    );
    ref.invalidate(knowledgeSnapshotProvider);
    if (mounted) {
      context.go(AppRoutes.document(item.id));
    }
  }
}
