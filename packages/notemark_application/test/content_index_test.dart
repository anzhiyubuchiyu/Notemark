import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:riverpod/riverpod.dart';
import 'package:test/test.dart';

void main() {
  late _ContentRepository repository;
  late ProviderContainer container;

  setUp(() {
    repository = _ContentRepository();
    container = ProviderContainer(
      overrides: [
        activeSpaceSessionProvider.overrideWith(
          (ref) async => _Session(repository),
        ),
      ],
    );
  });

  tearDown(() => container.dispose());

  for (final int count in <int>[0, 500, 1203]) {
    test('全量索引返回 $count 条内容，保留仓储顺序且没有重复或遗漏', () async {
      repository.contents = _contents(count);
      final List<ContentEntity> index = await container.read(
        documentIndexProvider.future,
      );
      expect(
        index.map((item) => item.id),
        repository.contents.map((item) => item.id),
      );
      expect(index.map((item) => item.id).toSet(), hasLength(count));
    });
  }

  test('文档列表返回超过 500 篇文档并保留类型过滤', () async {
    repository.contents = _contents(1203);
    final List<ContentEntity> documents = await container.read(
      documentsProvider.future,
    );
    expect(
      documents.map((item) => item.id),
      repository.contents
          .where((item) => item.kind == ContentKind.document)
          .map((item) => item.id),
    );
    expect(documents, hasLength(602));
  });

  test('后续页读取失败时传播错误，不把部分索引作为完整结果', () async {
    repository.contents = _contents(1203);
    repository.failAfterFirstPage = true;
    await expectLater(
      container.read(documentIndexProvider.future),
      throwsA(isA<StateError>()),
    );
  });
}

List<ContentEntity> _contents(int count) => <ContentEntity>[
  for (int index = 0; index < count; index++)
    ContentEntity(
      id: 'content-$index',
      kind: index.isEven ? ContentKind.document : ContentKind.note,
      title: '内容 $index',
      createdMs: index,
      updatedMs: index,
    ),
];

class _ContentRepository implements ContentRepository {
  List<ContentEntity> contents = <ContentEntity>[];
  bool failAfterFirstPage = false;

  @override
  Future<List<ContentEntity>> list({
    ContentKind? kind,
    String? parentId,
    bool includeDeleted = false,
    int limit = 500,
    int offset = 0,
  }) async {
    if (failAfterFirstPage && offset > 0) {
      throw StateError('分页读取失败');
    }
    return contents
        .where((item) => kind == null || item.kind == kind)
        .where((item) => includeDeleted || item.deletedAtMs == null)
        .skip(offset)
        .take(limit)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements SpaceSessionHandle {
  _Session(this.content);

  @override
  final ContentRepository content;

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
