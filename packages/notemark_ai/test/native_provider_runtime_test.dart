import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

class _ReplacementGateway implements AssistantChatGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      Stream<ChatChunk>.fromIterable(const <ChatChunk>[
        ChatChunk(text: '待替换'),
        ChatChunk(textReplacement: ''),
        ChatChunk(text: '正确文本'),
        ChatChunk(
          toolName: 'Read',
          toolCallId: 'native1',
          toolArguments: '{}',
          toolResult: '已读取',
          toolStatus: 'completed',
        ),
        ChatChunk(done: true),
      ]);
  @override
  Future<void> close() async {}
}
void main() {
  test('文本替换清空旧答案且原生工具活动不进入本机执行', () async {
    final List<ChatChunk> chunks = await _ReplacementGateway()
        .stream(
          const ChatRequest(
            model: 'fixture',
            messages: <AssistantMessage>[
              AssistantMessage(role: AssistantRole.user, content: '继续'),
            ],
          ),
        )
        .toList();
    // 文本替换通过 textReplacement 交给上层覆盖，不会与旧文本拼接。
    expect(
      chunks
          .where((ChatChunk value) => value.textReplacement != null)
          .single
          .textReplacement,
      '',
    );
    // 原生工具活动只作为事件上报，不产生可执行的工具调用。
    expect(chunks.expand((ChatChunk chunk) => chunk.toolCalls), isEmpty);
    expect(
      chunks
          .where((ChatChunk value) => value.toolName == 'Read')
          .single
          .toolResult,
      '已读取',
    );
  });
  test('原生签名与检索块随消息原样往返', () {
    const AssistantMessage plain = AssistantMessage(
      role: AssistantRole.assistant,
      content: '正文',
    );
    final AssistantMessage signed = plain.copyWith(
      providerMetadata: <String, dynamic>{
        'anthropicContent': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'thinking',
            'thinking': '推理',
            'signature': List<String>.filled(2048, 's').join(),
          },
        ],
      },
    );
    final AssistantMessage restored = AssistantMessage.fromJson(
      jsonDecode(signed.encode()) as Map<String, dynamic>,
    );
    expect(
      (restored.providerMetadata['anthropicContent'] as List).single['signature'],
      List<String>.filled(2048, 's').join(),
    );
    expect(
      signed.copyWith(
        toolCalls: const <AssistantToolCall>[
          AssistantToolCall(id: 'a', name: 'read_file', argumentsJson: '{}'),
        ],
      ).toolCalls.single.name,
      'read_file',
    );
  });
}
