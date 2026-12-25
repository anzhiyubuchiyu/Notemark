import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../../app/app_text_scale.dart';
import '../../shared/format.dart';
import 'assistant_message_images.dart';
import 'assistant_message_view.dart';
import 'assistant_service.dart';
import 'markdown_link_actions.dart';

/// 消息区正文/气泡的最大宽度。
///
/// 取本面板的局部可用宽度，减去列表左右内边距与左侧留白后封顶 [cap]。
/// 面板宽度只随分栏拖动连续变化，不会因整窗或其它分栏的动作而跳动，行宽因此平滑。
double assistantBubbleMaxWidth(BuildContext context, {required double cap}) {
  final double raw =
      AssistantContentWidthScope.maybeOf(context) ??
      MediaQuery.sizeOf(context).width;
  final double available = raw - AppSpacing.xl * 2 - 48;
  return math.min(cap, math.max(200, available));
}

/// 下发消息区当前可用宽度。
///
/// 正文与气泡按它计算最大宽度，不再读整窗 [MediaQuery]：面板是工作台分栏，
/// 内容宽度必须跟随本面板而不是整个窗口，缩放时行宽才能连续、不跳变。
class AssistantContentWidthScope extends InheritedWidget {
  const AssistantContentWidthScope({
    super.key,
    required this.width,
    required super.child,
  });

  final double width;

  static double? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AssistantContentWidthScope>()
      ?.width;

  @override
  bool updateShouldNotify(AssistantContentWidthScope oldWidget) =>
      oldWidget.width != width;
}

/// 用户消息：右对齐、主色浅染的气泡，宽度不超过会话区约七成。
///
/// 左下角保留完整圆角、右下角收小，指向发送者；浅染底色比深底白字更安静，
/// 也不会在深色主题里与卡片争夺注意力。
class AssistantUserMessageBubble extends StatelessWidget {
  const AssistantUserMessageBubble({
    super.key,
    required this.message,
    this.spaceId,
    this.label = '',
  });

  final AssistantMessage message;

  /// 解析附件缩略图用的数据空间；为空时附件只显示文件名。
  final String? spaceId;

  /// 气泡上方的角色标签；为空时不显示。
  ///
  /// 主对话的用户输入没有标签（气泡本身即身份）；只读详情里的团队事件、
  /// 补充消息与派工任务来自不同来源，用一行小字点明来源，不靠样式区分。
  final String label;

  @override
  Widget build(BuildContext context) {
    if (message.isSteer) {
      return AssistantSteerMessageTrail(message: message, spaceId: spaceId);
    }
    if (message.isQuestionAnswer) {
      return AssistantQuestionAnswerTrail(message: message);
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final double maxWidth = assistantBubbleMaxWidth(context, cap: 680);
    final Color bubbleColor = scheme.primary.withValues(alpha: 0.10);
    final Color textColor = scheme.onSurface;
    // 用户消息正文同样属于正文：取「正文字体大小」并复位文字缩放。
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    // 图片缩略图放在文本气泡上方、右对齐：小圆角方图，与气泡右边缘对齐。
    final Widget? imageStrip = message.images.isEmpty
        ? null
        : ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: AssistantMessageImages(
              images: message.images,
              thumbWidth: 96,
              thumbHeight: 96,
              borderRadius: 14,
              borderColor: scheme.primary,
              alignment: WrapAlignment.end,
              padding: const EdgeInsets.only(top: AppSpacing.sm, bottom: 6),
            ),
          );
    final Widget? bubble =
        (message.content.isEmpty && message.attachments.isEmpty)
        ? null
        : Container(
            constraints: BoxConstraints(maxWidth: maxWidth),
            margin: const EdgeInsets.only(
              left: 48,
              top: AppSpacing.sm,
              bottom: AppSpacing.md,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg - 2,
              vertical: AppSpacing.sm + 2,
            ),
            decoration: BoxDecoration(
              color: bubbleColor,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(AppRadius.xl),
                topRight: Radius.circular(AppRadius.xl),
                bottomLeft: Radius.circular(AppRadius.xl),
                bottomRight: Radius.circular(AppRadius.sm),
              ),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.12)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (message.content.isNotEmpty)
                  // 正文按正文字号精确渲染，附件等次要信息仍跟随非正文字号。
                  AppBodyTextScale(
                    child: AppSelectableText(
                      message.content,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: bodyFontSize,
                        height: 1.6,
                        color: textColor,
                      ),
                    ),
                  ),
                if (message.attachments.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final AssistantAttachmentReference reference
                            in message.attachments)
                          Chip(
                            avatar: const LucideIcon('paperclip'),
                            label: Text(reference.name),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
    final Widget? labelLine = label.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(
              top: AppSpacing.sm,
              left: 48,
              right: AppSpacing.xs,
            ),
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          );
    return Align(
      alignment: Alignment.centerRight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[?labelLine, ?imageStrip, ?bubble],
      ),
    );
  }
}

/// 回答提问条目：右对齐轻量消息，记录模型问了什么、用户答了什么。
///
/// 它与普通用户消息同属会话历史（消息流、导出与上下文重建都包含它），
/// 样式上用浅底色 + 「回答提问」标签区分。
class AssistantQuestionAnswerTrail extends StatelessWidget {
  const AssistantQuestionAnswerTrail({super.key, required this.message});

  final AssistantMessage message;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: assistantBubbleMaxWidth(context, cap: 760),
        ),
        margin: const EdgeInsets.only(
          left: 48,
          top: AppSpacing.xs,
          bottom: AppSpacing.md,
        ),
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
                LucideIcon('message-square', size: 12, color: scheme.primary),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '回答提问',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            AppBodyTextScale(
              child: AppSelectableText(
                message.content,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: bodyFontSize,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (message.attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final AssistantAttachmentReference reference
                        in message.attachments)
                      Chip(
                        avatar: const LucideIcon('paperclip'),
                        label: Text(reference.name),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 会话级提示行：上下文压缩等由界面产生、不是模型回复的可见回执。
///
/// 只占一行低对比文案，位于消息流中对应位置；不参与后续上下文。
class AssistantSessionNoticeLine extends StatelessWidget {
  const AssistantSessionNoticeLine({
    super.key,
    required this.message,
    this.icon = 'archive',
  });

  final AssistantMessage message;

  /// 行首图标；不同种类的会话提示用不同图标区分。
  final String icon;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          IconTheme(
            data: IconThemeData(size: 12, color: scheme.onSurfaceVariant),
            child: LucideIcon(icon),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              message.content,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 运行失败提示：会话历史里的系统条目，重启应用后仍在。
///
/// 错误色轻底 + 警示图标，居中收束在正文宽度内；与压缩回执同类但不是成功信息，
/// 用错误色区分。
class AssistantErrorNoticeLine extends StatelessWidget {
  const AssistantErrorNoticeLine({
    super.key,
    required this.message,
    this.truncated = false,
    this.onRetry,
    this.actionsEnabled = true,
  });

  final AssistantMessage message;

  /// 是否为本轮截断提示（非失败）：用中性色与「重试」入口。
  final bool truncated;

  final VoidCallback? onRetry;
  final bool actionsEnabled;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color accent = truncated ? scheme.tertiary : scheme.error;
    final bool hasActions = onRetry != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: accent.withValues(alpha: 0.14)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: LucideIcon(
                      'triangle-alert',
                      size: 14,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      message.content,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ),
              if (hasActions) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Row(
                  children: <Widget>[
                    if (onRetry != null)
                      TextButton.icon(
                        onPressed: actionsEnabled ? onRetry : null,
                        icon: const LucideIcon('rotate-ccw', size: 14),
                        label: const Text('重试'),
                        style: TextButton.styleFrom(
                          foregroundColor: accent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                          minimumSize: const Size(0, 32),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 代理消息条目：左对齐的系统记录条，承载子代理的运行回执与完成通知。
///
/// 用次级表面底色 + 左侧强调条表达「系统提示」的气质：不套用户气泡，也不与
/// 右对齐的「引导」「回答提问」记录混淆。正文按 Markdown 渲染，代码、路径与
/// 助手回复共用同一套排版和打开动作；过长时折叠并渐隐，可展开/收起。
class AssistantAgentNoticeBubble extends StatefulWidget {
  const AssistantAgentNoticeBubble({
    super.key,
    required this.message,
    this.workspaceDirectory,
    this.attachmentsDirectory,
  });

  final AssistantMessage message;

  /// 正文里相对文件路径的解析根，与助手回复保持一致。
  final String? workspaceDirectory;
  final String? attachmentsDirectory;

  @override
  State<AssistantAgentNoticeBubble> createState() =>
      AssistantAgentNoticeBubbleState();
}

class AssistantAgentNoticeBubbleState
    extends State<AssistantAgentNoticeBubble> {
  /// 折叠时展示的最大行数；超出时露出渐隐与展开按钮。
  static const int _collapsedLines = 8;

  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    // 系统记录比回复更收敛：字号跟随「正文字体大小」但封顶，避免抢走层级。
    final double bodyFontSize = math.min(
      AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize,
      15,
    );
    final String agentName = widget.message.agentName.trim();
    final String label = agentName.isEmpty ? '代理消息' : '代理消息 · 来自 $agentName';
    final String content = widget.message.content;
    final TextStyle bodyStyle =
        (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
          fontSize: bodyFontSize,
          height: 1.58,
          color: scheme.onSurface,
        );
    final double lineHeight = bodyFontSize * 1.58;
    final double collapsedHeight = lineHeight * _collapsedLines;

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        // 与助手回复同一条行宽：记录条不因为“卡片”而比正文更宽。
        constraints: const BoxConstraints(maxWidth: 760),
        margin: const EdgeInsets.only(
          top: AppSpacing.xs,
          bottom: AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: surfaces.subtle,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: theme.brightness == Brightness.light
              ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
              : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: <Widget>[
            // 左侧强调条：这条记录来自系统/代理，不是对话的另一方。
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 2,
              child: ColoredBox(color: scheme.primary.withValues(alpha: 0.45)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md + 2,
                AppSpacing.sm + 1,
                AppSpacing.md,
                AppSpacing.sm + 2,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(AppRadius.xs),
                        ),
                        child: Center(
                          child: LucideIcon(
                            'bot',
                            size: 11,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ),
                      if (widget.message.createdMs > 0)
                        Padding(
                          padding: const EdgeInsets.only(left: AppSpacing.sm),
                          child: Text(
                            formatTimestamp(widget.message.createdMs),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.7,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs + 2),
                  AppBodyTextScale(
                    child: LayoutBuilder(
                      builder:
                          (BuildContext context, BoxConstraints constraints) {
                            final bool overflows = _measureOverflows(
                              context,
                              content,
                              bodyStyle,
                              constraints.maxWidth,
                            );
                            final Widget body = _markdownBody(bodyStyle);
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                AnimatedSize(
                                  // 折叠与展开都经由这个容器：它的高度就是可见正文高度。
                                  key: const ValueKey<String>(
                                    'agent-notice-body',
                                  ),
                                  duration: AppMotion.of(
                                    context,
                                    AppDuration.fast,
                                  ),
                                  alignment: Alignment.topLeft,
                                  child: _expanded || !overflows
                                      ? body
                                      : SizedBox(
                                          height: collapsedHeight,
                                          child: Stack(
                                            children: <Widget>[
                                              // 正文按自然高度排版后再裁切：直接用
                                              // maxHeight 约束会让内部 Column 溢出报警。
                                              Positioned.fill(
                                                child: ClipRect(
                                                  child: OverflowBox(
                                                    alignment:
                                                        Alignment.topLeft,
                                                    maxHeight: double.infinity,
                                                    child: body,
                                                  ),
                                                ),
                                              ),
                                              // 折叠时底部渐隐：暗示还有内容，而不是硬切。
                                              Positioned(
                                                left: 0,
                                                right: 0,
                                                bottom: 0,
                                                height: lineHeight,
                                                child: IgnorePointer(
                                                  child: DecoratedBox(
                                                    decoration: BoxDecoration(
                                                      gradient: LinearGradient(
                                                        begin:
                                                            Alignment.topCenter,
                                                        end: Alignment
                                                            .bottomCenter,
                                                        colors: <Color>[
                                                          surfaces.subtle
                                                              .withValues(
                                                                alpha: 0,
                                                              ),
                                                          surfaces.subtle,
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                ),
                                if (overflows)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      top: AppSpacing.xs,
                                    ),
                                    child: InkWell(
                                      onTap: () => setState(
                                        () => _expanded = !_expanded,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.xs,
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 2,
                                          vertical: 2,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Text(
                                              _expanded ? '收起' : '展开全文',
                                              style: theme.textTheme.labelMedium
                                                  ?.copyWith(
                                                    color: scheme.primary,
                                                  ),
                                            ),
                                            const SizedBox(width: 2),
                                            LucideIcon(
                                              _expanded
                                                  ? 'chevron-up'
                                                  : 'chevron-down',
                                              size: 12,
                                              color: scheme.primary,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 正文按 Markdown 渲染：与助手回复共用排版、选中与文件打开动作。
  Widget _markdownBody(TextStyle style) => NotemarkMarkdownView(
    markdown: widget.message.content,
    baseStyle: style,
    onOpenLink: (Uri uri) => unawaited(openAssistantMarkdownLink(context, uri)),
    onOpenFile: (String path) => unawaited(
      openAssistantMarkdownTarget(
        context,
        path,
        workspaceDirectory: widget.workspaceDirectory,
        attachmentsDirectory: widget.attachmentsDirectory,
      ),
    ),
    // 解析器按解析根复用同一实例，否则本块渲染缓存永远不会命中。
    fileTargetResolver: assistantMarkdownFileResolver(
      workspaceDirectory: widget.workspaceDirectory,
      attachmentsDirectory: widget.attachmentsDirectory,
    ),
  );

  /// 折叠判断：按折叠行数测量，并把明显的多行正文也算作溢出。
  ///
  /// Markdown 的代码块与段落间距会让实际高度大于纯文本行数，宁可多给一次
  /// 展开入口，也不要把内容截断后没有入口。
  bool _measureOverflows(
    BuildContext context,
    String text,
    TextStyle style,
    double maxWidth,
  ) {
    if (maxWidth <= 0 || !maxWidth.isFinite) return false;
    if ('\n'.allMatches(text).take(_collapsedLines).length == _collapsedLines) {
      return true;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: _collapsedLines,
      textDirection: Directionality.of(context),
    )..layout(maxWidth: maxWidth);
    final bool overflows = painter.didExceedMaxLines;
    painter.dispose();
    return overflows;
  }
}

class AssistantSteerMessageTrail extends StatelessWidget {
  const AssistantSteerMessageTrail({
    super.key,
    required this.message,
    this.spaceId,
  });

  final AssistantMessage message;

  /// 解析附件缩略图用的数据空间；为空时附件只显示文件名。
  final String? spaceId;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: assistantBubbleMaxWidth(context, cap: 760),
        ),
        margin: const EdgeInsets.only(
          left: 48,
          top: AppSpacing.xs,
          bottom: AppSpacing.md,
        ),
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
                LucideIcon('zap', size: 12, color: scheme.primary),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '引导 · 已插入本轮',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            // 只发图片不写字时正文为空：此时不留空文本占位，附件即整条内容。
            if (message.content.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              AppBodyTextScale(
                child: AppSelectableText(
                  message.content,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: bodyFontSize,
                    height: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            // 随引导一起发出的附件与正文同处一张卡片：只发图片不写字时，
            // 这里就是这条引导的全部内容，不显示会让用户无法确认发没发出去。
            if (message.attachments.isNotEmpty)
              AssistantAttachmentPreviewStrip(
                spaceId: spaceId,
                attachments: message.attachments,
                alignment: WrapAlignment.end,
                padding: const EdgeInsets.only(top: 6),
              ),
          ],
        ),
      ),
    );
  }
}

/// 消息内附件缩略图的边长：与已有用户图片条的小圆角方图保持一致。
const double assistantAttachmentThumbSize = 88;

/// 附件预览：图片给缩略图（可点击放大），其余给文件名；已不可读的图片显式标注。
///
/// 会话历史只保存附件引用（不含字节），因此这里按引用即时解析文件。解析失败的
/// 图片不静默消失：显示为「图片已不可用」，让用户知道当初确实发过、只是文件没了。
class AssistantAttachmentPreviewStrip extends ConsumerStatefulWidget {
  const AssistantAttachmentPreviewStrip({
    super.key,
    required this.spaceId,
    required this.attachments,
    this.alignment = WrapAlignment.start,
    this.padding = EdgeInsets.zero,
  });

  /// 解析附件所在的账本空间；为空时不解析，只显示文件名。
  final String? spaceId;
  final List<AssistantAttachmentReference> attachments;
  final WrapAlignment alignment;
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<AssistantAttachmentPreviewStrip> createState() =>
      AssistantAttachmentPreviewStripState();
}

class AssistantAttachmentPreviewStripState
    extends ConsumerState<AssistantAttachmentPreviewStrip> {
  Future<Map<String, AssistantImage>> _images =
      Future<Map<String, AssistantImage>>.value(
        const <String, AssistantImage>{},
      );

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AssistantAttachmentPreviewStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 只有附件集合或空间变化才重新读盘：列表重建与窗口拉伸不重复解码。
    final String oldIds = oldWidget.attachments
        .map((AssistantAttachmentReference item) => item.id)
        .join(',');
    final String newIds = widget.attachments
        .map((AssistantAttachmentReference item) => item.id)
        .join(',');
    if (oldIds != newIds || oldWidget.spaceId != widget.spaceId) {
      _load();
    }
  }

  void _load() {
    final String? spaceId = widget.spaceId;
    if (spaceId == null || widget.attachments.isEmpty) {
      _images = Future<Map<String, AssistantImage>>.value(
        const <String, AssistantImage>{},
      );
      return;
    }
    _images = ref
        .read(assistantServiceProvider)
        .attachmentPreviewImages(
          spaceId,
          widget.attachments.map(
            (AssistantAttachmentReference item) => item.id,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: widget.padding,
      child: FutureBuilder<Map<String, AssistantImage>>(
        future: _images,
        builder:
            (
              BuildContext context,
              AsyncSnapshot<Map<String, AssistantImage>> snapshot,
            ) {
              if (snapshot.connectionState != ConnectionState.done) {
                // 首帧还没有字节：先占位，避免整条消息跳动。
                return const SizedBox(
                  height: assistantAttachmentThumbSize,
                  child: Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    ),
                  ),
                );
              }
              final Map<String, AssistantImage> images =
                  snapshot.data ?? const <String, AssistantImage>{};
              final List<Widget> children = <Widget>[];
              for (final AssistantAttachmentReference reference
                  in widget.attachments) {
                final AssistantImage? image = images[reference.id];
                if (image != null) {
                  children.add(
                    AssistantMessageImages(
                      images: <AssistantImage>[image],
                      thumbWidth: assistantAttachmentThumbSize,
                      thumbHeight: assistantAttachmentThumbSize,
                      borderRadius: 14,
                      fit: BoxFit.cover,
                      borderColor: scheme.primary,
                      padding: EdgeInsets.zero,
                    ),
                  );
                  continue;
                }
                final bool isImage = <String>{
                  'image/png',
                  'image/jpeg',
                  'image/webp',
                  'image/gif',
                }.contains(reference.mimeType);
                children.add(
                  Chip(
                    avatar: LucideIcon(
                      isImage ? 'image-off' : 'paperclip',
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                    label: Text(
                      isImage ? '${reference.name} · 图片已不可用' : reference.name,
                    ),
                  ),
                );
              }
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: widget.alignment,
                children: children,
              );
            },
      ),
    );
  }
}

/// 后台终端的结束通知：紧凑的系统事件行，排版与「分析」块里的工具行一致，
/// 只用一行说明「后台终端」与结束摘要，点击展开完整通知（结束屏幕等）。
///
/// 与子代理/后台任务的大卡片区分：它是宿主事件，不是对话的一方，也不该
/// 占据与助手正文同等的视觉分量。
class AssistantTerminalNoticeLine extends StatefulWidget {
  const AssistantTerminalNoticeLine({super.key, required this.message});

  final AssistantMessage message;

  @override
  State<AssistantTerminalNoticeLine> createState() =>
      AssistantTerminalNoticeLineState();
}

class AssistantTerminalNoticeLineState
    extends State<AssistantTerminalNoticeLine> {
  bool _expanded = false;
  bool _animateOpen = false;
  final ScrollController _detailScroll = ScrollController();

  @override
  void dispose() {
    _detailScroll.dispose();
    super.dispose();
  }

  /// 结束摘要：取通知正文第一行非空文本。
  String get _summary {
    for (final String line in widget.message.content.split('\n')) {
      final String trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String body = widget.message.content.trim();
    final TextStyle rowStyle = (theme.textTheme.bodySmall ?? const TextStyle())
        .copyWith(fontSize: AppTextSize.footnote, height: 1.2);
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => setState(() {
                    _expanded = !_expanded;
                    _animateOpen = _expanded;
                  }),
                  borderRadius: BorderRadius.circular(AppRadius.xs),
                  child: SizedBox(
                    height: AppControlHeight.small,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                      ),
                      child: Row(
                        children: <Widget>[
                          LucideIcon(
                            'terminal',
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: AppSpacing.xs + 2),
                          Text(
                            '后台终端',
                            style: rowStyle.copyWith(color: scheme.onSurface),
                          ),
                          if (_summary.isNotEmpty) ...<Widget>[
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                '· $_summary',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: rowStyle.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ] else
                            const Spacer(),
                          LucideIcon(
                            _expanded ? 'chevron-down' : 'chevron-right',
                            size: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (_expanded && body.isNotEmpty)
                AssistantExpandIn(
                  animate: _animateOpen,
                  startDelay: kAssistantExpandBuffer,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl - AppSpacing.xs,
                      0,
                      AppSpacing.sm,
                      AppSpacing.xs,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: AssistantDetailScrollRegion(
                        controller: _detailScroll,
                        child: AppSelectableText(
                          body,
                          style:
                              (theme.textTheme.bodySmall ?? const TextStyle())
                                  .copyWith(
                                    fontFamily: NotemarkTheme.monoFont,
                                    fontFamilyFallback:
                                        NotemarkTheme.monoFallback,
                                    fontSize: 12,
                                    height: 1.45,
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
