import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  late Directory root;
  late Directory aiRoot;
  late NotemarkV2PathsImpl paths;
  late NotemarkAiPathsImpl aiPaths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('assistant_ai_storage_');
    aiRoot = Directory.systemTemp.createTempSync('assistant_ai_storage_ai_');
    paths = NotemarkV2PathsImpl(root.path);
    aiPaths = NotemarkAiPathsImpl(aiRoot.path);
  });
  tearDown(() {
    for (final Directory directory in <Directory>[root, aiRoot]) {
      try {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上句柄释放偶有滞后。
      }
    }
  });

  test('会话与项目写入 AI 库，内容库不落 AI 行', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      aiPaths: aiPaths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);

    await service.createConversation('s1', id: 'c1', nowMs: 1, title: '会话');

    final NotemarkDatabase aiDatabase = NotemarkDatabase.openAiSpace(
      aiPaths.databaseFile('s1'),
    );
    addTearDown(aiDatabase.close);
    expect(
      aiDatabase.select('SELECT COUNT(*) AS c FROM conversations').first['c'],
      1,
    );

    final NotemarkDatabase contentDatabase = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    addTearDown(contentDatabase.close);
    expect(
      contentDatabase
          .select('SELECT COUNT(*) AS c FROM conversations')
          .first['c'],
      0,
    );
  });

  test('技能根落在 AI 数据根', () {
    final AssistantService service = AssistantService(
      paths: paths,
      aiPaths: aiPaths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);

    expect(service.defaultSkillRoots, <String>[aiPaths.skillsDirectory]);
  });

  test('启动装配把 AI 偏好写入独立 AI 设置库', () async {
    final AppDependencies dependencies = await createDependencies(
      AppEnvironment(
        dataRoot: root.path,
        appVersion: '1.0.0',
        platformLabel: 'test',
        isDebug: true,
      ),
      AppDiagnostics(),
      aiConfigRoot: aiRoot.path,
    );
    await dependencies.assistantPreferences!.write('ai.providers', '[]');

    final NotemarkDatabase aiSettings = NotemarkDatabase.openAiSettings(
      aiPaths.settingsDatabase,
    );
    addTearDown(aiSettings.close);
    expect(
      aiSettings
          .select(
            "SELECT payload FROM assistant_preferences "
            "WHERE preference_key = 'ai.providers'",
          )
          .first['payload'],
      '[]',
    );

    final NotemarkDatabase contentSettings = NotemarkDatabase.openSettings(
      paths.settingsDatabase,
    );
    addTearDown(contentSettings.close);
    expect(
      contentSettings.select(
        "SELECT payload FROM assistant_preferences "
        "WHERE preference_key = 'ai.providers'",
      ),
      isEmpty,
    );
  });

  test('用量报告只统计现存会话，会话删除后用量收口', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      aiPaths: aiPaths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);

    await service.createConversation('s1', id: 'c1', nowMs: 1, title: '会话一');
    await service.createConversation('s1', id: 'c2', nowMs: 2, title: '会话二');
    await service.append(
      's1',
      'c1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: 'a',
        model: 'm1',
        promptTokens: 10,
        completionTokens: 5,
      ),
      nowMs: 3,
    );
    await service.append(
      's1',
      'c2',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: 'b',
        model: 'm2',
        promptTokens: 100,
        completionTokens: 50,
      ),
      nowMs: 4,
    );

    final AssistantTokenUsageReport before = await service.tokenUsageReport(
      's1',
    );
    expect(before.total.totalTokens, 165);
    expect(before.byModel.keys.toList(), <String>['m2', 'm1']);
    expect(before.usageConversations, 2);

    await service.delete('s1', 'c1');

    final AssistantTokenUsageReport after = await service.tokenUsageReport(
      's1',
    );
    expect(after.total.totalTokens, 150);
    expect(after.total.requests, 1);
    expect(after.byModel.keys.toList(), <String>['m2']);
    expect(after.usageConversations, 1);
  });
}
