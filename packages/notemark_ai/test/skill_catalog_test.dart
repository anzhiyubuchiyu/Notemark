import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('发现 SKILL.md 并解析标题与描述', () async {
    final Directory root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    final Directory skill = Directory('${root.path}/a')
      ..createSync(recursive: true);
    File('${skill.path}/SKILL.md')
        .writeAsStringSync('---\ndescription: 描述A\n---\n# 技能A\n正文');

    final AssistantSkillDiscoveryResult result =
        await const AssistantSkillCatalog().discover(<String>[root.path]);
    expect(result.skills, hasLength(1));
    expect(result.skills.single.name, '技能A');
    expect(result.skills.single.description, '描述A');
    expect(result.skills.single.path, endsWith('SKILL.md'));
    expect(result.truncated, isFalse);
  });

  test('非绝对路径根目录被跳过', () async {
    final AssistantSkillDiscoveryResult result =
        await const AssistantSkillCatalog().discover(<String>[
          'relative/skills',
          '.agents/skills',
        ]);
    expect(result.skills, isEmpty);
    expect(result.skippedRoots, hasLength(2));
  });

  test('达到 64 项上限后停止并标记截断', () async {
    final Directory root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    for (var i = 0; i < 70; i++) {
      final Directory skill = Directory('${root.path}/s$i')
        ..createSync(recursive: true);
      File('${skill.path}/SKILL.md').writeAsStringSync('# 技能$i\n正文');
    }
    final AssistantSkillDiscoveryResult result =
        await const AssistantSkillCatalog().discover(<String>[root.path]);
    expect(result.skills, hasLength(64));
    expect(result.truncated, isTrue);
  });

  test('同名技能按根顺序去重：前面的根（工作区）优先', () async {
    final Directory root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    final Directory workspace = Directory('${root.path}/workspace')
      ..createSync(recursive: true);
    final Directory global = Directory('${root.path}/global')
      ..createSync(recursive: true);
    File('${(Directory('${workspace.path}/a')..createSync()).path}/SKILL.md')
        .writeAsStringSync('# 同名技能\n工作区版本');
    File('${(Directory('${global.path}/b')..createSync()).path}/SKILL.md')
        .writeAsStringSync('# 同名技能\n全局版本');
    File('${(Directory('${global.path}/c')..createSync()).path}/SKILL.md')
        .writeAsStringSync('# 仅全局技能\n');

    final AssistantSkillDiscoveryResult result =
        await const AssistantSkillCatalog().discover(<String>[
          workspace.path,
          global.path,
        ]);
    expect(result.skills, hasLength(2), reason: '同名技能只保留一份');
    final AssistantSkill shared = result.skills.firstWhere(
      (AssistantSkill skill) => skill.name == '同名技能',
    );
    expect(shared.path, contains('workspace'), reason: '工作区技能优先');
    expect(
      result.skills.map((AssistantSkill skill) => skill.name),
      contains('仅全局技能'),
    );
  });

  test('目录不存在时不报错', () async {
    final AssistantSkillDiscoveryResult result =
        await const AssistantSkillCatalog().discover(<String>[
          'C:/definitely-missing-skills-directory',
        ]);
    expect(result.skills, isEmpty);
    expect(result.truncated, isFalse);
  });

  test('非 UTF-8 的 SKILL.md 只跳过该技能，不影响同目录其它技能', () async {
    final Directory root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${(Directory('${root.path}/good')..createSync()).path}/SKILL.md')
        .writeAsStringSync('# 正常技能\n正文');
    File('${(Directory('${root.path}/bad')..createSync()).path}/SKILL.md')
        .writeAsBytesSync(<int>[0xFF, 0xFE, 0x41, 0x00, 0x42]);

    final AssistantSkillDiscoveryResult result =
        await const AssistantSkillCatalog().discover(<String>[root.path]);
    expect(
      result.skills.map((AssistantSkill skill) => skill.name),
      contains('正常技能'),
    );
    expect(result.skippedRoots, isEmpty, reason: '坏文件不应让整个根目录被跳过');
  });

  test('超长技能正文读取时截断并注明', () async {
    final Directory root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    final Directory skill = Directory('${root.path}/big')
      ..createSync(recursive: true);
    final String body = 'x' * (AssistantSkillCatalog.maxSkillCharacters + 500);
    final File file = File('${skill.path}/SKILL.md')
      ..writeAsStringSync('# 大技能\n$body');

    final String content = await const AssistantSkillCatalog().read(
      file.path,
      roots: <String>[root.path],
    );
    expect(content.length, lessThan(body.length));
    expect(content, contains('truncated'));
    expect(content, contains('# 大技能'));
  });

  test('按名分页可以读完整个技能，不切断表情字符，续读仍校验禁用状态', () async {
    final root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    const prefix = '# 归档\n';
    const split = AssistantSkillCatalog.maxSkillCharacters - 1;
    final file = File('${root.path}/SKILL.md')
      ..writeAsStringSync('$prefix${'x' * (split - prefix.length)}📝最后一步');
    const catalog = AssistantSkillCatalog();
    final first = await catalog.readByName('归档', roots: [root.path]);
    expect(first, contains('SKILL.md'));
    expect(first, contains('next_offset=$split'));
    final last = await catalog.readByName(
      '归档',
      roots: [root.path],
      offset: split,
    );
    expect(last, endsWith('📝最后一步'));
    expect(last, isNot(contains('next_offset')));
    for (final offset in [-1, split + 1, split + 100]) {
      await expectLater(
        catalog.readByName('归档', roots: [root.path], offset: offset),
        throwsFormatException,
      );
    }
    await expectLater(
      catalog.readByName(
        '归档',
        roots: [root.path],
        offset: split,
        disabledPaths: {file.path},
      ),
      throwsFormatException,
    );
  });

  test('授权清单只包含已启用技能的路径和名称，顺序即优先级', () async {
    final Directory root = Directory.systemTemp.createTempSync('skills_');
    addTearDown(() => root.deleteSync(recursive: true));
    final Directory workspace = Directory('${root.path}/workspace')
      ..createSync(recursive: true);
    final Directory global = Directory('${root.path}/global')
      ..createSync(recursive: true);
    final File shared = File(
      '${(Directory('${workspace.path}/a')..createSync()).path}/SKILL.md',
    )..writeAsStringSync('# 同名技能\n工作区版本');
    final File globalOnly = File(
      '${(Directory('${global.path}/b')..createSync()).path}/SKILL.md',
    )..writeAsStringSync('# 仅全局技能\n');
    final File disabled = File(
      '${(Directory('${global.path}/c')..createSync()).path}/SKILL.md',
    )..writeAsStringSync('# 已禁用技能\n');

    final result = await const AssistantSkillCatalog().discover(
      <String>[workspace.path, global.path],
      disabledPaths: <String>{disabled.path},
    );
    expect(result.skills.map((skill) => skill.name), ['同名技能', '仅全局技能']);
    // 发现结果给出解析过符号链的真实路径：临时目录在 Windows 上可能是 8.3 短名。
    expect(result.skills.map((skill) => skill.path), <String>[
      await shared.resolveSymbolicLinks(),
      await globalOnly.resolveSymbolicLinks(),
    ]);
  });
}
