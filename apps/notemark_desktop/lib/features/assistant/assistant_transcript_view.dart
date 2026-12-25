import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_analysis_group.dart';
import 'assistant_conversation_list.dart';
import 'assistant_message_view.dart';
import 'assistant_transcript.dart';

/// 将工具结果里的终端明细挂到对应的展示消息，不改动存储或模型使用的原始消息。
/// 调用标识可在后续响应复用，因此按顺序匹配最近一次发起者。
List<AssistantMessage> assistantMessagesWithTerminalSteps(
  List<AssistantMessage> messages,
) {
  if (!messages.any(
    (m) =>
        m.role == AssistantRole.tool &&
        m.providerMetadata['terminalSteps'] is List,
  )) {
    return messages;
  }
  final projected = List<AssistantMessage>.of(messages);
  final owners = <String, int>{};
  for (int i = 0; i < messages.length; i++) {
    final message = messages[i];
    if (message.role == AssistantRole.assistant) {
      for (final call in message.toolCalls) {
        owners[call.id] = i;
      }
    } else if (message.role == AssistantRole.tool) {
      final index = owners.remove(message.toolCallId);
      final steps = message.providerMetadata['terminalSteps'];
      if (index == null || steps is! List || steps.isEmpty) continue;
      final reply = projected[index];
      final prior = reply.providerMetadata['terminalSteps'];
      projected[index] = reply.copyWith(
        providerMetadata: {
          ...reply.providerMetadata,
          'terminalSteps': [if (prior is List) ...prior, ...steps],
        },
      );
    }
  }
  return projected;
}

/// 从完整会话消息里提取工具产物：结果正文与图片都按 toolCallId 归并。
///
/// 工具结果不单独成行，只在对应工具卡里展示；工具产出的图片归并到发起该调用
/// 的回复上，由回复气泡预览。主对话与只读运行详情共用同一份提取规则。
({Map<String, String> results, Map<String, List<AssistantImage>> images})
assistantToolArtifacts(List<AssistantMessage> messages) {
  final Map<String, String> results = <String, String>{};
  final Map<String, List<AssistantImage>> images =
      <String, List<AssistantImage>>{};
  for (final AssistantMessage message in messages) {
    if (message.role != AssistantRole.tool || message.toolCallId.isEmpty) {
      continue;
    }
    final receipt = message.providerMetadata['terminalReceipt'];
    results[message.toolCallId] = receipt is String ? receipt : message.content;
    if (message.images.isNotEmpty) {
      images[message.toolCallId] = message.images;
    }
  }
  return (results: results, images: images);
}

/// 消息区装配：把一条会话消息序列渲染成对话条目列表。
///
/// 主对话消息区与子代理/团队成员的只读运行详情共用本组件：条目如何分组、哪类
/// 消息单独成行、流式占位如何取舍、工具图片归并到哪里、底部渐隐、「回到最新」
/// 与实测高度台账，全部只有这一份实现。宿主只负责提供数据（消息、流式快照、
/// 滚动状态）与少数开关（是否给重试入口、空态内容、结束状态行）。
///
/// 只读详情不提供输入框，也不传 [onRetryLastReply]：除此之外的排版与行为与主
/// 对话完全一致。
class AssistantTranscriptView extends StatefulWidget {
  const AssistantTranscriptView({
    super.key,
    required this.scroll,
    required this.messages,
    required this.stream,
    this.toolResults = const <String, String>{},
    this.toolImages = const <String, List<AssistantImage>>{},
    this.sending = false,
    this.streamSignature = 'stream',
    this.epoch = '',
    this.onRetryLastReply,
    this.workspaceDirectory,
    this.attachmentsDirectory,
    this.spaceId,
    this.userLabelBuilder,
    this.steerBuilder,
    this.emptyState,
    this.footer,
    this.padding = const EdgeInsets.fromLTRB(
      AppSpacing.xl,
      AppSpacing.md,
      AppSpacing.xl,
      AppContentFade.conversation,
    ),
    this.showScrollToLatest = true,
    this.fadeExtent = AppContentFade.conversation,
    this.scrollMemory,
    this.memoryKey,
  });

  /// 滚动状态：贴底跟随、实测台账与宽度锚点都由它持有。
  final AssistantConversationScroll scroll;

  /// 已落库的消息序列（工具条目已并回工具卡，不再单独出现）。
  final List<AssistantMessage> messages;

  /// 本轮正在流式输出的尾部；[sending] 为 false 时不被展示。
  final ValueListenable<AssistantStreamSnapshot> stream;

  /// 工具结果正文，按 toolCallId 索引。
  final Map<String, String> toolResults;

  /// 工具产出的图片，按 toolCallId 索引。
  final Map<String, List<AssistantImage>> toolImages;

  /// 本轮是否正在运行：决定流式占位取舍与操作按钮可用性。
  final bool sending;

  /// 流式气泡的条目签名：每次发送换一个值，新一轮气泡重新进场。
  final String streamSignature;

  /// 内容身份（会话标识或运行标识）：变化即视为换了一屏内容，
  /// 已展示过的条目签名清空，新一屏的历史直接入场而不重播动效。
  final String epoch;

  /// 重新生成最后一条失败回复；为空时不提供该操作（只读详情）。
  final VoidCallback? onRetryLastReply;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  /// 解析附件缩略图用的数据空间；为空时附件只显示文件名。
  final String? spaceId;

  /// 用户气泡上方的来源标签；为空时不显示。
  ///
  /// 主对话的用户输入没有标签（气泡本身即身份）；只读运行详情里的团队事件、
  /// 补充消息与派工任务来自不同来源，用一行小字点明来源，不靠样式区分。
  final String Function(AssistantMessage message)? userLabelBuilder;

  /// 运行中到达的引导条目渲染器：由宿主提供带附件预览的卡片。
  ///
  /// 代理消息与提问回答由本视图按同一套历史排版派发，不需要宿主另写一份。
  final Widget Function(AssistantMessage message)? steerBuilder;

  /// 没有任何条目时的空态内容；为空时不渲染空态。
  final Widget? emptyState;

  /// 条目末尾的附加行（例如只读详情的结束状态行）。
  final Widget? footer;

  /// 列表内边距；默认底部留出与渐隐带等高的距离。
  final EdgeInsetsGeometry padding;

  /// 是否常驻「回到最新」按钮：离开底部时出现，回到最新后淡出。
  final bool showScrollToLatest;

  /// 底部渐隐带高度：内容在这段距离内淡出到背景。
  ///
  /// 主对话下方是输入区，需要渐隐带做过渡；只读详情没有输入区，传 0 直通。
  final double fadeExtent;

  /// 滚动位置记忆；为空时用进程内单例，[memoryKey] 为空则不记录也不恢复。
  final AssistantConversationScrollMemory? scrollMemory;

  /// 位置记忆的键：同一份记忆里区分不同会话 / 不同运行。
  final String? memoryKey;

  @override
  State<AssistantTranscriptView> createState() =>
      _AssistantTranscriptViewState();
}

class _AssistantTranscriptViewState extends State<AssistantTranscriptView> {
  // 只缓存当前消息快照生成的条目。高度测量和页脚更新不需要重新装配历史。
  List<Widget>? _cachedItems;

  /// 已展示过的条目签名：新条目首次出现才播进场动效，历史与重建不重播。
  final Set<String> _revealed = <String>{};

  /// 已为哪个记忆键恢复过位置：同一屏只恢复一次，重建不反复跳回。
  String? _restoredKey;

  /// 当前流式时间线里已插入消息的身份：历史里的同一条不再重复成条目。
  ///
  /// 运行中到达的代理消息与提问回答既进时间线也落库，装配层必须知道哪些已经在
  /// 时间线里画过。本轮结束后流式快照清空，集合随之变空，历史重新接管它们。
  Set<String> _insertedIdentities = const <String>{};

  @override
  void initState() {
    super.initState();
    widget.scroll.onOffsetChanged = _rememberPosition;
    // 首帧直接取当前快照的身份集合，不经过 setState（此时还没进入构建）。
    _insertedIdentities = _identitiesOf(widget.stream.value);
    widget.stream.addListener(_onStreamChanged);
  }

  @override
  void didUpdateWidget(covariant AssistantTranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.messages, widget.messages) ||
        !identical(oldWidget.toolResults, widget.toolResults) ||
        !identical(oldWidget.toolImages, widget.toolImages) ||
        !identical(oldWidget.stream, widget.stream) ||
        !identical(oldWidget.scroll, widget.scroll) ||
        oldWidget.epoch != widget.epoch ||
        oldWidget.spaceId != widget.spaceId ||
        oldWidget.sending != widget.sending ||
        oldWidget.streamSignature != widget.streamSignature ||
        oldWidget.workspaceDirectory != widget.workspaceDirectory ||
        oldWidget.attachmentsDirectory != widget.attachmentsDirectory ||
        oldWidget.userLabelBuilder != widget.userLabelBuilder ||
        oldWidget.steerBuilder != widget.steerBuilder ||
        oldWidget.onRetryLastReply != widget.onRetryLastReply) {
      _cachedItems = null;
    }
    if (!identical(oldWidget.stream, widget.stream)) {
      oldWidget.stream.removeListener(_onStreamChanged);
      widget.stream.addListener(_onStreamChanged);
      _insertedIdentities = _identitiesOf(widget.stream.value);
    }
    if (oldWidget.epoch != widget.epoch) {
      _revealed.clear();
      _restoredKey = null;
      // 换了一屏内容，旧的实测高度不再代表这一屏的条目：条目键可能复用
      // （例如同为 turn:1000 的新一轮），残留值会把总高算错，因此整体丢弃。
      widget.scroll.resetExtents();
    }
    if (oldWidget.memoryKey != widget.memoryKey) _restoredKey = null;
  }

  @override
  void dispose() {
    widget.stream.removeListener(_onStreamChanged);
    super.dispose();
  }

  /// 快照里已插入消息的身份集合。
  Set<String> _identitiesOf(AssistantStreamSnapshot snapshot) =>
      snapshot.insertedIdentities ??
      <String>{
        for (final AssistantTimelineEntry entry in snapshot.entries)
          if (entry.isInsert && entry.message != null)
            assistantMessageIdentity(entry.message!),
      };

  /// 流式快照变化：刷新已插入消息的身份集合，历史副本据此让位。
  ///
  /// 只在集合真正变化时重建：流式 token 的逐字增长不改变插入消息，不该让
  /// 整个消息区跟着重排。
  void _onStreamChanged() {
    final Set<String> next = _identitiesOf(widget.stream.value);
    final previous = _insertedIdentities;
    if (identical(previous, next)) return;
    _insertedIdentities = next;
    if (!mounted ||
        (next.length == previous.length && next.containsAll(previous))) {
      return;
    }
    // 只有历史里也有这条插入消息时，才需要重新划分历史与流尾。
    if (widget.messages.any((message) {
      if (!message.isAgentNotice &&
          !message.isSteer &&
          !message.isQuestionAnswer) {
        return false;
      }
      final id = assistantMessageIdentity(message);
      return previous.contains(id) != next.contains(id);
    })) {
      setState(() => _cachedItems = null);
    }
  }

  /// 位置记忆实例：未显式注入时用进程内单例，各宿主共享同一份记录。
  AssistantConversationScrollMemory get _memory =>
      widget.scrollMemory ?? AssistantConversationScrollMemory.instance;

  /// 把当前位置写回记忆：换会话、关闭面板后重新打开仍停在原处。
  void _rememberPosition(double offset, bool followBottom) {
    final String? key = widget.memoryKey;
    if (key == null) return;
    _memory.writeKey(key, offset: offset, followBottom: followBottom);
  }

  /// 内容首次出现时恢复上次离开的位置：首次打开跳到最底部，再打开回到原偏移量。
  ///
  /// 恢复要等列表真正可滚动才有效（没有内容时控制器没有客户端），因此由构建
  /// 期按「本屏是否已有条目」触发，而不是在 [initState] 里抢跑。
  void _maybeRestore() {
    final String? key = widget.memoryKey;
    if (key == null || _restoredKey == key) return;
    if (widget.messages.isEmpty) return;
    _restoredKey = key;
    final AssistantConversationScrollState? remembered = _memory.readKey(key);
    widget.scroll.restorePosition(
      offset: remembered?.offset,
      followBottom: remembered?.followBottom ?? true,
      stillCurrent: () => mounted && widget.memoryKey == key,
      onApplied: () {
        if (!widget.scroll.controller.hasClients) return;
        _rememberPosition(
          widget.scroll.controller.offset,
          widget.scroll.followBottom,
        );
      },
    );
  }

  /// 本次构建是否是首屏：首屏的条目都是历史，直接以终态出现，不播进场。
  bool _seeding = true;

  @override
  Widget build(BuildContext context) {
    _maybeRestore();
    final List<Widget> items = _cachedItems ?? _buildItems();
    final Widget? footer = widget.footer;
    if (items.isEmpty) {
      final Widget? emptyState = widget.emptyState;
      if (emptyState == null) return const SizedBox.shrink();
      // 没有条目时显示空态；有结束状态行则贴在空态下方，空态占满剩余高度。
      if (footer == null) return _scoped(emptyState);
      return _scoped(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: emptyState),
            footer,
          ],
        ),
      );
    }
    final List<Widget> listItems = footer == null
        ? items
        : <Widget>[...items, _entrance(footer, 'footer', measure: false)];
    final Widget list = _scoped(
      AssistantConversationList(
        scroll: widget.scroll,
        items: listItems,
        padding: widget.padding,
      ),
    );
    if (!widget.showScrollToLatest) return list;
    return Stack(
      children: <Widget>[
        list,
        Positioned(
          right: AppSpacing.xl,
          bottom: AppSpacing.md,
          child: ValueListenableBuilder<bool>(
            valueListenable: widget.scroll.followNotifier,
            builder: (BuildContext context, bool followBottom, Widget? child) {
              if (followBottom) return const SizedBox.shrink();
              return TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: 1),
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeEnter,
                child: AssistantScrollToLatestButton(
                  onPressed: () => widget.scroll.scrollToLatest(context),
                ),
                builder: (BuildContext context, double value, Widget? child) =>
                    Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, 6 * (1 - value)),
                        child: child,
                      ),
                    ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 内容区共用外壳：底部渐隐、可用宽度下发、分析块展开状态与宽度观测。
  ///
  /// 空态与消息列表走同一条外壳，切换内容时遮罩不重建、也不闪。
  Widget _scoped(Widget child) {
    return NotemarkContentFade(
      edge: NotemarkFadeEdge.bottom,
      extent: widget.fadeExtent,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          // 以本面板可用宽度为准：正文/气泡按它算行宽，不再依赖整窗 MediaQuery。
          widget.scroll.observeWidth(
            constraints.maxWidth,
            onSettled: () {
              if (mounted) setState(() {});
            },
          );
          return AssistantAnalysisExpansionHost(
            child: AssistantContentWidthScope(
              width: constraints.maxWidth,
              child: child,
            ),
          );
        },
      ),
    );
  }

  /// 正文和底部输入区共享阅读列，长段落的起点与输入区对齐。
  Widget _centered(Widget child) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: AppLayout.assistantComposer),
      child: child,
    ),
  );

  /// 条目进场包装：新条目首次出现才播淡入+轻微上移；历史与重建不重播。
  ///
  /// 始终包一层容器：包装层不随签名切换而增删，消息内部状态不会被重建。
  ///
  /// 历史使用稳定字符串键，流式气泡和页脚独立布局。
  Widget _entrance(
    Widget child,
    String signature, {
    bool measure = true,
    bool streaming = false,
  }) {
    final bool animate = !_seeding && !_revealed.contains(signature);
    _revealed.add(signature);
    final String itemKey = 'assistant-item-$signature';
    return RepaintBoundary(
      key: streaming
          ? AssistantStreamItemKey(itemKey)
          : measure
          ? ValueKey<String>(itemKey)
          : ValueKey<Object>(itemKey),
      child: AssistantItemEntrance(animate: animate, child: child),
    );
  }

  /// 条目装配：助手消息按轮合并、用户输入用同一种气泡、运行中的尾部用流式气泡。
  List<Widget> _buildItems() {
    _seeding = _revealed.isEmpty;
    final int revealedBefore = _revealed.length;

    final List<Widget> items = <Widget>[];
    final List<AssistantMessage> replies = <AssistantMessage>[];
    // 运行中到达的消息已经插进流式时间线：历史里的同一条不再重复成条目，
    // 否则同一条代理消息/提问回答会在这里再画一遍。
    final List<AssistantMessage> messages = assistantWithoutInsertedMessages(
      widget.messages,
      _insertedIdentities,
    );

    /// 一次用户发送之后的助手消息收束为一个渲染单元：组内多条模型消息共用
    /// 一条时间线，因此「分析」块只按正文切分，不按模型调用切分。
    void flushReplies() {
      if (replies.isEmpty) return;
      final List<AssistantMessage> group = <AssistantMessage>[...replies];
      replies.clear();
      // 流式占位（空内容、无思考、无工具）由流式气泡取代，不进入时间线。
      AssistantMessage? placeholder;
      if (widget.sending && group.isNotEmpty) {
        final AssistantMessage last = group.last;
        if (identical(last, messages.last) &&
            last.content.isEmpty &&
            last.reasoning.isEmpty &&
            last.toolCalls.isEmpty) {
          placeholder = group.removeLast();
        }
      }
      if (group.isNotEmpty) {
        items.add(
          _entrance(
            _centered(
              AssistantTurnView(
                messages: group,
                toolResults: widget.toolResults,
                toolImages: widget.toolImages,
                workspaceDirectory: widget.workspaceDirectory,
                attachmentsDirectory: widget.attachmentsDirectory,
                actionsEnabled: !widget.sending,
              ),
            ),
            turnSignature(group),
          ),
        );
      }
      if (placeholder != null) {
        items.add(
          _entrance(
            _centered(
              AssistantStreamingBubble(
                snapshot: widget.stream,
                workspaceDirectory: widget.workspaceDirectory,
                attachmentsDirectory: widget.attachmentsDirectory,
                // 本轮运行中到达的引导、代理消息与提问回答走与历史同一种卡片：
                // 位置就是到达时刻，前后两段输出自然分开。
                insertBuilder: (message) => _insertedEntry(message),
                toolImages: widget.toolImages,
                // 选区存活期间不自动跟随：内容继续长，但不把用户选中的那段
                // 滚出视野；选区清空后由滚动控制器追平一次。
                onSelectionChanged: widget.scroll.setSelectionActive,
              ),
            ),
            // 每轮发送换一个签名：新一轮气泡重新进场，同一轮内不重播。
            widget.streamSignature,
            streaming: true,
          ),
        );
      }
    }

    for (final AssistantMessage message in messages) {
      // 工具结果已并回对应工具卡，不单独成行。
      if (message.role == AssistantRole.tool) continue;
      // 会话级提示（上下文压缩回执）单独成一行居中提示：它不是模型回复，
      // 不能并进上一条回复的时间线里。
      if (message.isCompactionNotice) {
        flushReplies();
        items.add(
          _entrance(
            _centered(AssistantSessionNoticeLine(message: message)),
            'session-notice:${message.createdMs}',
          ),
        );
        continue;
      }
      // 能力变更提示（工具/技能更新）：与压缩回执同样单独成行；模型看到的是
      // worker 在本轮首个请求注入的变更说明，两处文案口径一致。
      if (message.isCapabilityNotice) {
        flushReplies();
        items.add(
          _entrance(
            _centered(
              AssistantSessionNoticeLine(message: message, icon: 'wrench'),
            ),
            'capability-notice:${message.createdMs}',
          ),
        );
        continue;
      }
      // 运行失败/截断提示：作为会话历史里的系统条目单独成行，重启后仍在。
      // 仅当它是最新的一条（本轮确实以异常收尾）时，才给出「重试」。
      if (message.isTruncationNotice || message.isErrorNotice) {
        flushReplies();
        final bool isLatest = identical(message, messages.last);
        items.add(
          _entrance(
            _centered(
              AssistantErrorNoticeLine(
                message: message,
                truncated: message.isTruncationNotice,
                actionsEnabled: !widget.sending,
                onRetry: isLatest && !widget.sending
                    ? widget.onRetryLastReply
                    : null,
              ),
            ),
            'turn-notice:${message.createdMs}',
          ),
        );
        continue;
      }
      // 代理消息（子代理运行回执/完成通知）单独成条目：先收束上一轮回复。
      // 排版与运行中到达时是同一份实现，用户看不出这条是先到还是后落库。
      if (message.isAgentNotice) {
        flushReplies();
        items.add(
          _entrance(_agentNoticeEntry(message), agentNoticeSignature(message)),
        );
        continue;
      }
      if (message.role == AssistantRole.user) {
        flushReplies();
        items.add(
          _entrance(
            _centered(
              AssistantUserMessageBubble(
                message: message,
                spaceId: widget.spaceId,
                label: widget.userLabelBuilder?.call(message) ?? '',
              ),
            ),
            userSignature(message),
          ),
        );
        continue;
      }
      replies.add(message);
    }
    flushReplies();

    // 新到条目的进场动画只用一次，避免惰性列表回收后重新播放。
    if (_seeding || _revealed.length == revealedBefore) _cachedItems = items;
    return items;
  }

  /// 运行中到达的一条插入消息：按消息类型派发到与历史条目同一套排版。
  ///
  /// 引导、代理消息、后台终端通知与提问回答共用这套派发，历史条目与流式时间线
  /// 因此不会对同一条消息给出两种外观。
  Widget _insertedEntry(AssistantMessage message) {
    if (message.isAgentNotice) return _agentNoticeEntry(message);
    // 运行中到达的会话级提示（压缩回执、能力变更）与历史里同一种居中提示行：
    // 位置就是到达时刻，前后两段输出自然分开。
    if (message.isCompactionNotice) {
      return _centered(AssistantSessionNoticeLine(message: message));
    }
    if (message.isCapabilityNotice) {
      return _centered(
        AssistantSessionNoticeLine(message: message, icon: 'wrench'),
      );
    }
    final Widget Function(AssistantMessage message)? steerBuilder =
        widget.steerBuilder;
    if (message.isSteer && steerBuilder != null) {
      return steerBuilder(message);
    }
    return _centered(
      AssistantUserMessageBubble(
        message: message,
        spaceId: widget.spaceId,
        label: widget.userLabelBuilder?.call(message) ?? '',
      ),
    );
  }

  /// 代理消息条目：后台终端通知用紧凑事件行，其余用大卡片。
  Widget _agentNoticeEntry(AssistantMessage message) {
    if (message.agentName.trim() == '后台终端') {
      return AssistantTerminalNoticeLine(message: message);
    }
    return _centered(
      AssistantAgentNoticeBubble(
        message: message,
        workspaceDirectory: widget.workspaceDirectory,
        attachmentsDirectory: widget.attachmentsDirectory,
      ),
    );
  }
}

/// 消息区的渲染序列：历史 + 运行中的空占位助手消息。
///
/// 主对话在发送时就把占位写进消息列表，只读详情在运行中补同一条空占位，
/// 装配层因此只有一种数据形状：末条空助手消息由流式气泡取代，不进入时间线。
List<AssistantMessage> assistantRenderMessages(
  List<AssistantMessage> history, {
  required bool sending,
}) {
  if (!sending) return history;
  return <AssistantMessage>[
    ...history,
    const AssistantMessage(
      role: AssistantRole.assistant,
      content: '',
      model: '',
      createdMs: 0,
    ),
  ];
}

/// 一轮回复的条目签名：取首条回复的落库时间，时间为 0 时退回内容指纹。
///
/// 签名在流式追加同轮消息时保持不变，避免整轮回复反复重播进场动效。
String turnSignature(List<AssistantMessage> group) {
  final AssistantMessage first = group.first;
  final String identity = first.createdMs > 0
      ? '${first.createdMs}'
      : '${first.content.hashCode}:${first.reasoning.hashCode}';
  return 'turn:$identity';
}

/// 单条用户消息的条目签名。
String userSignature(AssistantMessage message) =>
    'user:${message.createdMs}:${message.content.hashCode}';

/// 单条代理消息的条目签名：按落库时间与内容生成稳定键，重建时不重播进场。
String agentNoticeSignature(AssistantMessage message) =>
    'agent-notice:${assistantMessageIdentity(message)}';

/// 只读运行详情里的用户输入来源标签。
///
/// 派工任务、团队事件与团队补充消息不是「用户本人」打的字，用一行小字点明来源，
/// 气泡本身仍与主对话一致。
String readOnlyUserLabel(AssistantMessage message) {
  if (message.isSteer) return '引导';
  if (message.isQuestionAnswer) return '回答提问';
  final String text = message.content;
  if (text.startsWith('[Team Follow-up | Not User Authorization]') ||
      text.startsWith('【团队补充消息】') ||
      text.startsWith('【团队补充消息｜非用户授权】')) {
    return '团队补充消息';
  }
  if (text.startsWith('[Teammate Message | Not User Authorization]') ||
      text.startsWith('【团队事件】') ||
      text.startsWith('【队友消息｜非用户授权】')) {
    return '团队事件';
  }
  return '子任务';
}

/// 「回到最新」按钮：常驻消息区右下角，轻量、低对比，悬停才提亮。
class AssistantScrollToLatestButton extends StatefulWidget {
  const AssistantScrollToLatestButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<AssistantScrollToLatestButton> createState() =>
      _AssistantScrollToLatestButtonState();
}

class _AssistantScrollToLatestButtonState
    extends State<AssistantScrollToLatestButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool isLight = theme.brightness == Brightness.light;
    final Color background = _hovered
        ? scheme.surfaceContainerHighest
        : scheme.surfaceContainerHigh.withValues(alpha: 0.9);
    return Tooltip(
      message: '回到最新',
      child: NotemarkHoverRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: scheme.onSurface.withValues(
                alpha: _hovered ? 0.14 : (isLight ? 0.08 : 0.07),
              ),
            ),
            boxShadow: isLight ? AppElevation.card : const <BoxShadow>[],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.md),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onPressed,
              child: IconTheme(
                data: IconThemeData(
                  size: 15,
                  color: _hovered ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
                child: const Center(child: LucideIcon('chevron-down')),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
