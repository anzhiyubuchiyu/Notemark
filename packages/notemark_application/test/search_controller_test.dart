import 'dart:async';

import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:riverpod/riverpod.dart';
import 'package:test/test.dart';

class _ActiveId extends Notifier<String> {
  @override
  String build() => 'a';
  void switchTo(String value) => state = value;
}

final _activeId = NotifierProvider<_ActiveId, String>(_ActiveId.new);

SpaceDescriptor _space(String id) =>
    SpaceDescriptor(id: id, name: id, rootPath: '/$id');
ContentSearchHit _hit(String id) => ContentSearchHit(
  content: ContentEntity(
    id: id,
    kind: ContentKind.document,
    title: id,
    createdMs: 1,
    updatedMs: 1,
  ),
  snippet: id,
  score: 1,
);

class _Search implements SearchRepository {
  final requests = <Completer<List<ContentSearchHit>>>[];
  @override
  Future<List<ContentSearchHit>> search(
    String query, {
    Set<ContentKind>? kinds,
    int limit = 50,
    bool includeBody = true,
  }) {
    final pending = Completer<List<ContentSearchHit>>();
    requests.add(pending);
    return pending.future;
  }
}

class _Session implements SpaceSessionHandle {
  _Session(this.search);
  @override
  final SearchRepository search;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late ProviderContainer container;
  late Map<String, _Search> repositories;
  late Map<String, Completer<SpaceSessionHandle?>> sessions;

  setUp(() {
    repositories = {'a': _Search(), 'b': _Search()};
    sessions = {};
    container = ProviderContainer(
      overrides: [
        activeSpaceProvider.overrideWith((ref) => _space(ref.watch(_activeId))),
        activeSpaceSessionProvider.overrideWith((ref) async {
          final id = ref.watch(activeSpaceProvider)!.id;
          return sessions[id]?.future ?? _Session(repositories[id]!);
        }),
      ],
    );
    container.listen(searchProvider, (_, _) {});
  });
  tearDown(() => container.dispose());

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('切换空间清除已完成结果并隔离在途旧请求', () async {
    final controller = container.read(searchProvider.notifier);
    final first = controller.search('旧词');
    await settle();
    repositories['a']!.requests[0].complete([_hit('a-first')]);
    await first;
    expect(container.read(searchProvider).results.single.content.id, 'a-first');
    final stale = controller.search('旧空间在途');
    await settle();
    container.read(_activeId.notifier).switchTo('b');
    expect(container.read(searchProvider).results, isEmpty);
    expect(container.read(searchProvider).query, isEmpty);
    final current = controller.search('新词');
    await settle();
    repositories['b']!.requests.single.complete([_hit('b')]);
    await current;
    repositories['a']!.requests[1].complete([_hit('a-stale')]);
    await stale;
    expect(container.read(searchProvider).results.single.content.id, 'b');
    expect(container.read(searchProvider).query, '新词');
  });

  test('旧空间打开中切换空间后不会启动旧仓储搜索或覆盖新状态', () async {
    final pending = Completer<SpaceSessionHandle?>();
    sessions['a'] = pending;
    final stale = container.read(searchProvider.notifier).search('旧词');
    await settle();
    container.read(_activeId.notifier).switchTo('b');
    expect(container.read(searchProvider).loading, isFalse);
    final current = container.read(searchProvider.notifier).search('新词');
    await settle();
    repositories['b']!.requests.single.complete([_hit('b')]);
    await current;
    pending.complete(_Session(repositories['a']!));
    await stale;
    expect(repositories['a']!.requests, isEmpty);
    expect(container.read(searchProvider).results.single.content.id, 'b');
  });

  test('会话打开失败结束 loading 并提供错误', () async {
    final pending = Completer<SpaceSessionHandle?>();
    sessions['a'] = pending;
    final request = container.read(searchProvider.notifier).search('关键词');
    await settle();
    pending.completeError(StateError('空间无法打开'));
    await request;
    final state = container.read(searchProvider);
    expect(state.loading, isFalse);
    expect(state.query, '关键词');
    expect(state.error, contains('空间无法打开'));
  });

  test('仓储失败结束 loading，清空后旧失败不会恢复状态', () async {
    final controller = container.read(searchProvider.notifier);
    final request = controller.search('关键词');
    await settle();
    repositories['a']!.requests.single.completeError(StateError('检索失败'));
    await request;
    expect(container.read(searchProvider).error, contains('检索失败'));
    final stale = controller.search('旧词');
    await settle();
    controller.clear();
    repositories['a']!.requests.last.completeError(StateError('过期错误'));
    await stale;
    expect(container.read(searchProvider).error, isNull);
    expect(container.read(searchProvider).query, isEmpty);
  });
}
