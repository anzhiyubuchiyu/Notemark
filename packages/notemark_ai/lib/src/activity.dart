/// 一次工具调用的活动记录。
class AssistantActivity {
  const AssistantActivity({
    required this.toolName,
    required this.toolCallId,
    this.argumentsJson = '',
    this.result = '',
    this.status = '',
    this.elapsedMs = 0,
  });

  final String toolName;
  final String toolCallId;
  final String argumentsJson;
  final String result;
  final String status;
  final int elapsedMs;

  bool get finished => result.isNotEmpty || status.startsWith('工具完成');

  AssistantActivity copyWith({
    String? toolName,
    String? argumentsJson,
    String? result,
    String? status,
    int? elapsedMs,
  }) => AssistantActivity(
    toolName: toolName ?? this.toolName,
    toolCallId: toolCallId,
    argumentsJson: argumentsJson ?? this.argumentsJson,
    result: result ?? this.result,
    status: status ?? this.status,
    elapsedMs: elapsedMs ?? this.elapsedMs,
  );
}
