import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/project_rules.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory base;
  setUp(() {
    base = Directory.systemTemp.createTempSync('notemark_project_rules_');
    // 临时目录可以位于真实仓库内，隔离上层项目的规则。
    Directory(p.join(base.path, '.git')).createSync();
    addTearDown(() {
      if (base.existsSync()) base.deleteSync(recursive: true);
    });
  });

  File rule(Directory directory, String name, String content) {
    directory.createSync(recursive: true);
    return File(p.join(directory.path, name))..writeAsStringSync(content);
  }

  test('没有规则文件时不下发任何内容', () async {
    final Directory workspace = Directory(p.join(base.path, 'empty'))
      ..createSync();
    expect(await loadProjectRules(workspace.path), '');
  });

  test('工作区 AGENTS.md 随提示词下发，带路径标题', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '# 规则\n提交前运行测试。');
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('Project rules follow'));
    expect(rules, contains('### '));
    expect(rules, contains('AGENTS.md'));
    expect(rules, contains('提交前运行测试。'));
  });

  test('同目录 AGENTS.override.md 替代 AGENTS.md', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '普通规则');
    rule(workspace, 'AGENTS.override.md', '覆盖规则');
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('覆盖规则'));
    expect(rules, isNot(contains('普通规则')));
  });

  test('上级目录的规则一并下发，外层在前、工作区在后', () async {
    rule(base, 'AGENTS.md', '外层规则');
    final Directory workspace = Directory(p.join(base.path, 'child'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '内层规则');
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('外层规则'));
    expect(rules, contains('内层规则'));
    expect(rules.indexOf('外层规则'), lessThan(rules.indexOf('内层规则')));
  });

  test('超过上限时保留最靠近工作区的文件并标注截断', () async {
    rule(base, 'AGENTS.md', '外层规则');
    final Directory workspace = Directory(p.join(base.path, 'child'))
      ..createSync();
    rule(workspace, 'AGENTS.md', 'A' * 200);
    final String rules = await loadProjectRules(
      workspace.path,
      maxCharacters: 40,
    );
    expect(rules, contains('truncated'));
    expect(rules, isNot(contains('外层规则')));
    expect(rules, isNot(contains('A' * 41)));
  });

  test('非 UTF-8 的规则文件跳过，不影响继续向上查找', () async {
    rule(base, 'AGENTS.md', '外层规则');
    final Directory workspace = Directory(p.join(base.path, 'child'))
      ..createSync();
    File(
      p.join(workspace.path, 'AGENTS.md'),
    ).writeAsBytesSync(<int>[0xC3, 0x28]);
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('外层规则'));
    expect(rules, isNot(contains(p.join(workspace.path, 'AGENTS.md'))));
  });

  test('工作区不存在时不下发', () async {
    expect(await loadProjectRules(p.join(base.path, 'missing')), '');
  });

  test('规则用 system-reminder 包装，并声明优先级在全局规则之后', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '提交前运行测试。');
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('<system-reminder>'));
    expect(rules, contains('</system-reminder>'));
    expect(rules, contains('Project rules follow; they have lower priority than global rules.'));
  });

  test('同目录基础规则与 .local 覆盖层都加载，local 在后', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '基础规则');
    rule(workspace, 'CLAUDE.md', '第二份基础规则');
    rule(workspace, 'AGENTS.local.md', '本机覆盖规则');
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('基础规则'));
    expect(rules, contains('第二份基础规则'));
    expect(rules, contains('本机覆盖规则'));
    expect(rules.indexOf('基础规则'), lessThan(rules.indexOf('本机覆盖规则')));
  });

  test('同目录内容相同的规则只保留一份', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '相同规则');
    rule(workspace, 'CLAUDE.md', '相同规则\n');
    final String rules = await loadProjectRules(workspace.path);
    expect('相同规则'.allMatches(rules).length, 1);
  });

  test('.git 项目边界之外的规则不读取', () async {
    rule(base, 'AGENTS.md', '项目外规则');
    final Directory project = Directory(p.join(base.path, 'project'))
      ..createSync();
    Directory(p.join(project.path, '.git')).createSync();
    rule(project, 'AGENTS.md', '项目规则');
    final Directory workspace = Directory(p.join(project.path, 'child'))
      ..createSync();
    final String rules = await loadProjectRules(workspace.path);
    expect(rules, contains('Project rules follow'));
    expect(rules, isNot(contains('项目外规则')));
  });

  test('规则标题不暴露绝对路径：给工作区相对路径', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '提交前运行测试。');
    final String rules = await loadProjectRules(workspace.path);
    // 标题行只写相对位置，绝对路径不进模型上下文。
    expect(rules, isNot(contains(workspace.path)));
    expect(rules, isNot(contains(base.path)));
    expect(rules, contains('### AGENTS.md'));
  });

  test('超出预算时截断不切开代理对', () async {
    final Directory workspace = Directory(p.join(base.path, 'clip'))
      ..createSync();
    // 让预算正好落在 emoji（两个 UTF-16 码元）的中间。
    rule(workspace, 'AGENTS.md', 'AB😀CD');
    final String rules = await loadProjectRules(
      workspace.path,
      maxCharacters: 3,
    );
    expect(rules, contains('truncated'));
    // 截断结果必须是合法文本：不留下孤立代理项。
    for (int i = 0; i < rules.length; i++) {
      final int unit = rules.codeUnitAt(i);
      final bool high = unit >= 0xD800 && unit <= 0xDBFF;
      final bool low = unit >= 0xDC00 && unit <= 0xDFFF;
      if (high) {
        expect(i + 1, lessThan(rules.length), reason: '高位代理项必须在末尾之前');
        final int next = rules.codeUnitAt(i + 1);
        expect(
          next >= 0xDC00 && next <= 0xDFFF,
          isTrue,
          reason: '高位代理项后必须紧跟低位代理项（位置 $i）',
        );
      } else {
        expect(low, isFalse, reason: '不得出现没有配对的低位代理项（位置 $i）');
      }
    }
    expect(rules, contains('AB'));
  });

  test('全局规则排在所有工作区规则之后，并标明来源', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '工作区规则');
    final String global = rule(
      Directory(p.join(base.path, 'pi')),
      'AGENTS.md',
      '全局规则正文',
    ).path;
    final String rules = await loadProjectRules(
      workspace.path,
      globalRulesPath: global,
    );
    expect(rules, contains('工作区规则'));
    expect(rules, contains('全局规则正文'));
    expect(rules, contains('Pi global rules'));
    expect(
      rules.indexOf('工作区规则') < rules.indexOf('全局规则正文'),
      isTrue,
      reason: '全局规则是最宽泛的一层，必须排在工作区规则之后',
    );
  });

  test('没有工作区规则时只下发全局规则', () async {
    final Directory workspace = Directory(p.join(base.path, 'empty'))
      ..createSync();
    final String global = rule(
      Directory(p.join(base.path, 'pi')),
      'AGENTS.md',
      '仅全局',
    ).path;
    final String rules = await loadProjectRules(
      workspace.path,
      globalRulesPath: global,
    );
    expect(rules, contains('仅全局'));
    expect(rules, contains('global rules'));
  });

  test('全局规则与工作区规则内容相同时不重复写入', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '相同内容');
    final String global = rule(
      Directory(p.join(base.path, 'pi')),
      'AGENTS.md',
      '相同内容',
    ).path;
    final String rules = await loadProjectRules(
      workspace.path,
      globalRulesPath: global,
    );
    expect(
      '相同内容'.allMatches(rules).length,
      1,
      reason: '同一条规则不应因重复来源下发两遍',
    );
  });

  test('全局规则路径不存在时不报错', () async {
    final Directory workspace = Directory(p.join(base.path, 'workspace'))
      ..createSync();
    rule(workspace, 'AGENTS.md', '工作区规则');
    final String rules = await loadProjectRules(
      workspace.path,
      globalRulesPath: p.join(base.path, 'missing', 'AGENTS.md'),
    );
    expect(rules, contains('工作区规则'));
    expect(rules.contains('Pi global rules'), isFalse);
  });
}
