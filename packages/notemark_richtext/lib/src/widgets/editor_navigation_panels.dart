import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../controller/find_replace_controller.dart';
import '../controller/notemark_rich_text_controller.dart';
import '../controller/outline_controller.dart';

class RichEditorFindBar extends StatefulWidget {
  const RichEditorFindBar({
    super.key,
    required this.controller,
    required this.onNavigate,
    required this.onQueryChanged,
    required this.onClose,
    this.replace = false,
    this.readOnly = false,
  });
  final NotemarkRichTextController controller;
  final void Function(int blockIndex, int start, int end) onNavigate;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onClose;
  final bool replace;

  /// 只读时只保留查找与定位：替换入口与替换行都不出现。
  final bool readOnly;
  @override
  State<RichEditorFindBar> createState() => _RichEditorFindBarState();
}

class _RichEditorFindBarState extends State<RichEditorFindBar> {
  late final NotemarkFindReplaceController _find;
  final TextEditingController _replacement = TextEditingController();
  int _current = 0;
  bool _replace = false;

  @override
  void initState() {
    super.initState();
    _replace = widget.replace;
    _find = NotemarkFindReplaceController(widget.controller)
      ..setCaseSensitive(false)
      ..addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant RichEditorFindBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.replace != widget.replace) _replace = widget.replace;
  }

  void _changed() {
    if (mounted) {
      setState(() {
        _current = _current.clamp(
          0,
          (_find.matches.length - 1).clamp(0, 1 << 30),
        );
      });
    }
  }

  void _navigate(int delta) {
    if (_find.matches.isEmpty) return;
    setState(() => _current = (_current + delta) % _find.matches.length);
    final FindMatch match = _find.matches[_current];
    widget.onNavigate(match.blockIndex, match.start, match.end);
  }

  @override
  void dispose() {
    _find.removeListener(_changed);
    _find.dispose();
    _replacement.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 替换会改动正文：只读时既不展开替换行，也不让「展开替换」按钮可用。
    final bool canReplace = !widget.readOnly && !widget.controller.readOnly;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                IconButton(
                  tooltip: _replace ? '收起替换' : '展开替换',
                  onPressed: canReplace
                      ? () => setState(() => _replace = !_replace)
                      : null,
                  icon: NotemarkChevron(expanded: _replace, size: 16),
                ),
                Expanded(
                  child: TextField(
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: '查找',
                      isDense: true,
                    ),
                    onChanged: (String query) {
                      _current = 0;
                      _find.search(query);
                      widget.onQueryChanged(query);
                    },
                    onSubmitted: (_) => _navigate(1),
                  ),
                ),
                IconButton(
                  tooltip: '区分大小写',
                  isSelected: _find.caseSensitive,
                  onPressed: () => _find.setCaseSensitive(!_find.caseSensitive),
                  icon: const LucideIcon('type', size: 17),
                ),
                Text(
                  _find.matches.isEmpty
                      ? '0/0'
                      : '${_current + 1}/${_find.matches.length}',
                  style: theme.textTheme.labelSmall,
                ),
                IconButton(
                  tooltip: '上一处',
                  onPressed: _find.hasMatches ? () => _navigate(-1) : null,
                  icon: const LucideIcon('chevron-up', size: 18),
                ),
                IconButton(
                  tooltip: '下一处',
                  onPressed: _find.hasMatches ? () => _navigate(1) : null,
                  icon: const LucideIcon('chevron-down', size: 18),
                ),
                IconButton(
                  tooltip: '关闭查找',
                  onPressed: widget.onClose,
                  icon: const LucideIcon('x', size: 16),
                ),
              ],
            ),
            NotemarkAnimatedRevealSlot(
              visible: _replace && canReplace,
              duration: AppDuration.fast,
              child: Row(
                children: <Widget>[
                  const SizedBox(width: 40),
                  Expanded(
                    child: TextField(
                      controller: _replacement,
                      decoration: const InputDecoration(
                        hintText: '替换为',
                        isDense: true,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: !_find.hasMatches
                        ? null
                        : () {
                            final FindMatch match = _find.matches[_current];
                            _find.replaceMatch(match, _replacement.text);
                            _navigate(0);
                          },
                    child: const Text('替换'),
                  ),
                  TextButton(
                    onPressed: !_find.hasMatches
                        ? null
                        : () => _find.replaceAll(_replacement.text),
                    child: const Text('全部替换'),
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

class RichEditorOutline extends StatefulWidget {
  const RichEditorOutline({
    super.key,
    required this.controller,
    required this.onNavigate,
    required this.onClose,
  });
  final NotemarkRichTextController controller;
  final ValueChanged<int> onNavigate;
  final VoidCallback onClose;
  @override
  State<RichEditorOutline> createState() => _RichEditorOutlineState();
}

class _RichEditorOutlineState extends State<RichEditorOutline> {
  late final NotemarkOutlineController _outline;
  @override
  void initState() {
    super.initState();
    _outline = NotemarkOutlineController(widget.controller)
      ..addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _outline.removeListener(_changed);
    _outline.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 210,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(left: 14, right: 4),
            child: Row(
              children: <Widget>[
                const Expanded(child: Text('大纲')),
                IconButton(
                  tooltip: '关闭大纲',
                  onPressed: widget.onClose,
                  icon: const LucideIcon('x', size: 16),
                ),
              ],
            ),
          ),
          Expanded(
            child: NotemarkFadeSwitcher(
              child: _outline.entries.isEmpty
                  ? const Center(
                      key: ValueKey<String>('editor-outline-empty'),
                      child: Text('暂无标题'),
                    )
                  // 大纲列表是侧栏主滚动区：贴边一条拇指，行右侧让出滚动条间距。
                  : NotemarkScrollbar(
                      key: const ValueKey<String>('editor-outline-list'),
                      child: ListView(
                        children: <Widget>[
                          for (final OutlineEntry entry in _outline.entries)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.only(
                                left: 14 + (entry.level - 1) * 14,
                                right: AppScrollbar.gap,
                              ),
                              selected:
                                  entry.blockIndex ==
                                  widget.controller.selection.caret.blockIndex,
                              title: Text(
                                entry.text.isEmpty ? '未命名标题' : entry.text,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => widget.onNavigate(entry.blockIndex),
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    ),
  );
}
