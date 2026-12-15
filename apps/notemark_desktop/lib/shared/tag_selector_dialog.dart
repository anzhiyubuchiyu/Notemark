import 'package:material_ui/material_ui.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 标签选择器里的固定标签分组：名称在勾选时落成真实标签。
class TagPresetGroup {
  const TagPresetGroup(this.title, this.names);

  final String title;
  final List<String> names;
}

/// 预置固定标签：覆盖知识库、笔记与待办最常见的整理需求。
///
/// 这些名字只是建议，勾选时才创建为普通标签；创建后可正常改名或删除。
const List<TagPresetGroup> tagPresetGroups = <TagPresetGroup>[
  TagPresetGroup('处理状态', <String>['待整理', '进行中', '已完成', '已归档']),
  TagPresetGroup('内容性质', <String>['资料', '灵感', '结论', '问题']),
  TagPresetGroup('使用场景', <String>['项目', '参考', '稍后读', '重要']),
];

/// 打开统一的标签选择器：搜索、复选，勾选后立即生效。
///
/// [onCreateTag] 负责把输入的名称落成标签；[onChanged] 在每次勾选变化时
/// 收到完整的标签 id 集合，调用方按自己的实体写入。
Future<void> showTagSelectorDialog(
  BuildContext context, {
  required List<Tag> tags,
  required Set<String> selected,
  required Future<Tag> Function(String name) onCreateTag,
  required Future<void> Function(Set<String> tagIds) onChanged,
}) {
  return showNotemarkDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (BuildContext dialogContext) => _TagSelectorDialog(
      tags: tags,
      selected: selected,
      onCreateTag: onCreateTag,
      onChanged: onChanged,
    ),
  );
}

class _TagSelectorDialog extends StatefulWidget {
  const _TagSelectorDialog({
    required this.tags,
    required this.selected,
    required this.onCreateTag,
    required this.onChanged,
  });

  final List<Tag> tags;
  final Set<String> selected;
  final Future<Tag> Function(String name) onCreateTag;
  final Future<void> Function(Set<String> tagIds) onChanged;

  @override
  State<_TagSelectorDialog> createState() => _TagSelectorDialogState();
}

class _TagSelectorDialogState extends State<_TagSelectorDialog> {
  late final List<Tag> _tags = <Tag>[...widget.tags];
  late final Set<String> _selected = <String>{...widget.selected};
  final TextEditingController _query = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  String get _keyword => _query.text.trim().toLowerCase();

  /// 固定标签里尚未落成真实标签的名称。
  List<String> _presetNames(TagPresetGroup group) => <String>[
    for (final String name in group.names)
      if (!_tags.any((Tag tag) => tag.name == name) &&
          (_keyword.isEmpty || name.toLowerCase().contains(_keyword)))
        name,
  ];

  List<Tag> get _visibleTags => <Tag>[
    for (final Tag tag in _tags)
      if (_keyword.isEmpty || tag.name.toLowerCase().contains(_keyword)) tag,
  ];

  Future<void> _toggle(Tag tag, bool checked) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      if (checked) {
        _selected.add(tag.id);
      } else {
        _selected.remove(tag.id);
      }
    });
    try {
      await widget.onChanged(<String>{..._selected});
    } catch (error) {
      if (mounted) setState(() => _error = '标签保存失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createFrom(String rawName) async {
    final String name = rawName.trim();
    if (name.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Tag? existing = _tags
          .where((Tag tag) => tag.name == name)
          .firstOrNull;
      final Tag tag = existing ?? await widget.onCreateTag(name);
      if (!mounted) return;
      setState(() {
        if (existing == null) _tags.add(tag);
        _selected.add(tag.id);
        _query.clear();
      });
      await widget.onChanged(<String>{..._selected});
    } catch (error) {
      if (mounted) setState(() => _error = '标签创建失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePreset(String name) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Tag tag = await widget.onCreateTag(name);
      if (!mounted) return;
      setState(() {
        _tags.add(tag);
        _selected.add(tag.id);
      });
      await widget.onChanged(<String>{..._selected});
    } catch (error) {
      if (mounted) setState(() => _error = '标签创建失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color muted = theme.colorScheme.onSurfaceVariant;
    final List<Tag> visible = _visibleTags;
    final bool canCreate =
        _keyword.isNotEmpty &&
        !_tags.any((Tag tag) => tag.name.toLowerCase() == _keyword);
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.sm,
        0,
      ),
      contentPadding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        0,
      ),
      title: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '选择标签',
              style: theme.textTheme.titleMedium?.copyWith(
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
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: LucideIcon('search', size: 16),
                hintText: '搜索或输入新标签',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (String value) => _createFrom(value),
            ),
            const SizedBox(height: AppSpacing.sm),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: NotemarkScrollbar(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(right: AppScrollbar.gap),
                    children: <Widget>[
                      // 已有标签排在最前，固定标签分组跟在后面。
                      if (visible.isNotEmpty)
                        _group('全部标签', <Widget>[
                          for (final Tag tag in visible) _tagRow(tag),
                        ]),
                      for (final TagPresetGroup group in tagPresetGroups)
                        if (_presetNames(group).isNotEmpty)
                          _group(group.title, <Widget>[
                            for (final String name in _presetNames(group))
                              _presetRow(group.title, name, muted),
                          ]),
                      if (visible.isEmpty && canCreate)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.md,
                          ),
                          child: Text(
                            '按回车创建标签「${_query.text.trim()}」',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      if (visible.isEmpty && !canCreate)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.md,
                          ),
                          child: Text(
                            '没有匹配的标签。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Text(
                  _error!,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            Text(
              '多选，修改后自动生效。',
              style: theme.textTheme.labelSmall?.copyWith(color: muted),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
        ),
      ),
    );
  }

  Widget _group(String title, List<Widget> children) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(4, AppSpacing.sm, 4, AppSpacing.xs),
        child: Text(
          title,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      ...children,
    ],
  );

  Widget _tagRow(Tag tag) => CheckboxListTile(
    value: _selected.contains(tag.id),
    onChanged: _busy ? null : (bool? checked) => _toggle(tag, checked == true),
    contentPadding: EdgeInsets.zero,
    dense: true,
    controlAffinity: ListTileControlAffinity.leading,
    title: Text(tag.name),
  );

  Widget _presetRow(String groupTitle, String name, Color muted) =>
      CheckboxListTile(
        value: false,
        onChanged: _busy ? null : (_) => _togglePreset(name),
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(name),
        subtitle: Text(
          '固定标签 · $groupTitle',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(color: muted),
        ),
      );
}
