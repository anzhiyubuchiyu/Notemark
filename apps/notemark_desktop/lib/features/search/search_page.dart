import 'dart:async';

import 'package:material_ui/material_ui.dart' hide SearchController;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import '../shell/desktop_navigation_controller.dart';

/// 全局检索浮层：只返回选中内容，不切换页面。
///
/// 调用方自己决定拿到结果后做什么——打开内容、挂到待办上，或仅作参考。
Future<ContentEntity?> pickNotemarkContent(BuildContext context) {
  return showNotemarkDialog<ContentEntity>(
    context: context,
    builder: (BuildContext context) => Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: BorderSide(
          color: Theme.of(context).colorScheme.onSurface.withValues(
            alpha: Theme.of(context).brightness == Brightness.light
                ? 0.07
                : 0.08,
          ),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 480),
        child: ProviderScope(
          overrides: [searchProvider.overrideWith(SearchController.new)],
          child: const SearchPage(dialog: true),
        ),
      ),
    ),
  );
}

/// 打开全局检索浮层，独立保存查询，选择结果后再切换内容。
Future<void> showNotemarkSearchDialog(BuildContext context) async {
  final ContentEntity? selected = await pickNotemarkContent(context);
  if (selected == null || !context.mounted) return;
  ProviderScope.containerOf(context, listen: false)
      .read(desktopNavigationSectionProvider.notifier)
      .select(
        selected.kind == ContentKind.note
            ? AppRoutes.notes
            : AppRoutes.documents,
      );
  context.go(AppRoutes.document(selected.id));
}

/// 全局搜索：标题与正文检索。
///
/// 输入即搜（260ms 防抖），结果按类型筛选，`↑ ↓` 选择、`Enter` 打开；
/// 加载态用骨架行替代整页转圈，结果替换时不跳动。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, this.dialog = false});

  final bool dialog;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _focus = FocusNode();
  Timer? _debounce;
  String? _kindFilter;
  int _selected = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final SearchState state = ref.watch(searchProvider);
    final List<ContentSearchHit> hits = <ContentSearchHit>[
      for (final ContentSearchHit hit in state.results)
        if (hit.content.kind == ContentKind.note ||
            hit.content.kind == ContentKind.document)
          hit,
    ];
    final List<ContentSearchHit> results = _kindFilter == null
        ? hits
        : <ContentSearchHit>[
            for (final ContentSearchHit hit in hits)
              if (hit.content.kind.wireName == _kindFilter) hit,
          ];

    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (!widget.dialog)
          const NotemarkPageHeader(
            title: '全局搜索',
            eyebrow: '资料',
            description: '同时检索标题与正文，覆盖知识库、笔记与其他内容。',
          ),
        _SearchField(
          dialog: widget.dialog,
          onSubmitted: () => _handleKey(LogicalKeyboardKey.enter),
          controller: _query,
          focusNode: _focus,
          onChanged: (String value) {
            setState(() => _selected = 0);
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 260), () {
              unawaited(ref.read(searchProvider.notifier).search(value));
            });
          },
          onClear: _clearQuery,
        ),
        if (widget.dialog)
          Divider(
            height: 1,
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
            ),
          )
        else
          const SizedBox(height: AppSpacing.md),
        if (state.query.trim().isNotEmpty) ...<Widget>[
          _ResultFilters(
            hits: hits,
            selected: _kindFilter,
            onSelected: (String? value) => setState(() {
              _kindFilter = value;
              _selected = 0;
            }),
            visibleCount: results.length,
            loading: state.loading,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Expanded(
          // 输入提示、加载骨架、失败、空态与结果列表之间交叉淡入。
          child: NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                'search-body-${state.query.trim().isEmpty
                    ? 'idle'
                    : state.loading && state.results.isEmpty
                    ? 'loading'
                    : state.error != null
                    ? 'error'
                    : results.isEmpty
                    ? 'empty-${_kindFilter ?? 'all'}'
                    : 'results-${_kindFilter ?? 'all'}-${results.length}'}',
              ),
              child: state.query.trim().isEmpty
                  ? widget.dialog
                        ? const _SearchDialogEmptyState()
                        : const NotemarkEmptyState(
                            icon: LucideIcon('search'),
                            title: '搜索你的知识库',
                            message: '输入关键词，立刻定位到内容。结果会同时匹配标题与正文。',
                          )
                  : state.loading && state.results.isEmpty
                  ? const NotemarkCard(
                      padding: EdgeInsets.symmetric(
                        vertical: AppSpacing.sm,
                        horizontal: AppSpacing.sm,
                      ),
                      child: NotemarkSkeletonList(rows: 5),
                    )
                  : state.error != null
                  ? NotemarkEmptyState(
                      icon: const LucideIcon('circle-alert'),
                      title: '搜索失败',
                      message: state.error,
                      tone: AppTone.red,
                      action: FilledButton.tonalIcon(
                        onPressed: () => ref
                            .read(searchProvider.notifier)
                            .search(_query.text),
                        icon: const LucideIcon('refresh-cw', size: 15),
                        label: const Text('重试'),
                      ),
                    )
                  : results.isEmpty
                  ? NotemarkEmptyState(
                      icon: const LucideIcon('search'),
                      title: _kindFilter == null ? '没有找到结果' : '该类型下没有结果',
                      message: '换个关键词，或检查当前数据空间。',
                      action: _kindFilter == null
                          ? null
                          : OutlinedButton(
                              onPressed: () =>
                                  setState(() => _kindFilter = null),
                              child: const Text('查看全部类型'),
                            ),
                    )
                  : _SearchResults(
                      dialog: widget.dialog,
                      results: results,
                      selectedIndex: _selected.clamp(0, results.length - 1),
                      onHover: (int index) => setState(() => _selected = index),
                      query: state.query,
                      onOpen: _openResult,
                    ),
            ),
          ),
        ),
        if (state.results.isNotEmpty && !widget.dialog) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Text(
                state.loading ? '检索中…' : '${results.length} 条结果',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              const NotemarkKbd(label: '↑ ↓'),
              const SizedBox(width: AppSpacing.xs),
              Text(
                '选择',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              const NotemarkKbd(label: 'Enter'),
              const SizedBox(width: AppSpacing.xs),
              Text(
                '打开',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
        if (widget.dialog)
          _SearchDialogFooter(
            loading: state.loading,
            count: state.query.trim().isEmpty ? null : results.length,
          ),
      ],
    );
    final Widget keyboardContent = Focus(
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is KeyUpEvent ||
            (event.logicalKey != LogicalKeyboardKey.arrowUp &&
                event.logicalKey != LogicalKeyboardKey.arrowDown &&
                event.logicalKey != LogicalKeyboardKey.enter)) {
          return KeyEventResult.ignored;
        }
        _handleKey(event.logicalKey);
        return KeyEventResult.handled;
      },
      child: content,
    );
    if (widget.dialog) {
      return SizedBox(
        width: 640,
        height: state.query.trim().isEmpty ? 256 : 424,
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                Navigator.of(context).pop(),
          },
          child: keyboardContent,
        ),
      );
    }
    return NotemarkPage(
      maxWidth: AppLayout.standard,
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): _clearQuery,
        },
        child: keyboardContent,
      ),
    );
  }

  void _clearQuery() {
    _debounce?.cancel();
    _query.clear();
    setState(() {
      _selected = 0;
      _kindFilter = null;
    });
    ref.read(searchProvider.notifier).clear();
    _focus.requestFocus();
  }

  void _openResult(ContentEntity content) {
    if (widget.dialog) {
      Navigator.of(context).pop(content);
      return;
    }
    ref
        .read(desktopNavigationSectionProvider.notifier)
        .select(
          content.kind == ContentKind.note
              ? AppRoutes.notes
              : AppRoutes.documents,
        );
    context.go(AppRoutes.document(content.id));
  }

  void _handleKey(LogicalKeyboardKey key) {
    final SearchState state = ref.read(searchProvider);
    final List<ContentSearchHit> hits = <ContentSearchHit>[
      for (final ContentSearchHit hit in state.results)
        if (hit.content.kind == ContentKind.note ||
            hit.content.kind == ContentKind.document)
          hit,
    ];
    final List<ContentSearchHit> results = _kindFilter == null
        ? hits
        : <ContentSearchHit>[
            for (final ContentSearchHit hit in hits)
              if (hit.content.kind.wireName == _kindFilter) hit,
          ];
    if (results.isEmpty) {
      return;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _selected = (_selected + 1).clamp(0, results.length - 1));
    } else if (key == LogicalKeyboardKey.arrowUp) {
      setState(() => _selected = (_selected - 1).clamp(0, results.length - 1));
    } else if (key == LogicalKeyboardKey.enter) {
      _openResult(results[_selected.clamp(0, results.length - 1)].content);
    }
  }
}

class _SearchDialogEmptyState extends StatelessWidget {
  const _SearchDialogEmptyState();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color muted = theme.colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const NotemarkIconTile(
              icon: LucideIcon('search'),
              tone: AppTone.gray,
              size: 38,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '输入关键词开始搜索',
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '快速查找笔记、文档的标题与正文',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: muted.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchDialogFooter extends StatelessWidget {
  const _SearchDialogFooter({required this.loading, required this.count});

  final bool loading;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isLight = scheme.brightness == Brightness.light;
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      decoration: BoxDecoration(
        color: context.surfaces.chrome,
        border: Border(
          top: BorderSide(
            color: scheme.onSurface.withValues(alpha: isLight ? 0.07 : 0.06),
          ),
        ),
      ),
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodySmall!.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        child: Row(
          children: <Widget>[
            const NotemarkKbd(label: '↑ ↓'),
            const SizedBox(width: AppSpacing.xs),
            const Text('选择'),
            const SizedBox(width: AppSpacing.md),
            const NotemarkKbd(label: 'Enter'),
            const SizedBox(width: AppSpacing.xs),
            const Text('打开'),
            const SizedBox(width: AppSpacing.md),
            const NotemarkKbd(label: 'Esc'),
            const SizedBox(width: AppSpacing.xs),
            const Text('关闭'),
            const Spacer(),
            NotemarkNumeric(
              loading
                  ? '检索中…'
                  : count == null
                  ? '全局搜索'
                  : '$count 条结果',
            ),
          ],
        ),
      ),
    );
  }
}

/// 搜索框：大号、居中留白，聚焦时描边转强调色。
class _SearchField extends StatefulWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
    required this.onSubmitted,
    this.dialog = false,
  });

  final bool dialog;
  final VoidCallback onSubmitted;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return AnimatedBuilder(
      animation: widget.focusNode,
      builder: (BuildContext context, Widget? child) {
        final bool focused = widget.focusNode.hasFocus;
        return AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          height: widget.dialog ? 56 : 48,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: widget.dialog
              ? null
              : BoxDecoration(
                  color: context.surfaces.raised,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: focused
                        ? scheme.primary
                        : (theme.brightness == Brightness.light
                              ? scheme.onSurface.withValues(alpha: 0.07)
                              : Colors.transparent),
                    width: focused ? 1.5 : 1,
                  ),
                  boxShadow: focused ? context.surfaces.cardShadow : null,
                ),
          child: Row(
            children: <Widget>[
              // 聚焦时放大镜颜色插值。
              TweenAnimationBuilder<Color?>(
                tween: ColorTween(
                  end: focused ? scheme.primary : scheme.onSurfaceVariant,
                ),
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeStandard,
                builder: (BuildContext context, Color? color, Widget? _) =>
                    LucideIcon('search', size: 18, color: color),
              ),
              const SizedBox(width: AppSpacing.sm + 2),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: widget.focusNode,
                  autofocus: true,
                  style: theme.textTheme.bodyMedium,
                  decoration: InputDecoration(
                    hintText: widget.dialog ? '搜索笔记、文档的标题与正文' : '输入关键词…',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                  onChanged: widget.onChanged,
                  onSubmitted: (_) => widget.onSubmitted(),
                ),
              ),
              if (widget.controller.text.isNotEmpty)
                IconButton(
                  tooltip: '清空',
                  onPressed: widget.onClear,
                  iconSize: 15,
                  icon: const LucideIcon('x'),
                )
              else if (widget.dialog)
                IconButton(
                  tooltip: '关闭搜索',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const NotemarkKbd(label: 'Esc'),
                )
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const NotemarkKbd(label: 'Esc'),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      '清空',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 结果筛选：按内容类型收敛，计数实时跟随结果集。
class _ResultFilters extends StatelessWidget {
  const _ResultFilters({
    required this.hits,
    required this.selected,
    required this.onSelected,
    required this.visibleCount,
    required this.loading,
  });

  final List<ContentSearchHit> hits;
  final String? selected;
  final ValueChanged<String?> onSelected;
  final int visibleCount;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final Map<String, int> counts = <String, int>{};
    for (final ContentSearchHit hit in hits) {
      counts.update(
        hit.content.kind.wireName,
        (int value) => value + 1,
        ifAbsent: () => 1,
      );
    }
    final List<({String? value, String label})> options =
        <({String? value, String label})>[
          (value: null, label: '全部 ${hits.length}'),
          for (final MapEntry<String, int> entry in counts.entries)
            (
              value: entry.key,
              label: '${_kindLabel(entry.key)} ${entry.value}',
            ),
        ];
    return Row(
      children: <Widget>[
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: NotemarkFilterBar<String?>(
              options: <String?>[
                for (final ({String? value, String label}) item in options)
                  item.value,
              ],
              selected: selected,
              onSelected: onSelected,
              labelOf: (String? value) => options
                  .firstWhere(
                    (({String? value, String label}) item) =>
                        item.value == value,
                  )
                  .label,
            ),
          ),
        ),
        const Spacer(),
        if (loading)
          const SizedBox(
            width: 64,
            child: LinearProgressIndicator(minHeight: 2),
          )
        else if (selected != null)
          NotemarkPill(label: '$visibleCount 条', toned: true),
      ],
    );
  }

  static String _kindLabel(String wire) {
    return switch (wire) {
      'document' => '知识库',
      'note' => '笔记',
      'todoProject' => '待办',
      _ => '其他',
    };
  }
}

/// 结果列表：整块分组，每条显示类型、标题、摘要与时间。
class _SearchResults extends StatelessWidget {
  const _SearchResults({
    required this.dialog,
    required this.results,
    required this.selectedIndex,
    required this.onHover,
    required this.query,
    required this.onOpen,
  });

  final bool dialog;
  final ValueChanged<ContentEntity> onOpen;
  final List<ContentSearchHit> results;
  final int selectedIndex;
  final ValueChanged<int> onHover;
  final String query;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool isLight = theme.brightness == Brightness.light;
    final Widget rows = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int index = 0; index < results.length; index += 1)
          _SearchRow(
            key: ValueKey<String>('search-${results[index].content.id}'),
            hit: results[index],
            index: index,
            selected: index == selectedIndex,
            query: query,
            onHover: () => onHover(index),
            onTap: () => onOpen(results[index].content),
          ),
      ],
    );

    return NotemarkScrollbar(
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          dialog ? AppSpacing.sm : AppSpacing.lg,
          dialog ? AppSpacing.xs : 0,
          AppScrollbar.gap,
          dialog ? AppSpacing.sm : AppSpacing.xl,
        ),
        children: <Widget>[
          if (dialog)
            rows
          else
            Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: isLight
                    ? Border.all(
                        color: scheme.onSurface.withValues(alpha: 0.06),
                      )
                    : null,
              ),
              clipBehavior: Clip.antiAlias,
              padding: const EdgeInsets.all(AppSpacing.xs),
              child: rows,
            ),
        ],
      ),
    );
  }
}

class _SearchRow extends StatefulWidget {
  const _SearchRow({
    super.key,
    required this.hit,
    required this.index,
    required this.selected,
    required this.query,
    required this.onHover,
    required this.onTap,
  });

  final VoidCallback onTap;
  final ContentSearchHit hit;
  final int index;
  final bool selected;
  final String query;
  final VoidCallback onHover;

  @override
  State<_SearchRow> createState() => _SearchRowState();
}

class _SearchRowState extends State<_SearchRow> {
  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final ContentEntity content = widget.hit.content;
    return NotemarkReveal(
      order: widget.index,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => widget.onHover(),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppDuration.fast),
            margin: const EdgeInsets.symmetric(vertical: 1),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: widget.selected
                  ? scheme.onSurface.withValues(
                      alpha: theme.brightness == Brightness.dark ? 0.07 : 0.045,
                    )
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    NotemarkIconTile(
                      icon: _iconFor(content.kind),
                      tone: _toneFor(content.kind),
                      size: 24,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text.rich(
                        _highlight(
                          content.title.isEmpty ? '未命名内容' : content.title,
                          widget.query,
                          theme.textTheme.bodyMedium!.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          scheme,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    NotemarkPill(label: _kindLabel(content.kind)),
                    const SizedBox(width: AppSpacing.sm),
                    NotemarkNumeric(
                      formatTimestamp(content.updatedMs),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.xxl),
                  child: Text(
                    truncateText(widget.hit.snippet, maxLength: 180),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.55,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 命中词以强调色加底标出。
  static TextSpan _highlight(
    String text,
    String query,
    TextStyle base,
    ColorScheme scheme,
  ) {
    final String needle = query.trim();
    if (needle.isEmpty) {
      return TextSpan(text: text, style: base);
    }
    final String lower = text.toLowerCase();
    final String lowerNeedle = needle.toLowerCase();
    final List<InlineSpan> spans = <InlineSpan>[];
    int start = 0;
    while (true) {
      final int index = lower.indexOf(lowerNeedle, start);
      if (index < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (index > start) {
        spans.add(TextSpan(text: text.substring(start, index)));
      }
      spans.add(
        TextSpan(
          text: text.substring(index, index + needle.length),
          style: base.copyWith(
            color: scheme.primary,
            backgroundColor: scheme.primary.withValues(alpha: 0.12),
          ),
        ),
      );
      start = index + needle.length;
    }
    return TextSpan(style: base, children: spans);
  }

  static Widget _iconFor(ContentKind kind) {
    return switch (kind) {
      ContentKind.folder => const LucideIcon('folder'),
      ContentKind.document => const LucideIcon('file-text'),
      ContentKind.note => const LucideIcon('file-text'),
      ContentKind.todoNote => const LucideIcon('square-pen'),
      ContentKind.todoProject => const LucideIcon('list-tree'),
      ContentKind.unknown => const LucideIcon('file-plus'),
    };
  }

  static AppTone _toneFor(ContentKind kind) => AppTone.gray;

  static String _kindLabel(ContentKind kind) {
    return switch (kind) {
      ContentKind.folder => '文件夹',
      ContentKind.document => '知识库',
      ContentKind.note => '笔记',
      ContentKind.todoNote => '待办笔记',
      ContentKind.todoProject => '待办清单',
      ContentKind.unknown => '内容',
    };
  }
}
