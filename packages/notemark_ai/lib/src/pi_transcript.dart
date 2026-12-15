import 'dart:convert';

import 'models.dart';

/// 将 Pi 持久会话中的对话消息还原为应用使用的消息格式。
class AssistantPiTranscript {
  const AssistantPiTranscript._();

  static List<AssistantMessage> decode(String source) {
    final List<AssistantMessage> result = <AssistantMessage>[];
    for (final String line in const LineSplitter().convert(source)) {
      if (line.trim().isEmpty) continue;
      final Map<String, dynamic> entry =
          jsonDecode(line) as Map<String, dynamic>;
      if (entry['type'] != 'message') continue;
      final Map<String, dynamic> message = Map<String, dynamic>.from(
        entry['message'] as Map,
      );
      final String role = message['role'] as String? ?? '';
      if (!const <String>{'user', 'assistant', 'toolResult'}.contains(role)) {
        continue;
      }
      final dynamic content = message['content'];
      final List<Map<String, dynamic>> blocks = <Map<String, dynamic>>[
        for (final dynamic block
            in content is List ? content : const <dynamic>[])
          if (block is Map) Map<String, dynamic>.from(block),
      ];
      final Map<String, dynamic> usage = Map<String, dynamic>.from(
        message['usage'] as Map? ?? const <String, dynamic>{},
      );
      result.add(
        AssistantMessage(
          role: role == 'toolResult'
              ? AssistantRole.tool
              : AssistantRole.fromWire(role),
          content: content is String
              ? content
              : blocks
                    .where((block) => block['type'] == 'text')
                    .map((block) => block['text'] as String? ?? '')
                    .join('\n'),
          reasoning: blocks
              .where((block) => block['type'] == 'thinking')
              .map((block) => block['thinking'] as String? ?? '')
              .join('\n'),
          toolCalls: <AssistantToolCall>[
            for (final block in blocks.where(
              (block) => block['type'] == 'toolCall',
            ))
              AssistantToolCall(
                id: block['id'] as String? ?? '',
                name: block['name'] as String? ?? '',
                argumentsJson: jsonEncode(
                  block['arguments'] ?? <String, dynamic>{},
                ),
              ),
          ],
          toolCallId: message['toolCallId'] as String? ?? '',
          toolName: message['toolName'] as String? ?? '',
          model: message['model'] as String? ?? '',
          createdMs:
              (message['timestamp'] as num?)?.toInt() ??
              DateTime.tryParse(
                entry['timestamp'] as String? ?? '',
              )?.millisecondsSinceEpoch ??
              0,
          promptTokens: (usage['input'] as num?)?.toInt() ?? 0,
          completionTokens: (usage['output'] as num?)?.toInt() ?? 0,
        ),
      );
    }
    return result;
  }
}
