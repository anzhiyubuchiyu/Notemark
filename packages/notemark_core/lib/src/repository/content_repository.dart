import '../model/content.dart';

/// 内容仓储：文档、笔记、白板、思维导图等各类内容的统一入口。
abstract interface class ContentRepository {
  Future<List<ContentEntity>> list({
    ContentKind? kind,
    String? parentId,
    bool includeDeleted = false,
    int limit = 500,
    int offset = 0,
  });

  Future<ContentEntity?> findById(String id, {bool includeDeleted = false});

  Future<ContentEntity> insert(ContentEntity entity, {ContentBody? body});

  Future<ContentEntity> update(ContentEntity entity);

  Future<void> softDelete(String id, {required int deletedAtMs});

  Future<void> restore(String id, {required int updatedAtMs});

  Future<ContentBody?> readBody(String id);

  Future<void> writeBody(ContentBody body);

  Future<int> count({ContentKind? kind, bool includeDeleted = false});
}