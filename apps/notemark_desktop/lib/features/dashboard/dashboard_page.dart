import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import '../assistant/assistant_navigation_pane.dart';
import '../assistant/assistant_service.dart';
import '../knowledge/knowledge_providers.dart';
import '../search/search_page.dart';
import '../shell/desktop_navigation_controller.dart';

/// 工作台首页：欢迎区、统一搜索、快捷开始与最近打开。
///
/// 版面自上而下收敛：居中的问候语建立方向，
/// 一条搜索框承接「我要找什么」，六格快捷开始承接「我要做什么」，
/// 最近打开与待办速览承接「我刚才在做什么」，
/// 末尾展示空间概况，运行环境按需展开。
class DashboardPage extends ConsumerStatefulWidget {
  const DashboardPage({super.key});

  /// 首页内容宽度：宽屏居中，不随窗口无限拉宽。
  static const double contentMaxWidth = 880;

  @override
  ConsumerState<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends ConsumerState<DashboardPage> {
  /// 「最近打开」卡片锚点：快捷开始里的同名 tile 只滚动到这里。
  final GlobalKey _recentCardKey = GlobalKey();

  static const double _contentMaxWidth = DashboardPage.contentMaxWidth;

  /// 把「最近打开」卡片滚入视野；不切换导航域、不打开整页列表。
  void _scrollToRecent(BuildContext context) {
    final BuildContext? target = _recentCardKey.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: AppMotion.of(context, AppDuration.normal),
      curve: AppDuration.easeStandard,
      alignment: 0.05,
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<ContentEntity>> documents = ref.watch(
      documentsProvider,
    );
    final AsyncValue<int> activeTodos = ref.watch(activeTodoCountProvider);
    final AsyncValue<SpaceState> spaces = ref.watch(spaceManagerProvider);
    final AsyncValue<List<TodoItem>> todos = ref.watch(todosProvider);
    final AsyncValue<KnowledgeSnapshot?> knowledge = ref.watch(
      knowledgeSnapshotProvider,
    );
    final AppDependencies dependencies = ref.watch(appDependenciesProvider);

    final List<ContentEntity> documentsValue =
        documents.value ?? const <ContentEntity>[];
    final SpaceDescriptor? activeSpace = spaces.value?.active;
    final bool loading =
        (documents.isLoading && !documents.hasValue) ||
        (spaces.isLoading && !spaces.hasValue);
    final List<TodoItem> pendingTodos = (todos.value ?? const <TodoItem>[])
        .where((item) => !item.completed)
        .take(4)
        .toList();
    final List<ContentEntity> opened = ref.watch(_recentItems);
    final Widget recent = _RecentOpenedCard(
      key: _recentCardKey,
      items: opened,
      loading: opened.isEmpty && knowledge.isLoading && !knowledge.hasValue,
      onOpen: (item) => _openOpened(context, ref, item),
    );
    final Widget pending = _PendingTodosCard(
      items: pendingTodos,
      loading: todos.isLoading && !todos.hasValue,
      total: activeTodos.value ?? pendingTodos.length,
      onToggle: (id) => ref.read(todosProvider.notifier).toggle(id),
      onOpenAll: () => _selectOnly(ref, AppRoutes.todos),
    );
    return NotemarkPage(
      scrollable: true,
      maxWidth: _contentMaxWidth,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xxl,
        AppSpacing.xl,
        AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _WelcomeHeader(spaceName: activeSpace?.name),
          const SizedBox(height: AppSpacing.xl),
          const _SearchEntry(),
          const SizedBox(height: AppSpacing.xxl),
          Text(
            '快捷开始',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontSize: AppTextSize.cardTitle,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          // 「最近打开」tile 滚动到本页卡片，不切换导航域、不打开整页列表。
          _QuickStartGrid(onScrollToRecent: () => _scrollToRecent(context)),
          const SizedBox(height: AppSpacing.xl),
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 720) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    recent,
                    const SizedBox(height: AppSpacing.lg),
                    pending,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 192),
                      child: recent,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.lg),
                  Expanded(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 192),
                      child: pending,
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.xl),
          _SummaryStrip(
            loading: loading,
            documentCount: documentsValue.length,
            todoCount: activeTodos.value ?? 0,
            spaceCount: spaces.value?.spaces.length ?? 0,
            spaceName: activeSpace?.name,
            onOpenDocuments: () => _selectOnly(ref, AppRoutes.documents),
            onOpenTodos: () => _selectOnly(ref, AppRoutes.todos),
            onOpenSpaces: () {
              _selectOnly(ref, AppRoutes.spaces);
              context.go(AppRoutes.spaces);
            },
          ),
          const SizedBox(height: AppSpacing.lg),
          _EnvironmentCard(
            dependencies: dependencies,
            spaceName: activeSpace?.name,
          ),
        ],
      ),
    );
  }

  /// 纯导航入口：只切换左侧导航域，不新增标签、不替换当前编辑区。
  ///
  /// 文件夹、笔记、知识库、本地文件这类「在左侧查看」的入口都用它，
  /// 因此停在首页时点击这些入口，首页仍然保留。
  static void _selectOnly(WidgetRef ref, String route) {
    ref.read(desktopNavigationSectionProvider.notifier).select(route);
  }

  /// 打开最近打开的一条内容：笔记落到笔记导航域，文档落到知识库导航域。
  void _openOpened(BuildContext context, WidgetRef ref, ContentEntity item) {
    _selectOnly(
      ref,
      item.kind == ContentKind.note ? AppRoutes.notes : AppRoutes.documents,
    );
    context.go(AppRoutes.document(item.id));
  }

  static final _recentItems = Provider.autoDispose<List<ContentEntity>>((ref) {
    final snapshot = ref.watch(
      knowledgeSnapshotProvider.select((v) => v.value),
    );
    final documents = ref.watch(documentsProvider.select((v) => v.value));
    return _recentlyOpened(snapshot, documents ?? const <ContentEntity>[]);
  });

  /// 最近打开优先取「最近打开」记录，未记录过的按修改时间补齐。
  ///
  /// `documentsProvider` 只包含文档，笔记不在其中；因此把知识快照里的
  /// 文档与笔记一起并入，按 id 去重，同 id 时保留 provider 的实体。
  static List<ContentEntity> _recentlyOpened(
    KnowledgeSnapshot? snapshot,
    List<ContentEntity> documents,
  ) {
    final List<String> recentIds = snapshot?.recentIds ?? const <String>[];
    final Map<String, ContentEntity> merged = <String, ContentEntity>{};
    for (final ContentEntity item in snapshot?.contents ?? <ContentEntity>[]) {
      if (!_isOpenableKind(item.kind) || item.isDeleted) continue;
      merged[item.id] = item;
    }
    for (final ContentEntity item in documents) {
      if (!_isOpenableKind(item.kind) || item.isDeleted) continue;
      merged[item.id] = item;
    }
    // 按访问顺序取出已打开的条目，只有余下部分需要按修改时间排序。
    final List<ContentEntity> recent = [
      for (final String id in recentIds) ?merged.remove(id),
    ];
    final remaining = merged.values.toList()
      ..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    return recent..addAll(remaining);
  }

  /// 可在编辑器里打开的内容类型：知识库与笔记。
  static bool _isOpenableKind(ContentKind kind) =>
      kind == ContentKind.document || kind == ContentKind.note;
}

/// 欢迎区：居中问候语与日期行。
class _WelcomeHeader extends StatelessWidget {
  const _WelcomeHeader({required this.spaceName});

  final String? spaceName;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final DateTime now = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        NotemarkGreeting(greetingFor(now.hour)),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            NotemarkNumeric(
              dateLine(now),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            Text(
              '·',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
            Text(
              spaceName ?? '本地工作台',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 按小时给出问候语。
String greetingFor(int hour) {
  return switch (hour) {
    < 6 => '夜深了',
    < 11 => '早上好',
    < 14 => '中午好',
    < 18 => '下午好',
    _ => '晚上好',
  };
}

/// 日期行：`11 月 17 日 · 星期二`。
String dateLine(DateTime now) {
  const List<String> weekdays = <String>[
    '星期一',
    '星期二',
    '星期三',
    '星期四',
    '星期五',
    '星期六',
    '星期日',
  ];
  return '${now.month} 月 ${now.day} 日 · ${weekdays[now.weekday - 1]}';
}

/// 统一搜索入口：可聚焦、回车或空格激活，打开全局检索浮层。
class _SearchEntry extends StatelessWidget {
  const _SearchEntry();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final surfaces = context.surfaces;
    return NotemarkInteractive(
      onTap: () => unawaited(showNotemarkSearchDialog(context)),
      builder: (context, state) {
        final double t = state.focused ? 1 : state.hover;
        return Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: Color.lerp(surfaces.raised, surfaces.subtle, state.press),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: Color.lerp(
                theme.brightness == Brightness.light
                    ? scheme.onSurface.withValues(alpha: 0.07)
                    : Colors.transparent,
                state.focused
                    ? scheme.primary
                    : scheme.primary.withValues(alpha: 0.55),
                t,
              )!,
            ),
            boxShadow: BoxShadow.lerpList(
              surfaces.cardShadow,
              surfaces.cardHoverShadow,
              t,
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                LucideIcon(
                  'search',
                  size: 20,
                  color: Color.lerp(scheme.onSurfaceVariant, scheme.primary, t),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    '搜索笔记、文档…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: AppTextSize.cardTitle,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (constraints.maxWidth >= 360)
                  const NotemarkKbd(label: 'Ctrl + Shift + F'),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 快捷开始的数据项。
enum QuickStartKind { newNote, recent, newTodo, assistant, knowledge, files }

class _QuickAction {
  const _QuickAction({
    required this.label,
    required this.hint,
    required this.icon,
    required this.kind,
  });

  final String label;
  final String hint;
  final String icon;
  final QuickStartKind kind;
}

/// 六格快捷入口：三列两行，窄窗口降到两列、一列。
class _QuickStartGrid extends ConsumerWidget {
  const _QuickStartGrid({this.onScrollToRecent});

  /// 「最近打开」tile 的落地：滚动到本页的最近打开卡片。
  final VoidCallback? onScrollToRecent;

  static const List<_QuickAction> _actions = <_QuickAction>[
    _QuickAction(
      label: '新建笔记',
      hint: '随手记录想法',
      icon: 'square-pen',
      kind: QuickStartKind.newNote,
    ),
    _QuickAction(
      label: '最近打开',
      hint: '继续上次的内容',
      icon: 'history',
      kind: QuickStartKind.recent,
    ),
    _QuickAction(
      label: '新建待办',
      hint: '记下要做的事情',
      icon: 'list-checks',
      kind: QuickStartKind.newTodo,
    ),
    _QuickAction(
      label: 'AI 对话',
      hint: '提问、总结、生成说明',
      icon: 'message-circle',
      kind: QuickStartKind.assistant,
    ),
    _QuickAction(
      label: '知识库',
      hint: '全部文档与文件夹',
      icon: 'library',
      kind: QuickStartKind.knowledge,
    ),
    _QuickAction(
      label: '本地文件',
      hint: '浏览与编辑磁盘文件',
      icon: 'folder-open',
      kind: QuickStartKind.files,
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 三列需要每格至少约 190px；不足时退两列，再不足退一列。
        final int columns = constraints.maxWidth >= 600
            ? 3
            : (constraints.maxWidth >= 400 ? 2 : 1);
        const double gap = AppSpacing.lg;
        final double itemWidth =
            (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          key: const ValueKey<String>('dashboard-quick-grid'),
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (int index = 0; index < _actions.length; index += 1)
              SizedBox(
                width: itemWidth,
                child: _QuickActionTile(
                  action: _actions[index],
                  order: index,
                  onTap: () => _activate(context, ref, _actions[index].kind),
                ),
              ),
          ],
        );
      },
    );
  }

  /// 快捷入口落地：先切换左侧导航域，再打开对应内容，
  /// 让活动栏与列表面板跟随目标页面，而不是停在首页的域上。
  Future<void> _activate(
    BuildContext context,
    WidgetRef ref,
    QuickStartKind kind,
  ) async {
    /// 只要在左侧查看的入口：只切换导航域，不开标签、不替换编辑区。
    void selectSection(String route) {
      ref.read(desktopNavigationSectionProvider.notifier).select(route);
    }

    switch (kind) {
      case QuickStartKind.newNote:
        // 新建是真实实体操作，建完直接进详情。
        final ContentEntity note = await ref
            .read(documentsProvider.notifier)
            .createNote();
        if (context.mounted) {
          selectSection(AppRoutes.notes);
          context.go(AppRoutes.document(note.id));
        }
      case QuickStartKind.recent:
        // 只滚动到本页的最近打开卡片：不切导航域、不开标签。
        onScrollToRecent?.call();
      case QuickStartKind.newTodo:
        // 新建待办走独立的二级页面：先选所属项目、父任务与标签，再创建。
        if (context.mounted) {
          selectSection(AppRoutes.todos);
          context.go(AppRoutes.todoNew);
        }
      case QuickStartKind.assistant:
        // 新会话是真实实体操作，建完进该会话。
        final SpaceDescriptor? space = ref.read(activeSpaceProvider);
        if (space == null) return;
        final AppDependencies dependencies = ref.read(appDependenciesProvider);
        final AssistantConversation conversation = await ref
            .read(assistantServiceProvider)
            .createConversation(
              space.id,
              id: dependencies.ids.newId(),
              nowMs: dependencies.clock.nowMs(),
            );
        ref.invalidate(assistantNavigationConversationsProvider);
        if (context.mounted) {
          selectSection(AppRoutes.conversations);
          context.go(AppRoutes.assistantConversation(conversation.id));
        }
      case QuickStartKind.knowledge:
        selectSection(AppRoutes.documents);
      case QuickStartKind.files:
        selectSection(AppRoutes.files);
    }
  }
}

/// 单个快捷入口：图标块 + 标题 + 说明，可聚焦并用回车或空格激活。
class _QuickActionTile extends StatefulWidget {
  const _QuickActionTile({
    required this.action,
    required this.order,
    required this.onTap,
  });

  final _QuickAction action;
  final int order;
  final Future<void> Function() onTap;

  @override
  State<_QuickActionTile> createState() => _QuickActionTileState();
}

class _QuickActionTileState extends State<_QuickActionTile> {
  bool _busy = false;
  bool _showProgress = false;

  Future<void> _activate() async {
    if (_busy) return;
    _busy = true;
    final timer = Timer(AppDuration.normal, () {
      if (mounted) setState(() => _showProgress = true);
    });
    try {
      await widget.onTap();
    } finally {
      timer.cancel();
      _busy = false;
      if (mounted && _showProgress) setState(() => _showProgress = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final surfaces = context.surfaces;
    final labels = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.action.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          widget.action.hint,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
    return NotemarkReveal(
      order: widget.order,
      child: NotemarkInteractive(
        enabled: !_showProgress,
        onTap: _activate,
        builder: (context, state) {
          final double t = state.focused ? 1 : state.hover;
          return Transform.scale(
            scale: AppMotion.reduced(context) ? 1 : 1 - 0.012 * state.press,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.lg,
              ),
              decoration: BoxDecoration(
                color: Color.lerp(
                  surfaces.raised,
                  surfaces.subtle,
                  state.press,
                ),
                border: Border.all(
                  color: state.focused
                      ? scheme.primary
                      : Color.lerp(
                          theme.brightness == Brightness.light
                              ? scheme.onSurface.withValues(alpha: 0.06)
                              : Colors.transparent,
                          scheme.onSurface.withValues(
                            alpha: theme.brightness == Brightness.light
                                ? 0.1
                                : 0.09,
                          ),
                          t,
                        )!,
                ),
                borderRadius: BorderRadius.circular(AppRadius.lg),
                boxShadow: BoxShadow.lerpList(null, surfaces.cardShadow, t),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Color.lerp(
                        surfaces.subtle,
                        scheme.primaryContainer,
                        t,
                      ),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: _showProgress
                        ? const Center(
                            child: SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : LucideIcon(
                            widget.action.icon,
                            size: 19,
                            color: Color.lerp(
                              scheme.onSurface,
                              scheme.primary,
                              t,
                            ),
                          ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: labels),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 最近打开卡片：标题行带「查看全部」，条目沿用统一列表行。
///
/// 默认只显示最近几条；「查看全部」在本卡片内展开完整列表并可收起，
/// 不跳转整页列表、不新增侧栏形态。
class _RecentOpenedCard extends StatefulWidget {
  const _RecentOpenedCard({
    super.key,
    required this.items,
    required this.loading,
    required this.onOpen,
  });

  final List<ContentEntity> items;
  final bool loading;
  final ValueChanged<ContentEntity> onOpen;

  /// 收起时展示的条数。
  static const int collapsedCount = 5;

  @override
  State<_RecentOpenedCard> createState() => _RecentOpenedCardState();
}

class _RecentOpenedCardState extends State<_RecentOpenedCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final List<ContentEntity> items = widget.items;
    final bool collapsible = items.length > _RecentOpenedCard.collapsedCount;
    final List<ContentEntity> visible = _expanded
        ? items
        : items.take(_RecentOpenedCard.collapsedCount).toList();
    return _HomeCard(
      title: '最近打开',
      trailing: collapsible
          ? TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              child: NotemarkFadeSwitcher(
                duration: AppDuration.fast,
                child: KeyedSubtree(
                  key: ValueKey<bool>(_expanded),
                  child: Text(_expanded ? '收起' : '查看全部'),
                ),
              ),
            )
          : null,
      // 加载态、空态、收起与展开列表之间交叉淡入，高度随条目数量过渡。
      child: _HomeSizeTransition(
        child: NotemarkFadeSwitcher(
          duration: AppDuration.fast,
          child: KeyedSubtree(
            key: ValueKey<String>(
              'home-recent-${widget.loading
                  ? 'loading'
                  : items.isEmpty
                  ? 'empty'
                  : '${_expanded ? 'all' : 'collapsed'}-${visible.length}'}',
            ),
            child: widget.loading
                ? const Padding(
                    padding: EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      0,
                      AppSpacing.md,
                      AppSpacing.sm,
                    ),
                    child: NotemarkSkeletonList(rows: 3),
                  )
                : items.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      0,
                      AppSpacing.md,
                      AppSpacing.sm,
                    ),
                    child: NotemarkEmptyState(
                      icon: const LucideIcon('history'),
                      title: '还没有打开过内容',
                      message: '打开笔记或文档后，会按时间显示在这里。',
                      compact: true,
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xs,
                      0,
                      AppSpacing.xs,
                      AppSpacing.sm,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (int index = 0; index < visible.length; index += 1)
                          NotemarkListRow(
                            key: ValueKey<String>(
                              'home-recent-${visible[index].id}',
                            ),
                            icon: _iconFor(visible[index].kind),
                            tone: AppTone.gray,
                            title: visible[index].title.isEmpty
                                ? '未命名内容'
                                : visible[index].title,
                            subtitle: visible[index].kind == ContentKind.note
                                ? '笔记'
                                : '知识库',
                            meta: formatTimestamp(visible[index].updatedMs),
                            order: index,
                            showChevron: true,
                            onTap: () => widget.onOpen(visible[index]),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  static Widget _iconFor(ContentKind kind) => switch (kind) {
    ContentKind.note => const LucideIcon('square-pen'),
    _ => const LucideIcon('file-text'),
  };
}

/// 待办速览：最多四条未完成事项，点圆点即完成。
class _PendingTodosCard extends StatelessWidget {
  const _PendingTodosCard({
    required this.items,
    required this.total,
    required this.loading,
    required this.onToggle,
    required this.onOpenAll,
  });

  final List<TodoItem> items;
  final int total;
  final bool loading;
  final ValueChanged<String> onToggle;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return _HomeCard(
      title: '待办',
      subtitle: loading
          ? null
          : total == 0
          ? '全部完成'
          : '$total 项未完成',
      trailing: TextButton(onPressed: onOpenAll, child: const Text('全部')),
      child: loading
          ? const NotemarkSkeletonList(rows: 3)
          : items.isEmpty
          ? Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onOpenAll,
                child: const Padding(
                  padding: EdgeInsets.only(bottom: AppSpacing.sm),
                  child: NotemarkEmptyState(
                    icon: LucideIcon('list-checks'),
                    tone: AppTone.gray,
                    title: '没有未完成的待办',
                    message: '添加一件事，从今天开始',
                    compact: true,
                  ),
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xs,
                0,
                AppSpacing.xs,
                AppSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int index = 0; index < items.length; index += 1)
                    _TodoQuickRow(
                      key: ValueKey<String>('home-todo-${items[index].id}'),
                      title: items[index].title,
                      order: index,
                      onToggle: () => onToggle(items[index].id),
                    ),
                ],
              ),
            ),
    );
  }
}

class _TodoQuickRow extends StatefulWidget {
  const _TodoQuickRow({
    super.key,
    required this.title,
    required this.order,
    required this.onToggle,
  });

  final String title;
  final int order;
  final VoidCallback onToggle;

  @override
  State<_TodoQuickRow> createState() => _TodoQuickRowState();
}

class _TodoQuickRowState extends State<_TodoQuickRow> {
  bool _hovering = false;
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkReveal(
      order: widget.order,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            onTap: () {
              setState(() => _done = true);
              widget.onToggle();
            },
            borderRadius: BorderRadius.circular(AppRadius.md),
            hoverColor: Colors.transparent,
            focusColor: scheme.primary.withValues(alpha: 0.06),
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              decoration: BoxDecoration(
                color: _hovering
                    ? scheme.onSurface.withValues(alpha: 0.04)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: AnimatedOpacity(
                duration: AppMotion.of(context, AppDuration.normal),
                opacity: _done ? 0.4 : 1,
                child: Container(
                  constraints: const BoxConstraints(
                    minHeight: AppControlHeight.listRow,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  child: Row(
                    children: <Widget>[
                      AnimatedContainer(
                        duration: AppMotion.of(context, AppDuration.fast),
                        width: 15,
                        height: 15,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _hovering ? scheme.primary : scheme.outline,
                            width: 1.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      // 滚动页没有高度上限，提示按文字自身高度布局，只动画宽度。
                      NotemarkAnimatedExpand(
                        expanded: _hovering,
                        axis: Axis.horizontal,
                        duration: AppDuration.fast,
                        child: Padding(
                          padding: const EdgeInsets.only(left: AppSpacing.sm),
                          child: Text(
                            '完成',
                            maxLines: 1,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 首页卡片的高度过渡：减少动态效果时直接摆放子件。
///
/// 零时长下 [AnimatedSize] 会在自身布局里重新标脏，因此该模式下不用它。
class _HomeSizeTransition extends StatelessWidget {
  const _HomeSizeTransition({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return child;
    }
    return AnimatedSize(
      duration: AppMotion.of(context, AppDuration.normal),
      curve: AppDuration.easeStandard,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

/// 首页卡片外壳：标题行 + 右侧操作 + 内容区。
class _HomeCard extends StatelessWidget {
  const _HomeCard({
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool isLight = theme.brightness == Brightness.light;
    return Container(
      decoration: BoxDecoration(
        color: context.surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: isLight
            ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.sm,
              0,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppControlHeight.listRow,
              ),
              child: Row(
                children: <Widget>[
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontSize: AppTextSize.cardTitle,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: NotemarkNumeric(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  ?trailing,
                ],
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// 概况条：三个可点击的数字，替代占满一屏的统计卡。
class _SummaryStrip extends StatelessWidget {
  const _SummaryStrip({
    required this.loading,
    required this.documentCount,
    required this.todoCount,
    required this.spaceCount,
    required this.spaceName,
    required this.onOpenDocuments,
    required this.onOpenTodos,
    required this.onOpenSpaces,
  });

  final bool loading;
  final int documentCount;
  final int todoCount;
  final int spaceCount;
  final String? spaceName;
  final VoidCallback onOpenDocuments;
  final VoidCallback onOpenTodos;
  final VoidCallback onOpenSpaces;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const NotemarkSkeleton(height: 32, radius: AppRadius.md);
    }
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      children: <Widget>[
        _SummaryChip(
          icon: const LucideIcon('file-text', size: 15),
          value: '$documentCount',
          label: '篇内容',
          onTap: onOpenDocuments,
        ),
        _SummaryChip(
          icon: const LucideIcon('circle-check', size: 15),
          value: '$todoCount',
          label: '项待办',
          onTap: onOpenTodos,
        ),
        _SummaryChip(
          icon: const LucideIcon('layout-grid', size: 15),
          value: '$spaceCount',
          label: spaceName ?? '个空间',
          onTap: onOpenSpaces,
        ),
      ],
    );
  }
}

class _SummaryChip extends StatelessWidget {
  const _SummaryChip({
    required this.icon,
    required this.value,
    required this.label,
    required this.onTap,
  });

  final Widget icon;
  final String value;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextButton.icon(
      onPressed: onTap,
      icon: icon,
      label: NotemarkNumeric(
        '$value $label',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 运行环境：版本、平台、数据目录，只读。
class _EnvironmentCard extends StatelessWidget {
  const _EnvironmentCard({required this.dependencies, required this.spaceName});

  final AppDependencies dependencies;
  final String? spaceName;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      title: Text('运行环境', style: Theme.of(context).textTheme.bodySmall),
      leading: const LucideIcon('monitor', size: 16),
      shape: const Border(),
      dense: true,
      children: <Widget>[
        NotemarkKeyValueRow(
          label: '版本',
          value: dependencies.environment.appVersion,
          mono: false,
        ),
        NotemarkKeyValueRow(
          label: '平台',
          value: dependencies.environment.platformLabel,
          mono: false,
        ),
        NotemarkKeyValueRow(
          label: '激活空间',
          value: spaceName ?? '—',
          mono: false,
        ),
        NotemarkKeyValueRow(
          label: '数据目录',
          value: dependencies.environment.dataRoot,
        ),
      ],
    );
  }
}
