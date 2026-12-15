import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 推理档位的界面标签直接使用档位值，便于与供应商配置保持一致。
String assistantReasoningLevelLabel(String level) => level.trim();

/// 输入胶囊里模型入口的显示宽度上限：超出后先省略模型名。
const double assistantModelPillMaxWidth = 200;

/// 模型入口里与文字宽度无关的固定装饰宽度：左右内边距、文字与箭头的间距、
/// 下拉箭头。
const double assistantModelPillChrome = AppSpacing.xs * 2 + AppSpacing.xxs + 14;

/// 模型入口的完整文案：模型名与档位用间隔号连成一条，档位为空时只留模型名。
String assistantModelPillText(String modelLabel, String reasoningLabel) =>
    reasoningLabel.isEmpty ? modelLabel : '$modelLabel · $reasoningLabel';

/// 模型入口的实际显示宽度：按文案量出文字宽度，再加上固定装饰宽度，
/// 并以 [assistantModelPillMaxWidth] 封顶。
///
/// 输入胶囊用它算单行内联时被工具行占掉的宽度，两者必须用同一套算法，
/// 否则正文会在还放得下的时候提前换行。
double assistantModelPillWidth({
  required String modelLabel,
  required String reasoningLabel,
  required TextStyle? style,
  required TextScaler textScaler,
}) {
  final TextPainter painter = TextPainter(
    text: TextSpan(
      text: assistantModelPillText(modelLabel, reasoningLabel),
      style: style,
    ),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();
  return math.min(
    assistantModelPillMaxWidth,
    painter.width + assistantModelPillChrome,
  );
}

/// 输入区模型弹层的开关状态。
///
/// 弹层用 [OverlayPortal] 挂在输入胶囊之上：显隐由本控制器驱动，展开与收起
/// 各走一段动效，收起动画播完才真正移除浮层，因此不会在关闭瞬间硬切。
class AssistantModelMenuController extends ChangeNotifier {
  bool _open = false;

  /// 浮层与入口共用的点击组：点入口本身不算「点外部」。
  final Object tapGroup = Object();

  /// 弹层是否处于展开状态（含正在播放的收起动画）。
  bool get isOpen => _open;

  void open() {
    if (_open) return;
    _open = true;
    notifyListeners();
  }

  void close() {
    if (_open) {
      _open = false;
      notifyListeners();
    }
  }

  void toggle() => _open ? close() : open();
}

/// 输入胶囊的模型弹层锚点：负责浮层的挂载、定位与展开收起动效。
///
/// 锚点是整条输入胶囊：浮层右缘与胶囊右缘对齐、底边贴胶囊上沿向上展开（胶囊
/// 位于窗口底部）。展开时从下往上轻微移动并淡入，收起时反向播放。入口自身用
/// [AssistantModelMenuController.tapGroup] 加入同一点击组，点入口不算点外部。
class AssistantModelMenuAnchor extends StatefulWidget {
  const AssistantModelMenuAnchor({
    super.key,
    required this.controller,
    required this.menuBuilder,
    required this.child,
    this.onOpen,
  });

  final AssistantModelMenuController controller;

  /// 浮层内容；只在展开期间构建，收起后整棵子树随之释放。
  final WidgetBuilder menuBuilder;

  /// 输入胶囊整体。
  final Widget child;

  /// 首次展开时回调，用于按需读取供应商档案。
  final VoidCallback? onOpen;

  @override
  State<AssistantModelMenuAnchor> createState() =>
      _AssistantModelMenuAnchorState();
}

class _AssistantModelMenuAnchorState extends State<AssistantModelMenuAnchor>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  final OverlayPortalController _portal = OverlayPortalController();

  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: AppDuration.normal,
  );

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_sync);
    _reveal.addStatusListener(_onRevealStatus);
    if (widget.controller.isOpen) {
      _reveal.value = 1;
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (mounted && !_portal.isShowing) _portal.show();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reveal.duration = AppMotion.of(context, AppDuration.normal);
  }

  @override
  void didUpdateWidget(covariant AssistantModelMenuAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_sync);
      widget.controller.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sync);
    _reveal.removeStatusListener(_onRevealStatus);
    _reveal.dispose();
    super.dispose();
  }

  /// 收起动画播完才把浮层从 Overlay 上摘掉，避免关闭瞬间硬切。
  void _onRevealStatus(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;
    if (widget.controller.isOpen) return;
    if (_portal.isShowing) _portal.hide();
  }

  void _sync() {
    if (!mounted) return;
    if (widget.controller.isOpen) {
      if (!_portal.isShowing) _portal.show();
      _reveal.forward();
      widget.onOpen?.call();
      return;
    }
    _reveal.reverse();
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (BuildContext overlayContext) {
        return CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.topRight,
          followerAnchor: Alignment.bottomRight,
          offset: const Offset(0, -AppSpacing.xs),
          // Overlay 会给子级铺满窗口的紧约束；用 Align 放松约束并把浮层
          // 固定在跟随器的右下角，否则宽度会被撑到整窗。
          child: Align(
            alignment: Alignment.bottomRight,
            child: TapRegion(
              groupId: widget.controller.tapGroup,
              onTapOutside: (PointerDownEvent event) =>
                  widget.controller.close(),
              child: AnimatedBuilder(
                animation: _reveal,
                builder: (BuildContext context, Widget? child) {
                  final Animation<double> curved = CurvedAnimation(
                    parent: _reveal,
                    curve: AppDuration.easeEnter,
                    reverseCurve: AppDuration.easeExit,
                  );
                  return FadeTransition(
                    opacity: curved,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.04),
                        end: Offset.zero,
                      ).animate(curved),
                      child: ScaleTransition(
                        scale: Tween<double>(
                          begin: 0.98,
                          end: 1,
                        ).animate(curved),
                        child: child,
                      ),
                    ),
                  );
                },
                child: widget.menuBuilder(overlayContext),
              ),
            ),
          ),
        );
      },
      child: CompositedTransformTarget(link: _link, child: widget.child),
    );
  }
}

/// 输入胶囊里的模型入口：模型名与当前思考档位，点击展开档位弹层。
///
/// 纯文字标签加一枚下拉箭头，不给标签加底色或描边；悬停时浮出一层极淡底色，
/// 展开期间保持这层底色并让箭头翻转朝上，让「这一层已经打开」有明确指向。
class AssistantModelPill extends StatelessWidget {
  const AssistantModelPill({
    super.key,
    required this.controller,
    required this.modelLabel,
    required this.reasoningLabel,
    this.enabled = true,
  });

  final AssistantModelMenuController controller;
  final String modelLabel;

  /// 当前思考档位；为空表示不显示档位。
  final String reasoningLabel;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String text = assistantModelPillText(modelLabel, reasoningLabel);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: assistantModelPillMaxWidth),
      child: Tooltip(
        message: '模型与推理档位',
        // 入口加入弹层的点击组：点入口本身不算「点外部」，否则按下的瞬间
        // 浮层就被关掉、抬手时又被重新打开。
        child: TapRegion(
          groupId: controller.tapGroup,
          child: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? _) {
              final bool open = controller.isOpen;
              return NotemarkInteractive(
                enabled: enabled,
                onTap: controller.toggle,
                builder:
                    (BuildContext context, NotemarkInteractionState state) {
                      // 展开期间固定一层底色，其余时候只跟悬停进度。
                      final double tint = open ? 1 : state.hover;
                      return AnimatedContainer(
                        key: const ValueKey<String>(
                          'assistant-model-menu-trigger',
                        ),
                        duration: AppMotion.of(context, AppDuration.fast),
                        curve: AppDuration.easeStandard,
                        height: AppControlHeight.iconButton,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.onSurface.withValues(
                            alpha: 0.06 * tint,
                          ),
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Flexible(
                              child: Text(
                                text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                softWrap: false,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: Color.lerp(
                                    scheme.onSurfaceVariant,
                                    scheme.onSurface,
                                    tint,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xxs),
                            // 展开这一层只用箭头方向表达，不给标签加描边。
                            AnimatedRotation(
                              turns: open ? 0.5 : 0,
                              duration: AppMotion.of(context, AppDuration.fast),
                              curve: AppDuration.easeStandard,
                              child: IconTheme(
                                data: IconThemeData(
                                  size: 14,
                                  color: Color.lerp(
                                    scheme.onSurfaceVariant,
                                    scheme.onSurface,
                                    tint,
                                  ),
                                ),
                                child: const LucideIcon('chevron-down'),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 输入区的模型弹层：显示当前模型与思考档位，提供档位滑杆与供应商切换。
///
/// 打开时由对话页负责读取供应商档案；本组件只负责视图与选择回调。两页内容
/// （档位 / 供应商）之间淡入切换，高度变化走尺寸动画，浮层不会在切换时跳变。
class AssistantModelMenu extends StatefulWidget {
  const AssistantModelMenu({
    super.key,
    required this.config,
    required this.profiles,
    required this.activeProfileId,
    required this.loadingProfiles,
    required this.onProfileSelected,
    required this.onReasoningLevelSelected,
    required this.onOpenSettings,
    required this.onRefresh,
  });

  final AiProviderConfig config;

  /// 可切换的供应商档案；空列表表示仍在读取。
  final List<AiProviderProfile> profiles;
  final String activeProfileId;
  final bool loadingProfiles;
  final ValueChanged<String> onProfileSelected;
  final ValueChanged<String> onReasoningLevelSelected;

  /// 打开完整模型设置；这里仍可改地址、模型与档位表。
  final VoidCallback onOpenSettings;

  /// 重新读取当前供应商配置与档案列表。
  final VoidCallback onRefresh;

  @override
  State<AssistantModelMenu> createState() => _AssistantModelMenuState();
}

class _AssistantModelMenuState extends State<AssistantModelMenu> {
  /// 弹层第二页：供应商列表。
  bool _showProfiles = false;

  /// 拖动中的档位下标；松手后回落到配置值。
  int? _previewIndex;

  AiProviderProfile? get _activeProfile {
    for (final AiProviderProfile profile in widget.profiles) {
      if (profile.id == widget.activeProfileId) return profile;
    }
    return widget.profiles.isEmpty ? null : widget.profiles.first;
  }

  /// 当前配置里可选的档位，按标准顺序排列；关闭推理时不提供选择。
  List<AiReasoningLevel> get _levels {
    if (!widget.config.reasoningEnabled) return const <AiReasoningLevel>[];
    final List<AiReasoningLevel> configured = widget.config.reasoningLevels;
    final List<AiReasoningLevel> ordered = <AiReasoningLevel>[
      for (final String option in aiReasoningLevelOptions)
        for (final AiReasoningLevel level in configured)
          if (level.level == option) level,
    ];
    for (final AiReasoningLevel level in configured) {
      if (!ordered.any((AiReasoningLevel item) => item.level == level.level)) {
        ordered.add(level);
      }
    }
    return ordered;
  }

  int get _selectedIndex {
    final List<AiReasoningLevel> levels = _levels;
    if (levels.isEmpty) return 0;
    final String effort = widget.config.reasoningEffort.trim();
    final int matched = levels.indexWhere(
      (AiReasoningLevel level) => level.level == effort,
    );
    if (matched >= 0) return matched;
    final int off = levels.indexWhere(
      (AiReasoningLevel level) => level.level == 'off',
    );
    return off >= 0 ? off : 0;
  }

  int get _sliderIndex => (_previewIndex ?? _selectedIndex).clamp(
    0,
    math.max(0, _levels.length - 1),
  );

  @override
  void didUpdateWidget(covariant AssistantModelMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.reasoningEffort != widget.config.reasoningEffort) {
      _previewIndex = null;
    }
  }

  String get _modelCaption {
    final String name =
        _activeProfile?.effectiveName ?? widget.config.displayName;
    final String model = widget.config.model.trim();
    return model.isEmpty ? '$name/未选择模型' : '$name/$model';
  }

  String get _currentLevelLabel {
    final List<AiReasoningLevel> levels = _levels;
    if (levels.isEmpty) return '默认';
    if (_previewIndex == null && widget.config.reasoningEffort.trim().isEmpty) {
      return '默认';
    }
    final String label = assistantReasoningLevelLabel(
      levels[_sliderIndex].level,
    );
    return label.isEmpty ? '默认' : label;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      width: 300,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: scheme.brightness == Brightness.light
            ? AppElevation.popover
            : const <BoxShadow>[],
      ),
      // 两页之间切换时高度平滑过渡：浮层贴着输入区向上长，不跳变。
      child: AnimatedSize(
        duration: AppMotion.of(context, AppDuration.normal),
        curve: AppDuration.easeStandard,
        alignment: Alignment.topCenter,
        child: NotemarkFadeSwitcher(
          duration: AppDuration.fast,
          slideOffset: 0.02,
          alignment: Alignment.topCenter,
          child: KeyedSubtree(
            key: ValueKey<bool>(_showProfiles),
            child: _showProfiles ? _profilesView(theme) : _mainView(theme),
          ),
        ),
      ),
    );
  }

  Widget _mainView(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    final List<AiReasoningLevel> levels = _levels;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _modelRow(theme),
        Divider(height: 1, color: scheme.outlineVariant),
        if (!widget.config.reasoningEnabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Text(
              '推理等级已关闭，可在模型设置中开启。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          )
        else ...<Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 0),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '推理档位',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                _MenuIconAction(
                  key: const ValueKey<String>('assistant-model-refresh'),
                  tooltip: '刷新模型与档位',
                  icon: 'rotate-cw',
                  onPressed: widget.onRefresh,
                ),
              ],
            ),
          ),
          // 当前档位大字：拖动滑杆时随预览切换，切换只淡入不重排。
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
            child: SizedBox(
              height: 24,
              child: NotemarkFadeSwitcher(
                duration: AppDuration.fast,
                slideOffset: 0.08,
                alignment: Alignment.centerLeft,
                child: Text(
                  _currentLevelLabel,
                  key: ValueKey<String>('level-$_currentLevelLabel'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
          if (levels.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              child: Text(
                '还没有可用档位，可在模型设置里添加。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 0, 2, 0),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  tickMarkShape: levels.length > 1
                      ? const RoundSliderTickMarkShape(tickMarkRadius: 1.5)
                      : const RoundSliderTickMarkShape(tickMarkRadius: 0),
                  activeTickMarkColor: scheme.onPrimary.withValues(alpha: 0.7),
                  inactiveTickMarkColor: scheme.onSurfaceVariant.withValues(
                    alpha: 0.45,
                  ),
                ),
                child: Slider(
                  key: const ValueKey<String>('assistant-reasoning-slider'),
                  value: _sliderIndex.toDouble(),
                  min: 0,
                  max: math.max(1, levels.length - 1).toDouble(),
                  divisions: levels.length > 1 ? levels.length - 1 : null,
                  label: assistantReasoningLevelLabel(
                    levels[_sliderIndex].level,
                  ),
                  onChangeStart: levels.length > 1
                      ? (_) => NotemarkDragSession.beginDrag()
                      : null,
                  onChanged: levels.length > 1
                      ? (double value) =>
                            setState(() => _previewIndex = value.round())
                      : null,
                  onChangeEnd: levels.length > 1
                      ? (double value) {
                          NotemarkDragSession.endDrag();
                          final String level = levels[value.round()].level;
                          if (level != widget.config.reasoningEffort) {
                            widget.onReasoningLevelSelected(level);
                          }
                          // 预览交回配置值：保存失败时也不会停在未生效的档位。
                          setState(() => _previewIndex = null);
                        }
                      : null,
                ),
              ),
            ),
            if (levels.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Row(
                  children: <Widget>[
                    Text(
                      assistantReasoningLevelLabel(levels.first.level),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      assistantReasoningLevelLabel(levels.last.level),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              )
            else
              const SizedBox(height: 10),
          ],
        ],
      ],
    );
  }

  /// 模型行：点击进入供应商列表；行尾箭头表示可切换。
  Widget _modelRow(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    return _MenuRow(
      rowKey: const ValueKey<String>('assistant-model-menu-row'),
      onTap: () => setState(() => _showProfiles = true),
      leading: IconTheme(
        data: IconThemeData(size: 14, color: scheme.onSurfaceVariant),
        child: const LucideIcon('bot'),
      ),
      trailing: IconTheme(
        data: IconThemeData(size: 15, color: scheme.onSurfaceVariant),
        child: const LucideIcon('chevron-right'),
      ),
      child: Text(
        _modelCaption,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(color: scheme.primary),
      ),
    );
  }

  Widget _profilesView(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    final Widget list = widget.profiles.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  widget.loadingProfiles ? '正在读取模型…' : '还没有模型配置',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          )
        : ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 246),
            child: NotemarkScrollbar(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                children: <Widget>[
                  for (final AiProviderProfile profile in widget.profiles)
                    _profileRow(theme, profile),
                ],
              ),
            ),
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 12, 2),
          child: Row(
            children: <Widget>[
              _MenuIconAction(
                key: const ValueKey<String>('assistant-model-menu-back'),
                tooltip: '返回档位',
                icon: 'chevron-left',
                onPressed: () => setState(() => _showProfiles = false),
              ),
              const SizedBox(width: AppSpacing.xxs),
              Expanded(
                child: Text(
                  '选择模型',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        list,
        Divider(height: 1, color: scheme.outlineVariant),
        _MenuRow(
          rowKey: const ValueKey<String>('assistant-model-open-settings'),
          onTap: widget.onOpenSettings,
          leading: IconTheme(
            data: IconThemeData(size: 14, color: scheme.onSurfaceVariant),
            child: const LucideIcon('settings-2'),
          ),
          child: Text(
            '模型设置…',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _profileRow(ThemeData theme, AiProviderProfile profile) {
    final ColorScheme scheme = theme.colorScheme;
    final bool active = profile.id == widget.activeProfileId;
    final String model = profile.config.model.trim();
    return Material(
      color: active
          ? scheme.primary.withValues(alpha: 0.10)
          : Colors.transparent,
      child: InkWell(
        key: ValueKey<String>('assistant-model-profile-${profile.id}'),
        onTap: active ? null : () => widget.onProfileSelected(profile.id),
        hoverColor: active
            ? Colors.transparent
            : notemarkHoverColor(scheme.onSurface.withValues(alpha: 0.05)),
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      profile.effectiveName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      model.isEmpty ? '未选择模型' : model,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              if (active)
                IconTheme(
                  data: IconThemeData(size: 15, color: scheme.primary),
                  child: const LucideIcon('check'),
                )
              else
                IconTheme(
                  data: IconThemeData(size: 15, color: scheme.onSurfaceVariant),
                  child: const LucideIcon('chevron-right'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 弹层内的一行：悬停浮出极淡底色，按下轻微下沉。
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.rowKey,
    required this.onTap,
    this.leading,
    this.trailing,
    required this.child,
  });

  final Key rowKey;
  final VoidCallback onTap;
  final Widget child;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return NotemarkInteractive(
      onTap: onTap,
      builder: (BuildContext context, NotemarkInteractionState state) {
        return AnimatedContainer(
          key: rowKey,
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          color: scheme.onSurface.withValues(alpha: 0.05 * state.hover),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: <Widget>[
              if (leading != null) ...<Widget>[
                leading!,
                const SizedBox(width: AppSpacing.sm),
              ],
              Expanded(child: child),
              if (trailing != null) ...<Widget>[
                const SizedBox(width: AppSpacing.xs),
                trailing!,
              ],
            ],
          ),
        );
      },
    );
  }
}

/// 弹层头部的小图标按钮：固定 30 见方，悬停才浮出底色。
class _MenuIconAction extends StatelessWidget {
  const _MenuIconAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final String icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: 30,
        child: NotemarkInteractive(
          builder: (BuildContext context, NotemarkInteractionState state) {
            return Material(
              color: scheme.onSurface.withValues(alpha: 0.06 * state.hover),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onPressed,
                customBorder: const CircleBorder(),
                hoverColor: Colors.transparent,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                child: Center(
                  child: LucideIcon(
                    icon,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
