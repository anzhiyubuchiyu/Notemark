import 'command_tool_status.dart';

/// 一次工具调用的活动记录。
class AssistantActivity {
  const AssistantActivity({
    required this.toolName,
    required this.toolCallId,
    this.parentToolCallId = '',
    this.argumentsJson = '',
    this.result = '',
    this.status = '',
    this.elapsedMs = 0,
  });

  final String toolName;
  final String toolCallId;
  final String parentToolCallId;
  bool get isTerminalStep =>
      parentToolCallId.isNotEmpty && toolName.startsWith('terminal_');

  final String argumentsJson;
  final String result;
  final String status;
  final int elapsedMs;

  /// 仅用于对话展示；嵌套调用不是模型另外发起的工具请求。
  Map<String, dynamic> toTerminalStep() => {
    'toolName': toolName,
    'toolCallId': toolCallId,
    'parentToolCallId': parentToolCallId,
    'toolArguments': argumentsJson,
    'toolResult': result,
    'toolStatus': status,
    'elapsedMs': elapsedMs,
  };

  static Iterable<AssistantActivity> terminalSteps(Object? steps) sync* {
    if (steps is! List) return;
    for (final step in steps) {
      if (step is! Map) continue;
      final result = step['toolResult']?.toString() ?? '';
      final activity = AssistantActivity(
        toolCallId: step['toolCallId']?.toString() ?? '',
        parentToolCallId: step['parentToolCallId']?.toString() ?? '',
        toolName: step['toolName']?.toString() ?? '',
        argumentsJson: step['toolArguments']?.toString() ?? '',
        result: result,
        status: commandToolStatus(step['toolStatus']?.toString() ?? '', result),
        elapsedMs: step['elapsedMs'] is int ? step['elapsedMs'] as int : 0,
      );
      if (activity.isTerminalStep && activity.toolCallId.isNotEmpty) {
        yield activity;
      }
    }
  }

  static bool isTerminalStatus(String status) =>
      status.startsWith('工具完成') ||
      status.startsWith('工具失败') ||
      status.startsWith('工具退出码') ||
      status.startsWith('工具取消') ||
      status.startsWith('工具中止');

  bool get finished => result.isNotEmpty || isTerminalStatus(status);

  AssistantActivity copyWith({
    String? toolName,
    String? argumentsJson,
    String? result,
    String? status,
    int? elapsedMs,
  }) => AssistantActivity(
    toolName: toolName ?? this.toolName,
    toolCallId: toolCallId,
    parentToolCallId: parentToolCallId,
    argumentsJson: argumentsJson ?? this.argumentsJson,
    result: result ?? this.result,
    status: status ?? this.status,
    elapsedMs: elapsedMs ?? this.elapsedMs,
  );
}
