import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_composer_input.dart';
import 'assistant_model_menu.dart';
import 'assistant_slash_menu.dart';

/// 输入胶囊里主操作按钮的边长。
const double _primaryButtonSize = 34;

/// 图标在其方形热区里的水平留白：(热区 − 图标边长) / 2。
///
/// 工具栏下沉时正文以它作为左内边距，首字正好落在「+」图标的左边线上，
/// 而不是落在热区边缘（热区比图标宽，直接对齐会看起来偏左 6px）。
const double _iconGlyphInset = (AppControlHeight.iconButton - 18) / 2;

/// 单行内联时正文右侧的滚动条余量：正文紧邻模型入口，文字不能压到控件上。
const double _inlineTextRightGap = AppScrollbar.gap;

/// 换行判定的安全余量：TextPainter 的断行预测与 TextField 的真实排版在临界宽度
/// 上会有几像素偏差，多留一点余量让判定偏保守——宁可早一点切到工具栏下沉，
/// 也不要停在「正文已折行、工具栏仍内联」的第三态。
const double _wrapDecisionSafetyPx = 12;

/// 排版状态的滞回带宽：下沉态退回内联需要额外富余这么多宽度才触发。
/// 进入下沉与退回内联用不同阈值，拖动经过临界宽度时不会来回翻转。
const double _stackExitHysteresisPx = 24;

/// 正文的上下内边距：两种排版一致，切换时文字基线与卡片高度都不跳。
const double _textVerticalPadding = 8;

/// 对话输入胶囊：输入框与工具行的容器。
///
/// 一块实心填充色加大圆角构成输入区：不描边、不投影，靠底色与画布的明度差
/// 把输入区从正文里分出来。悬停与聚焦两种状态都在同一层底色上过渡，聚焦时
/// 另加一圈极淡的强调色内描边，让「正在输入」一眼可见；过渡不改变布局占位，
/// 卡片不会在指针进出时跳动。
///
/// 只有两种排版：单行时「+」、输入、模型胶囊与发送同处一行，正文物理强制
/// 单行；需要换行时正文占满整条卡片宽度，工具栏（「+」与模型、发送）下沉到
/// 下一行。内联态不会折行，因此不会出现「正文折行但工具栏仍内联」的中间态。
class AssistantComposerCapsule extends StatefulWidget {
  const AssistantComposerCapsule({
    super.key,
    required this.controller,
    required this.hintText,
    required this.onSubmit,
    required this.onAlternateSubmit,
    required this.onPickAttachments,
    required this.model,
    required this.modelLabel,
    required this.reasoningLabel,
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

  /// 模型名，用于在换行判断里量出工具行的固定宽度。
  final String modelLabel;

  /// 当前思考档位标签；为空表示不显示档位。
  final String reasoningLabel;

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
  /// 输入框子树的身份：单行内联与双行工具栏之间切换时保住同一个 State，
  /// 否则重建会丢焦点与输入法组字状态，正在打字时一换行就再也打不进去。
  final GlobalKey _inputKey = GlobalKey();

  /// 当前排版状态：true 为工具栏下沉的多行态，false 为单行内联态。
  ///
  /// 不每次 build 从宽度重算：滞回判定只在阈值真正越过时才翻转，拖动窗口时再
  /// 结合 [_freezeWhileDragging] 冻结，避免在临界宽度上反复横跳。
  bool _stacked = false;

  /// 拖动窗口期间保持上一次排版，松手后再按新宽度判定一次。
  bool get _freezeWhileDragging => NotemarkDragSession.isDragging;

  /// 监听拖拽会话：松手时刷新一次，让冻结期间的宽度变化得到判定。
  late final VoidCallback _unsubscribeDrag;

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
    _unsubscribeDrag = NotemarkDragSession.addListener(_onDragEnded);
  }

  void _onDragEnded() {
    if (!NotemarkDragSession.isDragging && mounted) setState(() {});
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
    _unsubscribeDrag();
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

  /// 单行内联布局里，正文之外被固定控件占掉的宽度。
  ///
  /// 「+」、两处间距、模型胶囊与发送按钮；模型胶囊按与 [AssistantModelPill]
  /// 相同的算法量出宽度，两者不会各自算一套。正文右侧还要留出
  /// [_inlineTextRightGap]，否则判定「放得下」而真实渲染会多折一行。
  double _inlineReservedWidth(ThemeData theme, TextScaler textScaler) {
    return AppControlHeight.iconButton +
        AppSpacing.sm +
        AppSpacing.xs +
        assistantModelPillWidth(
          modelLabel: widget.modelLabel,
          reasoningLabel: widget.reasoningLabel,
          style: theme.textTheme.bodySmall,
          textScaler: textScaler,
        ) +
        AppSpacing.xs +
        _primaryButtonSize +
        _inlineTextRightGap;
  }

  /// 正文在给定可用宽度下是否超过一行。
  bool _textOverflows({
    required String text,
    required double available,
    required ThemeData theme,
    required TextScaler textScaler,
  }) {
    if (text.isEmpty || available <= 0) return available <= 0 && text.isNotEmpty;
    if (text.contains('\n')) return true;
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: theme.textTheme.bodyMedium),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout(maxWidth: available);
    return painter.computeLineMetrics().length > 1;
  }

  /// 按当前宽度与文本计算目标排版状态，带滞回：
  ///
  /// 内联态只有在「正文确实放不进内联宽度」时才切到下沉；下沉态只有在
  /// 「正文放进内联宽度还富余 [_stackExitHysteresisPx]」时才退回内联。两个方向
  /// 用不同阈值，形成缓冲带，拖动窗口经过临界宽度时不会来回翻转。
  bool _targetStacked({
    required String text,
    required double contentWidth,
    required ThemeData theme,
    required TextScaler textScaler,
  }) {
    final double reserved = _inlineReservedWidth(theme, textScaler);
    final double inlineAvailable = contentWidth - reserved - _wrapDecisionSafetyPx;
    if (_stacked) {
      // 下沉态退回内联：内联宽度要能富余放下才算真的够宽。
      final double exitAvailable = inlineAvailable - _stackExitHysteresisPx;
      return _textOverflows(
        text: text,
        available: exitAvailable,
        theme: theme,
        textScaler: textScaler,
      );
    }
    return _textOverflows(
      text: text,
      available: inlineAvailable,
      theme: theme,
      textScaler: textScaler,
    );
  }

  /// 在帧回调里提交排版状态，避免 build 期间 setState。
  /// 拖动期间冻结：保持当前状态，松手后由下一帧重新判定。
  void _commitStacked(bool target) {
    if (_freezeWhileDragging) return;
    if (target == _stacked) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_freezeWhileDragging && target != _stacked) {
        setState(() => _stacked = target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    // 卡片底色：画布取 surfaceContainerLowest，浅色往下压一档、深色往上提
    // 一档，两边都用同一层极淡前景叠层，深浅主题的层次方向一致。
    final Color base = Color.alphaBlend(
      scheme.onSurface.withValues(alpha: dark ? 0.07 : 0.05),
      scheme.surfaceContainerLowest,
    );
    final Color hovered = Color.alphaBlend(
      scheme.onSurface.withValues(alpha: dark ? 0.035 : 0.025),
      base,
    );
    final Color focused = Color.alphaBlend(
      scheme.primary.withValues(alpha: dark ? 0.07 : 0.05),
      base,
    );
    final Widget inner = ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (BuildContext context, TextEditingValue textValue, Widget? _) {
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final TextScaler textScaler = MediaQuery.textScalerOf(context);
            // 计算目标状态并在帧回调提交；当前帧仍用已提交状态，拖动期间冻结。
            final bool target = _targetStacked(
              text: textValue.text,
              contentWidth: constraints.maxWidth,
              theme: theme,
              textScaler: textScaler,
            );
            _commitStacked(target);
            final bool stacked = _stacked;
            final Widget input = AssistantComposerInput(
              key: _inputKey,
              controller: widget.controller,
              focusNode: _focusNode,
              enabled: widget.enabled,
              hintText: widget.hintText,
              onSubmit: widget.onSubmit,
              onAlternateSubmit: widget.onAlternateSubmit,
              slashController: widget.slashController,
              onSlashQuery: widget.onSlashQuery,
              onPasteClipboard: widget.onPasteClipboard,
              // 两种排版共用同一套上下内边距，切换时文字基线不跳。
              // 下沉后左内边距取图标在热区里的留白，首字落在「+」的左边线上。
              contentPadding: EdgeInsets.fromLTRB(
                stacked ? _iconGlyphInset : 0,
                _textVerticalPadding,
                0,
                _textVerticalPadding,
              ),
              // 下沉后正文占满卡片宽度且允许多行；内联时物理强制单行，
              // 即便宽度判定有临界偏差也不会出现「正文折行+工具栏内联」。
              rightGap: stacked ? 0 : _inlineTextRightGap,
              maxLines: stacked ? 6 : 1,
            );
            final Widget leading = AssistantComposerIconAction(
              tooltip: '添加附件',
              icon: 'plus',
              onPressed: widget.onPickAttachments,
            );
            if (!stacked) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  leading,
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: input),
                  const SizedBox(width: AppSpacing.xs),
                  widget.model,
                  const SizedBox(width: AppSpacing.xs),
                  widget.send,
                ],
              );
            }
            // 工具栏下沉：「+」贴左内缘、模型与发送贴右内缘，与上一行正文
            // 的首尾对齐；行高取图标热区，与单行时的一致。
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                input,
                const SizedBox(height: AppSpacing.sm),
                SizedBox(
                  height: _primaryButtonSize,
                  child: Row(
                    children: <Widget>[
                      leading,
                      const Spacer(),
                      widget.model,
                      const SizedBox(width: AppSpacing.xs),
                      widget.send,
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    // 减少动态效果时不用 AnimatedSize：零时长会在自身 performLayout 里反复标脏。
    final Widget content = AppMotion.reduced(context)
        ? inner
        : AnimatedSize(
            duration: AppDuration.normal,
            curve: AppDuration.easeStandard,
            alignment: Alignment.topCenter,
            child: inner,
          );
    return NotemarkHoverRegion(
      onEnter: (_) => _hover.forward(),
      onExit: (_) => _hover.reverse(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? () => _focusNode.requestFocus() : null,
        child: AnimatedBuilder(
          animation: _surface,
          builder: (BuildContext context, Widget? child) {
            Color color = base;
            if (_hover.value > 0) {
              color = Color.lerp(color, hovered, _hover.value)!;
            }
            if (_focus.value > 0) {
              color = Color.lerp(color, focused, _focus.value)!;
            }
            return Container(
              key: const ValueKey<String>('assistant-composer-capsule'),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(AppRadius.capsule),
              ),
              // 聚焦的内描边走前景层：不改变卡片的填充与描边令牌，
              // 也不会因为多一圈边框把内容挤出原有内边距。
              foregroundDecoration: _focus.value <= 0
                  ? null
                  : BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.capsule),
                      border: Border.all(
                        color: scheme.primary.withValues(
                          alpha: 0.32 * _focus.value,
                        ),
                      ),
                    ),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm + 2,
                AppSpacing.sm + 2,
                AppSpacing.sm,
                AppSpacing.sm + 2,
              ),
              child: child,
            );
          },
          child: content,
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
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: AppControlHeight.iconButton,
        height: AppControlHeight.iconButton,
        child: NotemarkInteractive(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          builder: (BuildContext context, NotemarkInteractionState state) {
            return Transform.scale(
              scale: 1 - 0.08 * state.press,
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
  final VoidCallback onPressed;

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
        ? Colors.white.withValues(alpha: 0.12)
        : scheme.onSurface.withValues(alpha: 0.06);
    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: _primaryButtonSize,
        child: NotemarkInteractive(
          builder: (BuildContext context, NotemarkInteractionState state) {
            return Transform.scale(
              scale: 1 - 0.06 * state.press,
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
