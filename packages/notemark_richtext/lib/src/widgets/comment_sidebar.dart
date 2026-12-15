import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../controller/notemark_rich_text_controller.dart';
import '../core/model/comment_model.dart';

/// 批注侧栏：列出全部批注，支持定位锚点、解决/重开与删除。
///
/// 传入 [onAddComment] 时，标题行出现「添加批注」按钮，用当前选区新建批注；
/// 批注的新建入口只保留这一处，编辑器工具栏不再单独提供。
class NotemarkCommentSidebar extends StatelessWidget {
  const NotemarkCommentSidebar({
    super.key,
    required this.controller,
    this.title = '批注',
    this.width = 264,
    this.readOnly = false,
    this.onAddComment,
  });

  final NotemarkRichTextController controller;
  final String title;
  final double width;
  final bool readOnly;

  /// 新建批注的回调；为空表示不提供新建入口。
  final VoidCallback? onAddComment;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? child) {
        final ThemeData theme = Theme.of(context);
        final List<CommentModel> open = controller.openComments;
        final List<CommentModel> resolved = controller.resolvedComments;
        return SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: 0.6,
                      ),
                    ),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Text(title, style: theme.textTheme.titleSmall),
                    const Spacer(),
                    Text(
                      '${open.length} 条待处理',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (onAddComment != null)
                      IconButton(
                        key: const ValueKey<String>('comment-add'),
                        tooltip: '添加批注',
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 24,
                          height: 24,
                        ),
                        icon: const LucideIcon('plus', size: 14),
                        onPressed: onAddComment,
                      ),
                  ],
                ),
              ),
              if (open.isEmpty && resolved.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    onAddComment == null
                        ? '选中文本后可从工具条添加批注。'
                        : '选中文本后点右上角「添加批注」新建批注。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                Expanded(
                  // 批注列表是侧栏主滚动区：贴边一条拇指，右侧留出滚动条间距。
                  child: NotemarkScrollbar(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(
                        8,
                        8,
                        AppScrollbar.gap,
                        8,
                      ),
                      children: <Widget>[
                        for (final CommentModel comment in open)
                          _item(theme, comment, false),
                        if (resolved.isNotEmpty) ...<Widget>[
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Text(
                              '已解决 ${resolved.length} 条',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          for (final CommentModel comment in resolved)
                            _item(theme, comment, true),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _item(ThemeData theme, CommentModel comment, bool resolved) {
    final Color accent = resolved
        ? theme.colorScheme.outline
        : theme.colorScheme.tertiary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: accent.withValues(alpha: resolved ? 0.05 : 0.10),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => controller.focusComment(comment.id),
          child: Container(
            padding: const EdgeInsets.only(
              left: 8,
              right: 2,
              top: 6,
              bottom: 6,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border(left: BorderSide(color: accent, width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  comment.body,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: resolved ? theme.colorScheme.onSurfaceVariant : null,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        comment.author,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (!readOnly) ...<Widget>[
                      IconButton(
                        tooltip: resolved ? '重新打开' : '标记已解决',
                        iconSize: 14,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 24,
                          height: 24,
                        ),
                        onPressed: () => controller.setCommentResolved(
                          comment.id,
                          !resolved,
                        ),
                        icon: resolved
                            ? const LucideIcon('undo')
                            : const LucideIcon('check'),
                      ),
                      IconButton(
                        tooltip: '删除批注',
                        iconSize: 14,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 24,
                          height: 24,
                        ),
                        onPressed: () => controller.deleteComment(comment.id),
                        icon: const LucideIcon('x'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
