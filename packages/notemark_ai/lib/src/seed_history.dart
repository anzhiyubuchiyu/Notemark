import 'models.dart';

/// 历史种子规范化。
///
/// Pi 会话文件是运行上下文权威；本类只决定“首次建立 Pi 会话时”能种入哪些历史：
/// - 只取最后一次清空上下文之后的历史；
/// - 旧摘要记录之前的原始消息不再展开，只保留摘要本身。
///
/// 仅在 Pi 侧尚无会话文件时使用，不参与后续轮次的上下文重建。
class AssistantSeedHistory {
  const AssistantSeedHistory();

  /// 规范化用于首次种入 Pi 会话的历史。
  ///
  /// 引导（[AssistantMessage.isSteer]）是用户真实发出的一次输入，属于会话历史：
  /// 它与普通用户消息一样参与历史种子与本轮输入判定，界面只是用专用样式区分。
  List<AssistantMessage> normalize(List<AssistantMessage> messages) {
    final int resetIndex = messages.lastIndexWhere(
      (AssistantMessage message) => message.isContextReset,
    );
    // 清空上下文之前的内容已不在运行上下文中。
    final List<AssistantMessage> scoped = resetIndex < 0
        ? messages
        : messages.sublist(resetIndex + 1);
    final int summaryIndex = scoped.lastIndexWhere(
      (AssistantMessage message) => message.isSummary,
    );
    // 摘要之前的原始消息已折叠进摘要，不再重新展开。
    final List<AssistantMessage> effective = summaryIndex < 0
        ? scoped
        : scoped.sublist(summaryIndex);
    return <AssistantMessage>[
      for (final AssistantMessage message in effective)
        if (message.role != AssistantRole.system) message,
    ];
  }

  /// 本轮新用户输入：规范化历史中最后一条用户消息。
  AssistantMessage? inputOf(List<AssistantMessage> messages) {
    for (final AssistantMessage message in normalize(messages).reversed) {
      if (message.role == AssistantRole.user) return message;
    }
    return null;
  }
}
