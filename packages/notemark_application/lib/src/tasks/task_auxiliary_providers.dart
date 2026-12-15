import 'package:riverpod/riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

import '../content/content_controllers.dart';
import '../providers.dart';

/// 待办控制器。
class TodosController extends AsyncNotifier<List<TodoItem>> {
  @override
  Future<List<TodoItem>> build() async {
    final SpaceSessionHandle? session = await ref.watch(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return const <TodoItem>[];
    }
    return session.todos.list();
  }

  Future<TodoItem> add({
    required String title,
    String projectId = 'default',
    String? parentId,
  }) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      throw StateError('当前没有打开数据空间。');
    }
    title = title.trim();
    if (title.isEmpty) throw ArgumentError('待办标题不能为空。');
    if (projectId != 'default') {
      final ContentEntity? project = await session.content.findById(projectId);
      if (project == null ||
          project.isDeleted ||
          project.kind != ContentKind.todoProject) {
        throw ArgumentError('待办项目不存在或已删除。');
      }
    }
    if (parentId != null) {
      final TodoItem? parent = await session.todos.findById(parentId);
      if (parent == null || parent.isDeleted || parent.projectId != projectId) {
        throw ArgumentError('父待办不属于所选项目。');
      }
    }
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final int now = dependencies.clock.nowMs();
    final List<TodoItem> current = await session.todos.list();
    final int nextOrder =
        current
            .where(
              (TodoItem item) =>
                  item.projectId == projectId && item.parentId == parentId,
            )
            .fold<int>(
              0,
              (int max, TodoItem item) =>
                  item.orderIndex > max ? item.orderIndex : max,
            ) +
        1;
    final TodoItem item = TodoItem(
      id: dependencies.ids.newId(),
      projectId: projectId,
      parentId: parentId,
      title: title,
      orderIndex: nextOrder,
      createdMs: now,
      updatedMs: now,
    );
    await session.todos.insert(item);
    ref.invalidateSelf();
    return item;
  }

  Future<void> toggle(String id) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return;
    }
    final TodoItem? item = await session.todos.findById(id);
    if (item == null) {
      return;
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.todos.update(
      item.copyWith(completed: !item.completed, updatedMs: now),
    );
    ref.invalidateSelf();
  }

  Future<void> rename(String id, String title) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return;
    }
    final TodoItem? item = await session.todos.findById(id);
    if (item == null) {
      return;
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.todos.update(item.copyWith(title: title, updatedMs: now));
    ref.invalidateSelf();
  }

  /// 删除待办：仓储层连同子树与附属笔记一起软删除，共用同一删除时间。
  Future<void> remove(String id) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) return;
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.todos.softDelete(id, deletedAtMs: now);
    ref.invalidateSelf();
  }

  /// 恢复本次删除的原项及子树，连同随它们一起删除的附属笔记。
  Future<void> restore(String id) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) return;
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.todos.restore(id, restoredAtMs: now);
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
  }

  /// 移动子树；不允许环、跨项目父节点或失效父节点。
  Future<void> move(
    String id, {
    required String projectId,
    String? parentId,
  }) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) return;
    final List<TodoItem> items = await session.todos.list();
    final TodoItem? item = items
        .where((TodoItem item) => item.id == id)
        .firstOrNull;
    if (item == null) return;
    final Set<String> descendants = <String>{id};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final TodoItem child in items) {
        if (descendants.contains(child.parentId) && descendants.add(child.id)) {
          changed = true;
        }
      }
    }
    if (descendants.contains(parentId)) throw ArgumentError('不能将待办移动到自身或子项下。');
    if (parentId != null &&
        !items.any(
          (TodoItem parent) =>
              parent.id == parentId && parent.projectId == projectId,
        )) {
      throw ArgumentError('父待办不属于所选项目。');
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    for (final TodoItem child in items.where(
      (TodoItem child) => descendants.contains(child.id),
    )) {
      await session.todos.update(
        TodoItem(
          id: child.id,
          projectId: projectId,
          parentId: child.id == id ? parentId : child.parentId,
          title: child.title,
          orderIndex: child.orderIndex,
          completed: child.completed,
          createdMs: child.createdMs,
          updatedMs: now,
          metadata: child.metadata,
        ),
      );
    }
    ref.invalidateSelf();
  }

  Future<void> reorder(String id, int direction) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) return;
    final List<TodoItem> all = await session.todos.list();
    final TodoItem? item = all
        .where((TodoItem item) => item.id == id)
        .firstOrNull;
    if (item == null) return;
    final List<TodoItem> siblings =
        all
            .where(
              (TodoItem other) =>
                  other.projectId == item.projectId &&
                  other.parentId == item.parentId,
            )
            .toList()
          ..sort((TodoItem a, TodoItem b) {
            final int order = a.orderIndex.compareTo(b.orderIndex);
            return order == 0 ? a.id.compareTo(b.id) : order;
          });
    final int old = siblings.indexWhere((TodoItem other) => other.id == id);
    final int target = old + direction.sign;
    if (target < 0 || target >= siblings.length) return;
    siblings.insert(target, siblings.removeAt(old));
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    for (int index = 0; index < siblings.length; index++) {
      await session.todos.update(
        siblings[index].copyWith(orderIndex: index, updatedMs: now),
      );
    }
    ref.invalidateSelf();
  }

  Future<void> setTags(String id, Iterable<String> tagIds) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null || await session.todos.findById(id) == null) return;
    final Set<String> selected = tagIds.toSet();
    final Set<String> available = (await session.tags.listTags())
        .map((Tag tag) => tag.id)
        .toSet();
    if (!available.containsAll(selected)) throw ArgumentError('标签已不存在。');
    final List<String> previous = await session.tags.tagsForEntity(id);
    for (final String tag in previous.where(
      (String tag) => !selected.contains(tag),
    )) {
      await session.tags.detachTag(id, tag);
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    for (final String tag in selected.difference(previous.toSet())) {
      await session.tags.attachTag(id, tag, createdMs: now);
    }
    ref.invalidateSelf();
  }

  Future<void> refresh() async => ref.invalidateSelf();
}

final AsyncNotifierProvider<TodosController, List<TodoItem>> todosProvider =
    AsyncNotifierProvider<TodosController, List<TodoItem>>(TodosController.new);

/// 活跃待办数量。
final FutureProvider<int> activeTodoCountProvider = FutureProvider<int>((
  Ref ref,
) async {
  ref.watch(todosProvider);
  final SpaceSessionHandle? session = await ref.watch(
    activeSpaceSessionProvider.future,
  );
  if (session == null) {
    return 0;
  }
  return session.todos.activeCount();
});
