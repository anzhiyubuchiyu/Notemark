import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../app/cursor_hider.dart';
import 'assistant_slash_menu.dart';

/// 斜杠浮层与输入框之间的呼吸距离：不贴死输入框上沿，留出清晰的层次。
const double _slashGap = 10;

/// 对话输入框：主对话与团队协作对话共用的同一套输入行为。
///
/// 只负责文本输入与回车提交，工具栏与发送按钮由调用方按场景组合。
/// Enter（或小键盘 Enter）是主提交；Cmd/Ctrl+Enter 走另一行为（生成中可用
/// 来反向选择「排队 / 插话」）。
///
/// 输入以 `/` 开头时，上方展开斜杠命令候选：方向键上下选择、Tab 切换、回车
/// 把选中的命令写入输入框（不带参数的命令直接提交），Esc 收起。
class AssistantComposerInput extends StatefulWidget {
  const AssistantComposerInput({
    super.key,
    required this.controller,
    required this.enabled,
    required this.hintText,
    required this.onSubmit,
    this.onAlternateSubmit,
    this.slashController,
    this.onSlashQuery,
    this.onPasteClipboard,
    this.focusNode,
    this.contentPadding = const EdgeInsets.symmetric(vertical: 8),
    this.rightGap = AppScrollbar.gap,
    this.maxLines = 6,
  });

  final TextEditingController controller;
  final bool enabled;
  final String hintText;
  final VoidCallback onSubmit;

  /// 输入框焦点节点；宿主据此把「正在输入」反映到整条胶囊的视觉上。
  final FocusNode? focusNode;

  /// 由宿主按工具栏和正文的对齐位置设置内边距。
  final EdgeInsets contentPadding;

  /// 正文右侧与输入框外缘的最小间距。
  final double rightGap;

  /// 达到最大行数后，正文在输入框内滚动。
  final int maxLines;

  /// Cmd/Ctrl+Enter 的行为；为空时与 [onSubmit] 相同。
  final VoidCallback? onAlternateSubmit;

  /// 斜杠命令状态机；为空时不提供候选菜单。
  final AssistantSlashController? slashController;

  /// 输入以 `/` 开头时回调一次，用于按需拉取 Pi 侧的命令清单。
  final VoidCallback? onSlashQuery;

  /// Ctrl/Cmd+V 的自定义粘贴：由宿主读取剪贴板里的图片、附件或纯文本。
  ///
  /// 传入后本输入框接管粘贴快捷键，纯文本回落也在回调里完成；为空时沿用
  /// 文本域的默认文本粘贴。
  final Future<void> Function()? onPasteClipboard;

  @override
  State<AssistantComposerInput> createState() => _AssistantComposerInputState();
}

class _AssistantComposerInputState extends State<AssistantComposerInput> {
  /// 是否已在本次斜杠输入里请求过远端清单；输入回到普通正文时复位。
  bool _queried = false;

  /// 斜杠浮层锚点：跟随输入框上沿，浮层向上展开，不挤占正文布局。
  final LayerLink _slashLink = LayerLink();

  /// 输入框渲染对象的键：用来测出输入框的全局位置，决定浮层向上还是向下展开。
  final GlobalKey _anchorKey = GlobalKey();
  final OverlayPortalController _slashOverlay = OverlayPortalController();

  /// 浮层与输入框同属一个点击组：点输入框不算「点外部」。
  final Object _slashTapGroup = Object();

  /// 浮层当前是否已经 show 出来，避免重复 show/hide。
  bool _slashOverlayShown = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    widget.slashController?.addListener(_onMenuChanged);
    // 首帧后按当前状态对齐浮层：浮层已展开时（极少见）也能正确显示。
    WidgetsBinding.instance.addPostFrameCallback(
      (Duration _) => _syncSlashOverlay(),
    );
  }

  @override
  void didUpdateWidget(covariant AssistantComposerInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
    if (oldWidget.slashController != widget.slashController) {
      oldWidget.slashController?.removeListener(_onMenuChanged);
      widget.slashController?.addListener(_onMenuChanged);
      // 换了状态机后按新的展开状态对齐浮层显隐。
      WidgetsBinding.instance.addPostFrameCallback(
        (Duration _) => _syncSlashOverlay(),
      );
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    widget.slashController?.removeListener(_onMenuChanged);
    // 等本帧卸载结束再更新窗口覆盖层，避免在树锁定期间触发重建。
    WidgetsBinding.instance.addPostFrameCallback((_) => _releaseCursor());
    super.dispose();
  }

  void _onMenuChanged() {
    if (!mounted) return;
    setState(() {});
    _syncSlashOverlay();
  }

  /// 让浮层的显隐跟随斜杠菜单状态。show/hide 不能在 build 期间调用，统一放在
  /// 状态变化的回调与帧回调里。
  void _syncSlashOverlay() {
    if (!mounted) return;
    final bool open = widget.slashController?.isOpen ?? false;
    if (open == _slashOverlayShown) return;
    _slashOverlayShown = open;
    if (!open) _releaseCursor();
    if (open) {
      _slashOverlay.show();
    } else {
      _slashOverlay.hide();
    }
  }

  void _releaseCursor() {
    NotemarkCursorHider.instance.release(this);
  }

  void _onTextChanged() {
    final String text = widget.controller.text;
    final bool typingCommand = text.trimLeft().startsWith('/');
    if (!typingCommand) _releaseCursor();
    final AssistantSlashController? slash = widget.slashController;
    if (slash == null) return;
    slash.syncWithText(text);
    // 每次重新进入斜杠输入都拉一次清单：worker 可能刚启动，首次弹出时还没有
    // 提示词模板与技能；同一工作区的去重由宿主负责，这里不做节流。
    if (!typingCommand) {
      _queried = false;
      return;
    }
    if (_queried) return;
    _queried = true;
    widget.onSlashQuery?.call();
  }

  /// 把候选写入输入框。
  ///
  /// 一律在末尾补一个空格：补全后输入不再是「只敲了命令名」的状态，菜单随即收起；
  /// 不带参数提示的命令（如会话命令 `/compact`）同样如此，否则菜单会在
  /// [dismiss] 之后被下一次文本同步重新打开。
  void _apply(AssistantSlashCommand command, {bool submit = false}) {
    final AssistantSlashController? slash = widget.slashController;
    if (slash != null && slash.isDisabled(command)) return;
    slash?.dismiss();
    final String text = '${command.invocation} ';
    widget.controller.text = text;
    widget.controller.selection = TextSelection.collapsed(offset: text.length);
    if (submit && command.argumentHint.isEmpty) {
      widget.onSubmit();
    }
  }

  /// 让菜单优先消费方向键与 Esc；未消费的键交回输入框。
  ///
  /// 同时接受 [KeyRepeatEvent]：按住方向键时平台发的是重复事件，只认
  /// [KeyDownEvent] 会导致「按住不能连续滑动」。输入法组字期间一律不接管，
  /// 否则中文选词的方向键会被菜单吃掉。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final AssistantSlashController? slash = widget.slashController;
    if (slash == null || !slash.isOpen) return KeyEventResult.ignored;
    final bool composing = widget.controller.value.composing != TextRange.empty;
    if (slash.handleKeyEvent(event, composing: composing)) {
      if (slash.isOpen) NotemarkCursorHider.instance.hide(owner: this);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final VoidCallback alternate = widget.onAlternateSubmit ?? widget.onSubmit;
    final AssistantSlashController? slash = widget.slashController;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 浮层与输入框同宽；极端无界时退回到一个可用宽度。
        final double menuWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : 360;
        return OverlayPortal(
          controller: _slashOverlay,
          overlayChildBuilder: (BuildContext overlayContext) {
            if (slash == null || !slash.isOpen) {
              return const SizedBox.shrink();
            }
            // 默认向上展开（输入框在底部）；上方放不下且下方更宽裕时改为向下。
            bool openUp = true;
            final RenderObject? anchor = _anchorKey.currentContext
                ?.findRenderObject();
            if (anchor is RenderBox && anchor.hasSize) {
              final Offset topLeft = anchor.localToGlobal(Offset.zero);
              final double bottom = topLeft.dy + anchor.size.height;
              final double screenHeight = MediaQuery.sizeOf(overlayContext)
                  .height;
              final double spaceAbove = topLeft.dy;
              final double spaceBelow = screenHeight - bottom;
              // 上下哪边空间大就往哪边展开，避免浮层被窗口边缘截断。
              openUp = spaceAbove >= spaceBelow;
            }
            return CompositedTransformFollower(
              link: _slashLink,
              showWhenUnlinked: false,
              // 浮层左缘对齐输入框；向上时底边停在输入框上沿之上一段留白，
              // 向下时顶边停在输入框下沿之下一段留白，不贴死输入框。
              targetAnchor: openUp ? Alignment.topLeft : Alignment.bottomLeft,
              followerAnchor: openUp ? Alignment.bottomLeft : Alignment.topLeft,
              offset: Offset(0, openUp ? -_slashGap : _slashGap),
              child: Align(
                alignment: openUp ? Alignment.bottomLeft : Alignment.topLeft,
                child: TapRegion(
                  groupId: _slashTapGroup,
                  onTapOutside: (PointerDownEvent event) => slash.dismiss(),
                  child: TextFieldTapRegion(
                    child: SizedBox(
                      width: menuWidth,
                      child: AssistantSlashMenu(
                        commands: slash.filtered,
                        activeIndex: slash.activeIndex,
                        onHighlight: slash.highlight,
                        loading: slash.isLoading,
                        disabledReason: slash.reasonOf,
                        onSelected: (AssistantSlashCommand command) =>
                            _apply(command),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
          child: CompositedTransformTarget(
            key: _anchorKey,
            link: _slashLink,
            child: TapRegion(
              groupId: _slashTapGroup,
              child: FocusTraversalGroup(
                child: Focus(
                  onKeyEvent: _onKey,
                  onFocusChange: (bool focused) {
                    if (!focused) {
                      _releaseCursor();
                      widget.slashController?.dismiss();
                    }
                  },
                  child: CallbackShortcuts(
                    bindings: <ShortcutActivator, VoidCallback>{
                      // 按住快捷键只导入一次，避免重复附件。
                      if (widget.onPasteClipboard !=
                          null) ...<ShortcutActivator, VoidCallback>{
                        const SingleActivator(
                          LogicalKeyboardKey.keyV,
                          control: true,
                          includeRepeats: false,
                        ): () =>
                            unawaited(widget.onPasteClipboard!()),
                        const SingleActivator(
                          LogicalKeyboardKey.keyV,
                          meta: true,
                          includeRepeats: false,
                        ): () =>
                            unawaited(widget.onPasteClipboard!()),
                      },
                      const SingleActivator(LogicalKeyboardKey.enter): () {
                        // 菜单展开时回车交给高亮项，不直接发送；禁用的命令不执行。
                        final AssistantSlashController? menu =
                            widget.slashController;
                        if (menu != null && menu.isOpen) {
                          final AssistantSlashCommand? active = menu.active;
                          if (active != null) {
                            if (!menu.isDisabled(active)) {
                              _apply(active, submit: true);
                            }
                            return;
                          }
                        }
                        widget.onSubmit();
                      },
                      const SingleActivator(
                        LogicalKeyboardKey.numpadEnter,
                      ): () {
                        final AssistantSlashController? menu =
                            widget.slashController;
                        if (menu != null && menu.isOpen) {
                          final AssistantSlashCommand? active = menu.active;
                          if (active != null) {
                            if (!menu.isDisabled(active)) {
                              _apply(active, submit: true);
                            }
                            return;
                          }
                        }
                        widget.onSubmit();
                      },
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        control: true,
                      ): alternate,
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        meta: true,
                      ): alternate,
                      const SingleActivator(
                        LogicalKeyboardKey.numpadEnter,
                        control: true,
                      ): alternate,
                      const SingleActivator(
                        LogicalKeyboardKey.numpadEnter,
                        meta: true,
                      ): alternate,
                    },
                    child: NotemarkTextArea(
                      controller: widget.controller,
                      // 只响应用户实际编辑。移动选区、写入补全或恢复草稿时保持指针可见。
                      onChanged: (String text) {
                        if (widget.slashController?.isOpen ??
                            text.trimLeft() == '/') {
                          NotemarkCursorHider.instance.hide(owner: this);
                        } else {
                          _releaseCursor();
                        }
                      },
                      focusNode: widget.focusNode,
                      minLines: 1,
                      maxLines: widget.maxLines,
                      enabled: widget.enabled,
                      rightGap: widget.rightGap,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        height: 1.5,
                      ),
                      decoration: InputDecoration(
                        hintText: widget.hintText,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        isDense: true,
                        contentPadding: widget.contentPadding,
                        hintStyle: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 团队对话的紧凑输入框。
///
/// 大圆角取 [AppRadius.capsule]（单行时约等于卡片高度的一半），不描边也不投影，
/// 靠整体填充色与画布的明度差把输入区从正文里分出来；画布取
/// [ColorScheme.surfaceContainerLowest]，因此两种主题都用一层极淡前景叠层把卡片
/// 从画布上分开，避免同色只剩一圈边。
class AssistantComposerFrame extends StatelessWidget {
  const AssistantComposerFrame({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
  });

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color surface = Color.alphaBlend(
      scheme.onSurface.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.07 : 0.05,
      ),
      scheme.surfaceContainerLowest,
    );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppRadius.capsule),
      ),
      padding: padding,
      child: child,
    );
  }
}
