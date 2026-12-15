import '../model/auxiliary.dart';
import '../model/task_auxiliary.dart';

abstract interface class TagRepository {
  Future<List<Tag>> listTags();

  Future<Tag> createTag(Tag tag);

  Future<void> deleteTag(String id);

  Future<List<String>> tagsForEntity(String entityId);

  Future<void> attachTag(String entityId, String tagId, {required int createdMs});

  Future<void> detachTag(String entityId, String tagId);
}

abstract interface class LinkRepository {
  /// 空间内全部链接，按创建时间倒序；供图谱与统计一次性读取。
  Future<List<ContentLink>> allLinks({int limit = 20000});

  Future<List<ContentLink>> linksFrom(String sourceId);

  Future<List<ContentLink>> backlinks(String targetId);

  Future<void> addLink(ContentLink link);

  Future<void> removeLink(String sourceId, String targetId);
}

abstract interface class FileRepository {
  Future<FileObject?> findById(String id);

  Future<FileObject> register(FileObject file);


  Future<void> addUsage(FileUsage usage);

  Future<void> removeUsage(String fileId, String entityType, String entityId);
}

/// 待办仓储。
abstract interface class TodoRepository {
  /// 列出待办；[limit] 为空表示不限条数。
  Future<List<TodoItem>> list({
    String? projectId,
    bool includeCompleted = true,
    bool includeDeleted = false,
    int? limit,
    int offset = 0,
  });

  Future<TodoItem?> findById(String id);

  Future<TodoItem> insert(TodoItem item);

  Future<TodoItem> update(TodoItem item);

  /// 软删除待办，连同它的全部子孙与附属笔记，共用同一删除时间。
  Future<void> softDelete(String id, {required int deletedAtMs});

  /// 恢复待办、同批删除的子孙与随它们一起删除的附属笔记。
  Future<void> restore(String id, {required int restoredAtMs});

  Future<int> activeCount({String? projectId});

  Future<List<TodoSummary>> summaries();

  Future<List<TaskNodeIssue>> issuesFor(String taskNodeId);
}

/// 辅助数据仓储聚合。
abstract interface class AuxiliaryRepository {
  TagRepository get tags;

  LinkRepository get links;

  FileRepository get files;
}