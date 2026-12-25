import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import '../shell/desktop_destination_menu.dart';
import '../workbench/workbench_controller.dart';

/// 数据空间：切换、新建与移除。
///
/// 每个空间一张卡片，路径与时间收在副标题里，
/// 主要动作（切换 / 移除）就地暴露，不需要进详情页。
class SpacesPage extends ConsumerWidget {
  const SpacesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<SpaceState> value = ref.watch(spaceManagerProvider);
    final SpaceState? state = value.value;
    final List<SpaceDescriptor> spaces =
        state?.spaces ?? const <SpaceDescriptor>[];
    final SpaceDescriptor? active = state?.active;

    return NotemarkPage(
      maxWidth: AppLayout.standard,
      scrollable: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          NotemarkPageHeader(
            title: '数据空间',
            eyebrow: '空间',
            description: '每个空间拥有独立的数据库与附件目录，切换空间即切换整套数据。',
            actions: <Widget>[
              const DesktopDestinationMenu(
                parentRoute: AppRoutes.spaces,
                tooltip: '空间工具',
              ),
              FilledButton.icon(
                onPressed: () => _createSpace(context, ref),
                icon: const LucideIcon('plus'),
                label: const Text('新建空间'),
              ),
            ],
          ),
          // 加载骨架、空态与空间列表之间交叉淡入。
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                'spaces-${value.isLoading
                    ? 'loading'
                    : spaces.isEmpty
                    ? 'empty'
                    : 'list-${spaces.length}-${active?.id ?? ''}'}',
              ),
              child: value.isLoading
                  ? const _SpacesSkeleton()
                  : spaces.isEmpty
                  ? NotemarkEmptyState(
                      icon: const LucideIcon('layout-grid'),
                      title: '还没有数据空间',
                      message: '新建一个空间，开始组织你的知识库。',
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        _ActiveSpaceSummary(active: active),
                        const SizedBox(height: AppSpacing.lg),
                        NotemarkSectionHeader(
                          title: '全部空间',
                          subtitle: '共 ${spaces.length} 个 · 数据库与附件相互独立',
                        ),
                        Column(
                          children: <Widget>[
                            for (
                              int index = 0;
                              index < spaces.length;
                              index += 1
                            )
                              Padding(
                                padding: EdgeInsets.only(
                                  bottom: index == spaces.length - 1
                                      ? 0
                                      : AppSpacing.sm,
                                ),
                                child: _SpaceCard(
                                  space: spaces[index],
                                  isActive: spaces[index].id == active?.id,
                                  canDelete: spaces.length > 1,
                                  order: index,
                                  onSwitch: () async {
                                    if (spaces[index].id == active?.id) return;
                                    if (!await WorkbenchShutdownCoordinator
                                            .instance
                                            .persist() ||
                                        !context.mounted) {
                                      return;
                                    }
                                    await ref
                                        .read(spaceManagerProvider.notifier)
                                        .switchTo(spaces[index].id);
                                  },
                                  onDelete: () =>
                                      _deleteSpace(context, ref, spaces[index]),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        NotemarkBanner(
                          tone: NotemarkTone.neutral,
                          icon: const LucideIcon('copy'),
                          message: '从注册表移除空间不会删除磁盘上的数据文件；之后重新注册同一目录即可恢复。',
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _createSpace(BuildContext context, WidgetRef ref) async {
    final TextEditingController controller = TextEditingController(text: '新空间');
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('database'),
        title: const Text('新建数据空间'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '空间名称'),
          onSubmitted: (String value) => Navigator.of(context).pop(value),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    controller.dispose();
    final String trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty) {
      return;
    }
    if (!await WorkbenchShutdownCoordinator.instance.persist() ||
        !context.mounted) {
      return;
    }
    final SpaceDescriptor space = await ref
        .read(spaceManagerProvider.notifier)
        .createSpace(name: trimmed);
    await ref.read(spaceManagerProvider.notifier).switchTo(space.id);
    if (context.mounted) {
      NotemarkToast.show(
        context,
        '已创建并切换到「$trimmed」',
        tone: NotemarkTone.success,
      );
    }
  }

  Future<void> _deleteSpace(
    BuildContext context,
    WidgetRef ref,
    SpaceDescriptor space,
  ) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除数据空间'),
        content: Text('确定从注册表移除「${space.name}」吗？磁盘上的数据文件不会被删除，可重新注册该目录恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      if (ref.read(activeSpaceProvider)?.id == space.id &&
          (!await WorkbenchShutdownCoordinator.instance.persist() ||
              !context.mounted)) {
        return;
      }
      await ref.read(spaceManagerProvider.notifier).removeSpace(space.id);
    }
  }
}

/// 当前空间摘要：把「我现在在哪个空间」放在最上方。
class _ActiveSpaceSummary extends StatelessWidget {
  const _ActiveSpaceSummary({required this.active});

  final SpaceDescriptor? active;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: <Widget>[
          const NotemarkIconTile(
            icon: LucideIcon('circle-check'),
            size: 34,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        active?.name ?? '未选择空间',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    const NotemarkPill(
                      label: '当前空间',
                      toned: true,
                      icon: LucideIcon('workflow'),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  active?.rootPath ?? '—',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFamily: NotemarkTheme.monoFont,
                    fontFamilyFallback: NotemarkTheme.monoFallback,
                  ),
                ),
              ],
            ),
          ),
          NotemarkNumeric(
            active == null
                ? ''
                : '最近打开 ${formatTimestamp(active!.lastOpenedMs)}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 空间卡片：一次点击即可看到全部动作。
class _SpaceCard extends StatefulWidget {
  const _SpaceCard({
    required this.space,
    required this.isActive,
    required this.canDelete,
    required this.order,
    required this.onSwitch,
    required this.onDelete,
  });

  final SpaceDescriptor space;
  final bool isActive;
  final bool canDelete;
  final int order;
  final VoidCallback onSwitch;
  final VoidCallback onDelete;

  @override
  State<_SpaceCard> createState() => _SpaceCardState();
}

class _SpaceCardState extends State<_SpaceCard> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final SpaceDescriptor space = widget.space;

    return NotemarkReveal(
      order: widget.order,
      child: NotemarkHoverRegion(
        cursor: SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: _hovering
                ? Color.alphaBlend(
                    scheme.onSurface.withValues(alpha: 0.02),
                    context.surfaces.raised,
                  )
                : context.surfaces.raised,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: widget.isActive
                  ? scheme.primary.withValues(alpha: 0.55)
                  : (_hovering
                        ? scheme.onSurface.withValues(alpha: 0.16)
                        : scheme.onSurface.withValues(
                            alpha: theme.brightness == Brightness.light
                                ? 0.07
                                : 0.0,
                          )),
            ),
          ),
          child: Row(
            children: <Widget>[
              const NotemarkIconTile(
                icon: LucideIcon('folder'),
                size: 34,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            space.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              height: 1.35,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        if (widget.isActive) ...<Widget>[
                          const SizedBox(width: AppSpacing.sm),
                          const NotemarkPill(label: '当前', toned: true),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      space.rootPath,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFamily: NotemarkTheme.monoFont,
                        fontFamilyFallback: NotemarkTheme.monoFallback,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    NotemarkNumeric(
                      '创建于 ${formatTimestamp(space.createdMs)} · 最近打开 ${formatTimestamp(space.lastOpenedMs)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Tooltip(
                    message: widget.canDelete ? '删除空间' : '至少保留一个空间',
                    child: IconButton(
                      onPressed: widget.canDelete ? widget.onDelete : null,
                      icon: const LucideIcon('trash-2'),
                    ),
                  ),
                  if (!widget.isActive) ...<Widget>[
                    const SizedBox(width: AppSpacing.xs),
                    FilledButton.tonal(
                      onPressed: widget.onSwitch,
                      child: const Text('切换'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpacesSkeleton extends StatelessWidget {
  const _SpacesSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        for (int index = 0; index < 3; index += 1)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: context.surfaces.raised,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Theme.of(context).brightness == Brightness.light
                    ? Border.all(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.06),
                      )
                    : null,
              ),
              child: const NotemarkSkeletonList(rows: 1),
            ),
          ),
      ],
    );
  }
}
