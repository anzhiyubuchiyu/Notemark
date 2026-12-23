import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_conversation_list.dart';
import 'assistant_message_view.dart';
import 'assistant_service.dart';
import 'assistant_stream_accumulator.dart';
import 'assistant_task_tree.dart';
import 'assistant_transcript_view.dart';

/// 子代理 / 团队成员的只读运行详情。
///
/// 完整历史以 [AssistantSubAgentRegistry.history] 为权威：用户输入（团队事件）、
/// 助手回复、附带参数与结果的工具调用都按发生顺序渲染；运行中的增量事件只用于
/// 展示「当前流」尚未落入历史的尾部，避免历史与流式内容重复。
///
/// 消息区装配完全交给 [AssistantTranscriptView]：条目分组、工具图片归并、底部
/// 渐隐、贴底跟随、「回到最新」与实测高度台账与主对话是同一份实现。本视图自己
/// 只负责把注册表事件投影成消息序列与流式快照，并补上只读场景特有的空态与结束
/// 状态行。
class AssistantAgentDetailView extends StatefulWidget {
  const AssistantAgentDetailView({
    super.key,
    required this.service,
    required this.conversationId,
    required this.runId,
    required this.spaceId,
    this.title = '子代理详情',
    this.compact = false,
    this.workspaceDirectory,
    this.attachmentsDirectory,
    this.scrollMemory,
  });

  final AssistantService service;
  final String conversationId;
  final String runId;

  /// 所属数据空间：滚动位置记忆的键与主对话同源，跨空间不会串位。
  final String spaceId;

  final String title;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  /// 滚动位置记忆：切走再回来仍停在原处，与主对话共用同一份记忆。
  final AssistantConversationScrollMemory? scrollMemory;

  /// 面板模式：由左侧列表与顶部标题行给出摘要，视图不自带标题行与结束状态行。
  final bool compact;

  @override
  State<AssistantAgentDetailView> createState() =>
      _AssistantAgentDetailViewState();
}

class _AssistantAgentDetailViewState extends State<AssistantAgentDetailView> {
  /// 本视图渲染的是哪一次具体运行的会话：按运行标识区分，界面上「分析」块的
  /// 展开记录与流式气泡身份都挂在它下面。
  final ValueNotifier<AssistantStreamSnapshot> _stream =
      ValueNotifier<AssistantStreamSnapshot>(const AssistantStreamSnapshot());

  /// 详情滚动：运行中跟随尾部，用户上翻后交还控制权；与主对话同一套实现。
  final AssistantConversationScroll _scrollState =
      AssistantConversationScroll();

  StreamSubscription<String>? _sub;
  int _sequence = -1;

  /// 当前流的增量时间线：与主对话共用同一个聚合器，工具卡按 toolCallId 更新。
  final AssistantTimelineAccumulator _timeline = AssistantTimelineAccumulator();

  /// 注册表只在历史变化时替换快照，增量事件可以复用工具结果和已提交步骤。
  List<AssistantMessage> _history = const <AssistantMessage>[];
  Map<String, String> _toolResults = const <String, String>{};
  Map<String, List<AssistantImage>> _toolImages =
      const <String, List<AssistantImage>>{};
  AssistantTaskStatus _runStatus = AssistantTaskStatus.idle;
  String? _agentId;
  String? _error;
  String _status = '';

  /// 渲染用的消息序列：运行中在末尾补一条空占位助手消息。
  ///
  /// 主对话在发送时就把占位消息写进消息列表，流式气泡取代它；这里补齐同一份
  /// 数据形状，装配层因此不需要为只读详情开任何分支。
  List<AssistantMessage> _renderMessages = const <AssistantMessage>[];

  /// 当前轮已提交、但仍属于本轮时间线的助手步骤条目。
  ///
  /// 子代理每收到一次模型响应就把它写入历史，主对话则在整轮结束后才落库并在
  /// 本轮只留一条占位；若把这些步骤当历史条目渲染，它们会与流式尾部拆成两条
  /// 独立条目，「分析」块被提交边界切开。这里把整轮交回流式气泡的同一条时间线，
  /// 分析块因此仍只按正文分隔，与主对话运行中的形态一致。
  List<AssistantTimelineEntry> _liveSteps = const <AssistantTimelineEntry>[];

  int? _roundStart;
  int? _syncFrame;

  @override
  void initState() {
    super.initState();
    _scrollState.attach();
    _reset();
    _sync();
    // 只在该 run 有新事件时刷新，不做周期轮询：轮询会让组件在测试与后台
    // 常驻期间持续空转，也会在销毁后留下未取消的定时器。
    _sub = widget.service
        .subAgentRegistryFor(widget.spaceId)
        .changes
        .listen(_onChange);
  }

  void _onChange(String id) {
    if (!mounted || id != _agentId) return;
    // 同一帧只取一次历史与增量；注册表在水位断档时提供完整未提交流。
    _syncFrame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
      _syncFrame = null;
      if (mounted) _sync();
    });
  }

  @override
  void didUpdateWidget(covariant AssistantAgentDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service ||
        oldWidget.spaceId != widget.spaceId) {
      _sub?.cancel();
      _sub = widget.service
          .subAgentRegistryFor(widget.spaceId)
          .changes
          .listen(_onChange);
    }
    if (oldWidget.runId != widget.runId ||
        oldWidget.service != widget.service ||
        oldWidget.spaceId != widget.spaceId) {
      _reset();
      _sync();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    if (_syncFrame case final int frame) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(frame);
    }
    _scrollState.dispose();
    _stream.dispose();
    super.dispose();
  }

  void _reset() {
    _sequence = -1;
    _timeline.clear();
    _history = const <AssistantMessage>[];
    _renderMessages = const <AssistantMessage>[];
    _liveSteps = const <AssistantTimelineEntry>[];
    _toolResults = const <String, String>{};
    _toolImages = const <String, List<AssistantImage>>{};
    _agentId = null;
    _runStatus = AssistantTaskStatus.idle;
    _error = null;
    _status = '';
    _scrollState.setFollowBottom(true);
    _roundStart = null;
    _stream.value = const AssistantStreamSnapshot();
  }

  void _drainEvents(
    String agentId,
    List<AssistantMessage> messages,
    int roundStart,
  ) {
    final registry = widget.service.subAgentRegistryFor(widget.spaceId);
    final int sequence = registry.eventSequence(agentId);
    if (sequence == _sequence) return;
    final batch = registry.liveEvents(agentId, afterSequence: _sequence);
    if (batch.reset) _timeline.clear();
    for (final event in batch.events) {
      switch (event.kind) {
        case 'started':
        case 'assistant_committed':
          _timeline.clear();
          break;
        case 'response':
          _timeline.appendText(event.text);
          break;
        case 'replace':
          // Pi 回退的是整轮正文，已提交部分由历史或 _liveSteps 展示，不能再拼一次。
          final text = event.textReplacement ?? '';
          final committed = messages
              .skip(roundStart)
              .where((message) => message.role == AssistantRole.assistant)
              .map((message) => message.content)
              .join();
          _timeline.replaceText(
            text.startsWith(committed)
                ? text.substring(committed.length)
                : text,
          );
          break;
        case 'reasoning':
          _timeline.appendThinking(event.text);
          break;
        case 'tool_start':
        case 'tool':
          _applyToolEvent(event);
          break;
        default:
          break;
      }
    }
    _sequence = sequence;
  }

  void _sync() {
    final AssistantSubAgentRegistry registry = widget.service
        .subAgentRegistryFor(widget.spaceId);
    final info = registry.runInfo(widget.runId);
    final String? agentId = info?['agent_id'] as String?;
    if (info == null || agentId == null) {
      _reset();
      setState(() {});
      return;
    }
    // 增量流以成员身份寻址。旧运行归档后只取它自己的历史区间，避免串入下一轮。
    final bool latest = registry.runIdOf(agentId) == widget.runId;
    _agentId = latest ? agentId : null;
    final activity = latest ? registry.status(agentId) : null;
    final history = latest
        ? registry.history(agentId)
        : registry.runHistory(widget.runId);
    final messages = latest && history.isEmpty
        ? registry.result(agentId)?.history ?? history
        : history;
    final status = AssistantTaskStatus.fromRun(info);
    final bool finished = !status.active;
    final int elapsedMs =
        activity?['elapsedMs'] as int? ??
        ((info['finished_at_ms'] as int? ?? 0) -
            (info['started_at_ms'] as int? ?? 0));
    final int toolCalls = info['tool_calls'] as int? ?? 0;
    final String tool = info['current_tool'] as String? ?? '';
    final String label = status == AssistantTaskStatus.running
        ? (tool.isEmpty ? '正在生成…' : '正在调用 $tool')
        : status.label;
    _status =
        '$label · $toolCalls 次工具 · ${(elapsedMs / 1000).toStringAsFixed(1)} 秒';
    final int roundStart = activity?['historyStart'] as int? ?? messages.length;
    if (!finished) _drainEvents(agentId, messages, roundStart);
    final bool wasActive = _runStatus.active;
    _runStatus = status;
    if (!identical(messages, _history) ||
        wasActive != status.active ||
        _roundStart != roundStart) {
      _history = messages;
      _roundStart = roundStart;
      _error = info['error'] as String?;
      _projectHistory(roundStart, finished: finished);
      setState(() {});
    }
    _stream.value = _liveSnapshot(finished: finished);
    if (!finished) _scrollState.scrollToEnd();
  }

  void _projectHistory(int roundStart, {required bool finished}) {
    final artifacts = assistantToolArtifacts(_history);
    _toolResults = artifacts.results;
    _toolImages = artifacts.images;
    // 运行中的助手步骤与工具结果交回同一条流式时间线，边界止于本轮起点。
    final int liveStart = finished
        ? _history.length
        : () {
            final int tail = assistantLiveStepStart(_history);
            return tail < roundStart ? roundStart : tail;
          }();
    final projected = assistantMessagesWithTerminalSteps(_history);
    final Iterable<AssistantMessage> live = projected.skip(liveStart);
    _liveSteps = <AssistantTimelineEntry>[
      for (final AssistantMessage message in live)
        if (message.role == AssistantRole.assistant)
          ...messageTimelineEntries(message, _toolResults),
    ];
    // 与主对话同一条占位规则：运行中补一条空助手消息，由流式气泡取代。
    _renderMessages = assistantRenderMessages(
      liveStart >= projected.length
          ? projected
          : projected.sublist(0, liveStart),
      sending: !finished,
    );
    // 已由历史接手的工具卡写进时间线：主对话与只读详情走同一个扣减入口，
    // 同一张卡在两条路径上取舍一致。
    _timeline.markCommittedTools({
      ...assistantCommittedToolIds(_history, roundStart: roundStart),
      for (final step in _liveSteps)
        if (step.activity?.isTerminalStep == true) step.activity!.toolCallId,
    });
  }

  /// 工具事件投影成时间线条目：身份取自 toolCallId，参数与结果随事件带下，
  /// 因此流式期的工具卡与落库后拿到的是同一份内容。
  void _applyToolEvent(AssistantSubAgentEvent event) {
    final String name = event.toolName;
    if (name.isEmpty) return;
    final String id = event.toolCallId.isNotEmpty
        ? event.toolCallId
        : '${event.kind}:$name:${event.sequence}';
    final activity = AssistantActivity(
      toolName: name,
      toolCallId: id,
      parentToolCallId: event.parentToolCallId,
      argumentsJson: event.toolArguments,
      result: event.toolResult,
      status: event.toolStatus,
      elapsedMs: event.elapsedMs,
    );
    _timeline.upsertTool(activity, running: !activity.finished);
  }

  /// 运行中的当前流：事件流已按 started/assistant_committed 清尾，
  /// 这里直接展示尾部思考、正文与尚未进入 canonical 历史的工具卡。
  ///
  /// 已提交的助手步骤接在这条时间线前面（[_liveSteps]），本轮因此只有一条
  /// 时间线；已提交进历史的工具卡由 [_timeline] 按调用标识自行扣减，本视图不再
  /// 另算一份。
  AssistantStreamSnapshot _liveSnapshot({required bool finished}) {
    if (finished) return const AssistantStreamSnapshot();
    final AssistantStreamSnapshot tail = _timeline.snapshot(status: _status);
    if (_liveSteps.isEmpty) return tail;
    return AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[..._liveSteps, ...tail.entries],
      insertedIdentities: tail.insertedIdentities,
      status: tail.status,
      retrying: tail.retrying,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool running = _runStatus.active;
    final bool failed =
        _runStatus == AssistantTaskStatus.failed ||
        _runStatus == AssistantTaskStatus.interrupted;
    final Widget body = AssistantTranscriptView(
      scroll: _scrollState,
      messages: _renderMessages,
      stream: _stream,
      toolResults: _toolResults,
      toolImages: _toolImages,
      sending: running,
      streamSignature: 'stream:${widget.runId}',
      epoch: widget.runId,
      // 只读详情不给重试：它没有可重新发起的会话轮次。
      // 用户输入在这里都不是「用户本人」打的字，用一行小字点明来源。
      userLabelBuilder: readOnlyUserLabel,
      workspaceDirectory: widget.workspaceDirectory,
      attachmentsDirectory: widget.attachmentsDirectory,
      emptyState: _emptyState(),
      // 面板模式由左侧列表与顶部标题行给出状态摘要，详情内不重复；
      // 独立使用（非 compact）时在内容末尾补一行结束状态。
      footer: running || widget.compact ? null : _statusRow(theme),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        AppSpacing.md,
      ),
      // 只读详情下方没有输入区：不留渐隐带，底部只收一档常规留白。
      fadeExtent: 0,
      scrollMemory: widget.scrollMemory,
      // 与主对话同一套键口径：空间 + 会话/运行，跨空间不会串位。
      memoryKey: assistantTranscriptMemoryKey(
        spaceId: widget.spaceId,
        conversationId: widget.conversationId,
        scope: widget.runId,
      ),
    );
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(child: body),
        // 失败原因用设计系统横幅呈现，与页面其它错误提示一致；
        // 面板模式与独立模式都显示在内容下方。
        if (failed && (_error?.isNotEmpty ?? false))
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: NotemarkBanner(tone: NotemarkTone.danger, message: _error!),
          ),
      ],
    );
    if (widget.compact) return content;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _header(theme),
        const Divider(height: 1),
        Expanded(child: content),
      ],
    );
  }

  /// 没有可展示内容时的空态：与主对话共用同一套空态组件。
  Widget _emptyState() => const NotemarkEmptyState(
    compact: true,
    icon: LucideIcon('bot'),
    title: '暂无运行记录',
    message: '该成员还没有产生思考、工具调用或回复。',
  );

  /// 结束状态行：与主对话的流式状态行同一套排版，
  /// 只是进度指示换成按结果取色的状态图标。
  Widget _statusRow(ThemeData theme) {
    if (_status.isEmpty) return const SizedBox.shrink();
    final bool cancelled = _runStatus == AssistantTaskStatus.cancelled;
    final bool failed =
        _runStatus == AssistantTaskStatus.failed ||
        _runStatus == AssistantTaskStatus.interrupted;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs, bottom: AppSpacing.sm),
      child: AssistantRunStatusRow(
        label: _status,
        running: false,
        icon: cancelled
            ? 'circle-slash'
            : failed
            ? 'circle-alert'
            : 'circle-check',
        color: _runStatus.color(theme),
      ),
    );
  }

  /// 独立使用（非 compact）时的标题行：与主对话的会话头部同一套排版。
  Widget _header(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          IconTheme(
            data: IconThemeData(size: 16, color: theme.colorScheme.primary),
            child: const LucideIcon('bot'),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              widget.title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
            icon: const LucideIcon('x', size: 16),
          ),
        ],
      ),
    );
  }
}

/// 当前轮的助手步骤在历史里的起始下标。
///
/// 从末尾向前，连续的助手消息与其后的工具结果消息都属于本轮已提交的步骤；
/// 遇到其它角色（派工任务、团队事件、补充消息）即分段，那些内容在界面上是
/// 独立条目。返回下标的尾部由流式气泡接管，之前的部分仍作为历史条目渲染。
int assistantLiveStepStart(List<AssistantMessage> history) {
  int start = history.length;
  for (int index = history.length - 1; index >= 0; index--) {
    final AssistantRole role = history[index].role;
    if (role == AssistantRole.assistant) {
      start = index;
      continue;
    }
    // 工具结果不是段落边界：它归属于前面的助手步骤。
    if (role == AssistantRole.tool) continue;
    return start;
  }
  return start;
}
