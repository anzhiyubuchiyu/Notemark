import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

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

/// 路径比较用的规范化：统一分隔符与大小写。
String _norm(String path) => path.replaceAll('\\', '/').toLowerCase();

void main() {
  ({AssistantService service, Directory root}) createService() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_skill_roots_',
    );
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    return (
      service: AssistantService(
        paths: NotemarkV2PathsImpl(root.path),
        secureStorage: _MemorySecureStorage(),
      ),
      root: root,
    );
  }

  test('仓库子目录继承就近技能，worktree 边界之外的技能不会进入清单', () async {
    final env = createService();
    final repo = Directory(p.join(env.root.path, 'project'))..createSync();
    File(p.join(repo.path, '.git')).writeAsStringSync('gitdir: gitdata');
    final local = Directory(p.join(repo.path, 'app', 'src'))
      ..createSync(recursive: true);
    void writeSkill(Directory base, String name, String summary) {
      final dir = Directory(p.join(base.path, '.agents', 'skills', name))
        ..createSync(recursive: true);
      File(
        p.join(dir.path, 'SKILL.md'),
      ).writeAsStringSync('---\nname: $name\ndescription: $summary\n---\n正文');
    }

    writeSkill(env.root, 'outside', '仓库之外');
    writeSkill(repo, 'audit', '仓库审阅');
    writeSkill(repo, 'shared', '较远的同名技能');
    writeSkill(local.parent, 'shared', '就近版本');
    final commands = await env.service.slashCommands(
      's1',
      workspace: local.path,
    );
    expect(
      commands.map((c) => c.name),
      unorderedEquals(['skill:audit', 'skill:shared']),
    );
    expect(
      commands.singleWhere((c) => c.name == 'skill:shared').description,
      '工作区 · 就近版本',
    );
    expect(
      commands.singleWhere((c) => c.name == 'skill:audit').description,
      '工作区 · 仓库审阅',
    );
  });

  test('跨空间技能根取数据目录，不读用户主目录与进程启动目录', () {
    final ({AssistantService service, Directory root}) env = createService();
    final List<String> roots = env.service.skillRoots.map(_norm).toList();
    // 技能与提示词模板都收在 Notemark 数据目录内，应用之间互不干扰。
    expect(
      roots,
      contains(_norm(p.join(env.root.path, 'skills'))),
      reason: '跨空间共享技能根在数据目录下',
    );

    final String home =
        (Platform.environment['USERPROFILE'] ??
                Platform.environment['HOME'] ??
                '')
            .trim();
    if (home.isNotEmpty) {
      expect(
        roots,
        isNot(contains(_norm(p.join(home, '.agents', 'skills')))),
        reason: '不再读用户主目录下的技能目录',
      );
      expect(
        roots,
        isNot(contains(_norm(p.join(home, '.notemark', 'skills')))),
        reason: '不再读用户主目录下的 .notemark',
      );
    }
    final String current = Directory.current.absolute.path;
    expect(
      roots,
      isNot(contains(_norm(p.join(current, '.agents', 'skills')))),
      reason: '进程启动目录不作为技能根',
    );
  });

  test('设置里添加的技能根参与全局技能发现', () async {
    final ({AssistantService service, Directory root}) env = createService();
    final Directory skillRoot = Directory(
      p.join(env.root.path, 'custom-skills'),
    )..createSync(recursive: true);
    Directory(p.join(skillRoot.path, 'demo')).createSync(recursive: true);
    File(
      p.join(skillRoot.path, 'demo', 'SKILL.md'),
    ).writeAsStringSync('---\nname: 自定义技能\ndescription: 来自设置\n---\n# 自定义技能\n');
    final AiProviderConfig config = await env.service.loadConfig();
    await env.service.saveConfig(
      config.copyWith(skillRoots: <String>[skillRoot.path]),
    );

    expect(env.service.skillRoots.map(_norm), contains(_norm(skillRoot.path)));
    final AssistantSkillDiscoveryResult skills = await env.service
        .discoverSkills();
    expect(
      skills.skills.map((AssistantSkill skill) => skill.name),
      contains('自定义技能'),
    );
  });

  test('技能清单标注来源（工作区 / 全局 / 自定义）', () async {
    final ({AssistantService service, Directory root}) env = createService();
    String writeSkill(String root, String name) {
      final Directory directory = Directory(p.join(root, name))
        ..createSync(recursive: true);
      final File file = File(p.join(directory.path, 'SKILL.md'))
        ..writeAsStringSync(
          '---\nname: $name\ndescription: $name 描述\n---\n# $name\n',
        );
      return file.path;
    }

    final Directory workspace = Directory(p.join(env.root.path, 'workspace'))
      ..createSync(recursive: true);
    writeSkill(p.join(workspace.path, '.agents', 'skills'), 'workspace-skill');
    writeSkill(p.join(env.root.path, 'skills'), 'global-skill');
    final Directory customRoot = Directory(
      p.join(env.root.path, 'custom-skills'),
    )..createSync(recursive: true);
    writeSkill(customRoot.path, 'custom-skill');

    final AiProviderConfig config = await env.service.loadConfig();
    await env.service.saveConfig(
      config.copyWith(skillRoots: <String>[customRoot.path]),
    );

    final List<AssistantSlashCommand> commands = await env.service
        .slashCommands('s1', workspace: workspace.path);
    String descriptionOf(String name) => commands
        .firstWhere(
          (AssistantSlashCommand command) => command.name == 'skill:$name',
        )
        .description;

    expect(descriptionOf('workspace-skill'), startsWith('工作区 · '));
    expect(descriptionOf('global-skill'), startsWith('全局 · '));
    expect(descriptionOf('custom-skill'), startsWith('自定义 · '));
  });
}
