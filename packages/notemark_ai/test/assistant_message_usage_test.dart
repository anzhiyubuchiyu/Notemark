import 'package:test/test.dart';
import 'package:notemark_ai/notemark_ai.dart';

/// 助手消息的用量字段：非缓存输入、缓存命中与缓存写入需要分别保存并可序列化，
/// 侧栏据此还原真实上下文总量（prompt + cached + cacheWrite）与缓存命中率。
void main() {
  const AssistantMessage message = AssistantMessage(
    role: AssistantRole.assistant,
    content: '回答',
    promptTokens: 100,
    completionTokens: 20,
    cachedTokens: 40,
    cacheWriteTokens: 10,
  );

  test('toJson/fromJson 往返保留缓存命中与缓存写入', () {
    final AssistantMessage decoded = AssistantMessage.fromJson(message.toJson());
    expect(decoded.promptTokens, 100);
    expect(decoded.completionTokens, 20);
    expect(decoded.cachedTokens, 40);
    expect(decoded.cacheWriteTokens, 10);
    // 上下文总量 = 非缓存输入 + 缓存读 + 缓存写
    expect(
      decoded.promptTokens + decoded.cachedTokens + decoded.cacheWriteTokens,
      150,
    );
  });

  test('旧消息缺少新字段时缓存计数按 0 读出，向后兼容', () {
    final AssistantMessage decoded = AssistantMessage.fromJson(
      <String, dynamic>{
        'role': 'assistant',
        'content': '旧回答',
        'promptTokens': 50,
        'completionTokens': 5,
      },
    );
    expect(decoded.cachedTokens, 0);
    expect(decoded.cacheWriteTokens, 0);
  });

  test('copyWith 只改内容时不丢缓存计数', () {
    final AssistantMessage copy = message.copyWith(content: '新回答');
    expect(copy.content, '新回答');
    expect(copy.cachedTokens, 40);
    expect(copy.cacheWriteTokens, 10);
  });
}
