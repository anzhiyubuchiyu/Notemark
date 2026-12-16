import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

const AssistantConversation _conversation = AssistantConversation(
  id: 'c1',
  title: '测试会话',
  createdMs: 1000,
  updatedMs: 2000,
);

const List<AssistantMessage> _messages = <AssistantMessage>[
  AssistantMessage(
    role: AssistantRole.user,
    content: '你好',
    createdMs: 1001,
  ),
  AssistantMessage(
    role: AssistantRole.assistant,
    content: '你好，有什么可以帮你？',
    reasoning: '先打招呼',
    model: 'test-model',
    createdMs: 1002,
    promptTokens: 2,
    completionTokens: 4,
    toolCalls: <AssistantToolCall>[
      AssistantToolCall(id: 'call_1', name: 'read_document', argumentsJson: '{}'),
    ],
  ),
  AssistantMessage(
    role: AssistantRole.system,
    content: '历史上文摘要（仅供参考，原始记录可回查）：摘要',
    isSummary: true,
    createdMs: 1003,
  ),
];

void main() {
  test('会话副本保留项目标识，并可显式覆盖', () {
    const AssistantConversation scoped = AssistantConversation(
      id: 'c2',
      title: '项目会话',
      createdMs: 1,
      updatedMs: 2,
      projectId: 'p1',
    );
    expect(scoped.copyWith(title: '改名').projectId, 'p1');
    expect(scoped.copyWith(projectId: 'p2').projectId, 'p2');
    expect(scoped.projectId, 'p1');
  });

  test('JSONL 往返保持会话与消息字段', () {
    final String encoded = AssistantConversationJsonlCodec.encode(
      _conversation,
      _messages,
    );
    expect(encoded, contains('"type":"conversation"'));
    expect(encoded, contains('"type":"notice"'));
    expect(encoded, contains(assistantExportPrivacyNotice));

    final AssistantConversationExport decoded =
        AssistantConversationJsonlCodec.decode(encoded);
    expect(decoded.conversation.id, 'c1');
    expect(decoded.conversation.title, '测试会话');
    expect(decoded.messages, hasLength(3));
    expect(decoded.messages[1].reasoning, '先打招呼');
    expect(decoded.messages[1].toolCalls.single.name, 'read_document');
    expect(decoded.messages[2].isSummary, isTrue);
    expect(decoded.messages[2].content, contains('历史上文摘要'));
  });

  test('JSONL 缺少会话头时抛出格式错误', () {
    expect(
      () => AssistantConversationJsonlCodec.decode('{"type":"message"}\n'),
      throwsA(isA<FormatException>()),
    );
  });

  test('Markdown 导出包含角色、思考与隐私声明', () {
    final String markdown = AssistantConversationMarkdownCodec.encode(
      _conversation,
      _messages,
    );
    expect(markdown, startsWith('# 测试会话'));
    expect(markdown, contains('## 用户'));
    expect(markdown, contains('## 助手'));
    expect(markdown, contains('## 系统'));
    expect(markdown, contains('> 思考：先打招呼'));
    expect(markdown, contains('> 调用工具：read_document'));
    expect(markdown, contains(assistantExportPrivacyNotice));
  });

  test('Markdown 导出对空正文给出占位', () {
    final String markdown = AssistantConversationMarkdownCodec.encode(
      _conversation,
      const <AssistantMessage>[
        AssistantMessage(role: AssistantRole.assistant, content: ''),
      ],
    );
    expect(markdown, contains('（空）'));
  });

  test('上下文压缩回执是系统提示：往返保留标记且不进历史种子', () {
    const AssistantMessage notice = AssistantMessage(
      role: AssistantRole.system,
      content: '上下文已压缩：12.0k → 2.0k Token。',
      createdMs: 1004,
      isCompactionNotice: true,
    );
    final AssistantMessage restored = AssistantMessage.fromJson(notice.toJson());
    expect(restored.isCompactionNotice, isTrue);
    expect(restored.role, AssistantRole.system);
    expect(
      const AssistantSeedHistory().normalize(<AssistantMessage>[
        ..._messages,
        notice,
      ]).any((AssistantMessage message) => message.isCompactionNotice),
      isFalse,
      reason: '压缩回执不是模型说过的话，重建上下文时不能种进去',
    );
  });

  test('运行失败提示是系统提示：往返保留标记且不进历史种子', () {
    const AssistantMessage notice = AssistantMessage(
      role: AssistantRole.system,
      content: '连接失败：401 Unauthorized',
      createdMs: 1005,
      isErrorNotice: true,
    );
    final AssistantMessage restored = AssistantMessage.fromJson(notice.toJson());
    expect(restored.isErrorNotice, isTrue);
    expect(restored.role, AssistantRole.system);
    expect(
      const AssistantSeedHistory().normalize(<AssistantMessage>[
        ..._messages,
        notice,
      ]).any((AssistantMessage message) => message.isErrorNotice),
      isFalse,
      reason: '失败提示不是模型回复，重建上下文时不能种进去',
    );
  });

  test('压缩结果按 k/M 简写展示压缩前后上下文规模', () {
    const AssistantPiCompaction compaction = AssistantPiCompaction(
      conversationId: 'c1',
      compacted: true,
      tokensBefore: 123456,
      tokensAfter: 2100,
    );
    expect(compaction.summaryLabel, '上下文已压缩：123.5k → 2.1k Token');
    expect(compaction.receipt, contains('123.5k → 2.1k Token'));
    expect(compaction.receipt, contains('聊天记录仍保留'));
    const AssistantPiCompaction cancelled = AssistantPiCompaction(
      conversationId: 'c1',
      compacted: false,
      cancelled: true,
    );
    expect(cancelled.receipt, isEmpty);
    expect(cancelled.error, isNull);
  });

  test('自动压缩回执标明来源，与手动压缩同款展示压缩收益', () {
    const AssistantPiCompaction auto = AssistantPiCompaction(
      conversationId: 'c1',
      compacted: true,
      automatic: true,
      tokensBefore: 123456,
      tokensAfter: 2100,
    );
    expect(auto.summaryLabel, '上下文已自动压缩：123.5k → 2.1k Token');
    expect(auto.receipt, contains('上下文已自动压缩'));
    expect(auto.receipt, contains('123.5k → 2.1k Token'));
    expect(auto.receipt, contains('聊天记录仍保留'));
  });
}