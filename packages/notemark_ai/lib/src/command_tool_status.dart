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
    'A non-zero exit code does not necessarily mean a command failed; read the output and exit code first. '
    'Treat cancelled or interrupted commands as terminated and do not retry automatically.';

/// 工作区文件的读写约定。
const String fileReadInstruction = 'Use read to read files; read large files in chunks.';
const String fileWriteInstruction = 'Read an existing file before overwriting it, and prefer targeted edits.';
const String fileEditInstruction = 'Read a file before editing. edit targets must match uniquely; otherwise relocate.';
const String fileFindInstruction = 'Use find to locate files by path.';
const String fileGrepInstruction = 'Use grep to search files by content.';

/// 只对会结算并通知的异步工作使用此等待策略。
const String waitPolicyInstruction =
    'Continue independent work when available. Use a single bounded blocking wait only when you must have the result in this turn. '
    'Otherwise, or after a timeout, state what you are waiting for and end this turn to await notification; do not poll status or report completion.';

/// 一次性后台任务与持久终端的统一策略。
const String backgroundExecutionInstruction =
    'Run short non-interactive commands directly; use background jobs for long commands (settled on exit). '
    'Use a persistent terminal when stdin, TUI, REPL, or preserved shell state is needed. '
    'terminal_send only confirms input; no new terminal output does not mean the command finished. Return to the shell from pagers or interactive prompts before sending the next command. '
    'Use a one-off command or job_start when you need an exit code. Verify prerequisites separately before deleting or overwriting. '
    'After user takeover, stay read-only, pause related actions, wait for user instructions, and do not repeatedly reopen. Do not enter passwords, verification codes, or keys on the user\'s behalf.';

/// 多步骤工作与等待策略共用本轮的完成判据。
const String autonomousWorkInstruction =
    'Before multi-step edits, list verifiable steps (goal/scope/risks/verification) and keep advancing actionable items.';
