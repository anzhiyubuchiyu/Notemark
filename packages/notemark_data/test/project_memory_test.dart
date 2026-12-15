import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {

  late Directory root;
  late NotemarkV2PathsImpl paths;
  late NotemarkDatabase database;

  setUp(() {
    root = createTempDataRoot();
    paths = NotemarkV2PathsImpl(root.path);
    database = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
  });

  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });

  group('项目目录', () {
    test('空项目标识归入默认项目', () {
      expect(
        paths.projectDir('s1', ''),
        paths.projectDir('s1', ProjectDescriptor.defaultId),
      );
      expect(
        paths.projectTeamDir('s1', ''),
        p.join(paths.projectDir('s1', ProjectDescriptor.defaultId), 'team'),
      );
    });

    test('项目目录位于空间目录内，随空间迁移', () {
      expect(paths.projectDir('s1', 'p1'), p.join(paths.spaceRoot('s1'), 'projects', 'p1'));
    });
  });

  group('项目存储', () {
    test('未登记时回退到默认项目', () async {
      final List<ProjectDescriptor> projects = await SqliteProjectStore(
        database,
      ).list();
      expect(projects.single.id, ProjectDescriptor.defaultId);
    });

    test('登记后按创建顺序返回，默认项目排首位', () async {
      final SqliteProjectStore store = SqliteProjectStore(database);
      await store.upsert(
        const ProjectDescriptor(id: 'p2', name: '第二项目', createdMs: 2),
      );
      await store.upsert(
        const ProjectDescriptor(id: 'p1', name: '第一项目', createdMs: 1),
      );
      final List<ProjectDescriptor> projects = await store.list();
      expect(
        projects.map((ProjectDescriptor project) => project.id),
        <String>[ProjectDescriptor.defaultId, 'p1', 'p2'],
      );
    });

    test('默认项目不可删除', () async {
      expect(
        () => SqliteProjectStore(database).delete(ProjectDescriptor.defaultId),
        throwsFormatException,
      );
    });

    test('记忆中出现但未登记的项目标识可被列出', () async {
      await SqliteAssistantMemoryStore(database).write(
        const AssistantMemoryRecord(
          id: 'm1',
          conversationId: 'c1',
          kind: AssistantMemoryKind.fact,
          module: '',
          text: '记忆',
          createdMs: 1,
          projectId: 'observed',
        ),
      );
      expect(
        await SqliteProjectStore(database).memoryProjectIds(),
        <String>['observed'],
      );
    });
  });
}
