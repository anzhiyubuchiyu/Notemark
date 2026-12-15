import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/external_link_launcher.dart';

void main() {
  test('允许的协议交给系统打开', () async {
    final List<List<String>> commands = <List<String>>[];
    final ExternalLinkLauncher launcher = ExternalLinkLauncher(
      runner: (List<String> command) async {
        commands.add(command);
        return ProcessResult(1, 0, '', '');
      },
    );

    await launcher.open(Uri.parse('https://example.test/docs'));
    await launcher.open(Uri.parse('mailto:someone@example.test'));
    await launcher.open(Uri.file('C:/data/report.pdf'));

    expect(commands, hasLength(3));
    expect(commands.first.take(3), <String>['cmd', '/c', 'start']);
    expect(commands.first.last, 'https://example.test/docs');
  });

  test('拒绝未知协议', () async {
    final ExternalLinkLauncher launcher = ExternalLinkLauncher(
      runner: (List<String> command) async => ProcessResult(1, 0, '', ''),
    );
    await expectLater(
      launcher.open(Uri.parse('javascript:alert(1)')),
      throwsArgumentError,
    );
  });

  test('系统命令失败时抛出状态错误', () async {
    final ExternalLinkLauncher launcher = ExternalLinkLauncher(
      runner: (List<String> command) async => ProcessResult(1, 3, '', ''),
    );
    await expectLater(
      launcher.open(Uri.parse('https://example.test')),
      throwsStateError,
    );
  });
}
