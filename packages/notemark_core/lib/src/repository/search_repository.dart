import '../model/content.dart';

/// 全局搜索仓储。
abstract interface class SearchRepository {
  Future<List<ContentSearchHit>> search(
    String query, {
    Set<ContentKind>? kinds,
    int limit = 50,
    bool includeBody = true,
  });
}