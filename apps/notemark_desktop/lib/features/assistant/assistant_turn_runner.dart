import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:notemark_ai/notemark_ai.dart';

import 'assistant_message_view.dart';
import 'assistant_stream_accumulator.dart';

/// 一轮会话运行结束后的结果快照。
class AssistantTurnOutcome {
  const AssistantTurnOutcome({
    this.content = '',
    this.reasoning = '',
    this.toolCalls = const <AssistantToolCall>[],
    this.toolResults = const <String, String>{},
    this.toolImages = const <String, List<AssistantImage>>{},
    this.runError,
    this.stoppedAtTurnLimit = false,
    this.stopReason = '',
    this.stopKind = '',
  });

  /// 本轮回复正文（重试或文本替换后的最终内容）。
  final String content;

  /// 本轮思考内容。
  final String reasoning;

  /// 本轮发生过的工具调用，按发生顺序。
  final List<AssistantToolCall> toolCalls;

  /// 工具调用 id → 工具结果文本。
  final Map<String, String> toolResults;

  /// 在存储快照接管前，沿用本轮已显示的工具图片。
  final Map<String, List<AssistantImage>> toolImages;

  /// 运行失败信息；正常结束或轮次上限截断时为 null。
  final String? runError;

  /// 本轮是否因达到运行轮次上限被截断。
  ///
  /// 截断不是失败：回复正文、思考与工具调用都照常保留，界面只把上限
  /// 提示作为运行状态展示。
  final bool stoppedAtTurnLimit;

  /// 提前收尾的原因（重复调用保护等）；空表示正常结束。
  ///
  /// 与 [stoppedAtTurnLimit] 同属截断而不是失败：内容有效，界面只做提示。
  final String stopReason;

  /// 提前收尾的种类（`turn-limit` / `repeat-guard` / `max-tokens` / `no-answer`）；
  /// 界面据此选择提示文案，避免把「没有正文」说成「重复调用」。
  final String stopKind;

  /// 本轮是否被提前收尾（轮次上限或其它保护）。
  bool get stoppedEarly => stoppedAtTurnLimit || stopReason.isNotEmpty;
}

/// 消费一轮回复的流式生成器。
typedef AssistantTurnStarter = Stream<ChatChunk> Function();

/// 一轮会话运行的后台托管。
///
/// 运行不再由页面驱动：这里负责消费网关流、聚合时间线与工具活动，
/// 页面只订阅 [stream] 渲染。关闭标签页（页面销毁）只取消订阅，
/// 运行继续到结束，结果仍由会话层落库；重新打开会话时从 [stream]
/// 恢复到进行中的流式视图。
class AssistantTurnRunner {
  AssistantTurnRunner({
    required this.spaceId,
    required this.conversationId,
    required this.model,
    required this.cancellation,
    required this.starter,
  });

  final String spaceId;
  final String conversationId;

  /// 本轮回复使用的模型名，用于结束时的消息占位。
  final String model;

  /// 本轮取消句柄：页面「停止」与关闭运行都通过它中断生成。
  final AssistantRunCancellation cancellation;

  final AssistantTurnStarter starter;

  /// 流式快照：节流后的时间线 + 状态，页面订阅它渲染。
  final ValueNotifier<AssistantStreamSnapshot> stream =
      ValueNotifier<AssistantStreamSnapshot>(const AssistantStreamSnapshot());

  /// 本轮工具活动，按发生顺序。
  ///
  /// 界面不直接读它：工具卡的参数、结果与状态由 [stream] 快照携带下发，
  /// 这里保留活动是为了收尾时组装本轮的工具调用与结果。
  List<AssistantActivity> activities = <AssistantActivity>[];

  /// 当前工具状态文案（如「正在调用工具：read」）。
  String status = '';

  /// [status] 是否来自自动重试提示；真实内容或工具状态到达后即失效。
  bool _retrying = false;

  /// 本轮已到达的正文与思考，供页面在重连时立即还原气泡。
  final StringBuffer _content = StringBuffer();
  final StringBuffer _reasoning = StringBuffer();
  String get content => _content.toString();
  String get reasoning => _reasoning.toString();

  final Completer<AssistantTurnOutcome> _done =
      Completer<AssistantTurnOutcome>();
  final AssistantTimelineAccumulator _timeline = AssistantTimelineAccumulator();
  final Map<String, List<AssistantImage>> _toolImages = {};
  bool _started = false;
  bool _finished = false;

  /// 本轮结束（成功或失败）时完成。
  Future<AssistantTurnOutcome> get done => _done.future;

  bool get isRunning => _started && !_finished;

  /// 本轮累计发生的工具调用，按发生顺序。
  List<AssistantToolCall> get toolCalls => <AssistantToolCall>[
    for (final AssistantActivity activity in activities)
      if (activity.toolName.isNotEmpty && activity.toolCallId.isNotEmpty)
        AssistantToolCall(
          id: activity.toolCallId,
          name: activity.toolName,
          argumentsJson: activity.argumentsJson,
        ),
  ];

  /// 工具调用 id → 工具结果文本。
  Map<String, String> get toolResults => <String, String>{
    for (final AssistantActivity activity in activities)
      if (activity.toolCallId.isNotEmpty && activity.result.isNotEmpty)
        activity.toolCallId: activity.result,
  };

  /// 启动消费；重复调用无效。
  void start() {
    if (_started) return;
    _started = true;
    unawaited(_consume());
  }

  /// 记下一条本轮运行中到达的会话消息，并立即发布一次快照。
  ///
  /// 引导、代理消息（子代理回执/完成通知、后台终端通知）与提问回答都走这里：
  /// 它们作为时间线里的真实条目插在当前时刻，把前后两段输出分开，位置就是消息
  /// 到达的时刻，而不是本轮结束后堆到消息末尾。回显前引导还在待发送区，不会
  /// 提前画进正文。
  void recordInsert(AssistantMessage message) {
    _timeline.recordInsert(message);
    _publishNow();
  }

  /// 引导回显：模型已收到这条引导，把它插进时间线的当前时刻。
  void recordSteer(AssistantMessage message) => recordInsert(message);

  /// 图片由完整工具消息送达，与活动增量可能先后到达，按调用标识合并。
  void recordToolImages(String id, List<AssistantImage> images) {
    if (!isRunning || id.isEmpty || images.isEmpty) return;
    _toolImages[id] = images;
    _syncTool(id);
    _publishNow();
  }

  void _syncTool(String id) {
    for (final activity in activities) {
      if (activity.toolCallId != id) continue;
      _timeline.upsertTool(
        activity,
        running: !activity.finished,
        images: _toolImages[id] ?? const [],
      );
      return;
    }
  }

  /// 服务层投递一条运行中到达的会话消息（代理消息、提问回答）。
  ///
  /// 本轮已结束时不画：它已经由历史渲染，再插一次只会留下一条永远追不上的副本。
  void recordInsertedMessage(AssistantMessage message) {
    if (!isRunning) return;
    recordInsert(message);
  }

  /// 丢弃流式时间线里的插入消息条目。
  ///
  /// 页面重新接管一轮运行时会先从会话历史重建消息区：历史里已经有同一条消息，
  /// 流式气泡再画一次就重复了。消息本身仍在会话历史里，不影响模型上下文。
  void clearInserts() {
    if (_timeline.clearInserts()) _publishNow();
  }

  /// 丢弃流式时间线里的插入消息条目，与 [clearInserts] 同义。
  void clearSteers() => clearInserts();

  /// 时间线里已插入消息的身份集合：装配层据此跳过历史里的同一条消息。
  Set<String> get insertedIdentities => _timeline.insertedIdentities;

  /// 历史里已接手的工具调用标识写进时间线：这些卡由历史渲染，流尾不再重复画。
  void markCommittedTools(Set<String> toolIds) {
    _timeline.markCommittedTools(toolIds);
  }

  /// 立即把当前快照推给界面（不受节流限制）。
  void _publishNow() {
    stream.value = _timeline.snapshot(status: status, retrying: _retrying);
  }

  /// 请求停止本轮；取消由网关与执行器收尾。
  void stop() {
    if (_finished) return;
    cancellation.cancel();
  }

  Future<void> _consume() async {
    int lastPublishMs = 0;
    void publish({bool force = false}) {
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      if (!force && nowMs - lastPublishMs < 33) return;
      lastPublishMs = nowMs;
      _publishNow();
    }

    void appendThinking(String delta) => _timeline.appendThinking(delta);

    void appendText(String delta) => _timeline.appendText(delta);

    String? runError;
    bool stoppedAtTurnLimit = false;
    String stopReason = '';
    String stopKind = '';
    try {
      await for (final ChatChunk chunk in starter()) {
        if (chunk.reasoning.isNotEmpty) {
          _reasoning.write(chunk.reasoning);
          appendThinking(chunk.reasoning);
          _clearRetryStatus();
        }
        if (chunk.textReplacement != null) {
          _content
            ..clear()
            ..write(chunk.textReplacement!);
          // 文本被整体替换时只清理正文片段，保留此前发生的思考步骤与已回显的引导：
          // 引导是用户真实发出的一次输入，不能因为自动重试回退正文而消失。
          _timeline.replaceText(chunk.textReplacement!);
        }
        if (chunk.text.isNotEmpty) {
          _content.write(chunk.text);
          appendText(chunk.text);
          _clearRetryStatus();
        }
        if (chunk.toolCallId.isNotEmpty) {
          _mergeActivity(chunk);
          _syncTool(chunk.toolCallId);
        }
        if (chunk.retryAttempt > 0 || chunk.retryFinished) {
          _applyRetryStatus(chunk);
          // 重试提示要立刻可见：退避期间没有后续增量，节流会把它压到下一次事件。
          publish(force: true);
        }
        if (chunk.toolStatus.isNotEmpty) {
          _clearRetryStatus();
          status = chunk.toolStatus;
        }
        if (chunk.stopReason.isNotEmpty) {
          // 提前收尾只记录原因，本轮正文与工具调用仍然有效。
          stopReason = chunk.stopReason;
          if (chunk.stopKind.isNotEmpty) stopKind = chunk.stopKind;
        }
        publish();
      }
    } on Object catch (error) {
      // 轮次上限停止不是失败：本轮已产生的正文、思考与工具调用照常保留，
      // 只记录截断标志，由页面以运行状态提示；真正的运行错误才进 runError。
      if (isAssistantTurnLimitStop(error)) {
        stoppedAtTurnLimit = true;
      } else {
        runError = '$error';
      }
    } finally {
      _finished = true;
      publish(force: true);
      if (!_done.isCompleted) {
        _done.complete(
          AssistantTurnOutcome(
            content: content,
            reasoning: reasoning,
            toolCalls: toolCalls,
            toolResults: toolResults,
            toolImages: Map.unmodifiable(_toolImages),
            runError: runError,
            stoppedAtTurnLimit: stoppedAtTurnLimit,
            stopReason: stopReason,
            stopKind: stopKind,
          ),
        );
      }
    }
  }

  /// 按 toolCallId 合并工具活动：参数、结果、状态与耗时就近覆盖。
  void _mergeActivity(ChatChunk chunk) {
    final int index = activities.indexWhere(
      (AssistantActivity activity) => activity.toolCallId == chunk.toolCallId,
    );
    final AssistantActivity? previous = index >= 0 ? activities[index] : null;
    final AssistantActivity merged = AssistantActivity(
      toolName: chunk.toolName.isEmpty
          ? (previous?.toolName ?? '')
          : chunk.toolName,
      toolCallId: chunk.toolCallId,
      argumentsJson: chunk.toolArguments.isEmpty
          ? (previous?.argumentsJson ?? '')
          : chunk.toolArguments,
      result: chunk.toolResult.isEmpty
          ? (previous?.result ?? '')
          : chunk.toolResult,
      status: chunk.toolStatus.isEmpty
          ? (previous?.status ?? '')
          : chunk.toolStatus,
      elapsedMs: chunk.elapsedMs == 0
          ? (previous?.elapsedMs ?? 0)
          : chunk.elapsedMs,
    );
    final List<AssistantActivity> next = List<AssistantActivity>.of(activities);
    if (index >= 0) {
      next[index] = merged;
    } else {
      next.add(merged);
    }
    activities = next;
  }

  /// 把自动重试进度写进运行状态；重试收尾时回到正常状态。
  void _applyRetryStatus(ChatChunk chunk) {
    if (chunk.retryFinished) {
      _retrying = false;
      // 恢复成功后不再显示重试提示；放弃时保留文案，等错误条接管。
      if (chunk.retrySucceeded) status = '';
      return;
    }
    _retrying = true;
    status = _retryStatusText(chunk);
  }

  /// 清除自动重试提示：已经出现真实内容或工具状态，提示不再成立。
  void _clearRetryStatus() {
    if (!_retrying) return;
    _retrying = false;
    status = '';
  }

  /// 重试中的运行状态文案；不足 1 秒的退避按毫秒展示，避免出现「0 秒」。
  static String _retryStatusText(ChatChunk chunk) {
    final int total = chunk.retryMaxAttempts > 0
        ? chunk.retryMaxAttempts
        : chunk.retryAttempt;
    final String wait = chunk.retryDelayMs > 0
        ? '，等待 ${_delayText(chunk.retryDelayMs)}后重新请求'
        : '';
    return '第 ${chunk.retryAttempt}/$total 次重试$wait…';
  }

  /// 毫秒转可读时长：整秒不保留小数，其余保留一位。
  static String _delayText(int delayMs) {
    if (delayMs < 1000) return '$delayMs 毫秒';
    final double seconds = delayMs / 1000;
    return delayMs % 1000 == 0
        ? '${seconds.toInt()} 秒'
        : '${seconds.toStringAsFixed(1)} 秒';
  }
}

/// 会话运行注册表：按 `spaceId:conversationId` 保存进行中的运行。
///
/// 页面销毁不影响运行：重新打开同一会话时从这里取回进行中的 [AssistantTurnRunner]，
/// 继续显示流式输出与「停止」入口。
class AssistantTurnRegistry {
  final Map<String, AssistantTurnRunner> _runners =
      <String, AssistantTurnRunner>{};

  String _key(String spaceId, String conversationId) =>
      '$spaceId:$conversationId';

  /// 取进行中的运行；没有则返回 null。
  AssistantTurnRunner? active(String spaceId, String conversationId) =>
      _runners[_key(spaceId, conversationId)];

  /// 登记一轮运行，结束后自动移除。
  AssistantTurnRunner put(AssistantTurnRunner runner) {
    final String key = _key(runner.spaceId, runner.conversationId);
    _runners[key] = runner;
    unawaited(
      runner.done.whenComplete(() {
        if (identical(_runners[key], runner)) _runners.remove(key);
      }),
    );
    return runner;
  }

  /// 停止并移除指定会话的进行中运行。
  AssistantTurnRunner? take(String spaceId, String conversationId) {
    final String key = _key(spaceId, conversationId);
    final AssistantTurnRunner? runner = _runners.remove(key);
    return runner;
  }

  /// 该会话是否有进行中的运行。
  bool isRunning(String spaceId, String conversationId) =>
      _runners.containsKey(_key(spaceId, conversationId));

  /// 停止并等待所有在途运行退出。
  ///
  /// 服务销毁时使用：运行收尾里仍可能写消息、同步目标或释放会话租约，不能
  /// 在它们完成前关闭数据库。
  Future<void> stopAll() async {
    final List<AssistantTurnRunner> runners = _runners.values.toList();
    for (final AssistantTurnRunner runner in runners) {
      runner.stop();
    }
    await Future.wait<void>(
      runners.map(
        (AssistantTurnRunner runner) => runner.done
            .then<void>((AssistantTurnOutcome _) {})
            .catchError((Object _) {}),
      ),
    );
    _runners.clear();
  }
}
