import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('失败文案按退出码改成可读状态，不再标记失败', () {
    expect(
      commandToolStatus('工具失败：bash', '检查完成\nCommand exited with code 1'),
      '工具退出码 1：bash',
    );
    expect(
      commandToolStatus('工具失败：powershell', 'Command exited with code 2'),
      '工具退出码 2：powershell',
    );
  });

  test('退出码 0 与非命令输出保持原状态', () {
    expect(
      commandToolStatus('工具失败：bash', 'Command exited with code 0'),
      '工具失败：bash',
    );
    expect(commandToolStatus('工具失败：bash', '没有退出码的失败'), '工具失败：bash');
    expect(
      commandToolStatus('工具完成：bash', 'Command exited with code 1'),
      '工具完成：bash',
    );
    expect(commandToolStatus('', ''), '');
  });

  test('终端只确认输入已发送，拒绝和缺少回执时不会显示成功', () {
    const status = '工具完成：terminal_send';
    expect(
      commandToolStatus(status, '{"ok":true,"input_sent":true}'),
      '输入已发送 · 命令结果未确认',
    );
    expect(commandToolStatus(status, '{"ok":false}'), '输入未发送');
    const partialStatus = '输入仅部分发送 · 请先检查终端';
    expect(
      commandToolStatus(status, '{"ok":false,"input_partial":true}'),
      partialStatus,
    );
    expect(isFailedToolStatus(partialStatus), isTrue);
    expect(commandToolStatus(status, ''), '输入结果未确认');
    expect(commandToolStatus('工具失败：terminal_send', ''), '工具失败：terminal_send');
  });

  test('退出码解析只认命令退出提示', () {
    expect(commandExitCode('a\nCommand exited with code 127\nb'), 127);
    expect(commandExitCode('Command exited with code abc'), isNull);
    expect(commandExitCode('普通输出'), isNull);
    expect(commandExitCode('输出\n[exit code: 3]'), 3);
  });

  test('系统提示词约定说明非零退出码不等于失败', () {
    expect(commandToolInstruction, contains('non-zero exit code does not necessarily mean a command failed'));
    expect(commandToolInstruction, contains('read the output and exit code first'));
    expect(commandToolInstruction, contains('Treat cancelled or interrupted commands as terminated'));
  });
}
