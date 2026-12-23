import 'dart:async';

import 'agent_gateway.dart';
import 'background_command.dart';
import 'cancellation.dart';
import 'gateway.dart';
import 'models.dart';
import 'pi_worker_gateway.dart';
import 'providers.dart';

/// 达到运行轮次上限时的结束文案。
///
/// Pi worker 用这段文案作为本轮被截断的停止原因；宿主据此把上限停止与
/// 真正的运行失败区分开。
const String assistantTurnLimitStopMessage = '达到运行轮次上限，已停止。';

/// 本轮因达到运行轮次上限被截断。
///
/// 截断不是失败：本轮已经生成并落库的助手消息、思考、工具调用与提问回答
/// 仍然有效。调用方保留这些内容，仅把上限提示作为界面状态展示。
class AssistantTurnLimitStop extends AssistantChatException {
  const AssistantTurnLimitStop([super.message = assistantTurnLimitStopMessage]);
}

/// 判断错误是否是轮次上限停止；异常类型与 worker 文案两种形态都认。
bool isAssistantTurnLimitStop(Object? error) {
  if (error is AssistantTurnLimitStop) return true;
  if (error == null) return false;
  return '$error'.contains('达到运行轮次上限');
}

/// 工具执行器：返回给 Pi Agent 的工具结果文本。
abstract interface class AssistantToolExecutor {
  Future<String> execute(AssistantToolCall call);
}

/// 目标续跑回调：返回 null 表示当前目标不再续跑。
abstract interface class AssistantGoalContinuation {
  Future<String?> nextMessage();
}

/// 一次能力变更：工具或技能集合相对上一次用户请求的变化。
///
/// 设置在保存时不打断当前轮次；下一次用户请求开始时 worker 按新配置重建能力，
/// 并把差异带回宿主：模型通过一次性注入得知变化，界面把它作为会话级提示落库。
class AssistantCapabilityChange {
  const AssistantCapabilityChange({
    this.addedTools = const <String>[],
    this.removedTools = const <String>[],
    this.addedSkills = const <String>[],
    this.removedSkills = const <String>[],
  });

  factory AssistantCapabilityChange.fromJson(Map<String, dynamic> json) =>
      AssistantCapabilityChange(
        addedTools: _names(json['added']),
        removedTools: _names(json['removed']),
        addedSkills: _names(json['skillsAdded']),
        removedSkills: _names(json['skillsRemoved']),
      );

  final List<String> addedTools;
  final List<String> removedTools;
  final List<String> addedSkills;
  final List<String> removedSkills;

  /// 是否真的发生了变化。
  bool get isEmpty =>
      addedTools.isEmpty &&
      removedTools.isEmpty &&
      addedSkills.isEmpty &&
      removedSkills.isEmpty;

  /// 界面展示的一句话摘要。
  ///
  /// 只给计数：明细留给 hover 或日得，正文过长会把会话提示变成一堆工具名。
  String get notice {
    final List<String> lines = <String>[];
    if (addedTools.isNotEmpty || removedTools.isNotEmpty) {
      lines.add(
        '工具已更新 · 新增 ${addedTools.length} 个，移除 ${removedTools.length} 个',
      );
    }
    if (addedSkills.isNotEmpty || removedSkills.isNotEmpty) {
      lines.add(
        '技能已更新 · 新增 ${addedSkills.length} 个，移除 ${removedSkills.length} 个',
      );
    }
    return lines.join('\n');
  }

  static List<String> _names(Object? value) => <String>[
    for (final Object? item in (value as List<dynamic>?) ?? <dynamic>[])
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
}

/// Pi Agent 运行事件。
class AssistantRunEvent {
  const AssistantRunEvent({
    this.text = '',
    this.textReplacement,
    this.reasoning = '',
    this.toolName = '',
    this.toolCallId = '',
    this.parentToolCallId = '',
    this.toolArguments = '',
    this.toolResult = '',
    this.elapsedMs = 0,
    this.toolStatus = '',
    this.done = false,
    this.cancelled = false,
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.cachedTokens = 0,
    this.usage,
    this.conversationId = '',
    this.compacted = false,
    this.autoCompacted = false,
    this.compactionReason,
    this.tokensBefore = 0,
    this.tokensAfter = 0,
    this.retryAttempt = 0,
    this.retryMaxAttempts = 0,
    this.retryDelayMs = 0,
    this.retryFinished = false,
    this.retrySucceeded = false,
    this.retryError = '',
    this.sessionPath,
    this.error,
    this.command,
    this.stopKind = '',
    this.stopReason = '',
    this.capabilityChange,
  });

  final String text;
  final String? textReplacement;
  final String reasoning;
  final String toolName;
  final String toolCallId;
  final String parentToolCallId;
  final String toolArguments;
  final String toolResult;
  final int elapsedMs;
  final String toolStatus;
  final bool done;
  final bool cancelled;

  /// 本次模型请求的输入 / 输出 Token；多轮时由宿主累加。
  final int promptTokens;
  final int completionTokens;

  /// 输入 token 中命中上游提示缓存的部分；供应商未上报时为 0。
  final int cachedTokens;

  /// 单次请求的完整用量（含缓存读写与费用）；Pi 会话提供时才有值。
  final AssistantPiUsage? usage;

  /// 事件所属 Pi 会话标识。
  final String conversationId;

  /// 是否完成了一次压缩（手动 compact 命令返回）。
  final bool compacted;

  /// 是否由 Pi 在运行中自动完成了一次压缩（compaction_end 事件）。
  ///
  /// 与 [compacted] 分开：手动压缩走 compact 命令回执，自动压缩由会话事件
  /// 上报，两者都要在界面留下可见回执，但来源与处理路径不同。
  final bool autoCompacted;
  final String? compactionReason;
  final int tokensBefore;
  final int tokensAfter;

  /// 判断 worker 的 compaction 子对象是否表示一次完成的自动压缩。
  ///
  /// 与手动 compact 回执分开：自动压缩由 compaction_end 事件上报，未中止且
  /// 给出了压缩后占用才算完成。集中在此便于解析与测试口径一致。
  static bool isAutoCompactionEnd(Map<String, dynamic>? compaction) {
    if (compaction == null || compaction['type'] != 'end') return false;
    if (compaction['aborted'] == true) return false;
    final Object? after = compaction['tokensAfter'];
    return after is num && after > 0;
  }

  /// Pi 的自动重试进度；0 表示本次事件不带重试信息。
  final int retryAttempt;

  /// 自动重试上限；与 [retryAttempt] 一起用于展示「第 N/M 次重试」。
  final int retryMaxAttempts;

  final int retryDelayMs;

  /// 重试是否已收尾（成功恢复或放弃）。
  final bool retryFinished;

  /// [retryFinished] 为 true 时，本次重试是否恢复成功。
  final bool retrySucceeded;

  /// 触发重试的错误文案；重试恢复成功时为空。
  final String retryError;

  /// Pi 会话文件路径，用于排障与展示。
  final String? sessionPath;
  final String? error;

  /// 后台命令状态更新；非命令事件为 null。
  final AssistantBackgroundCommand? command;

  /// 提前收尾的种类（`turn-limit` / `repeat-guard`）；空表示没有提前收尾。
  ///
  /// 提前收尾不是失败：本轮已经产出的回答仍然有效，模型只是被上限或防死循环
  /// 保护截断了一次。
  final String stopKind;

  /// 提前收尾的原因文案；为空表示本轮正常结束。
  final String stopReason;

  /// 工具/技能集合相对上一次用户请求的变化；本轮没有变化时为 null。
  final AssistantCapabilityChange? capabilityChange;

  /// 本轮是否因达到运行轮次上限被截断。
  bool get stoppedAtTurnLimit =>
      stopKind == 'turn-limit' || isAssistantTurnLimitStop(error);

  /// 本轮是否被提前收尾（轮次上限或重复调用保护）。
  bool get stoppedEarly => stopKind.isNotEmpty || stoppedAtTurnLimit;
}

/// 完整 Agent 循环只由 Pi worker 执行。
class AssistantAgentRuntime {
  AssistantAgentRuntime({
    required this.gateway,
    required this.executor,
    this.maxTurns = 128,
    this.maxRepeatedCalls = defaultMaxRepeatedCalls,
  });

  /// 同一次工具调用的默认累计上限。
  ///
  /// 只拦完全相同的调用反复出现；探测与排查里相邻命令通常各不相同，
  /// 阈值过小会把仍在推进的工作误判成死循环并终止整轮。
  static const int defaultMaxRepeatedCalls = 5;

  final AssistantChatGateway gateway;
  final AssistantToolExecutor executor;
  final int maxTurns;
  final int maxRepeatedCalls;

  /// 运行一轮 Pi 会话。
  ///
  /// [session] 标识 Pi 侧持久会话；[input] 是本轮新用户输入。
  /// [prepareInject] 只提供一次性业务注入，不替换会话上下文。
  Stream<AssistantRunEvent> run(
    ChatRequest request, {
    AssistantRunCancellation? cancellation,
    AssistantGoalContinuation? goalContinuation,
    Future<String?> Function(String reply)? finishCheck,
    Future<List<AssistantMessage>> Function()? prepareInject,
    Future<void> Function(AssistantMessage message)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) {
    final AssistantChatGateway value = gateway;
    if (value is AssistantAgentGateway) {
      return value.runAgent(
        request,
        executor: executor,
        maxTurns: maxTurns,
        maxRepeatedCalls: maxRepeatedCalls,
        cancellation: cancellation,
        goalContinuation: goalContinuation,
        finishCheck: finishCheck,
        prepareInject: prepareInject,
        onMessage: onMessage,
        onModelStarted: onModelStarted,
        onModelReceived: onModelReceived,
        session: session,
        input: input,
        requestConfig: requestConfig,
      );
    }
    // 注入式普通流只做单轮转发；工具循环与续跑不会回到 Dart。
    return _singlePass(
      value,
      request,
      cancellation: cancellation,
      prepareInject: prepareInject,
    );
  }

  Stream<AssistantRunEvent> _singlePass(
    AssistantChatGateway value,
    ChatRequest request, {
    AssistantRunCancellation? cancellation,
    Future<List<AssistantMessage>> Function()? prepareInject,
  }) async* {
    var current = request;
    final List<AssistantMessage> inject =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    if (inject.isNotEmpty) {
      current = ChatRequest(
        model: request.model,
        messages: <AssistantMessage>[...request.messages, ...inject],
        systemPrompt: request.systemPrompt,
        maxTokens: request.maxTokens,
        tools: request.tools,
      );
    }
    await for (final ChatChunk chunk in value.stream(current)) {
      yield AssistantRunEvent(
        text: chunk.text,
        textReplacement: chunk.textReplacement,
        reasoning: chunk.reasoning,
        toolName: chunk.toolName,
        toolCallId: chunk.toolCallId,
        parentToolCallId: chunk.parentToolCallId,
        toolArguments: chunk.toolArguments,
        toolResult: chunk.toolResult,
        elapsedMs: chunk.elapsedMs,
        toolStatus: chunk.toolStatus,
        done: chunk.done,
        cancelled: chunk.cancelled,
        promptTokens: chunk.promptTokens,
        completionTokens: chunk.completionTokens,
        cachedTokens: chunk.cachedTokens,
        retryAttempt: chunk.retryAttempt,
        retryMaxAttempts: chunk.retryMaxAttempts,
        retryDelayMs: chunk.retryDelayMs,
        retryFinished: chunk.retryFinished,
        retrySucceeded: chunk.retrySucceeded,
        retryError: chunk.retryError,
        error: chunk.error,
      );
    }
    if (cancellation?.isCancelled == true) {
      yield const AssistantRunEvent(done: true, cancelled: true);
    }
  }
}
