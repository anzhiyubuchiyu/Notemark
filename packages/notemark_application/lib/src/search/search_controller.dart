import 'package:riverpod/riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

import '../providers.dart';

class SearchState {
  const SearchState({
    this.query = '',
    this.results = const <ContentSearchHit>[],
    this.loading = false,
    this.error,
  });

  final String query;
  final List<ContentSearchHit> results;
  final bool loading;
  final String? error;

  bool get isEmpty =>
      query.trim().isNotEmpty && !loading && results.isEmpty && error == null;
}

/// 全局搜索控制器：标题 + 正文的即时检索。
class SearchController extends Notifier<SearchState> {
  int _generation = 0;

  @override
  SearchState build() {
    ref.watch(activeSpaceProvider.select((space) => space?.id));
    _generation++;
    ref.onDispose(() => _generation++);
    return const SearchState();
  }

  Future<void> search(String query) async {
    final int generation = ++_generation;
    if (query.trim().isEmpty) {
      state = const SearchState();
      return;
    }
    state = SearchState(query: query, results: state.results, loading: true);
    try {
      final SpaceSessionHandle? session = await ref.read(
        activeSpaceSessionProvider.future,
      );
      if (generation != _generation) return;
      if (session == null) {
        state = SearchState(query: query);
        return;
      }
      final List<ContentSearchHit> hits = await session.search.search(
        query,
        limit: 80,
      );
      if (generation != _generation) {
        return;
      }
      state = SearchState(query: query, results: hits, loading: false);
    } catch (error) {
      if (generation != _generation) {
        return;
      }
      state = SearchState(query: query, loading: false, error: '$error');
    }
  }

  void clear() {
    _generation++;
    state = const SearchState();
  }
}

final NotifierProvider<SearchController, SearchState> searchProvider =
    NotifierProvider<SearchController, SearchState>(SearchController.new);
