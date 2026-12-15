import 'dart:io';

import 'package:test/test.dart';
import 'package:path/path.dart' as p;
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';

import 'sqlite_test_env.dart';

void main() {

  late Directory root;
  late NotemarkV2PathsImpl paths;
  late SqliteSpaceRegistry registry;

  setUp(() {
    root = createTempDataRoot();
    paths = NotemarkV2PathsImpl(
      root.path,
      spaceRootResolver: (id) => registry.rootPathFor(id),
    );
    registry = SqliteSpaceRegistry.open(paths);
  });

  tearDown(() {
    registry.close();
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  SpaceDescriptor space(String id, {String name = '空间'}) => SpaceDescriptor(
        id: id,
        name: name,
        rootPath: paths.spaceRoot(id),
        createdMs: 1,
        lastOpenedMs: 1,
      );

  test('空注册表返回 revision 0', () async {
    final SpaceRegistryDocument document = await registry.load();
    expect(document.spaces, isEmpty);
    expect(document.revision, 0);
    expect(document.activeId, isNull);
  });

  test('注册空间后自动激活并递增 revision', () async {
    await registry.register(space('a'));
    final SpaceRegistryDocument document = await registry.load();
    expect(document.spaces, hasLength(1));
    expect(document.activeId, 'a');
    expect(document.revision, 1);

    final SpaceRegistryDocument again = await registry.register(space('a'));
    expect(again.spaces, hasLength(1), reason: '同 id 重复注册应幂等');
  });

  test('同一路径不同 id 拒绝注册', () async {
    await registry.register(space('a'));
    final SpaceDescriptor duplicate = SpaceDescriptor(
      id: 'b',
      name: '重复',
      rootPath: paths.spaceRoot('a').replaceAll('/', '\\').toUpperCase(),
      createdMs: 1,
    );
    await expectLater(registry.register(duplicate), throwsA(isA<SpaceFailure>()));
  });

  test('revision 不一致抛冲突', () async {
    final SpaceRegistryDocument initial = await registry.load();
    await registry.register(space('a'));
    final SpaceRegistryDocument current = await registry.load();
    await expectLater(
      registry.save(current, expectedRevision: initial.revision),
      throwsA(isA<SpaceRegistryConflict>()),
    );
  });

  test('切换、触摸与移除空间', () async {
    await registry.register(space('a'));
    await registry.register(space('b'));
    await registry.setActive('a');
    SpaceRegistryDocument document = await registry.load();
    expect(document.activeId, 'a');

    document = await registry.touch('b', openedAtMs: 99);
    expect(document.activeId, 'b');
    expect(document.findById('b')!.lastOpenedMs, 99);

    document = await registry.remove('b');
    expect(document.spaces.map((SpaceDescriptor s) => s.id), <String>['a']);
    expect(document.activeId, 'a');
  });

  test('自定义根目录用于会话和所有按 ID 解析的路径，重启后保留', () async {
    final custom = p.join(root.path, 'external-workspace');
    final descriptor = space('custom').copyWith(rootPath: custom);
    await registry.register(descriptor);
    expect(paths.spaceRoot('custom'), custom);
    expect(paths.databaseFile('custom'), p.join(custom, 'space.db'));
    final session = SpaceSession.open(descriptor, NotemarkV2PathsImpl(root.path));
    try {
      expect(File(paths.databaseFile('custom')).existsSync(), isTrue);
      expect(Directory(paths.attachmentsDir('custom')).existsSync(), isTrue);
      expect(session.database.filePath, paths.databaseFile('custom'));
      expect(Directory('${root.path}/spaces/custom').existsSync(), isFalse);
    } finally {
      session.close();
    }
    registry.close();
    registry = SqliteSpaceRegistry.open(paths);
    expect(paths.spaceRoot('custom'), custom);
    final current = await registry.load();
    final moved = '$custom-moved';
    await registry.save(current.copyWith(spaces: [descriptor.copyWith(rootPath: moved)]), expectedRevision: current.revision);
    expect(paths.spaceRoot('custom'), moved);
  });

  test('重启后数据仍在', () async {
    await registry.register(space('a', name: '工作'));
    registry.close();
    registry = SqliteSpaceRegistry.open(paths);
    final SpaceRegistryDocument document = await registry.load();
    expect(document.spaces.single.name, '工作');
  });
}