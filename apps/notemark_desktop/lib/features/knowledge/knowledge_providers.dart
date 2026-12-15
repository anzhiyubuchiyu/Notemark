import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';

/// 知识组织与本地数据工具共用的当前空间连接；跟随空间会话释放。
final knowledgeStoreProvider = FutureProvider<KnowledgeStore?>((Ref ref) async {
  final SpaceSessionHandle? session = await ref.watch(
    activeSpaceSessionProvider.future,
  );
  if (session == null || !ref.mounted) return null;
  final dependencies = ref.read(appDependenciesProvider);
  final NotemarkDatabase database = NotemarkDatabase.openSpace(
    dependencies.paths.databaseFile(session.space.id),
  );
  ref.onDispose(database.close);
  return KnowledgeStore(database);
});

final knowledgeSnapshotProvider = FutureProvider<KnowledgeSnapshot?>((
  Ref ref,
) async {
  ref.watch(todosProvider);
  // 复用内容索引，避免每次内容变更都让快照再扫一遍 content_rows。
  final List<ContentEntity> contents = await ref.watch(
    documentIndexProvider.future,
  );
  final KnowledgeStore? store = await ref.watch(knowledgeStoreProvider.future);
  return store?.snapshot(preloadedContents: contents);
});
