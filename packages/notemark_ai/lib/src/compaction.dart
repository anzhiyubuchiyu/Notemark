/// 一次手动上下文压缩的结果，供界面展示压缩收益。
///
/// 运行上下文由 Pi 会话文件持有；本类型不携带 Dart 侧摘要，也不改动历史记录。
class AssistantPiCompaction {
  const AssistantPiCompaction({
    required this.conversationId,
    required this.compacted,
    this.cancelled = false,
    this.tokensBefore = 0,
    this.tokensAfter = 0,
    this.automatic = false,
    this.error,
  });

  final String conversationId;

  /// 是否实际完成压缩。
  final bool compacted;

  /// 是否由用户中途停止；取消不是失败。
  final bool cancelled;

  /// 压缩前上下文 Token 数。
  final int tokensBefore;

  /// 压缩后上下文 Token 数。
  final int tokensAfter;

  /// 是否由 Pi 在运行中自动触发；用于回执文案区分手动/自动压缩。
  final bool automatic;

  /// 失败原因；成功或取消时为 null。
  final String? error;

  String get _verb => automatic ? '上下文已自动压缩' : '上下文已压缩';

  /// 未产生压缩（例如没有可压缩历史）时的说明。
  String? get summaryLabel =>
      compacted ? '$_verb：${_formatTokens(tokensBefore)} → '
                '${_formatTokens(tokensAfter)} Token' : null;

  /// 压缩回执正文：作为一条会话级提示落库，用户之后仍能在会话里看到。
  String get receipt {
    if (!compacted) return '';
    return '$_verb：${_formatTokens(tokensBefore)} → '
        '${_formatTokens(tokensAfter)} Token。'
        '聊天记录仍保留在本会话中，可随时回看；后续回复基于压缩后的上下文继续。';
  }

  /// 上下文 Token 数的简写：十万级用 k，百万级用 M。
  static String _formatTokens(int value) {
    if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
    if (value >= 1000) return '${(value / 1000).toStringAsFixed(1)}k';
    return '$value';
  }
}

/// 把 Pi 与 worker 的压缩错误翻译成面向用户的提示。
///
/// 无法识别的错误保留原文；空错误归为「压缩未完成」。
String describeCompactionError(String? raw) {
  final String text = (raw ?? '')
      .trim()
      .replaceFirst(RegExp(r'^AssistantChatException:\s*'), '');
  if (text.isEmpty) return '压缩未完成。';
  if (text.contains('Nothing to compact')) return '上下文还很小，暂不需要压缩。';
  if (text.contains('Already compacted')) return '当前上下文已经压缩过，无需重复压缩。';
  if (text.contains('No model selected') ||
      text.contains('No model') ||
      text.contains('缺少模型标识')) {
    return '尚未选择模型，无法压缩。';
  }
  if (text.contains('没有可压缩的上下文')) return '当前会话还没有可压缩的上下文。';
  if (text.contains('Compaction cancelled')) return '已取消压缩。';
  return text;
}