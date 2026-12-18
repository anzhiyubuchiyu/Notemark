/// 内置命令工具退出码的宿主侧解读。
///
/// Pi 用退出码判定工具成败，但非零退出码不一定等于失败。宿主只调整界面
/// 文案与系统提示词约定，不改变 Pi 的 `isError` 语义或工具输出正文。
library;

import 'dart:convert';

/// 从命令输出里取出退出码；没有匹配时返回 null。
int? commandExitCode(String result) {
  final Match? match =
      RegExp(r'Command exited with code (\d+)').firstMatch(result) ??
      RegExp(r'\[exit code: (\d+)\]').firstMatch(result);
  if (match == null) return null;
  return int.tryParse(match.group(1) ?? '');
}

/// 终端回执只能确认这次写入，单条命令的退出状态需要另行确认。
String terminalSendStatus(String result) {
  try {
    final receipt = jsonDecode(result);
    if (receipt is Map) {
      if (receipt['input_partial'] == true) return '输入仅部分发送 · 请先检查终端';
      if (receipt['ok'] == false || receipt['input_sent'] == false) {
        return '输入未发送';
      }
      if (receipt['input_sent'] == true || receipt['ok'] == true) {
        return '输入已发送 · 命令结果未确认';
      }
    }
  } on FormatException {
    // 屏幕文本可能被裁剪，无法从中确认是否写入。
  }
  return '输入结果未确认';
}

/// 工具详情和分析步骤共用错误标记。
bool isFailedToolStatus(String status) =>
    status.contains('失败') || status == '输入未发送' || status.startsWith('输入仅部分发送');

/// 终端写入和一次性命令使用不同的结果文案。
String commandToolStatus(String status, String result) {
  if (status == '工具完成：terminal_send') return terminalSendStatus(result);
  if (!status.startsWith('工具失败')) return status;
  final int? code = commandExitCode(result);
  if (code == null || code == 0) return status;
  final String name = status.replaceFirst('工具失败：', '').trim();
  return '工具退出码 $code${name.isEmpty ? '' : '：$name'}';
}

/// 命令执行结果的解释规则。
const String commandToolInstruction =
    '命令非零退出码不一定表示失败，先读输出和退出码。取消或中断的命令按终止处理，不自动重试。';

/// 工作区文件的读写约定。
const String fileReadInstruction = '使用 read 读文件，大文件分段读取。';
const String fileWriteInstruction = '覆盖已有文件前先用 read 核对，优先局部编辑。';
const String fileEditInstruction = '编辑文件前先 read。edit 目标须唯一命中，否则重新定位。';
const String fileFindInstruction = '文件按路径用 find。';
const String fileGrepInstruction = '文件按内容用 grep。';

/// 只对会结算并通知的异步工作使用此等待策略。
const String waitPolicyInstruction =
    '有独立工作就继续做。仅当本轮必须拿到结果时，才用一次带超时的阻塞等待。'
    '否则或超时后说明等待对象并结束本轮，等通知唤醒，不轮询状态，不报完成。';

/// 一次性后台任务与持久终端的统一策略。
const String backgroundExecutionInstruction =
    '非交互短命令直接执行，耗时命令使用后台任务，任务退出即结算。'
    '需要 stdin、TUI、REPL 或保持 shell 状态时用持久终端。'
    'terminal_send 只确认输入，终端没有新输出不代表命令结束。遇到分页器或等待输入的程序，先确认已回到 shell 再发下一条命令。'
    '需要退出码时用一次性命令或 job_start。删除、覆盖前单独核实前置步骤。'
    '用户接管后只读，暂停相关操作等用户指示，不要反复重开。不代输密码、验证码或密钥。';

/// 多步骤工作与等待策略共用本轮的完成判据。
const String autonomousWorkInstruction =
    '多步骤任务修改前先列可验证步骤，覆盖目标、范围、风险和验证，持续推进可做的工作。';
