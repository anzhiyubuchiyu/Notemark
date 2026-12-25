import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../../app/app_text_scale.dart';
import 'assistant_composer_input.dart';
import 'markdown_link_actions.dart';

/// 已停用成员的消息保留在历史中，收发双方则须是不同的在用成员。
List<AssistantTeamMember> teamRecipients(
  List<AssistantTeamMember> members,
  String? currentMemberId,
) {
  if (!members.any(
    (member) => member.id == currentMemberId && member.isEnabled,
  )) {
    return const <AssistantTeamMember>[];
  }
  return [
    for (final member in members)
      if (member.id != currentMemberId && member.isEnabled) member,
  ];
}

/// 团队协作对话：成员间消息以主对话一致的气泡与元信息渲染。
///
/// 只做展示与发送，不承担目标/成员/任务板等管理动作——那些留在团队管理区。
class AssistantTeamConversationView extends StatefulWidget {
  const AssistantTeamConversationView({
    super.key,
    required this.members,
    required this.messages,
    required this.currentMemberId,
    required this.recipient,
    required this.onRecipientChanged,
    required this.onSend,
    this.busy = false,
    this.onOpenMember,
  });

  final List<AssistantTeamMember> members;
  final List<AssistantTeamMessage> messages;
  final String? currentMemberId;

  /// 当前选中的接收人；为空表示未选。
  final String recipient;
  final ValueChanged<String> onRecipientChanged;

  /// 发送一条消息；返回后由父级刷新快照。
  final Future<void> Function(String body, String toMemberId) onSend;
  final bool busy;

  /// 点击消息作者查看该成员的输出详情。
  final void Function(AssistantTeamMember member)? onOpenMember;

  @override
  State<AssistantTeamConversationView> createState() =>
      _AssistantTeamConversationViewState();
}

class _AssistantTeamConversationViewState
    extends State<AssistantTeamConversationView> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // 输入变化只影响发送按钮可用性，按需重建即可。
    _input.addListener(_onInputChanged);
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant AssistantTeamConversationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.messages.length != widget.messages.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  @override
  void dispose() {
    _input.removeListener(_onInputChanged);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    if (!mounted || !_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  String _nameOf(String memberId) {
    for (final AssistantTeamMember member in widget.members) {
      if (member.id == memberId) return member.name;
    }
    return memberId.isEmpty ? '全体' : memberId;
  }

  AssistantTeamMember? _memberOf(String memberId) {
    for (final AssistantTeamMember member in widget.members) {
      if (member.id == memberId) return member;
    }
    return null;
  }

  bool get _canSend =>
      !widget.busy &&
      _input.text.trim().isNotEmpty &&
      teamRecipients(
        widget.members,
        widget.currentMemberId,
      ).any((member) => member.id == widget.recipient);

  Future<void> _send() async {
    if (!_canSend) return;
    final String body = _input.text.trim();
    final String to = widget.recipient;
    _input.clear();
    setState(() {});
    await widget.onSend(body, to);
    if (mounted) _scrollToBottom();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final others = teamRecipients(widget.members, widget.currentMemberId);
    final bool canCompose = !widget.busy && others.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: widget.messages.isEmpty
              ? Center(
                  child: Text(
                    canCompose ? '还没有团队消息。选择接收人后发送第一条。' : '还没有团队消息。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              : NotemarkScrollbar(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.md,
                      AppSpacing.lg,
                      AppSpacing.sm,
                    ),
                    itemCount: widget.messages.length,
                    itemBuilder: (BuildContext context, int index) {
                      final AssistantTeamMessage message =
                          widget.messages[index];
                      final author = _memberOf(message.fromMemberId);
                      return _TeamMessageBubble(
                        message: message,
                        fromName: _nameOf(message.fromMemberId),
                        toName: _nameOf(message.toMemberId),
                        isMine: message.fromMemberId == widget.currentMemberId,
                        onOpenAuthor:
                            author == null ||
                                author.isLead ||
                                widget.onOpenMember == null
                            ? null
                            : () => widget.onOpenMember!(author),
                      );
                    },
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.xs,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    '发送给',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: const ValueKey<String>('team-recipient'),
                      initialValue:
                          others.any((member) => member.id == widget.recipient)
                          ? widget.recipient
                          : null,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      hint: Text(others.isEmpty ? '暂无可用收件人' : '选择成员'),
                      items: <DropdownMenuItem<String>>[
                        for (final AssistantTeamMember member in others)
                          DropdownMenuItem<String>(
                            value: member.id,
                            child: Text(
                              member.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: !canCompose
                          ? null
                          : (String? value) =>
                                widget.onRecipientChanged(value ?? ''),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              AssistantComposerFrame(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                      child: AssistantComposerInput(
                        controller: _input,
                        enabled: canCompose,
                        hintText: '给团队成员发消息…',
                        onSubmit: () => unawaited(_send()),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        TextButton.icon(
                          onPressed: _canSend ? () => unawaited(_send()) : null,
                          icon: const LucideIcon('send', size: 15),
                          label: const Text('发送'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 单条团队消息：复用主对话的元信息 + 正文排版，仅补充收发对象。
class _TeamMessageBubble extends StatelessWidget {
  const _TeamMessageBubble({
    required this.message,
    required this.fromName,
    required this.toName,
    required this.isMine,
    required this.onOpenAuthor,
  });

  final AssistantTeamMessage message;
  final String fromName, toName;
  final bool isMine;
  final VoidCallback? onOpenAuthor;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    // 团队消息正文属于正文：取「正文字体大小」并复位文字缩放。
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: isMine
            ? scheme.primary.withValues(alpha: 0.06)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: theme.brightness == Brightness.light
            ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              LucideIcon(
                'user-round',
                size: 13,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: InkWell(
                  onTap: onOpenAuthor,
                  child: Text(
                    '$fromName → $toName',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (message.createdMs > 0)
                Text(
                  formatClock(message.createdMs),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          // 正文按正文字号精确渲染，并与主对话共用同一套 Markdown 排版；
          // 收发对象与时间属于次要信息，跟随非正文字号。
          AppBodyTextScale(
            child: NotemarkMarkdownView(
              markdown: message.body,
              baseStyle: theme.textTheme.bodyMedium?.copyWith(
                fontSize: bodyFontSize,
                height: 1.6,
              ),
              onOpenLink: (Uri uri) =>
                  unawaited(openAssistantMarkdownLink(context, uri)),
              onOpenFile: (String path) =>
                  unawaited(openAssistantMarkdownTarget(context, path)),
              // 团队会话没有会话工作目录：只认绝对路径，解析失败退回行内代码。
              fileTargetResolver: resolveAssistantMarkdownFile,
            ),
          ),
        ],
      ),
    );
  }
}

/// 团队消息的短时间显示（时:分），不引入日期以免噪声。
String formatClock(int milliseconds) {
  final DateTime time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  return '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}';
}
