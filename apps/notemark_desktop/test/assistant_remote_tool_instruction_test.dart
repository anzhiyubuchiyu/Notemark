import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';

void main() {
  test('后台任务与终端策略覆盖用途、结算和用户接管', () {
    for (final String expected in <String>[
      '后台任务',
      '持久终端',
      '后台任务（退出即结算）',
      '用户接管后只读',
      '终端无新输出不代表命令结束',
    ]) {
      expect(
        backgroundExecutionInstruction,
        contains(expected),
        reason: '缺少 $expected',
      );
    }
    expect(backgroundExecutionInstruction, contains('密码'));
  });

  test('命令策略与后台执行策略分离', () {
    expect(commandToolInstruction, isNot(contains('终端')));
    expect(commandToolInstruction, isNot(contains('后台任务')));
    expect(
      commandToolInstruction,
      isNot(equals(backgroundExecutionInstruction)),
    );
  });
}
