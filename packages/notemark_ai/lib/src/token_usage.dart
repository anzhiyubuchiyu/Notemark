import 'models.dart';

/// Token 用量汇总。
///
/// [promptTokens] 与 [completionTokens] 是供应商上报的计费口径输入/输出；
/// [cachedTokens] 与 [cacheWriteTokens] 是上游提示缓存的命中与写入，未上报缓存的
/// 供应商恒为 0。上下文真实规模见 [contextTokens]。
class AssistantTokenUsage {
  const AssistantTokenUsage({
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.cachedTokens = 0,
    this.cacheWriteTokens = 0,
    this.requests = 0,
  });

  final int promptTokens;
  final int completionTokens;

  /// 本次请求中命中上游提示缓存（KV cache）的输入 token。
  final int cachedTokens;

  /// 本次请求中写入上游提示缓存（cache creation）的输入 token。
  final int cacheWriteTokens;

  /// 产生用量的助手消息条数。
  final int requests;

  /// 计费口径的输入 + 输出 token；不含缓存命中与缓存写入。
  int get totalTokens => promptTokens + completionTokens;

  /// 真实上下文输入规模：非缓存输入 + 缓存命中 + 缓存写入。
  int get contextTokens => promptTokens + cachedTokens + cacheWriteTokens;

  /// 缓存命中占全部输入 token 的比例。
  ///
  /// 没有输入 token 时返回 0；未上报缓存的供应商同样为 0。
  double get cacheHitRate =>
      contextTokens <= 0 ? 0 : cachedTokens / contextTokens;

  /// 平均每次请求的计费 token 数。
  double get averageTokensPerRequest =>
      requests <= 0 ? 0 : totalTokens / requests;

  /// 从助手消息聚合；缺少用量的消息不计入。
  factory AssistantTokenUsage.fromMessages(
    Iterable<AssistantMessage> messages,
  ) {
    var prompt = 0;
    var completion = 0;
    var cached = 0;
    var cacheWrite = 0;
    var requests = 0;
    for (final AssistantMessage message in messages) {
      if (message.promptTokens <= 0 &&
          message.completionTokens <= 0 &&
          message.cachedTokens <= 0 &&
          message.cacheWriteTokens <= 0) {
        continue;
      }
      prompt += message.promptTokens;
      completion += message.completionTokens;
      cached += message.cachedTokens;
      cacheWrite += message.cacheWriteTokens;
      requests++;
    }
    return AssistantTokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      cachedTokens: cached,
      cacheWriteTokens: cacheWrite,
      requests: requests,
    );
  }

  AssistantTokenUsage operator +(AssistantTokenUsage other) =>
      AssistantTokenUsage(
        promptTokens: promptTokens + other.promptTokens,
        completionTokens: completionTokens + other.completionTokens,
        cachedTokens: cachedTokens + other.cachedTokens,
        cacheWriteTokens: cacheWriteTokens + other.cacheWriteTokens,
        requests: requests + other.requests,
      );

  /// 按模型聚合用量；空模型名归入「未知模型」，只保留有用量的模型，结果按
  /// 消耗总量倒序。
  static Map<String, AssistantTokenUsage> byModel(
    Iterable<AssistantMessage> messages,
  ) {
    final Map<String, List<AssistantMessage>> grouped =
        <String, List<AssistantMessage>>{};
    for (final AssistantMessage message in messages) {
      final String key = message.model.trim().isEmpty
          ? '未知模型'
          : message.model.trim();
      grouped.putIfAbsent(key, () => <AssistantMessage>[]).add(message);
    }
    final List<MapEntry<String, AssistantTokenUsage>> entries =
        <MapEntry<String, AssistantTokenUsage>>[
          for (final MapEntry<String, List<AssistantMessage>> entry
              in grouped.entries)
            MapEntry<String, AssistantTokenUsage>(
              entry.key,
              AssistantTokenUsage.fromMessages(entry.value),
            ),
        ];
    entries.removeWhere(
      (MapEntry<String, AssistantTokenUsage> entry) =>
          entry.value.requests <= 0,
    );
    entries.sort(
      (
        MapEntry<String, AssistantTokenUsage> a,
        MapEntry<String, AssistantTokenUsage> b,
      ) => b.value.totalTokens.compareTo(a.value.totalTokens),
    );
    return <String, AssistantTokenUsage>{
      for (final MapEntry<String, AssistantTokenUsage> entry in entries)
        entry.key: entry.value,
    };
  }
}

/// 单条消息的用量样本：所属会话、模型名与四个 token 字段。
///
/// 存储层可以只读出这些字段而不解码消息正文，聚合出与
/// [AssistantTokenUsageReport.fromConversations] 相同的快照。
class AssistantUsageSample {
  const AssistantUsageSample({
    this.conversationId = '',
    this.model = '',
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.cachedTokens = 0,
    this.cacheWriteTokens = 0,
  });

  final String conversationId;
  final String model;
  final int promptTokens;
  final int completionTokens;
  final int cachedTokens;
  final int cacheWriteTokens;

  /// 是否上报过用量；四个字段全为 0 的消息不计入统计。
  bool get hasUsage =>
      promptTokens > 0 ||
      completionTokens > 0 ||
      cachedTokens > 0 ||
      cacheWriteTokens > 0;

  /// 该条消息贡献的用量；有用量时计入一次请求。
  AssistantTokenUsage get usage => AssistantTokenUsage(
    promptTokens: promptTokens,
    completionTokens: completionTokens,
    cachedTokens: cachedTokens,
    cacheWriteTokens: cacheWriteTokens,
    requests: hasUsage ? 1 : 0,
  );
}

/// 一个数据空间的用量快照：总计、按模型明细与会话覆盖数。
class AssistantTokenUsageReport {
  const AssistantTokenUsageReport({
    this.total = const AssistantTokenUsage(),
    this.byModel = const <String, AssistantTokenUsage>{},
    this.conversations = 0,
    this.usageConversations = 0,
  });

  final AssistantTokenUsage total;

  /// 按模型聚合的用量，按消耗总量倒序。
  final Map<String, AssistantTokenUsage> byModel;

  /// 参与统计的会话数。
  final int conversations;

  /// 其中产生过用量的会话数。
  final int usageConversations;

  /// 从各会话的消息序列聚合：一次遍历同时得到总计、按模型明细与会话数。
  factory AssistantTokenUsageReport.fromConversations(
    Iterable<List<AssistantMessage>> conversations,
  ) {
    final List<AssistantMessage> all = <AssistantMessage>[];
    var conversationCount = 0;
    var usageCount = 0;
    for (final List<AssistantMessage> messages in conversations) {
      conversationCount++;
      if (AssistantTokenUsage.fromMessages(messages).requests > 0) {
        usageCount++;
      }
      all.addAll(messages);
    }
    return AssistantTokenUsageReport(
      total: AssistantTokenUsage.fromMessages(all),
      byModel: AssistantTokenUsage.byModel(all),
      conversations: conversationCount,
      usageConversations: usageCount,
    );
  }

  /// 从逐条消息的用量样本聚合。
  ///
  /// 结果与 [AssistantTokenUsageReport.fromConversations] 一致，但调用方只需要
  /// 用量字段与会话标识——存储层不必解码消息正文。传入的 [conversations] 是参与
  /// 统计的会话总数，样本里出现的只是其中有消息的会话。
  factory AssistantTokenUsageReport.fromUsageSamples(
    Iterable<AssistantUsageSample> samples, {
    required int conversations,
  }) {
    AssistantTokenUsage total = const AssistantTokenUsage();
    final Map<String, AssistantTokenUsage> byModel =
        <String, AssistantTokenUsage>{};
    final Set<String> usageConversations = <String>{};
    for (final AssistantUsageSample sample in samples) {
      if (!sample.hasUsage) continue;
      total = total + sample.usage;
      if (sample.conversationId.isNotEmpty) {
        usageConversations.add(sample.conversationId);
      }
      final String key = sample.model.trim().isEmpty
          ? '未知模型'
          : sample.model.trim();
      byModel[key] =
          (byModel[key] ?? const AssistantTokenUsage()) + sample.usage;
    }
    final List<MapEntry<String, AssistantTokenUsage>> entries =
        byModel.entries.toList(growable: false)..sort(
          (
            MapEntry<String, AssistantTokenUsage> a,
            MapEntry<String, AssistantTokenUsage> b,
          ) => b.value.totalTokens.compareTo(a.value.totalTokens),
        );
    return AssistantTokenUsageReport(
      total: total,
      byModel: <String, AssistantTokenUsage>{
        for (final MapEntry<String, AssistantTokenUsage> entry in entries)
          entry.key: entry.value,
      },
      conversations: conversations,
      usageConversations: usageConversations.length,
    );
  }
}
