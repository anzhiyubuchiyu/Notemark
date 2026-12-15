import 'dart:convert';

import 'models.dart';

/// 会话导出结果。
class AssistantConversationExport {
  const AssistantConversationExport({
    required this.conversation,
    required this.messages,
  });

  final AssistantConversation conversation;
  final List<AssistantMessage> messages;
}

/// 会话导出隐私声明。
const String assistantExportPrivacyNotice =
    '导出文件未加密。会话正文、工具输出、服务地址、提示词和自定义字段也可能包含隐私，请勿公开分享。';

/// JSONL 会话编解码：首行为会话头，其后为逐条消息，末行为隐私声明。
class AssistantConversationJsonlCodec {
  const AssistantConversationJsonlCodec._();

  static String encode(
    AssistantConversation conversation,
    List<AssistantMessage> messages,
  ) {
    final List<String> lines = <String>[
      jsonEncode(<String, dynamic>{
        'type': 'conversation',
        'conversation': conversation.toJson(),
      }),
      for (final AssistantMessage message in messages)
        jsonEncode(<String, dynamic>{
          'type': 'message',
          'message': message.toJson(),
        }),
      jsonEncode(<String, dynamic>{
        'type': 'notice',
        'text': assistantExportPrivacyNotice,
      }),
    ];
    return '${lines.join('\n')}\n';
  }

  static AssistantConversationExport decode(String source) {
    AssistantConversation? conversation;
    final List<AssistantMessage> messages = <AssistantMessage>[];
    for (final String line in source.split('\n')) {
      final String trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final Object? decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) {
        continue;
      }
      final Object? type = decoded['type'];
      if (type == 'conversation') {
        final Object? raw = decoded['conversation'];
        if (raw is Map<String, dynamic>) {
          conversation = AssistantConversation.fromJson(raw);
        }
      } else if (type == 'message') {
        final Object? raw = decoded['message'];
        if (raw is Map<String, dynamic>) {
          messages.add(AssistantMessage.fromJson(raw));
        }
      }
    }
    if (conversation == null) {
      throw const FormatException('JSONL 会话文件缺少会话头。');
    }
    return AssistantConversationExport(
      conversation: conversation,
      messages: messages,
    );
  }
}

/// Markdown 会话编解码：正文按角色分节，思考与工具调用作为引用块。
class AssistantConversationMarkdownCodec {
  const AssistantConversationMarkdownCodec._();

  static String encode(
    AssistantConversation conversation,
    List<AssistantMessage> messages,
  ) {
    final StringBuffer buffer = StringBuffer()
      ..writeln('# ${conversation.title}')
      ..writeln()
      ..writeln('- 会话 ID：${conversation.id}')
      ..writeln('- 创建时间：${_iso(conversation.createdMs)}')
      ..writeln('- 更新时间：${_iso(conversation.updatedMs)}')
      ..writeln();
    for (final AssistantMessage message in messages) {
      buffer
        ..writeln('## ${_roleLabel(message.role)}')
        ..writeln();
      if (message.reasoning.isNotEmpty) {
        buffer
          ..writeln('> 思考：${_inline(message.reasoning)}')
          ..writeln();
      }
      if (message.toolCalls.isNotEmpty) {
        buffer
          ..writeln(
            '> 调用工具：${message.toolCalls.map((AssistantToolCall call) => call.name).join('、')}',
          )
          ..writeln();
      }
      buffer
        ..writeln(message.content.isEmpty ? '（空）' : message.content)
        ..writeln();
    }
    buffer
      ..writeln('---')
      ..writeln()
      ..writeln(assistantExportPrivacyNotice)
      ..writeln();
    return buffer.toString();
  }

  static String _roleLabel(AssistantRole role) => switch (role) {
    AssistantRole.system => '系统',
    AssistantRole.user => '用户',
    AssistantRole.assistant => '助手',
    AssistantRole.tool => '工具',
  };

  static String _inline(String value) => value.replaceAll('\n', ' ').trim();

  static String _iso(int milliseconds) {
    if (milliseconds <= 0) {
      return '—';
    }
    return DateTime.fromMillisecondsSinceEpoch(milliseconds).toIso8601String();
  }
}
