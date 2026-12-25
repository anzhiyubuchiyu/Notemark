import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show
        SelectedContent,
        SelectionEdgeUpdateEvent,
        SelectionEventType,
        SelectionResult;
import 'package:flutter/services.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../../app/app_text_scale.dart';
import '../../shared/format.dart';
import 'assistant_analysis_group.dart';
import 'markdown_link_actions.dart';

/// 一次流式生成的展示快照。主对话与子代理只读详情共用。
class AssistantStreamSnapshot {
  const AssistantStreamSnapshot({
    this.entries = const <AssistantTimelineEntry>[],
    this.status = '',
    this.retrying = false,
    this.insertedIdentities,
  });

  /// 按到达顺序排列的正文、思考与工具调用。
  final List<AssistantTimelineEntry> entries;

  /// 同一批插入消息随正文增量复用。手工装配的快照可由视图从条目推导。
  final Set<String>? insertedIdentities;

  final String status;

  /// 本轮是否处于自动重试回退窗口。
  ///
  /// 重试会回退当前 attempt 的半截正文，内容瞬间变短；流式气泡据此在重试
  /// 期间保持峰值高度，避免列表高度塌缩把用户已上翻的阅读位置 clamp 回底部。
  final bool retrying;
}

/// 助手回复的时间线条目：正文片段、思考片段、一次工具调用或在运行中插入的会话消息。
///
/// 消息视图与流式气泡共用该顺序模型，思考与工具调用都按实际发生位置记录，
/// 再由「分析」块把相邻的思考与工具调用收在一起。插入条目承载一条会话消息
/// （引导、代理消息、提问回答）：它把前后两段输出分开，位置就是消息到达的
/// 时刻，本轮结束后由会话历史里的同一条消息接替。
class AssistantTimelineEntry {
  const AssistantTimelineEntry.text(this.text)
    : kind = AssistantTimelineEntryKind.text,
      images = const [],
      reasoning = '',
      activity = null,
      running = false,
      message = null;

  const AssistantTimelineEntry.thinking(this.reasoning)
    : kind = AssistantTimelineEntryKind.thinking,
      images = const [],
      text = '',
      activity = null,
      running = false,
      message = null;

  const AssistantTimelineEntry.tool(
    this.activity, {
    this.running = false,
    this.images = const [],
  }) : kind = AssistantTimelineEntryKind.tool,
       text = '',
       reasoning = '',
       message = null;

  /// 运行中到达的一条会话消息：正文、附件与到达时刻都在 [message] 里。
  ///
  /// 引导、代理消息（子代理回执/完成通知、后台终端通知）与提问回答都走这个
  /// 条目：它们把前后两段输出分开，位置就是消息到达的时刻。
  const AssistantTimelineEntry.insert(AssistantMessage this.message)
    : kind = AssistantTimelineEntryKind.insert,
      images = const [],
      text = '',
      reasoning = '',
      activity = null,
      running = false;

  final AssistantTimelineEntryKind kind;

  /// 流式工具返回的图片，历史消息通过 toolCallId 从会话投影读取。
  final List<AssistantImage> images;

  /// 正文片段；思考、工具与插入条目为空串。
  final String text;

  /// 思考片段；其余条目为空串。
  final String reasoning;

  /// 工具调用活动；正文、思考与插入条目为 null。
  final AssistantActivity? activity;

  /// 工具是否仍在调用中，只影响状态图标与文案。
  final bool running;

  /// 插入条目携带的会话消息；其余条目为 null。
  final AssistantMessage? message;

  bool get isTool => kind == AssistantTimelineEntryKind.tool;

  bool get isThinking => kind == AssistantTimelineEntryKind.thinking;

  bool get isInsert => kind == AssistantTimelineEntryKind.insert;
}

/// 时间线条目类型。
enum AssistantTimelineEntryKind { text, thinking, tool, insert }

/// 助手消息：无气泡背景，左侧正文 + 元信息 + 操作行。
class AssistantMessageView extends StatelessWidget {
  const AssistantMessageView({
    super.key,
    required this.message,
    required this.toolResults,
    this.toolImages = const <String, List<AssistantImage>>{},
    this.onRetry,
    this.actionsEnabled = true,
    this.showMeta = true,
    this.workspaceDirectory,
    this.attachmentsDirectory,
  });

  final AssistantMessage message;
  final Map<String, String> toolResults;

  /// 工具产出的图片，按 toolCallId 索引，内联到对应工具步骤下方。
  final Map<String, List<AssistantImage>> toolImages;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  /// 重新生成这条回复；为 null 时不显示该操作。
  final VoidCallback? onRetry;

  /// 运行中禁用操作，避免与流式轮次并发。
  final bool actionsEnabled;

  /// 是否显示模型名与时间；同一轮内连续的回复块只在第一块上显示。
  final bool showMeta;

  @override
  Widget build(BuildContext context) {
    final List<String> meta = <String>[
      if (message.model.isNotEmpty) message.model,
      if (message.createdMs > 0) formatTimestamp(message.createdMs),
    ];
    final List<AssistantTimelineEntry> entries = messageTimelineEntries(
      message,
      toolResults,
    );
    return _AssistantReplyBody(
      identity:
          'message:${message.createdMs}:${message.content.hashCode}:'
          '${message.reasoning.hashCode}',
      meta: meta,
      entries: entries,
      toolImages: toolImages,
      hasActions: assistantHasContent(message.content) && onRetry != null,
      onRetry: onRetry,
      actionsEnabled: actionsEnabled,
      showMeta: showMeta,
      bodyStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.6),
      workspaceDirectory: workspaceDirectory,
      attachmentsDirectory: attachmentsDirectory,
    );
  }
}

/// 一次用户发送得到的整段助手回复：把同轮的多条模型消息合并成一条时间线。
///
/// 一次响应可能分多次模型调用完成（每次调用各存一条助手消息），但「分析」
/// 块只按正文切分：正文之间的思考与工具调用无论来自第几次调用都并在一起，
/// 正文出现才收束当前分析块。
class AssistantTurnView extends StatelessWidget {
  const AssistantTurnView({
    super.key,
    required this.messages,
    required this.toolResults,
    this.toolImages = const <String, List<AssistantImage>>{},
    this.onRetry,
    this.actionsEnabled = true,
    this.showMeta = true,
    this.workspaceDirectory,
    this.attachmentsDirectory,
  });

  /// 同一次用户发送之后、下一条用户消息之前的助手消息，按发生顺序排列。
  final List<AssistantMessage> messages;

  final Map<String, String> toolResults;

  /// 工具产出的图片，按 toolCallId 索引，内联到对应工具步骤下方。
  final Map<String, List<AssistantImage>> toolImages;

  /// 重新生成这条回复；为 null 时不显示该操作。
  final VoidCallback? onRetry;

  final bool actionsEnabled;

  /// 是否显示模型名与时间；同一轮内连续的回复只在首块上显示。
  final bool showMeta;

  final String? workspaceDirectory;
  final String? attachmentsDirectory;

  @override
  Widget build(BuildContext context) {
    if (messages.isEmpty) {
      return const SizedBox.shrink();
    }
    final AssistantMessage first = messages.first;
    final bool hasText = messages.any(
      (AssistantMessage message) => assistantHasContent(message.content),
    );
    return _AssistantReplyBody(
      // 本轮的稳定身份：只取首条回复的落库时间（缺失时退回内容指纹）。
      // 同一轮里后续模型消息提交时不改变该值，用户展开的分析块因此不会被收起。
      identity:
          'turn:${first.createdMs > 0 ? '${first.createdMs}' : '${first.content.hashCode}:${first.reasoning.hashCode}'}'
          ':${first.model}',
      meta: <String>[
        if (first.model.isNotEmpty) first.model,
        if (first.createdMs > 0) formatTimestamp(first.createdMs),
      ],
      entries: <AssistantTimelineEntry>[
        for (final AssistantMessage message in messages)
          ...messageTimelineEntries(message, toolResults),
      ],
      toolImages: toolImages,
      hasActions: hasText && onRetry != null,
      onRetry: onRetry,
      actionsEnabled: actionsEnabled,
      showMeta: showMeta,
      bodyStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.6),
      workspaceDirectory: workspaceDirectory,
      attachmentsDirectory: attachmentsDirectory,
    );
  }
}

/// 回复块共用的排版：元信息、时间线、图片与操作行。
///
/// 单条消息视图与整轮回复视图只在「怎样得到 entries / meta」上不同，
/// 排版与操作行为完全一致。
class _AssistantReplyBody extends StatelessWidget {
  const _AssistantReplyBody({
    required this.identity,
    required this.meta,
    required this.entries,
    required this.toolImages,
    required this.hasActions,
    required this.onRetry,
    required this.actionsEnabled,
    required this.showMeta,
    required this.bodyStyle,
    required this.workspaceDirectory,
    required this.attachmentsDirectory,
  });

  /// 本视图的稳定身份：分析块的会话级展开记录用它区分不同消息/不同轮次。
  final String identity;

  final List<String> meta;
  final List<AssistantTimelineEntry> entries;
  final Map<String, List<AssistantImage>> toolImages;
  final bool hasActions;
  final VoidCallback? onRetry;
  final bool actionsEnabled;
  final bool showMeta;
  final TextStyle? bodyStyle;
  final String? workspaceDirectory;
  final String? attachmentsDirectory;

  /// 本条回复是否可一键复制：只看是否存在非空白的正文块。
  ///
  /// 拼接结果只在按下「复制」时才算：每次构建都拼一遍会在长回复上反复复制
  /// 整段正文，而构建只需要判断按钮显不显示。
  static bool _hasCopyableText(List<AssistantTimelineEntry> entries) {
    for (final AssistantTimelineEntry entry in entries) {
      if (entry.kind == AssistantTimelineEntryKind.text &&
          assistantHasContent(entry.text)) {
        return true;
      }
    }
    return false;
  }

  /// 一键复制的正文：只拼接正文块，不含思考与工具细节。
  static String _copyTextOf(List<AssistantTimelineEntry> entries) => entries
      .where(
        (AssistantTimelineEntry entry) =>
            entry.kind == AssistantTimelineEntryKind.text,
      )
      .map((AssistantTimelineEntry entry) => entry.text)
      .join('\n\n')
      .trim();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool copyable = _hasCopyableText(entries);
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (showMeta && meta.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs + 2),
              child: Text(
                meta.join('  ·  '),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.85,
                  ),
                ),
              ),
            ),
          if (entries.isNotEmpty)
            // 正文限宽：窗口再宽也保持舒适行宽，不让段落拉成一条长行。
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: AssistantTimelineView(
                identity: identity,
                entries: entries,
                bodyStyle: bodyStyle,
                workspaceDirectory: workspaceDirectory,
                attachmentsDirectory: attachmentsDirectory,
                toolImages: toolImages,
              ),
            )
          else
            Text('…', style: theme.textTheme.bodyMedium),
          if (hasActions || copyable) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Row(
              children: <Widget>[
                if (copyable)
                  _MessageAction(
                    icon: 'copy',
                    label: '复制',
                    enabled: true,
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: _copyTextOf(entries)),
                      );
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        const SnackBar(
                          content: Text('已复制'),
                          duration: Duration(milliseconds: 1200),
                        ),
                      );
                    },
                  ),
                if (copyable && onRetry != null)
                  const SizedBox(width: AppSpacing.xs),
                if (onRetry != null)
                  _MessageAction(
                    icon: 'rotate-ccw',
                    label: '重试',
                    enabled: actionsEnabled,
                    onPressed: onRetry!,
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
        ],
      ),
    );
  }
}

/// 一条会话消息的稳定身份：运行中插入的时间线条目与历史里的同一条消息据此
/// 判等。
///
/// 落库消息带落库时刻，同一时刻里再按角色、标记与内容区分（同一毫秒可能落
/// 多条通知）；未落库的占位没有时刻，退回内容指纹。
String assistantMessageIdentity(AssistantMessage message) {
  final String content = message.content;
  final String agent = message.agentName;
  final String pending = message.providerMetadata['steerPendingId'] is String
      ? message.providerMetadata['steerPendingId'] as String
      : '';
  return <Object?>[
    message.createdMs,
    message.role.wireName,
    message.isSteer,
    message.isQuestionAnswer,
    message.isAgentNotice,
    message.isCompactionNotice,
    message.isCapabilityNotice,
    message.isErrorNotice,
    message.isTruncationNotice,
    agent,
    pending,
    content.length,
    content.hashCode,
  ].join('|');
}

/// 历史里已经由运行中时间线画过的消息：装配层跳过它们，同一条消息不会
/// 在流式气泡与历史条目里各出现一次。
List<AssistantMessage> assistantWithoutInsertedMessages(
  List<AssistantMessage> messages,
  Set<String> insertedIdentities,
) {
  if (insertedIdentities.isEmpty) return messages;
  return <AssistantMessage>[
    for (final AssistantMessage message in messages)
      if (!insertedIdentities.contains(assistantMessageIdentity(message)))
        message,
  ];
}

/// 文本里是否至少有一个非空白字符。
///
/// 只为判断「有没有内容」而整段 trim 会为目标串复制一份：流式正文与工具
/// 结果动辄数十万字符，而消息区每帧都要对每条消息重算一次。这里按有界扫描
/// 代替；开头一段扫不到时再退回整段判断，保证与 trim 语义一致。
bool assistantHasContent(String value) {
  const int scanLimit = 4096;
  final int limit = value.length <= scanLimit ? value.length : scanLimit;
  for (int index = 0; index < limit; index++) {
    final int unit = value.codeUnitAt(index);
    if (unit != 0x20 &&
        unit != 0x09 &&
        unit != 0x0A &&
        unit != 0x0B &&
        unit != 0x0C &&
        unit != 0x0D &&
        unit != 0xA0 &&
        unit != 0x3000 &&
        unit != 0xFEFF) {
      return true;
    }
  }
  return value.length > scanLimit && value.trim().isNotEmpty;
}

/// 把已保存的消息展开为时间线条目：思考在前，其后是正文与本次响应的工具调用。
///
/// 模型的一次响应先输出思考、再输出正文并发起工具调用，因此该顺序与真实发生
/// 时间一致；多轮调用由多条消息的先后顺序表达。只有空白的正文不产生正文条目：
/// 它既不可见，也不应该因此把前后的思考与工具切成两个分析块。
List<AssistantTimelineEntry> messageTimelineEntries(
  AssistantMessage message,
  Map<String, String> toolResults,
) => <AssistantTimelineEntry>[
  if (assistantHasContent(message.reasoning))
    AssistantTimelineEntry.thinking(message.reasoning),
  if (assistantHasContent(message.content))
    AssistantTimelineEntry.text(message.content),
  for (final AssistantToolCall call in message.toolCalls) ...[
    AssistantTimelineEntry.tool(
      AssistantActivity(
        toolName: call.name,
        toolCallId: call.id,
        argumentsJson: call.argumentsJson,
        result: toolResults[call.id] ?? '',
        status: call.name == 'terminal_send'
            ? terminalSendStatus(toolResults[call.id] ?? '')
            : (toolResults[call.id] ?? '').isEmpty
            ? '已调用'
            : '已完成',
      ),
    ),
    for (final step in AssistantActivity.terminalSteps(
      message.providerMetadata['terminalSteps'],
    ))
      if (step.parentToolCallId == call.id) AssistantTimelineEntry.tool(step),
  ],
];

/// 按时间顺序渲染正文与分析块；消息视图与流式气泡共用。
class AssistantTimelineView extends StatefulWidget {
  const AssistantTimelineView({
    super.key,
    required this.entries,
    this.identity = '',
    this.bodyStyle,
    this.running = false,
    this.workspaceDirectory,
    this.attachmentsDirectory,
    this.insertBuilder,
    this.onSelectionChanged,
    this.tailKey,
    this.tailOverride,
    this.toolImages = const <String, List<AssistantImage>>{},
  });

  final List<AssistantTimelineEntry> entries;

  /// 贴在时间线最末尾那一块上的定位 key：流式气泡拿它判断指针是否按在
  /// 正在增长的那一块里。
  final Key? tailKey;

  /// 冻结中的末端块：非空且起始下标对得上时，用它的快照内容渲染。
  ///
  /// 只有正在写的那一块需要冻结，其余块始终按最新内容渲染。
  final AssistantTimelineBlock? tailOverride;

  /// 本视图的稳定身份：分析块展开记录按「视图身份 + 块起始下标」区分。
  ///
  /// 同一作用域里会同时挂多条消息、历史与流式气泡；只按下标会让不同视图的
  /// 同名块共用一条展开记录，展开一个就把另一个收起。
  final String identity;

  /// 插入消息条目的渲染器：由宿主按消息类型派发（引导卡片、代理消息卡片、
  /// 后台终端行、回答提问记录）。
  ///
  /// 为空时退回内置的轻量条目，保证插入消息的正文不会被静默丢掉。
  final Widget Function(AssistantMessage message)? insertBuilder;

  /// 消息区选区的变化回调：选中文本时给出内容，清空选区时给出 null。
  ///
  /// 流式气泡用它暂停内容刷新：流式追加会重排文字，正在拖选的锚点会跟着
  /// 文本增长而漂移；先把画面冻结在用户开始选择的那一刻，选区结束再追平。
  final ValueChanged<SelectedContent?>? onSelectionChanged;

  /// 宿主给定的正文样式；字号以「正文字体大小」为准。
  final TextStyle? bodyStyle;

  /// 流式输出中：最后一个分析块的展开内容末尾显示运行计时。
  final bool running;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  /// 工具产出的图片，按 toolCallId 索引，内联到对应分析步骤下方。
  final Map<String, List<AssistantImage>> toolImages;

  @override
  State<AssistantTimelineView> createState() => _AssistantTimelineViewState();

  /// 正文字号以「正文字体大小」为准；未挂载字号作用域时沿用宿主样式。
  TextStyle? _bodyStyle(double? bodyFontSize) {
    if (bodyFontSize == null) return bodyStyle;
    return (bodyStyle ?? const TextStyle()).copyWith(fontSize: bodyFontSize);
  }
}

typedef _RenderedBlock = ({
  AssistantTimelineBlock block,
  Widget view,
  bool live,
});

class _AssistantTimelineViewState extends State<AssistantTimelineView> {
  // 只保留上一帧的可见分块。复用前文时同时核对内容，允许重试与同长度替换。
  Map<int, _RenderedBlock> _previous = const <int, _RenderedBlock>{};

  @override
  void didUpdateWidget(covariant AssistantTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.identity != oldWidget.identity ||
        widget.bodyStyle != oldWidget.bodyStyle ||
        widget.workspaceDirectory != oldWidget.workspaceDirectory ||
        widget.attachmentsDirectory != oldWidget.attachmentsDirectory ||
        widget.insertBuilder != oldWidget.insertBuilder ||
        widget.toolImages != oldWidget.toolImages) {
      _previous = const <int, _RenderedBlock>{};
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _previous = const <int, _RenderedBlock>{};
  }

  @override
  Widget build(BuildContext context) {
    final style = widget._bodyStyle(AppBodyFontSize.maybeOf(context));
    final blocks = groupAssistantTimeline(widget.entries);
    final frozen = widget.tailOverride;
    final next = <int, _RenderedBlock>{};
    final children = <Widget>[];
    for (final current in blocks) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AppSpacing.xs + 2));
      }
      // 按下时的末块可能已移到中间，按起始下标匹配冻结内容。
      final block = frozen != null && frozen.startIndex == current.startIndex
          ? frozen
          : current;
      final bool last = identical(current, blocks.last);
      final bool live = widget.running && last && block.isAnalysis;
      final old = _previous[block.startIndex];
      final Widget view;
      if (old != null &&
          identical(old.block.message, block.message) &&
          old.live == live &&
          old.block.text == block.text &&
          listEquals(old.block.steps, block.steps)) {
        view = old.view;
      } else {
        view = RepaintBoundary(child: _buildBlock(block, style, live));
      }
      if (widget.running) {
        next[block.startIndex] = (block: block, view: view, live: live);
      }
      children.add(
        last && !block.isInsert && widget.tailKey != null
            ? KeyedSubtree(key: widget.tailKey, child: view)
            : view,
      );
    }
    _previous = next;
    return NotemarkSelectionArea(
      onSelectionChanged: widget.onSelectionChanged,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  Widget _buildBlock(
    AssistantTimelineBlock block,
    TextStyle? style,
    bool live,
  ) {
    if (block.isInsert) {
      final message = block.message!;
      return widget.insertBuilder?.call(message) ??
          AssistantInsertedMessageEntry(message: message);
    }
    if (block.isAnalysis) {
      return AssistantAnalysisBlock(
        blockKey: 'analysis@${widget.identity}:${block.startIndex}',
        steps: block.steps,
        running: live,
        bodyStyle: style,
        toolImages: widget.toolImages,
      );
    }
    return AppBodyTextScale(
      child: NotemarkMarkdownView(
        markdown: block.text,
        baseStyle: style,
        onOpenLink: (Uri uri) =>
            unawaited(openAssistantMarkdownLink(context, uri)),
        onOpenFile: (String path) => unawaited(
          openAssistantMarkdownTarget(
            context,
            path,
            workspaceDirectory: widget.workspaceDirectory,
            attachmentsDirectory: widget.attachmentsDirectory,
          ),
        ),
        fileTargetResolver: assistantMarkdownFileResolver(
          workspaceDirectory: widget.workspaceDirectory,
          attachmentsDirectory: widget.attachmentsDirectory,
        ),
        ownSelectionArea: false,
      ),
    );
  }
}

/// 消息底部操作按钮：紧凑、无边框，hover 时才显示底色。
class _MessageAction extends StatelessWidget {
  const _MessageAction({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onPressed,
  });

  final String icon;
  final String label;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color color = enabled
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.38);
    return Tooltip(
      message: label,
      // 按住时轻微收缩，给出按下反馈；点击仍由内部 InkWell 承担。
      child: NotemarkPressScale(
        enabled: enabled,
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                IconTheme(
                  data: IconThemeData(size: 13, color: color),
                  child: LucideIcon(icon),
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 跨层滚动的连续滑动协调：一次连续滑动只归属一层，停顿超过阈值才允许换层。
///
/// 归属规则是「外层优先」：新一次滑动停在内层详情上且内层可滚，才交给内层；
/// 其余情况都归外层消息列表。滑动进行中（滚轮间隔小于 [hold]）无论指针移到
/// 哪一层都保持原归属，因此在外层持续滚动时不会被指针扫过分析块而跳进内层；
/// 要操作内层，必须停在内层上停顿超过 [hold] 再起手。
class AssistantScrollCoordination {
  AssistantScrollCoordination({this.hold = const Duration(milliseconds: 300)});

  /// 连续滚轮的停顿阈值。
  final Duration hold;

  DateTime? _lastSignal;

  /// 当前连续滑动是否归属内层详情。
  bool _lockInner = false;

  /// 记录一次滚轮信号，返回本次是否由内层（详情滚动区）接管。
  ///
  /// [hitInner] 指针是否命中内层内容；[innerCanScroll] 内层是否还能朝本方向
  /// 继续滚（已到边界时为 false）。新一次滑动只有命中内层且能继续滚才归内层，
  /// 否则归外层。
  bool noteSignal({required bool hitInner, required bool innerCanScroll}) {
    final DateTime now = DateTime.now();
    final bool isNew =
        _lastSignal == null || now.difference(_lastSignal!) >= hold;
    _lastSignal = now;
    if (isNew) {
      _lockInner = hitInner && innerCanScroll;
    }
    return _lockInner;
  }
}

/// 主对话消息区的滚动作用域：把外层列表 controller 与跨层协调交给内层详情，
/// 让内层在「该滚外层」时把滚轮转交给外层，而不是自己抢占。
class AssistantMessageScrollScope extends InheritedWidget {
  const AssistantMessageScrollScope({
    super.key,
    required this.controller,
    required this.coordination,
    required super.child,
  });

  /// 外层消息列表的 controller。
  final ScrollController controller;

  /// 跨层滚动协调器。
  final AssistantScrollCoordination coordination;

  static AssistantMessageScrollScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AssistantMessageScrollScope>();

  @override
  bool updateShouldNotify(AssistantMessageScrollScope oldWidget) =>
      controller != oldWidget.controller ||
      coordination != oldWidget.coordination;
}

/// 展开详情的滚动区，带「滚动防穿透」。
///
/// 内容超出限高时在自身范围内滚动，滚动条常驻显示且可直接拖动。分析块与步骤
/// 详情是嵌套在消息列表里的独立滚动区，默认滚轮会在内外层之间连贯穿透，一次
/// 连续滑动从一层连到另一层。这里按「外层优先 + 停顿换层」处理：
///
/// - 处在外层消息区的滚动作用域内时，一次连续滑动默认归外层；只有指针停在内层
///   详情上、内层可滚，并且是停顿后的新一次滑动，才把这次滑动交给内层；
/// - 滑动进行中（间隔不超过 [holdDuration]）保持原归属，指针扫过分析块不会把
///   外层滚动带进内层；
/// - 内层到边界后继续滚仍归当前层，需要停顿后再滚才切到另一层。
///
/// 不在消息区作用域内（独立使用）时退化为内层优先的防穿透。
///
/// 触摸拖拽由 Scrollable 自身的一次手势独占，天然只作用当前层，不受影响。
///
/// 整条消息共用选区。外层按各详情的可见视口排序和命中，视口内的正文仍是一个
/// 连续的选择单元，拖到边缘时由外层选区容器协调滚动。
class AssistantDetailScrollRegion extends StatefulWidget {
  const AssistantDetailScrollRegion({
    super.key,
    required this.controller,
    required this.child,
    this.holdDuration = const Duration(milliseconds: 300),
  });

  final ScrollController controller;
  final Widget child;

  /// 连续滚轮的停顿阈值：间隔不超过它视为同一次滑动，超过后允许切换层级。
  final Duration holdDuration;

  @override
  State<AssistantDetailScrollRegion> createState() =>
      _AssistantDetailScrollRegionState();
}

class _AssistantDetailScrollRegionState
    extends State<AssistantDetailScrollRegion> {
  final _selection = _DetailViewportSelectionDelegate();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  /// 消息区滚动作用域；不在作用域内时为 null。
  AssistantMessageScrollScope? _scope;

  /// 独立使用时的上一次滚轮时间，用于退化路径的防穿透。
  DateTime? _lastStandalone;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scope = AssistantMessageScrollScope.maybeOf(context);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final double dy = event.scrollDelta.dy;
    if (dy == 0 || !widget.controller.hasClients) return;
    final AssistantMessageScrollScope? scope = _scope;
    if (scope == null || !scope.controller.hasClients) {
      _handleStandalone(event, dy);
      return;
    }
    final ScrollPosition inner = widget.controller.position;
    final bool canScrollFurther = dy > 0
        ? inner.pixels < inner.maxScrollExtent - 0.5
        : inner.pixels > inner.minScrollExtent + 0.5;
    final bool useInner = scope.coordination.noteSignal(
      hitInner: true,
      innerCanScroll: canScrollFurther,
    );
    // 抢占这次滚轮并统一转发：归属内层则滚内层，否则把滚轮交给外层列表。
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent resolved,
    ) {
      if (resolved is! PointerScrollEvent) return;
      _applyScroll(
        useInner ? widget.controller : scope.controller,
        resolved.scrollDelta.dy,
      );
    });
  }

  /// 独立使用（无消息区作用域）时的防穿透：内层优先，到边界停顿后放行外层。
  void _handleStandalone(PointerScrollEvent event, double dy) {
    final ScrollPosition position = widget.controller.position;
    if (position.maxScrollExtent <= position.minScrollExtent + 0.5) return;
    final DateTime now = DateTime.now();
    final bool sameContinuous =
        _lastStandalone != null &&
        now.difference(_lastStandalone!) < widget.holdDuration;
    _lastStandalone = now;
    final bool canScrollFurther = dy > 0
        ? position.pixels < position.maxScrollExtent - 0.5
        : position.pixels > position.minScrollExtent + 0.5;
    if (!canScrollFurther && !sameContinuous) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent resolved,
    ) {
      if (resolved is! PointerScrollEvent) return;
      _applyScroll(widget.controller, resolved.scrollDelta.dy);
    });
  }

  /// 按滚轮位移驱动指定滚动区；优先走 pointerScroll 保持原生手感。
  void _applyScroll(ScrollController controller, double dy) {
    if (!controller.hasClients) return;
    final ScrollPosition position = controller.position;
    if (position is ScrollPositionWithSingleContext) {
      position.pointerScroll(dy);
      return;
    }
    final double target = (position.pixels + dy).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target != position.pixels) controller.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) {
    final selectable = SelectionContainer.maybeOf(context) != null;
    Widget content = Listener(
      onPointerSignal: _onPointerSignal,
      child: widget.child,
    );
    if (selectable) {
      content = NotemarkBlockSelection(
        registrar: _selection,
        constrainToLine: true,
        child: content,
      );
    }
    Widget body = SingleChildScrollView(
      controller: widget.controller,
      padding: const EdgeInsets.only(right: AppScrollbar.gap),
      child: content,
    );
    if (selectable) {
      // 只让视口向外注册，正文直接挂到视口代理，跳过 Scrollable 的整块选择与自动滚动。
      body = SelectionContainer(
        delegate: _selection,
        child: SelectionContainer.disabled(child: body),
      );
    }
    return NotemarkScrollbar(
      controller: widget.controller,
      // 内容溢出时常驻显示拇指；不溢出时滚动条不绘制。
      thumbVisibility: true,
      child: body,
    );
  }
}

/// 越过详情的端点在本块只延伸到可见边界，并让外层继续查找相邻块。
/// 否则滚出视口的长文本仍会在相邻详情的位置截获拖选。
class _DetailViewportSelectionDelegate
    extends StaticSelectionContainerDelegate {
  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    final viewport = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & containerSize,
    );
    final y = event.globalPosition.dy;
    if (y >= viewport.top && y < viewport.bottom) {
      return super.handleSelectionEdgeUpdate(event);
    }
    final above = y < viewport.top;
    final edge = above
        ? viewport.topLeft
        : viewport.bottomRight - const Offset(0, 0.5);
    super.handleSelectionEdgeUpdate(
      event.type == SelectionEventType.startEdgeUpdate
          ? SelectionEdgeUpdateEvent.forStart(
              globalPosition: edge,
              granularity: event.granularity,
            )
          : SelectionEdgeUpdateEvent.forEnd(
              globalPosition: edge,
              granularity: event.granularity,
            ),
    );
    return above ? SelectionResult.previous : SelectionResult.next;
  }
}

/// 展开前的短暂缓冲：点击后略顿再展开，避免快速连点或流式追加时的高度跳动。
/// 集中在同一处定义，实机验收后可统一调时长。
const Duration kAssistantExpandBuffer = Duration(milliseconds: 60);

/// 展开内容的进场过渡：高度与透明度一起展开，收起时由调用方条件卸载。
///
/// 分析块与工具卡的历史内容在收起状态不留在树里（避免折叠后仍被读屏与
/// 查找命中），因此这里只负责「展开瞬间」的进场；高度过渡让整块内容不会
/// 直接跳出，宽度与排版在过渡结束后与常驻布局一致。
class AssistantExpandIn extends StatefulWidget {
  const AssistantExpandIn({
    super.key,
    required this.child,
    this.animate = true,
    this.startDelay = Duration.zero,
  });

  final Widget child;

  /// 是否播放展开过渡。
  ///
  /// 首次构建时已经处于展开状态（历史默认展开、流式块默认展开）的用法
  /// 传 false：内容直接以终态布局出现，不把可点行压成 0 高度。
  final bool animate;

  /// 展开动画前的延迟缓冲：点击后先停这么久再开始展开，让高度变化有
  /// 缓冲感、不瞬间跳出；系统开启减少动效时不生效。
  final Duration startDelay;

  @override
  State<AssistantExpandIn> createState() => _AssistantExpandInState();
}

class _AssistantExpandInState extends State<AssistantExpandIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: AppDuration.easeEnter,
  );
  bool _started = false;
  Timer? _delayTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final Duration duration = AppMotion.of(context, AppDuration.normal);
    _controller.duration = duration;
    if (!widget.animate || duration == Duration.zero) {
      _controller.value = 1;
    } else if (widget.startDelay > Duration.zero &&
        !AppMotion.reduced(context)) {
      _delayTimer = Timer(widget.startDelay, () {
        if (mounted) _controller.forward();
      });
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizeTransition(
      sizeFactor: _curve,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: _curve, child: widget.child),
    );
  }
}

/// 流式回复气泡：只在快照变化时重建自身，不触发整页刷新。
class AssistantStreamingBubble extends StatefulWidget {
  const AssistantStreamingBubble({
    super.key,
    required this.snapshot,
    this.workspaceDirectory,
    this.attachmentsDirectory,
    this.insertBuilder,
    this.toolImages = const <String, List<AssistantImage>>{},
    this.onSelectionChanged,
  });

  final ValueListenable<AssistantStreamSnapshot> snapshot;

  /// 消息区是否有选中的文字：宿主据此在选区存活期间暂停自动跟随。
  final ValueChanged<bool>? onSelectionChanged;

  /// 工具产出的图片，按 toolCallId 索引，内联到对应工具步骤下方。
  final Map<String, List<AssistantImage>> toolImages;

  /// 本轮运行中到达的插入消息由宿主提供渲染（带附件预览与来源标签）。
  final Widget Function(AssistantMessage message)? insertBuilder;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  @override
  State<AssistantStreamingBubble> createState() =>
      _AssistantStreamingBubbleState();
}

class _AssistantStreamingBubbleState extends State<AssistantStreamingBubble>
    with WidgetsBindingObserver {
  /// 本气泡的稳定身份：同一会话里历史消息与流式气泡共用展开记录，
  /// 靠它把本轮流式分析块与历史里同名工具的块区分开。
  late final String _identity = 'stream:${identityHashCode(this)}';

  /// 消息区里是否拿着一选中文字（只用于把状态转给宿主的自动跟随）。
  bool _selectionActive = false;

  /// 上一次非重试状态的快照：重试回退时用它撑住高度。
  AssistantStreamSnapshot? _rendered;

  /// 贴在末端块上的定位 key。
  final GlobalKey _tailKey = GlobalKey();

  /// 冻结中的末端块：指针按在正在增长的那一块里时记下它按下瞬间的内容。
  ///
  /// 只冻结这一块：流式追加会让它的文本重排，选区端点会跟着漂；其余块照常
  /// 追最新内容，指针抬起即解冻，冻结期间的增量一次性出现。
  AssistantTimelineBlock? _frozenTail;

  /// 自动重试开始前最后一份完整内容。
  ///
  /// Pi 自动重试会回退当前 attempt 的半截正文（textReplacement 清空正文），
  /// 内容瞬间塌缩会让列表 maxScrollExtent 变小，把用户已上翻的阅读位置
  /// clamp 回底部，看起来像「重试时滑不动」。重试窗口内继续展示这份内容，
  /// 气泡高度不塌缩；重试收尾（retrying 复位）后立即恢复跟随最新正文。
  AssistantStreamSnapshot? _beforeRetrySnapshot;

  /// 上一帧是否处于重试窗口，用于检测 retrying 的下降沿。
  bool _wasRetrying = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 窗口失活时指针可能已在外面抬起：当作松手，末端块回到追平状态。
    if (state != AppLifecycleState.resumed) _releaseTail();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 气泡先于选区消失（本轮结束、切换会话）时把「选区还活着」的状态收回去，
    // 否则宿主的自动跟随会一直挂着不恢复。
    if (_selectionActive) widget.onSelectionChanged?.call(false);
    super.dispose();
  }

  void _handleSelectionChanged(SelectedContent? content) {
    final bool active = content != null && content.plainText.trim().isNotEmpty;
    if (active == _selectionActive) return;
    _selectionActive = active;
    widget.onSelectionChanged?.call(active);
  }

  /// 指针按在正在写的那一块里：冻结它的渲染，别让文字在选区下面长。
  void _onPointerDown(
    PointerDownEvent event,
    List<AssistantTimelineEntry> entries,
  ) {
    // 上一次拖选若在窗口外松手，收不到 up 事件：这里先解冻，免得末端块
    // 一直停在旧内容上。
    if (_frozenTail != null) {
      setState(() => _frozenTail = null);
    }
    final BuildContext? context = _tailKey.currentContext;
    final RenderObject? object = context?.findRenderObject();
    if (object is! RenderBox || !object.hasSize) return;
    final Rect rect = MatrixUtils.transformRect(
      object.getTransformTo(null),
      Offset.zero & object.size,
    );
    if (!rect.contains(event.position)) return;
    final blocks = groupAssistantTimeline(entries);
    if (blocks.isNotEmpty) setState(() => _frozenTail = blocks.last);
  }

  /// 松开指针：解冻末端块，冻结期间的增量一次性追平。
  void _releaseTail() {
    if (_frozenTail == null) return;
    setState(() => _frozenTail = null);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ValueListenableBuilder<AssistantStreamSnapshot>(
      valueListenable: widget.snapshot,
      builder:
          (BuildContext context, AssistantStreamSnapshot value, Widget? child) {
            // 进入重试窗口的那一帧缓存回退前的完整内容；退出时清空，
            // 让新正文从零增长照常显示。
            if (value.retrying && !_wasRetrying) {
              _beforeRetrySnapshot ??= _rendered;
            } else if (!value.retrying && _wasRetrying) {
              _beforeRetrySnapshot = null;
            }
            _wasRetrying = value.retrying;
            // 重试窗口内沿用回退前的完整内容以保持高度；窗口结束立即恢复。
            final bool holdingForRetry =
                value.retrying && _beforeRetrySnapshot != null;
            if (!value.retrying) {
              _rendered = value;
            }
            final AssistantStreamSnapshot shown = holdingForRetry
                ? _beforeRetrySnapshot!
                : value;
            return Container(
              margin: const EdgeInsets.only(
                top: AppSpacing.sm,
                bottom: AppSpacing.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (shown.entries.isNotEmpty)
                    Listener(
                      onPointerDown: (event) =>
                          _onPointerDown(event, shown.entries),
                      onPointerUp: (PointerUpEvent event) => _releaseTail(),
                      onPointerCancel: (PointerCancelEvent event) =>
                          _releaseTail(),
                      child: AssistantTimelineView(
                        identity: _identity,
                        entries: shown.entries,
                        running: true,
                        bodyStyle: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.5,
                        ),
                        workspaceDirectory: widget.workspaceDirectory,
                        attachmentsDirectory: widget.attachmentsDirectory,
                        insertBuilder: widget.insertBuilder,
                        tailKey: _tailKey,
                        tailOverride: _frozenTail,
                        onSelectionChanged: _handleSelectionChanged,
                        toolImages: widget.toolImages,
                      ),
                    ),
                  const SizedBox(height: AppSpacing.xs),
                  AssistantRunStatusRow(
                    // 状态行始终取最新快照：重试回退期间也要显示「第 N/M 次重试」；
                    // 选区只冻结末端块，输出本身仍在走，不必写成「已暂停」。
                    label: value.status.isEmpty ? '正在生成…' : value.status,
                  ),
                ],
              ),
            );
          },
    );
  }
}

/// 运行状态行：进度指示 + 阶段文案。
///
/// 主对话的流式气泡与子代理只读详情共用同一行排版：运行中用旋转指示，
/// 结束后换成状态图标，文案本身按阶段交叉淡入，不整行跳动。
class AssistantRunStatusRow extends StatelessWidget {
  const AssistantRunStatusRow({
    super.key,
    required this.label,
    this.running = true,
    this.icon = 'circle-check',
    this.color,
  });

  final String label;

  /// 运行中：左侧显示进度指示，忽略 [icon]。
  final bool running;

  /// 结束态图标：完成、取消或失败由调用方选择。
  final String icon;

  /// 文案与图标颜色；为空时取次级前景色。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color resolved = color ?? theme.colorScheme.onSurfaceVariant;
    return Row(
      children: <Widget>[
        if (running)
          const SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          LucideIcon(icon, size: 12, color: resolved),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          // 尾部状态换阶段（生成 → 调用工具 → 结束）时交叉淡入。
          child: NotemarkFadeSwitcher(
            alignment: Alignment.centerLeft,
            slideOffset: 0.06,
            child: KeyedSubtree(
              key: ValueKey<String>(label),
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(color: resolved),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 一次工具调用：紧凑单行展示，点开后查看参数与结果。
class AssistantToolCallCard extends StatefulWidget {
  const AssistantToolCallCard({
    super.key,
    required this.name,
    required this.argumentsJson,
    required this.result,
    required this.status,
    this.elapsedMs = 0,
    this.running = false,
  });

  final String name;
  final String argumentsJson;
  final String result;
  final String status;
  final int elapsedMs;
  final bool running;

  @override
  State<AssistantToolCallCard> createState() => _AssistantToolCallCardState();
}

class _AssistantToolCallCardState extends State<AssistantToolCallCard> {
  bool _expanded = false;

  /// 仅用户点开时播展开过渡；默认折叠的卡片首帧不参与布局过渡。
  bool _animateOpen = false;

  /// 展开内容的滚动控制器：消息列表关闭了子树自动滚动条，必须显式提供。
  final ScrollController _detailScroll = ScrollController();

  @override
  void dispose() {
    _detailScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AssistantToolDisplay display = AssistantToolDisplay.of(
      widget.name,
      widget.argumentsJson,
    );
    final status = _normalizedStatus();
    final bool failed = isFailedToolStatus(status);
    final String metadata = <String>[
      display.kind,
      widget.name,
      if (widget.elapsedMs > 0) '${widget.elapsedMs} ms',
      status,
    ].join(' · ');
    final String args = assistantPrettyJson(widget.argumentsJson);
    final String output = assistantClipText(widget.result, 4000);
    final Color statusColor = failed
        ? scheme.error
        : widget.running
        ? scheme.onSurfaceVariant
        : scheme.primary.withValues(alpha: 0.75);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Tooltip(
          message: metadata,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => setState(() {
                _expanded = !_expanded;
                _animateOpen = _expanded;
              }),
              child: SizedBox(
                height: 26,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: <Widget>[
                      LucideIcon(
                        display.icon,
                        size: 14,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          display.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      const SizedBox(width: 4),
                      // 终端发送仅确认写入，保留终端图标。
                      NotemarkIconSwap(
                        name: failed
                            ? 'circle-alert'
                            : widget.running
                            ? 'loader-circle'
                            : widget.name == 'terminal_send'
                            ? 'terminal'
                            : 'circle-check',
                        size: 12,
                        color: statusColor,
                      ),
                      const SizedBox(width: 4),
                      NotemarkChevron(
                        expanded: _expanded,
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_expanded)
          AssistantExpandIn(
            animate: _animateOpen,
            startDelay: kAssistantExpandBuffer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 2, 4, 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: AssistantDetailScrollRegion(
                  controller: _detailScroll,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (args.isNotEmpty) ...<Widget>[
                        AssistantToolDetailSection(label: '参数', text: args),
                        const SizedBox(height: AppSpacing.xs),
                      ],
                      if (output.isNotEmpty)
                        AssistantToolDetailSection(label: '结果', text: output)
                      else
                        Text(
                          widget.running ? '等待结果…' : '结果不可用。',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  String _normalizedStatus() {
    if (widget.running) {
      if (widget.status.isNotEmpty && widget.status.startsWith('正在调用工具')) {
        return '调用中';
      }
      return widget.status.isEmpty ? '调用中' : widget.status;
    }
    if (widget.name == 'terminal_send' &&
        (widget.status.isEmpty ||
            widget.status == '已完成' ||
            widget.status.startsWith('工具完成'))) {
      return terminalSendStatus(widget.result);
    }
    if (widget.status.isEmpty) return '已完成';
    if (widget.status.startsWith('工具完成')) return '已完成';
    return widget.status;
  }
}

class AssistantToolDisplay {
  const AssistantToolDisplay(this.icon, this.kind, this.title);

  final String icon;
  final String kind;

  /// 折叠行标题：`<类别> · <文件名或参数摘要>`，摘要缺失时只显示类别文案。
  final String title;

  /// 路径类参数：标题里只保留末两段，避免长绝对路径挤占一行。
  static const List<String> _pathKeys = <String>[
    'path',
    'filePath',
    'file_path',
    'file',
    'filename',
    'target',
  ];

  /// 检索类参数：查询词优先，路径其次。
  static const List<String> _patternKeys = <String>[
    'pattern',
    'query',
    'keyword',
    'regex',
    'text',
  ];

  static const List<String> _commandKeys = <String>['command', 'cmd', 'script'];

  /// 标题/名称类参数：待办、技能、记忆等工具用它做一行摘要。
  static const List<String> _titleKeys = <String>[
    'title',
    'name',
    'module',
    'topic',
    'id',
  ];

  static AssistantToolDisplay of(String name, String argumentsJson) {
    final String lower = name.toLowerCase();
    final Map<String, Object?> args = _arguments(argumentsJson);
    // 两种 MCP 工具名并存：原生 Pi 的 `mcp__<服务>__<工具>`，
    // 与宿主直连的 `mcp.<服务>__<工具>`（外部工具）。
    if (lower.startsWith('mcp__') || lower.startsWith('mcp.')) {
      final String exposed = lower.startsWith('mcp__')
          ? name.substring(5)
          : name.substring(4);
      final List<String> parts = exposed.split('__');
      final String label = parts.length > 1
          ? '${parts.first} · ${parts.sublist(1).join(' · ')}'
          : exposed;
      return AssistantToolDisplay('puzzle', 'MCP', 'MCP 调用 · $label');
    }
    if (lower == 'sub_agent' || lower.contains('sub_agent')) {
      final String task = _text(args, const <String>['task']);
      final String action = _text(args, const <String>['action']);
      final String label = task.isNotEmpty
          ? '子代理 · ${assistantClipText(task, 42)}'
          : action.isEmpty || action == 'run'
          ? '运行子代理'
          : '子代理 · $action';
      return AssistantToolDisplay('bot', '子代理', label);
    }
    if (lower.contains('skill')) {
      return AssistantToolDisplay(
        'book-open',
        '技能',
        _line('技能', _text(args, _titleKeys), 40),
      );
    }
    if (lower.contains('search') ||
        lower.contains('grep') ||
        lower.contains('find')) {
      final String pattern = assistantClipText(_text(args, _patternKeys), 36);
      final String path = _pathSummary(_text(args, _pathKeys));
      final String summary = <String>[
        pattern,
        path,
      ].where((String value) => value.isNotEmpty).join(' · ');
      return AssistantToolDisplay('search', '搜索', _line('搜索', summary, 64));
    }
    if (lower.contains('read') || lower.contains('list')) {
      return AssistantToolDisplay(
        'file-text',
        '读取',
        _line('读取', _pathSummary(_text(args, _pathKeys)), 64),
      );
    }
    if (lower.contains('write') ||
        lower.contains('create') ||
        lower.contains('append') ||
        lower.contains('apply') ||
        lower.contains('insert') ||
        lower.contains('update') ||
        lower.contains('edit') ||
        lower.contains('delete') ||
        lower.contains('move') ||
        lower.contains('replace')) {
      return AssistantToolDisplay(
        'pencil',
        '修改',
        _line('修改', _pathSummary(_text(args, _pathKeys)), 64),
      );
    }
    if (lower.contains('bash') ||
        lower.contains('power') ||
        lower.contains('command') ||
        lower.contains('terminal')) {
      return AssistantToolDisplay(
        'terminal',
        '终端',
        _line('执行', assistantClipText(_text(args, _commandKeys), 48), 64),
      );
    }
    if (lower.contains('todo') || lower.contains('task')) {
      return AssistantToolDisplay(
        'list-tree',
        '待办',
        _line('待办', assistantClipText(_text(args, _titleKeys), 36), 48),
      );
    }
    if (lower.contains('memory')) {
      final String summary = _text(args, _patternKeys).isNotEmpty
          ? _text(args, _patternKeys)
          : _text(args, _titleKeys);
      return AssistantToolDisplay(
        'sparkles',
        '记忆',
        _line('记忆', assistantClipText(summary, 36), 48),
      );
    }
    final String raw = _firstText(args);
    return AssistantToolDisplay(
      'wrench',
      '工具',
      raw.isEmpty ? '调用工具' : _line('工具', assistantClipText(raw, 40), 48),
    );
  }

  /// 类别 + 摘要的一行标题；摘要为空时退回「调用工具」式旧文案。
  static String _line(String kind, String summary, int limit) {
    final String trimmed = summary.trim();
    if (trimmed.isEmpty) {
      return switch (kind) {
        '技能' => '读取技能',
        '搜索' => '搜索内容',
        '读取' => '读取内容',
        '修改' => '修改内容',
        '终端' => '执行命令',
        '待办' => '处理待办',
        '记忆' => '访问记忆',
        _ => '调用工具',
      };
    }
    return '$kind · ${assistantClipText(trimmed, limit)}';
  }

  /// 路径摘要：反斜杠统一成正斜杠，只留末两段。
  static String _pathSummary(String raw) {
    final String normalized = raw.replaceAll('\\', '/').trim();
    if (normalized.isEmpty) return '';
    final List<String> parts = normalized
        .split('/')
        .where((String part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    final String tail = parts.length <= 2
        ? parts.join('/')
        : parts.sublist(parts.length - 2).join('/');
    return assistantClipText(tail, 60);
  }

  /// 按给定键顺序取第一个非空字符串参数。
  static String _text(Map<String, Object?> args, List<String> keys) {
    for (final String key in keys) {
      final Object? value = args[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
      if (value is num) return '$value';
    }
    return '';
  }

  /// 未知工具：取第一个标量参数值，作为一行摘要。
  static String _firstText(Map<String, Object?> args) {
    for (final Object? value in args.values) {
      if (value is String && value.trim().isNotEmpty) return value.trim();
      if (value is num) return '$value';
    }
    return '';
  }

  static Map<String, Object?> _arguments(String json) {
    try {
      final Object? decoded = jsonDecode(json);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // 非法参数按无摘要处理，完整内容仍在展开详情里。
    }
    return const <String, Object?>{};
  }
}

/// 工具详情的一段：标题 + 等宽正文，不再套第二层卡片。
class AssistantToolDetailSection extends StatelessWidget {
  const AssistantToolDetailSection({
    super.key,
    required this.label,
    required this.text,
  });

  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        // 用 Text 而不是 SelectableText：后者是独立选区域，会切断跨段拖选；
        // 参与外层共享选区后，工具参数/结果也能与正文一起选中复制。外层再包
        // 一层统一高亮：等宽小字的选区与正文同一行高口径，不会出现一行高一行低。
        NotemarkSelectionBackdrop(
          child: Text(
            text,
            textWidthBasis: TextWidthBasis.longestLine,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: NotemarkTheme.monoFont,
              fontFamilyFallback: NotemarkTheme.monoFallback,
              fontSize: 12,
              height: 1.45,
            ),
          ),
        ),
      ],
    );
  }
}

String assistantPrettyJson(String raw) {
  if (raw.trim().isEmpty) return '';
  try {
    return const JsonEncoder.withIndent('  ').convert(jsonDecode(raw));
  } on FormatException {
    return raw;
  }
}

String assistantClipText(String value, int limit) {
  final String trimmed = value.trim();
  if (trimmed.length <= limit) return trimmed;
  return '${trimmed.substring(0, limit)}…';
}

/// 流式时间线里的一条插入消息：右对齐轻量卡片，标明它在本轮何时被插入。
///
/// 宿主按消息类型注入自己的渲染器（带附件缩略图、来源标签与操作入口），
/// 这里只在没有注入渲染器时兼底，保证插入消息的正文一定看得见。
class AssistantInsertedMessageEntry extends StatelessWidget {
  const AssistantInsertedMessageEntry({super.key, required this.message});

  final AssistantMessage message;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String label = message.isAgentNotice
        ? (message.agentName.trim().isEmpty
              ? '代理消息'
              : '代理消息 · 来自 ${message.agentName.trim()}')
        : message.isQuestionAnswer
        ? '回答提问'
        : '引导 · 已插入本轮';
    final String icon = message.isAgentNotice
        ? 'bot'
        : message.isQuestionAnswer
        ? 'message-square'
        : 'zap';
    return Align(
      alignment: message.isAgentNotice
          ? Alignment.centerLeft
          : Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 760),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.sm + 2,
        ),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: theme.brightness == Brightness.light
              ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                LucideIcon(icon, size: 12, color: scheme.primary),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            if (message.content.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                message.content,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
