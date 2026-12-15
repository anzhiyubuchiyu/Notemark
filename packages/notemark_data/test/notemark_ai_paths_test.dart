import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {

  test('配置落在 AI 根，空间运行时数据跟随空间目录', () {
    final String configRoot = p.join('C:', 'ai-config');
    final String contentRoot = p.join('C:', 'content-root');
    final NotemarkV2Paths content = NotemarkV2PathsImpl(contentRoot);
    final NotemarkAiPaths paths = NotemarkAiPathsImpl(
      configRoot,
      spaceRootResolver: content.spaceRoot,
    );

    // 配置：只这些留在 AI 根。
    expect(paths.root, configRoot);
    expect(paths.settingsDatabase, p.join(configRoot, 'user-settings.db'));
    expect(paths.skillsDirectory, p.join(configRoot, 'skills'));
    expect(paths.promptsDirectory, p.join(configRoot, 'prompts'));

    // 运行时数据：会话库、Pi 会话与原始报文跟随内容空间目录。
    expect(paths.spaceRoot('s1'), content.spaceRoot('s1'));
    expect(paths.databaseFile('s1'), content.databaseFile('s1'));
    expect(
      paths.agentDir('s1'),
      p.join(content.spaceRoot('s1'), 'assistant', 'pi'),
    );
  });

  test('未提供空间解析器时退回 AI 根下的 spaces', () {
    final String root = p.join('C:', 'ai-root');
    final NotemarkAiPaths paths = NotemarkAiPathsImpl(root);

    expect(paths.spaceRoot('s1'), p.join(root, 'spaces', 's1'));
    expect(paths.databaseFile('s1'), p.join(root, 'spaces', 's1', 'space.db'));
    expect(
      paths.agentDir('s1'),
      p.join(root, 'spaces', 's1', 'assistant', 'pi'),
    );
  });

  test('AI 设置库只建助手偏好表，空间 AI 库不建内容表', () {
    final Directory root = createTempDataRoot();
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final NotemarkAiPaths paths = NotemarkAiPathsImpl(root.path);

    final NotemarkDatabase settings = NotemarkDatabase.openAiSettings(
      paths.settingsDatabase,
    );
    addTearDown(settings.close);
    final List<String> settingTables = settings
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%'",
        )
        .map((dynamic row) => row['name'] as String)
        .toList();
    expect(settingTables, contains('assistant_preferences'));

    final NotemarkDatabase ai = NotemarkDatabase.openAiSpace(
      paths.databaseFile('s1'),
    );
    addTearDown(ai.close);
    final List<String> aiTables = ai
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%'",
        )
        .map((dynamic row) => row['name'] as String)
        .toList();
    for (final String table in <String>[
      'conversations',
      'messages',
      'turn_previews',
      'learning_objects',
      'learning_records',
      'project_rows',
      'team_rows',
      'team_members',
      'team_tasks',
      'team_goals',
      'team_messages',
      'assistant_agent_runs',
    ]) {
      expect(aiTables, contains(table), reason: '缺少 AI 表 $table');
    }
    expect(aiTables, isNot(contains('content_rows')));
  });
}
