import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_data/notemark_data.dart';

import '../knowledge/knowledge_providers.dart';

/// 当前空间回收站里的条目；跟随内容索引与待办列表刷新。
final trashEntriesProvider = FutureProvider<List<TrashEntry>>((Ref ref) async {
  ref.watch(todosProvider);
  ref.watch(documentIndexProvider);
  final KnowledgeStore? store = await ref.watch(
    knowledgeStoreProvider.future,
  );
  if (store == null || !ref.mounted) return const <TrashEntry>[];
  return TrashStore(store.database).scan();
});

/// 回收站操作：恢复、彻底删除、清空。
///
/// 每次操作后让内容索引、文档列表、待办列表与知识快照一起失效，
/// 恢复出来的内容立刻回到各自该在的位置。
class TrashController extends Notifier<void> {
  @override
  void build() {}

  Future<void> _run(Future<void> Function(TrashStore store) action) async {
    final KnowledgeStore? store = await ref.read(
      knowledgeStoreProvider.future,
    );
    if (store == null) throw StateError('当前没有打开数据空间。');
    await action(TrashStore(store.database));
    ref.invalidate(trashEntriesProvider);
    ref.invalidate(knowledgeStoreProvider);
    ref.invalidate(knowledgeSnapshotProvider);
    ref.invalidate(documentIndexProvider);
    ref.invalidate(documentsProvider);
    ref.invalidate(todosProvider);
  }

  /// 按内容 id 恢复，供删除后的「撤销」直接使用。
  Future<void> restoreContent(String id) async {
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await _run((TrashStore store) => store.restoreContent(id, now: now));
  }

  Future<void> restore(TrashEntry entry) async {
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await _run((TrashStore store) async {
      if (entry.isTodo) {
        await store.restoreTodo(entry.id, now: now);
      } else {
        await store.restoreContent(entry.id, now: now);
      }
    });
  }

  Future<void> purge(TrashEntry entry) => _run((TrashStore store) async {
    if (entry.isTodo) {
      await store.purgeTodo(entry.id);
    } else {
      await store.purgeContent(entry.id);
    }
  });

  Future<void> empty() => _run((TrashStore store) => store.empty());
}

final trashControllerProvider = NotifierProvider<TrashController, void>(
  TrashController.new,
);
