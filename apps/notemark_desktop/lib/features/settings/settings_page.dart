import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/custom_font_service.dart';
import '../assistant/assistant_service.dart';
import '../library/theme_library.dart';
import '../shell/desktop_destination_menu.dart';
import 'ai_settings_page.dart';
import 'codebase_index_panel.dart';

/// 设置分区。
enum SettingsSection { appearance, editor, ai, window, data }

/// 打开设置模态：顶部标题与关闭按钮，左侧分组索引，右侧当前分区。
///
/// 模态与 `/settings` 路由共用同一份分区内容；
/// 设置改动即时落盘，因此右上角常驻「已自动保存」。
Future<void> showNotemarkSettingsDialog(
  BuildContext context, {
  SettingsSection section = SettingsSection.appearance,
  AiSettingsTab? aiTab,
}) {
  return showNotemarkDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.32),
    builder: (BuildContext dialogContext) {
      final Size screen = MediaQuery.sizeOf(dialogContext);
      final double width = math.min(screen.width - AppSpacing.xxl, 1180);
      final double height = math.min(screen.height - AppSpacing.xxl, 820);
      return Dialog(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(AppSpacing.lg),
        child: SizedBox(
          width: width,
          height: height,
          child: SettingsPage(
            embedded: true,
            initialSection: section,
            initialAiTab: aiTab,
            onClose: () => Navigator.of(dialogContext).pop(),
          ),
        ),
      );
    },
  );
}

/// 设置：外观、编辑器、窗口通知与应用数据。
///
/// 分区索引常驻左侧，右侧只滚当前分区，调整某一项不会丢失上下文。
/// [embedded] 为真时按模态内嵌形态渲染，由 [showNotemarkSettingsDialog] 使用。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({
    super.key,
    this.embedded = false,
    this.initialSection = SettingsSection.appearance,
    this.initialAiTab,
    this.onClose,
  });

  final bool embedded;
  final SettingsSection initialSection;

  /// AI 分区首帧停留的标签页；为空时留在默认的「模型配置」。
  final AiSettingsTab? initialAiTab;
  final VoidCallback? onClose;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late SettingsSection _section = widget.initialSection;
  String _query = '';

  @override
  void initState() {
    super.initState();
    // 打开设置即预热 AI 设置的档案、当前配置与提示词；从外观分区切到 AI 分区时
    // 首帧就能用缓存渲染，不再出现一次读档的骨架或按钮由禁用变可用的闪烁。
    unawaited(ref.read(assistantServiceProvider).prefetchSettings());
  }

  Future<void> _pickFont() async {
    const XTypeGroup group = XTypeGroup(
      label: '字体文件',
      extensions: <String>['ttf', 'otf'],
    );
    final XFile? file = await openFile(acceptedTypeGroups: <XTypeGroup>[group]);
    if (file == null) {
      return;
    }
    final bool loaded = await CustomFontService.instance.loadFromFile(
      file.path,
    );
    if (!loaded) {
      if (mounted) {
        NotemarkToast.show(
          context,
          '字体加载失败，请选择有效的 ttf 或 otf 文件。',
          tone: NotemarkTone.danger,
        );
      }
      return;
    }
    await ref.read(appSettingsProvider.notifier).setCustomFontPath(file.path);
    if (mounted) {
      NotemarkToast.show(context, '字体已应用', tone: NotemarkTone.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<AppSettings> value = ref.watch(appSettingsProvider);
    final AppSettings? settings = value.value;
    final AppDependencies dependencies = ref.watch(appDependenciesProvider);
    final AsyncValue<SpaceState> spaces = ref.watch(spaceManagerProvider);
    final String customFontPath =
        (settings?.extra['customFontPath'] as String?) ?? '';
    final String customFontLabel = customFontPath.isEmpty
        ? '系统默认字体'
        : customFontPath.split(RegExp(r'[\\/]')).last;

    final Widget body = settings == null
        ? const _SettingsSkeleton()
        : _layout(
            settings: settings,
            dependencies: dependencies,
            spaces: spaces,
            customFontPath: customFontPath,
            customFontLabel: customFontLabel,
          );

    if (widget.embedded) {
      return _SettingsSurface(onClose: widget.onClose, child: body);
    }
    return NotemarkPage(
      maxWidth: AppLayout.wide,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          NotemarkPageHeader(
            title: '设置',
            eyebrow: '系统',
            description: '外观、编辑器与应用数据。设置保存在本机数据目录，不上传。',
            actions: <Widget>[
              const DesktopDestinationMenu(
                parentRoute: AppRoutes.settings,
                tooltip: '设置工具',
              ),
            ],
          ),
          Expanded(child: body),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              Text(
                'Notemark 桌面版 · 纯本地运行，不依赖自有服务端。',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              NotemarkPill(
                label: dependencies.environment.appVersion,
                icon: const LucideIcon('tag'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _layout({
    required AppSettings settings,
    required AppDependencies dependencies,
    required AsyncValue<SpaceState> spaces,
    required String customFontPath,
    required String customFontLabel,
  }) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool narrow = constraints.maxWidth < 720;
        final Widget rail = _SettingsRail(
          section: _section,
          query: _query,
          horizontal: narrow,
          onQueryChanged: (String value) => setState(() => _query = value),
          onChanged: (SettingsSection value) =>
              setState(() => _section = value),
        );
        // 分区正文按分区身份交叉淡入：索引切换时不会瞬间换成新内容。
        final Widget body = NotemarkFadeSwitcher(
          child: KeyedSubtree(
            key: ValueKey<String>('settings-body-${_section.name}'),
            child: _SettingsBody(
              section: _section,
              settings: settings,
              dependencies: dependencies,
              spaces: spaces,
              customFontPath: customFontPath,
              customFontLabel: customFontLabel,
              initialAiTab: widget.initialAiTab,
              onPickFont: _pickFont,
            ),
          ),
        );
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              rail,
              const SizedBox(height: AppSpacing.md),
              Expanded(child: body),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(width: AppLayout.settingsRail, child: rail),
            Container(
              width: 1,
              color: Theme.of(context).colorScheme.onSurface.withValues(
                alpha: Theme.of(context).brightness == Brightness.light
                    ? 0.07
                    : 0.06,
              ),
            ),
            Expanded(child: body),
          ],
        );
      },
    );
  }
}

/// 设置分区元数据：分组名、标题、说明与检索关键词。
typedef _SectionMeta = ({
  SettingsSection value,
  String group,
  String label,
  String hint,
  Widget icon,
  AppTone tone,
  List<String> keywords,
});

const List<_SectionMeta> _sectionMeta = <_SectionMeta>[
  (
    value: SettingsSection.appearance,
    group: '偏好设置',
    label: '外观',
    hint: '主题与配色',
    icon: LucideIcon('sun'),
    tone: AppTone.gray,
    keywords: <String>['外观', '主题', '颜色', '配色', '浅色', '深色', '跟随系统'],
  ),
  (
    value: SettingsSection.editor,
    group: '偏好设置',
    label: '编辑器',
    hint: '字号与保存',
    icon: LucideIcon('type'),
    tone: AppTone.gray,
    keywords: <String>['编辑器', '字号', '字体', '自动保存', '正文'],
  ),
  (
    value: SettingsSection.ai,
    group: '偏好设置',
    label: 'AI',
    hint: '模型与能力',
    icon: LucideIcon('sparkles'),
    tone: AppTone.gray,
    keywords: <String>[
      'AI',
      '模型',
      '供应商',
      'API Key',
      '用量',
      'Token',
      '记忆',
      'MCP',
      '技能',
      'Skill',
      '项目指令',
      '系统指令',
      '内置函数',
      '工具',
      'ChatGPT',
    ],
  ),
  (
    value: SettingsSection.window,
    group: '偏好设置',
    label: '窗口与通知',
    hint: '托盘与提醒',
    icon: LucideIcon('bell'),
    tone: AppTone.gray,
    keywords: <String>['窗口', '通知', '托盘', '关闭', '提醒'],
  ),
  (
    value: SettingsSection.data,
    group: '存储与关于',
    label: '应用数据',
    hint: '目录与空间',
    icon: LucideIcon('database'),
    tone: AppTone.gray,
    keywords: <String>['数据', '目录', '版本', '空间', '数据库'],
  ),
];

String _sectionLabelOf(SettingsSection section) {
  for (final _SectionMeta meta in _sectionMeta) {
    if (meta.value == section) return meta.label;
  }
  return '外观';
}

String _sectionGroupOf(SettingsSection section) {
  for (final _SectionMeta meta in _sectionMeta) {
    if (meta.value == section) return meta.group;
  }
  return '偏好设置';
}

/// 模态外壳：标题行与内容区，负责圆角、描边与阴影。
class _SettingsSurface extends StatelessWidget {
  const _SettingsSurface({required this.child, this.onClose});

  final Widget child;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    return Material(
      color: surfaces.raised,
      borderRadius: BorderRadius.circular(AppRadius.xl),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.xl),
          border: Border.all(
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
            ),
          ),
          color: surfaces.raised,
          boxShadow: surfaces.popoverShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: Row(
                children: <Widget>[
                  const NotemarkIconTile(
                    icon: LucideIcon('settings'),
                    size: 30,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Text(
                    '设置',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontSize: AppTextSize.sectionTitle,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  const _AutoSavedIndicator(),
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭设置',
                    onPressed:
                        onClose ?? () => Navigator.of(context).maybePop(),
                    icon: const LucideIcon('x', size: 17),
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              color: scheme.onSurface.withValues(
                alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// 保存方式说明：设置项改动即落盘，不宣称某一次保存已经成功。
class _AutoSavedIndicator extends StatelessWidget {
  const _AutoSavedIndicator();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        NotemarkStatusDot(
          color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
          size: 6,
        ),
        const SizedBox(width: AppSpacing.xs + 1),
        Text(
          '更改自动保存，无需手动提交',
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 分区索引：检索框 + 分组标题 + 图标条目。
class _SettingsRail extends StatelessWidget {
  const _SettingsRail({
    required this.section,
    required this.query,
    required this.onChanged,
    required this.onQueryChanged,
    this.horizontal = false,
  });

  final SettingsSection section;
  final String query;
  final ValueChanged<SettingsSection> onChanged;
  final ValueChanged<String> onQueryChanged;
  final bool horizontal;

  @override
  Widget build(BuildContext context) {
    final String normalized = query.trim().toLowerCase();
    final List<_SectionMeta> visible = <_SectionMeta>[
      for (final _SectionMeta meta in _sectionMeta)
        if (normalized.isEmpty ||
            meta.label.toLowerCase().contains(normalized) ||
            meta.hint.toLowerCase().contains(normalized) ||
            meta.keywords.any((String word) => word.contains(normalized)))
          meta,
    ];
    final List<Widget> items = <Widget>[];
    String? lastGroup;
    for (final _SectionMeta meta in visible) {
      if (meta.group != lastGroup) {
        items.add(_RailGroupLabel(meta.group));
        lastGroup = meta.group;
      }
      items.add(
        _RailItem(
          key: ValueKey<String>('settings-rail-${meta.value.name}'),
          label: meta.label,
          hint: meta.hint,
          icon: meta.icon,
          tone: meta.tone,
          selected: meta.value == section,
          onTap: () => onChanged(meta.value),
        ),
      );
    }

    if (horizontal) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            for (final Widget item in items) SizedBox(width: 172, child: item),
          ],
        ),
      );
    }
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: AppControlHeight.regular,
            child: TextField(
              style: theme.textTheme.bodySmall,
              decoration: const InputDecoration(
                hintText: '搜索设置项…',
                prefixIcon: LucideIcon('search', size: 15),
                prefixIconConstraints: BoxConstraints(minWidth: 32),
                contentPadding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
              ),
              onChanged: onQueryChanged,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Expanded(
            // 检索无结果与命中列表之间交叉淡入，避免输入时列表瞬间抽空。
            child: NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              child: KeyedSubtree(
                key: ValueKey<bool>(visible.isEmpty),
                child: visible.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.lg,
                        ),
                        child: Text(
                          '没有匹配的设置项',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : NotemarkScrollbar(
                        child: ListView(
                          // 设置分区列表是页面内主滚动区：右侧留出滚动条间距。
                          padding: const EdgeInsets.only(
                            right: AppScrollbar.gap,
                          ),
                          children: items,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailGroupLabel extends StatelessWidget {
  const _RailGroupLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xs + 1,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.xs,
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    super.key,
    required this.label,
    required this.hint,
    required this.icon,
    required this.tone,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String hint;
  final Widget icon;
  final AppTone tone;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          margin: const EdgeInsets.only(bottom: AppSpacing.xs),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm + 2,
            vertical: AppSpacing.sm + 2,
          ),
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: widget.selected,
            hovered: _hovering,
            radius: AppRadius.sm,
          ),
          child: Row(
            children: <Widget>[
              // 选中指示条：高度随选中态伸缩，横向占位固定，行宽不跳。
              AnimatedContainer(
                duration: AppMotion.of(context, AppDuration.fast),
                curve: AppDuration.easeStandard,
                width: 3,
                height: widget.selected ? 26 : 0,
                decoration: BoxDecoration(
                  color: AppSelectionStyle.indicator(context),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              NotemarkIconTile(icon: widget.icon, tone: widget.tone, size: 26),
              const SizedBox(width: AppSpacing.sm + 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    // 标题颜色按选中态插值，切换分区时不会瞬切成强调色。
                    TweenAnimationBuilder<Color?>(
                      tween: ColorTween(
                        end: widget.selected
                            ? scheme.primary
                            : scheme.onSurface,
                      ),
                      duration: AppMotion.of(context, AppDuration.fast),
                      curve: AppDuration.easeStandard,
                      builder:
                          (BuildContext context, Color? color, Widget? _) =>
                              Text(
                                widget.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: AppTextSize.body - 0.5,
                                  fontWeight: widget.selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: color,
                                ),
                              ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      widget.hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: AppTextSize.footnote,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsBody extends ConsumerWidget {
  const _SettingsBody({
    required this.section,
    required this.settings,
    required this.dependencies,
    required this.spaces,
    required this.customFontPath,
    required this.customFontLabel,
    required this.onPickFont,
    this.initialAiTab,
  });

  final SettingsSection section;
  final AppSettings settings;
  final AppDependencies dependencies;
  final AsyncValue<SpaceState> spaces;
  final String customFontPath;
  final String customFontLabel;
  final Future<void> Function() onPickFont;

  /// AI 分区首帧停留的标签页；为空时留在默认的「模型配置」。
  final AiSettingsTab? initialAiTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (section == SettingsSection.ai) {
      // AI 分区整体交给整页，标题区仍是「偏好设置 › AI」，下面直接是标签页。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.md,
              AppSpacing.xl,
              0,
            ),
            child: _Breadcrumb(section: section),
          ),
          Expanded(
            child: AiSettingsPage(
              initialTab: initialAiTab ?? AiSettingsTab.models,
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.md,
            AppSpacing.xl,
            AppSpacing.sm,
          ),
          child: _Breadcrumb(section: section),
        ),
        Expanded(
          child: NotemarkScrollbar(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                0,
                AppSpacing.xl,
                AppSpacing.xl,
              ),
              children: <Widget>[
                switch (section) {
                  SettingsSection.appearance => _appearance(context, ref),
                  SettingsSection.editor => _editor(context, ref),
                  SettingsSection.ai => const SizedBox.shrink(),
                  SettingsSection.window => _window(context, ref),
                  SettingsSection.data => _data(context),
                },
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _appearance(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionTitle('主题模式'),
        const _SectionHint('选择界面的明暗主题，也可以跟随系统自动切换。'),
        const SizedBox(height: AppSpacing.md),
        _ThemeModePicker(
          value: settings.themePreference,
          onChanged: (ThemePreference value) {
            ref.read(appSettingsProvider.notifier).setThemePreference(value);
          },
        ),
        const SizedBox(height: AppSpacing.xl),
        const _SectionTitle('自定义配色'),
        const _SectionHint('浅色与深色各自独立配色，主题保存在本机，可导出为 JSON 文件。'),
        const SizedBox(height: AppSpacing.md),
        _ColorSchemeCard(),
      ],
    );
  }

  Widget _editor(BuildContext context, WidgetRef ref) {
    final bool onPageSwitch = settings.saveMode == SaveMode.onPageSwitch;
    return NotemarkPanel(
      children: <Widget>[
        NotemarkSettingRow(
          icon: const LucideIcon('save'),
          title: '切换页面时保存',
          description: onPageSwitch
              ? '切换标签、关闭标签或退出时自动保存笔记、知识库与本地文件的正文'
              : '仅 Ctrl+S 或保存按钮落盘正文；切换标签保留草稿，关闭标签前会询问未保存修改',
          trailing: Switch(
            value: onPageSwitch,
            onChanged: (bool value) {
              ref
                  .read(appSettingsProvider.notifier)
                  .setSaveMode(
                    value ? SaveMode.onPageSwitch : SaveMode.manual,
                  );
            },
          ),
        ),
        NotemarkSettingRow(
          icon: const LucideIcon('type'),
          title: '正文字体大小',
          description: 'Markdown 编辑器与 AI 消息正文',
          trailing: _CommitSlider(
            value: settings.bodyFontSize,
            min: AppSettings.minBodyFontSize,
            max: AppSettings.maxBodyFontSize,
            divisions: 12,
            format: (double value) => '${value.toStringAsFixed(0)} px',
            onCommit: (double value) {
              ref.read(appSettingsProvider.notifier).setBodyFontSize(value);
            },
          ),
        ),
        NotemarkSettingRow(
          icon: const LucideIcon('type'),
          tone: AppTone.gray,
          title: '非正文字体大小',
          description: '标题、列表、按钮等界面文字',
          trailing: _CommitSlider(
            value: settings.uiFontSize,
            min: AppSettings.minUiFontSize,
            max: AppSettings.maxUiFontSize,
            divisions: 8,
            format: (double value) => '${value.toStringAsFixed(0)} px',
            onCommit: (double value) {
              ref.read(appSettingsProvider.notifier).setUiFontSize(value);
            },
          ),
        ),
        NotemarkSettingRow(
          icon: const LucideIcon('type'),
          title: '正文字体',
          description: customFontLabel,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (customFontPath.isNotEmpty)
                TextButton(
                  onPressed: () {
                    ref
                        .read(appSettingsProvider.notifier)
                        .setCustomFontPath(null);
                  },
                  child: const Text('恢复默认'),
                ),
              const SizedBox(width: AppSpacing.xs),
              OutlinedButton(onPressed: onPickFont, child: const Text('选择字体')),
            ],
          ),
        ),
      ],
    );
  }

  Widget _window(BuildContext context, WidgetRef ref) {
    return NotemarkPanel(
      children: <Widget>[
        NotemarkSettingRow(
          icon: const LucideIcon('minus'),
          tone: AppTone.gray,
          title: '关闭窗口时隐藏到托盘',
          description: '关闭按钮改为隐藏主窗口，退出请使用托盘菜单',
          trailing: Switch(
            value: settings.closeToTray,
            onChanged: (bool value) {
              ref.read(appSettingsProvider.notifier).setCloseToTray(value);
            },
          ),
        ),
        NotemarkSettingRow(
          icon: const LucideIcon('bell'),
          title: '系统通知',
          description: 'AI 长任务完成后的桌面提醒，仅在窗口最小化或隐藏到托盘时发送；应用在前台可见时不打扰',
          trailing: Switch(
            value: settings.notificationsEnabled,
            onChanged: (bool value) {
              ref
                  .read(appSettingsProvider.notifier)
                  .setNotificationsEnabled(value);
            },
          ),
        ),
      ],
    );
  }

  Widget _data(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkPanel(
          children: <Widget>[
            NotemarkKeyValueRow(
              label: '数据根目录',
              value: dependencies.environment.dataRoot,
              trailing: TextButton.icon(
                onPressed: () =>
                    _openDirectory(dependencies.environment.dataRoot),
                icon: const LucideIcon('folder-open', size: 14),
                label: const Text('打开'),
              ),
            ),
            NotemarkKeyValueRow(
              label: '应用版本',
              value: dependencies.environment.appVersion,
            ),
            NotemarkKeyValueRow(
              label: '平台',
              value: dependencies.environment.platformLabel,
            ),
            NotemarkKeyValueRow(
              label: '数据空间',
              value:
                  '${spaces.value?.spaces.length ?? 0} 个 · 当前 ${spaces.value?.active?.name ?? '—'}',
              mono: false,
            ),
            NotemarkKeyValueRow(
              label: '当前数据库',
              value: dependencies.paths.databaseFile(
                spaces.value?.active?.id ?? '',
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        NotemarkBanner(
          tone: NotemarkTone.neutral,
          icon: const LucideIcon('lock'),
          message:
              '每个空间拥有独立的数据库与附件目录；切换空间即切换整套数据，'
              '磁盘上的文件不会被应用删除。',
        ),
        const SizedBox(height: AppSpacing.xl),
        const CodebaseIndexPanel(),
      ],
    );
  }

  Future<void> _openDirectory(String path) async {
    await Process.run('explorer', <String>[path], runInShell: true);
  }
}

/// 分区面包屑：`偏好设置 › 外观`。
class _Breadcrumb extends StatelessWidget {
  const _Breadcrumb({required this.section});

  final SettingsSection section;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      children: <Widget>[
        Text(
          _sectionGroupOf(section),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs + 2),
          child: LucideIcon(
            'chevron-right',
            size: 13,
            color: scheme.onSurfaceVariant,
          ),
        ),
        Text(
          _sectionLabelOf(section),
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
        fontSize: AppTextSize.cardTitle,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }
}

class _SectionHint extends StatelessWidget {
  const _SectionHint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 主题模式三张预览卡：缩略示意图 + 名称 + 说明 + 选中标记。
class _ThemeModePicker extends StatelessWidget {
  const _ThemeModePicker({required this.value, required this.onChanged});

  final ThemePreference value;
  final ValueChanged<ThemePreference> onChanged;

  @override
  Widget build(BuildContext context) {
    const List<({ThemePreference value, String label, String hint})> options =
        <({ThemePreference value, String label, String hint})>[
          (value: ThemePreference.system, label: '跟随系统', hint: '当前 · 随系统切换'),
          (value: ThemePreference.light, label: '浅色', hint: '清爽、明亮'),
          (value: ThemePreference.dark, label: '深色', hint: '专注、低干扰'),
        ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double available = constraints.maxWidth;
        final int columns = available >= 520 ? 3 : (available >= 320 ? 2 : 1);
        const double gap = AppSpacing.md;
        final double width = columns == 1
            ? available
            : (available - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final ({ThemePreference value, String label, String hint})
                option
                in options)
              SizedBox(
                width: width,
                child: _ThemeModeCard(
                  key: ValueKey<String>('settings-theme-${option.value.name}'),
                  label: option.label,
                  hint: option.hint,
                  preview: option.value,
                  selected: option.value == value,
                  onTap: () => onChanged(option.value),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ThemeModeCard extends StatelessWidget {
  const _ThemeModeCard({
    super.key,
    required this.label,
    required this.hint,
    required this.preview,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String hint;
  final ThemePreference preview;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.06)
          : surfaces.raised,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        hoverColor: Colors.transparent,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm + 2,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: selected
                  ? scheme.primary
                  : scheme.onSurface.withValues(
                      alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
                    ),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              // 极窄或极矮时保留模式文字，不渲染缩略图，避免挤压溢出。
              final bool showPreview =
                  constraints.maxWidth >= 150 && constraints.maxHeight >= 30;
              return Row(
                children: <Widget>[
                  if (showPreview) ...<Widget>[
                    _ThemePreview(which: preview),
                    const SizedBox(width: AppSpacing.md),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        // 竖向空间不足时省略说明行，标题始终可见。
                        if (constraints.maxHeight >= 34)
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(
                              hint,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  _SelectionMark(selected: selected),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 主题缩略示意图：深色或浅色的迷你界面轮廓。
///
/// 尺寸随可用空间收缩，最小可退化为纯底色块，不会撑破父级约束。
class _ThemePreview extends StatelessWidget {
  const _ThemePreview({required this.which});

  final ThemePreference which;

  @override
  Widget build(BuildContext context) {
    final profile = context.themeProfile;
    final bool dark = switch (which) {
      ThemePreference.dark => true,
      ThemePreference.light => false,
      ThemePreference.system =>
        MediaQuery.platformBrightnessOf(context) == Brightness.dark,
    };
    final brightness = dark ? Brightness.dark : Brightness.light;
    Color resolve(String key, Color fallback) =>
        profile?.color(brightness, key, fallback) ?? fallback;
    final background = resolve('chrome', dark ? AppPalette.darkChrome : AppPalette.lightChrome);
    final surface = resolve('surface', dark ? AppPalette.darkRaised : AppPalette.lightRaised);
    final line = resolve('border', dark ? AppPalette.darkLine : AppPalette.lightLine);
    final bar = resolve('brand', dark ? AppPalette.darkAccent : AppPalette.lightAccent);
    return SizedBox(
      width: 46,
      height: 34,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          final double height = constraints.maxHeight;
          final double titleHeight = (height * 0.2).clamp(0, 7);
          final double lineHeight = (height * 0.09).clamp(0, 3);
          final double gap = (height * 0.06).clamp(0, 2);
          final double usable = height - titleHeight - gap * 2;
          // 能放下几条迷你文本线：不足一条就只画底色块。
          final int lines = lineHeight <= 0 || usable <= 0
              ? 0
              : ((usable + gap) / (lineHeight + gap)).floor().clamp(0, 3);
          return Container(
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(color: line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(height: titleHeight, color: surface),
                if (lines > 0)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      (width * 0.13).clamp(0, 6),
                      gap,
                      (width * 0.13).clamp(0, 6),
                      0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        for (int index = 0; index < lines; index += 1)
                          Padding(
                            padding: EdgeInsets.only(top: index == 0 ? 0 : gap),
                            child: Container(
                              width:
                                  width *
                                  (index == 0
                                      ? 0.35
                                      : (index == 1 ? 0.56 : 0.44)),
                              height: lineHeight,
                              decoration: BoxDecoration(
                                color: bar.withValues(alpha: 0.55),
                                borderRadius: BorderRadius.circular(
                                  lineHeight / 2,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (!selected) {
      return Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: scheme.outline),
        ),
      );
    }
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(shape: BoxShape.circle, color: scheme.primary),
      child: IconTheme(
        data: IconThemeData(color: scheme.onPrimary, size: 11),
        child: const LucideIcon('check'),
      ),
    );
  }
}

/// 当前配色摘要：五枚色块、当前主题名与主题库入口。
class _ColorSchemeCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    final NotemarkThemeProfile? profile = ref.watch(activeThemeProfileProvider);
    final String themeName = profile?.name ?? defaultThemeName;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: theme.brightness == Brightness.light
            ? Border.all(color: scheme.onSurface.withValues(alpha: 0.07))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      themeName,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '浅色与深色配色互不影响，保存并应用后立即生效。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              OutlinedButton(
                // 模态内先关闭设置层再跳转，避免主题库被盖在对话框后面。
                onPressed: () {
                  final NavigatorState navigator = Navigator.of(context);
                  if (navigator.canPop()) {
                    navigator.pop();
                  }
                  context.go(AppRoutes.library);
                },
                child: const Text('打开主题库'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              for (final ({String label, Color color}) entry
                  in <({String label, Color color})>[
                    (label: '强调色', color: scheme.primary),
                    (label: '背景', color: surfaces.canvas),
                    (label: '内容表面', color: surfaces.raised),
                    (label: '文字', color: scheme.onSurface),
                    (label: '错误', color: scheme.error),
                  ])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          height: 26,
                          decoration: BoxDecoration(
                            color: entry.color,
                            borderRadius: BorderRadius.circular(AppRadius.xs),
                            border: Border.all(
                              color: scheme.onSurface.withValues(
                                alpha: theme.brightness == Brightness.light
                                    ? 0.08
                                    : 0.1,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          entry.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingsSkeleton extends StatelessWidget {
  const _SettingsSkeleton();

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: AppLayout.settingsRail,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              children: <Widget>[
                for (int index = 0; index < 4; index += 1)
                  const Padding(
                    padding: EdgeInsets.only(bottom: AppSpacing.xs),
                    child: NotemarkSkeleton(
                      width: 180,
                      height: 42,
                      radius: AppRadius.sm,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const Expanded(
          child: Padding(
            padding: EdgeInsets.all(AppSpacing.xl),
            child: NotemarkPanel(
              children: <Widget>[NotemarkSkeletonList(rows: 4)],
            ),
          ),
        ),
      ],
    );
  }
}

/// 滑块数值局部预览，完成一次手势后才持久化设置。
class _CommitSlider extends StatefulWidget {
  const _CommitSlider({
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.format,
    required this.onCommit,
  });
  final double value, min, max;
  final int divisions;
  final String Function(double) format;
  final ValueChanged<double> onCommit;

  @override
  State<_CommitSlider> createState() => _CommitSliderState();
}

class _CommitSliderState extends State<_CommitSlider> {
  double? _preview;
  bool _cancelled = false;

  @override
  void didUpdateWidget(covariant _CommitSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _preview = null;
  }

  @override
  Widget build(BuildContext context) {
    final double value = (_preview ?? widget.value).clamp(
      widget.min,
      widget.max,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(
          width: 180,
          child: Listener(
            onPointerCancel: (_) {
              _cancelled = true;
              setState(() => _preview = null);
            },
            child: Slider(
              value: value,
              min: widget.min,
              max: widget.max,
              divisions: widget.divisions,
              label: widget.format(value),
              onChangeStart: (_) {
                _cancelled = false;
                NotemarkDragSession.beginDrag();
              },
              onChanged: (double value) => setState(() => _preview = value),
              onChangeEnd: (double value) {
                NotemarkDragSession.endDrag();
                if (!_cancelled && value != widget.value) {
                  widget.onCommit(value);
                }
              },
            ),
          ),
        ),
        SizedBox(
          width: 60,
          child: Text(
            widget.format(value),
            textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
