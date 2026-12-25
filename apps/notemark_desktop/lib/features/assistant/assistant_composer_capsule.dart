import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_composer_input.dart';
import 'assistant_slash_menu.dart';

/// 输入胶囊里主操作按钮的边长。
const double _primaryButtonSize = 34;

/// 图标在其方形热区里的水平留白：(热区 − 图标边长) / 2。
///
/// 正文首字与工具栏「+」图标的左缘对齐。
const double _iconGlyphInset = (AppControlHeight.iconButton - 18) / 2;

/// 正文、附件与工具栏使用同一个表面，输入换行时工具栏保持在底部。
class AssistantComposerCapsule extends StatefulWidget {
  const AssistantComposerCapsule({
    super.key,
    required this.controller,
    required this.hintText,
    required this.onSubmit,
    required this.onAlternateSubmit,
    required this.onPickAttachments,
    required this.model,
    this.attachments,
    this.controls,
    this.dragging = false,
    required this.send,
    this.slashController,
    this.onSlashQuery,
    this.onPasteClipboard,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String hintText;
  final VoidCallback onSubmit;
  final VoidCallback onAlternateSubmit;

  /// 打开附件选择；为空时「+」置灰。
  final VoidCallback? onPickAttachments;

  /// 模型胶囊；由调用方组合展开态与点击行为。
  final Widget model;

  final Widget? attachments;
  final Widget? controls;
  final bool dragging;

  /// 主操作按钮（发送或停止），由调用方按运行态组合。
  final Widget send;

  final AssistantSlashController? slashController;
  final VoidCallback? onSlashQuery;
  final Future<void> Function()? onPasteClipboard;
  final bool enabled;

  @override
  State<AssistantComposerCapsule> createState() =>
      _AssistantComposerCapsuleState();
}

class _AssistantComposerCapsuleState extends State<AssistantComposerCapsule>
    with TickerProviderStateMixin {
  /// 输入框焦点：胶囊据此把「正在输入」反映到底色与内描边上。
  final FocusNode _focusNode = FocusNode(debugLabel: 'assistant-composer');

  /// 指针停在胶囊上的进度。
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: AppDuration.normal,
  );

  /// 输入框获得焦点的进度。
  late final AnimationController _focus = AnimationController(
    vsync: this,
    duration: AppDuration.normal,
  );

  late final Listenable _surface = Listenable.merge(<Listenable>[
    _hover,
    _focus,
  ]);

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 系统开启「减少动态效果」时直达终态，不留过渡。
    final bool reduced = AppMotion.reduced(context);
    _hover.duration = reduced ? Duration.zero : AppDuration.normal;
    _focus.duration = reduced ? Duration.zero : AppDuration.normal;
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _hover.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_focusNode.hasFocus) {
      _focus.forward();
    } else {
      _focus.reverse();
    }
  }

  /// 指针在胶囊任意位置按下：把焦点交给输入框。
  ///
  /// 落在正文里时文本框自己的手势会把光标放到落点，这里只在尚未聚焦时补一次
  /// 请求，不抢定位权；落在工具栏留白或附件条上时，这一次按下就能直接开始输入。
  void _focusAt() {
    if (_focusNode.hasFocus) return;
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool isLight = theme.brightness == Brightness.light;
    final base = !isLight
        ? Color.alphaBlend(
            scheme.onSurface.withValues(alpha: 0.055),
            context.surfaces.raised,
          )
        : context.surfaces.raised;
    final radius = BorderRadius.circular(AppRadius.xl);
    final input = AssistantComposerInput(
      // 稳定身份：附件条件插入/移除或加载期密集 setState 时，避免输入框
      // 被同位置的其他子树替换而 dispose，保住焦点与输入法组字状态。
      key: const ValueKey<String>('assistant-composer-input-field'),
      controller: widget.controller,
      focusNode: _focusNode,
      enabled: widget.enabled,
      hintText: widget.hintText,
      onSubmit: widget.onSubmit,
      onAlternateSubmit: widget.onAlternateSubmit,
      slashController: widget.slashController,
      onSlashQuery: widget.onSlashQuery,
      onPasteClipboard: widget.onPasteClipboard,
      contentPadding: const EdgeInsets.fromLTRB(_iconGlyphInset, 5, 0, 7),
      rightGap: 0,
      maxLines: 6,
    );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 三块区域各自带稳定 Key：附件是条件插入的头部节点，若三者都无 Key，
        // 插入/移除附件会让同类型的 TextFieldTapRegion 按位置错位复用，
        // 承载输入框的 Element 被 dispose 重建，正在输入的焦点与输入法组字状态随
        // 之丢失（表现为粘贴附件后必须再点一次才能继续输入）。
        if (widget.attachments != null) ...[
          TextFieldTapRegion(
            key: const ValueKey<String>('assistant-composer-attachments'),
            child: widget.attachments!,
          ),
        ],
        TextFieldTapRegion(
          key: const ValueKey<String>('assistant-composer-input'),
          child: input,
        ),
        const SizedBox(height: AppSpacing.xs),
        TextFieldTapRegion(
          key: const ValueKey<String>('assistant-composer-toolbar'),
          child: SizedBox(
            height: _primaryButtonSize,
            child: LayoutBuilder(
              builder: (context, constraints) {
                return Row(
                  children: [
                    AssistantComposerIconAction(
                      tooltip: '添加附件',
                      icon: 'plus',
                      onPressed: widget.onPickAttachments,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(child: widget.controls ?? const SizedBox.shrink()),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: (constraints.maxWidth - 126).clamp(
                          0.0,
                          constraints.maxWidth * 0.48,
                        ),
                      ),
                      child: widget.model,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    widget.send,
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
    return NotemarkHoverRegion(
      onEnter: (_) => _hover.forward(),
      onExit: (_) => _hover.reverse(),
      // 按下的瞬间就接管焦点：胶囊整个表面都是输入区，包括工具栏之间的留白
      // 与内边距。用 [Listener] 而不是 [GestureDetector.onTap]——点击要等抬手
      // 并在手势竞技场里胜出，内层文本框的点击识别器会把第一次按下吃掉，
      // 于是要先点一次拿到焦点、再点一次才落光标。
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: widget.enabled
            ? (PointerDownEvent _) => _focusAt()
            : null,
        child: AnimatedBuilder(
          animation: _surface,
          builder: (BuildContext context, Widget? child) {
            final highlight = widget.dragging ? 1.0 : _focus.value;
            final color = Color.alphaBlend(
              scheme.primary.withValues(alpha: highlight * 0.016),
              base,
            );
            return Container(
              key: const ValueKey<String>('assistant-composer-capsule'),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: color,
                borderRadius: radius,
                border: Border.all(
                  color: scheme.onSurface.withValues(
                    alpha: (isLight ? 0.08 : 0.07) + _hover.value * 0.05,
                  ),
                ),
              ),
              // 固定前景层，避免聚焦动画在按下和松开之间重建编辑器、断开输入法。
              foregroundDecoration: BoxDecoration(
                borderRadius: radius,
                border: highlight == 0
                    ? null
                    : Border.all(
                        color: scheme.primary.withValues(
                          alpha: highlight * 0.68,
                        ),
                      ),
              ),
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                    child: child,
                  ),
                  if (widget.dragging)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: Color.alphaBlend(
                            scheme.primary.withValues(alpha: 0.07),
                            base,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              LucideIcon(
                                'upload',
                                size: 18,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Flexible(
                                child: Text(
                                  '松开以添加附件',
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(color: scheme.primary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
          child: AppMotion.reduced(context)
              ? content
              : AnimatedSize(
                  duration: AppDuration.fast,
                  alignment: Alignment.bottomCenter,
                  curve: AppDuration.easeStandard,
                  child: content,
                ),
        ),
      ),
    );
  }
}

/// 胶囊输入区内的图标动作：固定 [AppControlHeight.iconButton] 见方，无底色。
///
/// 只有图标与悬停时才浮出的一层极淡底色：圆形底在输入胶囊里是一块多余的
/// 形状，与占位文字抢注意力；悬停与按下的轻微缩放足以表达「可点」。
class AssistantComposerIconAction extends StatelessWidget {
  const AssistantComposerIconAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final String icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool enabled = onPressed != null;
    final bool reduced = AppMotion.reduced(context);
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: AppControlHeight.iconButton,
        height: AppControlHeight.iconButton,
        child: NotemarkInteractive(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          builder: (BuildContext context, NotemarkInteractionState state) {
            return Transform.scale(
              scale: reduced ? 1.0 : 1 - 0.08 * state.press,
              child: Material(
                color: Colors.transparent,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onPressed,
                  customBorder: const CircleBorder(),
                  // 显式悬停色要过拖拽隔离：拖动滚动条划过时不亮。
                  hoverColor: notemarkHoverColor(
                    scheme.onSurface.withValues(alpha: 0.06),
                  ),
                  splashColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  child: IconTheme(
                    data: IconThemeData(
                      size: 18,
                      color: enabled
                          ? scheme.onSurfaceVariant
                          : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                    ),
                    child: Center(child: LucideIcon(icon)),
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

/// 胶囊输入区内的主操作按钮：发送与中断共用同一枚圆形按钮。
///
/// 有可发送内容时是主色实心圆；空输入时只留一枚无底色的箭头，不抢注意力。
/// 生成中切换为停止时改填警示色。底色与图标颜色都走过渡：开始输入时按钮由
/// 透明渐变为实心，而不是一下子亮起来；按下时轻微收缩。
class AssistantComposerPrimaryButton extends StatelessWidget {
  const AssistantComposerPrimaryButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.filled = true,
    this.danger = false,
  });

  final String tooltip;
  final String icon;
  final VoidCallback? onPressed;

  /// 是否填充底色；空输入时为 false，只留图标。
  final bool filled;

  /// 警示色填充：用于中断正在进行的生成。
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color background = danger
        ? scheme.error
        : (filled ? scheme.primary : Colors.transparent);
    final Color foreground = danger
        ? scheme.onError
        : (filled
              ? scheme.onPrimary
              : scheme.onSurfaceVariant.withValues(alpha: 0.55));
    final Color hover = danger || filled
        ? foreground.withValues(alpha: 0.12)
        : scheme.onSurface.withValues(alpha: 0.06);
    final bool reduced = AppMotion.reduced(context);
    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: _primaryButtonSize,
        child: NotemarkInteractive(
          builder: (BuildContext context, NotemarkInteractionState state) {
            return Transform.scale(
              scale: reduced ? 1.0 : 1 - 0.06 * state.press,
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppDuration.normal),
                curve: AppDuration.easeStandard,
                decoration: BoxDecoration(
                  color: background,
                  shape: BoxShape.circle,
                ),
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onPressed,
                    customBorder: const CircleBorder(),
                    hoverColor: notemarkHoverColor(hover),
                    splashColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    child: Center(
                      child: NotemarkIconSwap(
                        name: icon,
                        size: 16,
                        color: foreground,
                      ),
                    ),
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
