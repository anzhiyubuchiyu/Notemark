import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'terminal_ime_client.dart';
import 'terminal_key_input.dart';
import 'terminal_session.dart';
import 'terminal_mouse.dart';
import 'terminal_engine.dart';

part 'terminal_painter.dart';

typedef _PinnedCell = ({TerminalLine line, int column});

/// 终端画面：等宽文本网格 + 光标 + 选区 + 键盘输入。
///
/// 渲染只画可视行，回滚区交给列表滚动；输入分两路——控制键由
/// [TerminalKeyEncoder] 直接写字节，可打印字符与中文交给 [TerminalImeClient]
/// 持有的输入法连接，提交后整段写入会话。
class TerminalView extends StatefulWidget {
  const TerminalView({
    super.key,
    required this.session,
    this.selected = true,
    this.onOpenLink,
  });

  final TerminalSession session;
  final Future<void> Function(Uri uri)? onOpenLink;

  /// 当前工作台里该会话是否是终端页的当前选中项。
  ///
  /// 未选中的会话在 IndexedStack 里仍然挂载、ticker 也不被禁用，
  /// 只能由页面显式告知；与 [TickerMode] 一起决定会话是否“可见”。
  final bool selected;

  @override
  State<TerminalView> createState() => _TerminalViewState();
}

class _TerminalViewState extends State<TerminalView>
    with WidgetsBindingObserver {
  static const double _fontSize = 13;
  static const double _padding = 10;

  // 同一窗口中可能有多个常驻终端，只有当前持焦者能解除自己的拦截。
  static const _terminalFocus = BasicMessageChannel<Object?>(
    'notemark/terminalFocus',
    StandardMessageCodec(),
  );
  static FocusNode? _terminalFocusOwner;

  final ScrollController _scroll = ScrollController();
  final _horizontal = ScrollController(keepScrollOffset: false);
  final FocusNode _imeFocus = FocusNode(debugLabel: 'terminal-ime');
  GlobalKey<TerminalImeClientState> _imeKey =
      GlobalKey<TerminalImeClientState>();

  Timer? _resizeTimer;
  (int, int)? _resizeTarget;
  bool _scrollScheduled = false;
  bool _inputEnabled = false;
  int _focusEpoch = 0;
  Timer? _blinkTimer;
  final _cursorOn = ValueNotifier(true);
  late final _overlayAnimation = Listenable.merge([_scroll, _cursorOn]);
  bool _following = true;
  bool _reportedVisible = false;
  _GlyphCache? _glyphs;
  double get _cellWidth => _glyphs!.metrics.cellWidth;
  double get _rowHeight => _glyphs!.metrics.rowHeight;
  ({_PinnedCell start, _PinnedCell end})? _selection;
  ({TerminalLine line, double inset})? _topLine;
  bool _alternate = false;

  TextEditingValue? _composing;
  _Anchor? _lockedAnchor;
  _Cell? _lastVisibleCursor;
  _Cell? _reverseCell;
  int _anchorRevision = -1;
  bool _foreground = true;
  bool? _reportedFocus;
  Uri? _hovered;
  _PinnedCell? _pressCell;
  int? _pressedButton;
  Offset? _secondaryTapLocal;
  _Cell? _lastReportedCell;
  int? _pointer;
  final GlobalKey _surfaceKey = GlobalKey();
  bool _caretScheduled = false;
  Rect? _caret;
  bool _wasVisible = false;

  TerminalEngine get _screen => widget.session.screen;
  bool get _effectiveVisible =>
      widget.selected && TickerMode.valuesOf(context).enabled;
  bool get _interactive => _reportedVisible && widget.session.acceptsUserInput;
  bool get _tracksMouse => _interactive && _screen.mouseTracking;
  bool get _focused =>
      _reportedVisible && _foreground && _imeFocus.hasPrimaryFocus;
  double get _scrollOffset => _scroll.hasClients ? _scroll.offset : 0;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onSessionChanged);
    _screen.onClipboardWrite = _writeClipboard;
    _imeFocus.addListener(_onFocusChanged);
    _scroll.addListener(_onScrollChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _focusEpoch++;
    _syncFocus();
    if (mounted) setState(() {});
    if (!_foreground || !_reportedVisible || !_imeFocus.hasPrimaryFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focused) _focusTerminal(rebind: true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }

  @override
  void didUpdateWidget(covariant TerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      final old = oldWidget.session;
      _imeKey = GlobalKey<TerminalImeClientState>();
      if (old.screen.onClipboardWrite == _writeClipboard) {
        old.screen.onClipboardWrite = null;
      }
      _cancelResize();
      _resetPointer();
      _inputEnabled = false;
      _focusEpoch++;
      old.removeListener(_onSessionChanged);
      if (_reportedFocus == true &&
          old.screen.reportFocus &&
          old.acceptsUserInput) {
        old.writeBytes([27, 91, 79]);
      }
      old.setVisible(false);
      widget.session.addListener(_onSessionChanged);
      _screen.onClipboardWrite = _writeClipboard;
      _reportedFocus = null;
      _reportedVisible = _wasVisible = false;
      _selection = null;
      _topLine = null;
      _following = true;
      _lastVisibleCursor = null;
      _anchorRevision = -1;
      _composing = null;
      _lockedAnchor = null;
    }
    _syncVisibility();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_screen.onClipboardWrite == _writeClipboard) {
      _screen.onClipboardWrite = null;
    }
    widget.session.removeListener(_onSessionChanged);
    if (_reportedVisible) {
      _reportedVisible = false;
      _syncFocus();
      widget.session.setVisible(false);
    }
    _imeFocus.removeListener(_onFocusChanged);
    _scroll.removeListener(_onScrollChanged);
    _resizeTimer?.cancel();
    _blinkTimer?.cancel();
    _cursorOn.dispose();
    _glyphs?.dispose();
    _scroll.dispose();
    _horizontal.dispose();
    _imeFocus.dispose();
    super.dispose();
  }

  void _syncVisibility() {
    final visible = _effectiveVisible;
    if (_reportedVisible != visible) {
      _reportedVisible = visible;
      widget.session.setVisible(visible);
    }
    _syncFocus();
    if (!visible) {
      _cancelResize();
      _focusEpoch++;
      _lockedAnchor = null;
      _composing = null;
      _resetPointer();
    } else if (!_wasVisible) {
      _syncViewport();
      if (!_interactive) _queueFocus();
      _scheduleScroll();
    }
    _wasVisible = visible;
    _configureBlink();
  }

  void _queueFocus() {
    final session = widget.session;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          session == widget.session &&
          _reportedVisible &&
          _foreground) {
        _focusTerminal();
      }
    });
  }

  void _syncFocus() {
    final focused = _focused;
    // Windows 划词软件模拟的 Ctrl+C 只应在终端内被过滤，与 PTY 焦点上报无关。
    if (defaultTargetPlatform == TargetPlatform.windows &&
        focused != (_terminalFocusOwner == _imeFocus)) {
      _terminalFocusOwner = focused ? _imeFocus : null;
      unawaited(_terminalFocus.send(focused));
    }
    // ConPTY 的 reportFocus 恒为 true，但焦点序列回写进 ConPTY 会泄漏到 shell
    // 输入行；引擎已对 ConPTY 关闭该上报，这里按引擎结果执行。
    if (!widget.session.acceptsUserInput || !_screen.reportFocus) {
      _reportedFocus = null;
      return;
    }
    if (_reportedFocus == focused) return;
    if (focused || _reportedFocus == true) {
      widget.session.writeBytes([27, 91, focused ? 73 : 79]);
    }
    _reportedFocus = focused;
  }

  void _writeClipboard(String text) {
    if (!_focused || !_interactive || !widget.session.allowClipboardWrite) {
      return;
    }
    unawaited(
      Clipboard.setData(ClipboardData(text: text)).catchError((Object _) {
        if (mounted && _focused) NotemarkToast.show(context, '剪贴板写入失败');
      }),
    );
  }

  void _configureBlink() {
    if (!_interactive || AppMotion.reduced(context)) {
      _blinkTimer?.cancel();
      _blinkTimer = null;
      _cursorOn.value = true;
      return;
    }
    _blinkTimer ??= Timer.periodic(const Duration(milliseconds: 560), (_) {
      if (_focused &&
          _composing == null &&
          _screen.cursorVisible &&
          _screen.cursorStyle.blink) {
        _cursorOn.value = !_cursorOn.value;
      }
    });
  }

  void _focusTerminal({bool rebind = false}) {
    if (!_reportedVisible || !_foreground) return;
    if (!_imeFocus.hasPrimaryFocus) {
      _imeFocus.requestFocus();
    } else if (_interactive) {
      _imeKey.currentState?.ensureInputConnection(force: rebind);
    }
  }

  void _onFocusChanged() {
    if (!mounted) return;
    _focusEpoch++;
    _syncFocus();
    _cursorOn.value = true;
    setState(() {});
  }

  void _onSessionChanged() {
    if (!mounted) return;
    _syncFocus();
    if (!_reportedVisible) return;
    _syncViewport();
    setState(() {});
    _scheduleScroll();
  }

  void _syncViewport() {
    if (_alternate != _screen.isAlternateScreen) {
      _alternate = _screen.isAlternateScreen;
      _selection = null;
      _resetPointer();
      _topLine = null;
      _following = true;
      _lastVisibleCursor = null;
      _anchorRevision = -1;
    }
    if (_selection != null && _normalizedSelection == null) _selection = null;
    if (_screen.scrollbackLength == 0) {
      _topLine = null;
      _following = true;
    }
    final top = _topLine;
    if (top == null ||
        _following ||
        !_scroll.hasClients ||
        !_scroll.position.hasContentDimensions ||
        _scroll.position.isScrollingNotifier.value) {
      return;
    }
    // 回滚区满后总高度不再变化。原行仍在时保持它的屏幕位置，淘汰后停在最早可读行。
    final row = _screen.locate(top.line);
    final target = row == null ? 0.0 : row * _rowHeight + top.inset;
    if ((target - _scrollOffset).abs() > 0.1) {
      _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
    } else if (row == null) {
      _topLine = (line: _screen.lineAt(0), inset: 0);
    }
  }

  void _scheduleScroll() {
    if (_scrollScheduled || !_following || !_reportedVisible) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted && _reportedVisible && _following && _pressCell == null) {
        _jumpToBottom();
      }
    });
  }

  void _onScrollChanged() {
    if (!_scroll.hasClients) {
      return;
    }
    final double distance =
        _scroll.position.maxScrollExtent - _scroll.position.pixels;
    // 距离底部不到一行时继续跟随输出，用户主动上翻后停止跟随。
    _following = distance <= _rowHeight * 1.5;
    final row = math.max(0, (_scrollOffset / _rowHeight).floor());
    _topLine = _following
        ? null
        : (line: _screen.lineAt(row), inset: _scrollOffset - row * _rowHeight);
  }

  void _jumpToBottom() {
    if (!_scroll.hasClients) {
      return;
    }
    final double target = _scroll.position.maxScrollExtent;
    if ((_scroll.position.pixels - target).abs() < 1) {
      return;
    }
    _scroll.jumpTo(target);
  }

  void _cancelResize() {
    _resizeTimer?.cancel();
    _resizeTimer = null;
    _resizeTarget = null;
  }

  // 只读查看保持 PTY 尺寸，防止改变正在运行的程序的折行或全屏布局。
  void _scheduleResize(int columns, int lines) {
    if (!_reportedVisible ||
        widget.session.agentControlled ||
        (columns == widget.session.columns && lines == widget.session.lines)) {
      _cancelResize();
      return;
    }
    if (_resizeTarget == (columns, lines)) return;
    _cancelResize();
    _resizeTarget = (columns, lines);
    _resizeTimer = Timer(const Duration(milliseconds: 120), () {
      _resizeTarget = null;
      if (!mounted || !_reportedVisible || widget.session.agentControlled) {
        return;
      }
      _selection = null;
      _resetPointer();
      widget.session.resize(columns, lines);
      _scheduleScroll();
    });
  }

  // 只在完整画面中识别唯一的反色单元格，整块高亮和多处反色均不作为输入位置。
  _Cell? _findReverseCell() {
    _Cell? found;
    for (
      int row = _screen.scrollbackLength;
      row < _screen.scrollbackLength + _screen.lines;
      row++
    ) {
      final line = _screen.lineAt(row);
      for (int col = 0; col < line.columns; col++) {
        if (line.attributesAt(col) & TerminalAttribute.inverse == 0 ||
            line.isContinuation(col)) {
          continue;
        }
        if (found != null) return null;
        found = (row: row - _screen.scrollbackLength, column: col);
      }
    }
    return found;
  }

  _Cell get _cursor => (
    row: _screen.scrollbackLength + _screen.cursorRow,
    column: _screen.cursorColumn,
  );

  _Anchor _inputAnchor() {
    final mode = widget.session.imeMode;
    if (_screen.cursorVisible) {
      _lastVisibleCursor = (
        row: _screen.cursorRow,
        column: _screen.cursorColumn,
      );
    } else if (_anchorRevision != _screen.revision) {
      _anchorRevision = _screen.revision;
      _reverseCell = _findReverseCell();
    }
    final current = (row: _screen.cursorRow, column: _screen.cursorColumn);
    final candidate = _screen.cursorVisible
        ? current
        : _reverseCell ?? _lastVisibleCursor;
    final reliable =
        candidate != null &&
        candidate.row >= 0 &&
        candidate.row < _screen.lines &&
        candidate.column < _screen.columns &&
        (_screen.cursorVisible ||
            _reverseCell != null ||
            candidate != (row: 0, column: 0));
    return (
      cell: reliable ? candidate : current,
      floating:
          mode == TerminalImeMode.fixed ||
          (!reliable && mode == TerminalImeMode.automatic),
    );
  }

  void _scheduleCaretRect(Rect caret) {
    _caret = caret;
    if (_caretScheduled || !_interactive || !_focused) return;
    _caretScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _caretScheduled = false;
      if (!mounted || !_interactive || !_focused) return;
      final box = _surfaceKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final monoStyle = _glyphs!.style;
      _imeKey.currentState?.syncGeometry(
        size: box.size,
        transform: box.getTransformTo(null),
        cursorRect: _caret!,
        style: TextInputStyle(
          fontFamily: monoStyle.fontFamily,
          fontSize: _glyphs!.scaler.scale(_fontSize),
          fontWeight: monoStyle.fontWeight,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          letterSpacing: monoStyle.letterSpacing,
          lineHeight: _rowHeight,
        ),
      );
    });
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (!_focused) return KeyEventResult.ignored;
    if (TerminalKeyEncoder.isAltGraph(keyboard)) {
      return KeyEventResult.skipRemainingHandlers;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (keyboard.isControlPressed &&
        (key == LogicalKeyboardKey.insert ||
            (key == LogicalKeyboardKey.keyC &&
                (keyboard.isShiftPressed || !_interactive)))) {
      unawaited(_copySelection());
      return KeyEventResult.handled;
    }
    if (!_interactive) return KeyEventResult.skipRemainingHandlers;
    if (keyboard.isShiftPressed &&
        (key == LogicalKeyboardKey.insert ||
            (keyboard.isControlPressed && key == LogicalKeyboardKey.keyV))) {
      unawaited(_pasteFromClipboard());
      return KeyEventResult.handled;
    }

    final List<int>? bytes = TerminalKeyEncoder.encode(
      event,
      applicationCursorKeys: _screen.applicationCursorKeys,
    );
    if (bytes != null && bytes.isNotEmpty) {
      widget.session.writeBytes(bytes);
      return KeyEventResult.handled;
    }
    // 带修饰键但没映射到 VT 序列的组合不要落进输入框。
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.handled;
    }
    // 连接丢失时恢复建连，可打印字符始终由输入法连接提交。
    final ime = _imeKey.currentState;
    if (ime != null && !ime.hasInputConnection) ime.ensureInputConnection();
    return KeyEventResult.ignored;
  }

  /// 输入法提交的文本写进终端；组字中的拼音由 [TerminalImeClient] 拦在外面。
  void _onImeInsert(String text) {
    if (!_interactive || !_focused || text.isEmpty) return;
    widget.session.writeText(text);
    _following = true;
    _jumpToBottom();
  }

  void _onComposing(TextEditingValue? value) {
    if (!mounted || !_reportedVisible || _composing == value) return;
    if (value == null) {
      _lockedAnchor = null;
      _cursorOn.value = true;
    } else {
      _lockedAnchor ??= _inputAnchor();
    }
    setState(() => _composing = value);
  }

  Future<void> _pasteFromClipboard() async {
    final epoch = _focusEpoch;
    final ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException {
      if (mounted && epoch == _focusEpoch && _focused) {
        NotemarkToast.show(context, '无法读取剪贴板');
      }
      return;
    }
    final String text = data?.text ?? '';
    if (!mounted ||
        epoch != _focusEpoch ||
        !_interactive ||
        !_focused ||
        text.isEmpty ||
        _composing != null) {
      return;
    }
    widget.session.paste(text);
    _following = true;
    _jumpToBottom();
  }

  /// 选区的右键菜单：只提供复制，不改选区也不移动光标。
  Future<void> _showSelectionMenu(Offset globalPosition) async {
    final OverlayState? overlay = Overlay.maybeOf(context);
    final RenderBox? overlayBox =
        overlay?.context.findRenderObject() as RenderBox?;
    if (overlay == null || overlayBox == null) return;
    final Offset anchor = overlayBox.globalToLocal(globalPosition);
    final String? action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        anchor.dx,
        anchor.dy,
        overlayBox.size.width - anchor.dx,
        overlayBox.size.height - anchor.dy,
      ),
      items: const <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'copy',
          height: 34,
          child: Text('复制'),
        ),
      ],
    );
    if (!mounted || action != 'copy') return;
    await _copySelection();
  }

  Future<void> _copySelection() async {
    final String text = _selectionText();
    if (text.isEmpty) {
      if (!mounted) return;
      NotemarkToast.show(context, '先拖选要复制的文本。');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      if (mounted) NotemarkToast.show(context, '剪贴板写入失败');
      return;
    }
    if (mounted) {
      NotemarkToast.show(
        context,
        '已复制 ${text.length} 个字符',
        tone: NotemarkTone.success,
      );
    }
  }

  _PinnedCell _pin(_Cell cell) =>
      (line: _screen.lineAt(cell.row), column: cell.column);

  _Selection? get _normalizedSelection {
    final selection = _selection;
    if (selection == null) return null;
    final startRow = _screen.locate(selection.start.line);
    final endRow = _screen.locate(selection.end.line);
    if (startRow == null || endRow == null) return null;
    var start = (row: startRow, column: selection.start.column);
    var end = (row: endRow, column: selection.end.column);
    if (start.row > end.row ||
        (start.row == end.row && start.column > end.column)) {
      (start, end) = (end, start);
    }
    if (_screen.lineAt(start.row).isContinuation(start.column)) {
      start = (row: start.row, column: start.column - 1);
    }
    if (_screen.lineAt(end.row).widthAt(end.column) == 2) {
      end = (row: end.row, column: end.column + 1);
    }
    return (start: start, end: end);
  }

  String _selectionText() {
    final selection = _normalizedSelection;
    if (selection == null) return '';
    return _screen.selectedText(
      selection.start.row,
      selection.start.column,
      selection.end.row,
      selection.end.column,
    );
  }

  // 监听器、网格和输入法变换的原点都在内边距内。
  _Cell _cellAt(Offset point) => (
    row: ((point.dy + _scrollOffset) / _rowHeight).floor().clamp(
      0,
      _screen.scrollbackLength + _screen.lines - 1,
    ),
    column: (point.dx / _cellWidth).floor().clamp(0, _screen.columns - 1),
  );

  bool _canReport(_Cell cell) =>
      _tracksMouse &&
      _following &&
      cell.row >= _screen.scrollbackLength &&
      !HardwareKeyboard.instance.isShiftPressed;

  void _report(_Cell cell, TerminalMouseAction action, int button) {
    if (!_tracksMouse ||
        (action == TerminalMouseAction.move && cell == _lastReportedCell)) {
      return;
    }
    final keys = HardwareKeyboard.instance;
    final bytes = terminalMouseReport(
      _screen,
      action: action,
      button: button,
      column: cell.column,
      row: cell.row - _screen.scrollbackLength,
      control: keys.isControlPressed,
      alt: keys.isAltPressed,
    );
    if (bytes == null) return;
    _lastReportedCell = cell;
    widget.session.writeBytes(bytes);
  }

  void _resetPointer() {
    _pointer = null;
    _pressedButton = null;
    _pressCell = null;
    _secondaryTapLocal = null;
    _lastReportedCell = null;
  }

  Future<void> _openLink(Uri link) async {
    try {
      if (widget.onOpenLink != null) {
        await widget.onOpenLink!(link);
      } else {
        // 仅传入经过协议校验的网页地址，作为单独参数传给系统，不经命令解释器。
        await Process.start('explorer.exe', [
          link.toString(),
        ], mode: ProcessStartMode.detached);
      }
    } on Exception {
      if (mounted) NotemarkToast.show(context, '无法打开终端链接');
    }
  }

  void _onDown(PointerDownEvent event) {
    if (!_reportedVisible || _pointer != null) return;
    _focusTerminal();
    final cell = _cellAt(event.localPosition);
    final link = _screen.lineAt(cell.row).linkAt(cell.column);
    if (_interactive &&
        event.buttons == kPrimaryButton &&
        HardwareKeyboard.instance.isControlPressed &&
        link != null) {
      unawaited(_openLink(link));
      return;
    }
    // 右键落在已有选区上：保留选区，抬起后弹出复制菜单；点在选区外按普通点击收起。
    if (event.buttons & kSecondaryButton != 0 &&
        !HardwareKeyboard.instance.isShiftPressed &&
        _selectionContains(cell)) {
      _pointer = event.pointer;
      _secondaryTapLocal = event.localPosition;
      return;
    }
    _pointer = event.pointer;
    if (_selection != null) setState(() => _selection = null);
    if (event.kind == PointerDeviceKind.mouse && _canReport(cell)) {
      final button = switch (event.buttons) {
        kPrimaryButton => 0,
        kMiddleMouseButton => 1,
        kSecondaryButton => 2,
        _ => null,
      };
      if (button != null) {
        _pressedButton = button;
        _report(cell, TerminalMouseAction.press, button);
      }
    } else if (event.buttons == kPrimaryButton &&
        event.kind != PointerDeviceKind.touch) {
      _pressCell = _pin(cell);
    }
  }

  bool _selectionContains(_Cell cell) {
    final selection = _normalizedSelection;
    if (selection == null) return false;
    final start = selection.start;
    final end = selection.end;
    if (cell.row < start.row || cell.row > end.row) return false;
    if (cell.row == start.row && cell.column < start.column) return false;
    if (cell.row == end.row && cell.column > end.column) return false;
    return true;
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final cell = _cellAt(event.localPosition);
    if (_pressedButton case final button?) {
      _report(cell, TerminalMouseAction.move, button);
    } else if (_pressCell case final start?) {
      final end = _pin(cell);
      if (_selection?.end != end) {
        setState(() => _selection = (start: start, end: end));
      }
    }
  }

  void _onUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (_secondaryTapLocal != null) {
      final bool cancelled = event is PointerCancelEvent;
      _resetPointer();
      if (!cancelled) unawaited(_showSelectionMenu(event.position));
      return;
    }
    if (_pressedButton case final button?) {
      _report(
        _cellAt(event.localPosition),
        TerminalMouseAction.release,
        button,
      );
    }
    _resetPointer();
  }

  void _onHover(PointerHoverEvent event) {
    final cell = _cellAt(event.localPosition);
    final link = _screen.lineAt(cell.row).linkAt(cell.column);
    if (_hovered != link) setState(() => _hovered = link);
    if (_canReport(cell)) _report(cell, TerminalMouseAction.move, 3);
  }

  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_tracksMouse) return;
    final cell = _cellAt(event.localPosition);
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted || !_reportedVisible) return;
      final delta = event.scrollDelta;
      if (_canReport(cell)) {
        final button = delta.dy == 0
            ? (delta.dx < 0 ? 66 : 67)
            : (delta.dy < 0 ? 64 : 65);
        _report(cell, TerminalMouseAction.wheel, button);
      } else if (_scroll.hasClients) {
        _scroll.position.pointerScroll(delta.dy);
      }
    });
  }

  // 狭小的只读视口跟随最后的输出和光标，不滚到下面预留的空行。
  int _visibleLineCount(double height) {
    final first = _screen.scrollbackLength;
    var end = first + _screen.lines;
    if (widget.session.agentControlled && height < _screen.lines * _rowHeight) {
      final cursor = first + _screen.cursorRow;
      while (end > cursor + 1 && _screen.lineAt(end - 1).isBlank) {
        end--;
      }
    }
    return end;
  }

  Widget _scrollableGrid({required double width, required Widget child}) {
    final gridWidth = _screen.columns * _cellWidth;
    if (widget.session.agentControlled && gridWidth > width) {
      child = NotemarkScrollbar(
        controller: _horizontal,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: gridWidth, child: child),
        ),
      );
    }
    return NotemarkScrollbar(
      controller: _scroll,
      notificationPredicate: (notice) => notice.metrics.axis == Axis.vertical,
      child: child,
    );
  }

  Widget _buildOverlay(Size size, _GlyphCache cache, Color highlight) {
    _Preedit? layout;
    if (_interactive && _focused) {
      final historyHeight = _screen.scrollbackLength * _rowHeight;
      // 列表在帧末跟随输出。计算候选窗时使用目标位置，避免每次滚屏都先跳到底部预览。
      final offset = _scrollScheduled && _following && _pressCell == null
          ? math.max(
              0.0,
              historyHeight + _screen.lines * _rowHeight - size.height,
            )
          : _scrollOffset;
      layout = _Preedit.layout(
        _lockedAnchor ?? _inputAnchor(),
        _composing,
        size,
        cache.metrics,
        offset - historyHeight,
      );
      _scheduleCaretRect(layout.caret);
    }

    var style = _screen.cursorStyle;
    Rect? cursor;
    if (layout != null && _composing == null) {
      if (_screen.cursorVisible && (_cursorOn.value || !style.blink)) {
        final cell = _cursor;
        cursor = Rect.fromLTWH(
          cell.column * _cellWidth,
          cell.row * _rowHeight - _scrollOffset,
          _cellWidth,
          _rowHeight,
        );
      } else if (!_screen.cursorVisible &&
          _reverseCell == null &&
          !layout.anchor.floating &&
          _following) {
        // 尊重程序隐藏的系统光标。仅当没有自绘反色格且有行内锚点时标出输入位置。
        cursor = layout.caret;
        style = (shape: TerminalCursorShape.underline, blink: false);
      }
    }
    return ClipRect(
      child: CustomPaint(
        painter: _OverlayPainter(
          cache: cache,
          selection: _normalizedSelection,
          scroll: _scrollOffset,
          cursor: cursor,
          ime: _composing == null ? null : layout,
          style: style,
          highlight: highlight,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_inputEnabled != _interactive) {
      _inputEnabled = _interactive;
      _focusEpoch++;
      _lockedAnchor = null;
      _composing = null;
      _resetPointer();
      _configureBlink();
      if (_inputEnabled) _queueFocus();
    }
    final theme = Theme.of(context);
    final palette = TerminalPalette.of(context);
    final mono = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontFamily: NotemarkTheme.monoFont,
      fontFamilyFallback: NotemarkTheme.monoFallback,
      fontSize: _fontSize,
      fontFeatures: const [
        FontFeature.disable('liga'),
        FontFeature.disable('kern'),
      ],
      height: 1.45,
      color: palette.defaultForeground,
      letterSpacing: 0,
    );
    final scaler = MediaQuery.textScalerOf(context);
    if (_glyphs?.style != mono ||
        _glyphs?.scaler != scaler ||
        _glyphs?.palette.defaultBackground != palette.defaultBackground) {
      _glyphs?.dispose();
      _glyphs = _GlyphCache(mono, scaler, palette);
    }
    final cache = _glyphs!;
    final surface = TerminalImeClient(
      key: _imeKey,
      focusNode: _imeFocus,
      enabled: _interactive,
      onKeyEvent: _onKeyEvent,
      onInsert: _onImeInsert,
      onComposing: _onComposing,
      child: ColoredBox(
        color: palette.defaultBackground,
        child: Padding(
          padding: const EdgeInsets.all(_padding),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = Size(
                constraints.hasBoundedWidth ? constraints.maxWidth : 800,
                constraints.hasBoundedHeight ? constraints.maxHeight : 400,
              );
              _scheduleResize(
                (size.width / _cellWidth).floor().clamp(20, 400),
                (size.height / _rowHeight).floor().clamp(5, 200),
              );
              // 显式滚动条放在选区监听之外：指针落在滚动条轨道或拇指上时，
              // 它的前景绘制会先吃掉命中测试，下层负责终端选区的 Listener
              // 收不到按下与拖动事件，拖滚动条就不会顺带拖出选区。传入同一个
              // 控制器同时关掉桌面端自动滚动条，每个方向只提供一条。
              return _scrollableGrid(
                width: size.width,
                child: MouseRegion(
                  key: _surfaceKey,
                  cursor: _hovered != null
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.text,
                  onExit: (_) {
                    if (_hovered != null) setState(() => _hovered = null);
                  },
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onDown,
                    onPointerMove: _onMove,
                    onPointerUp: _onUp,
                    onPointerCancel: _onUp,
                    onPointerHover: _onHover,
                    onPointerSignal: _onWheel,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        IgnorePointer(
                          ignoring: _tracksMouse,
                          child: ListView.builder(
                            controller: _scroll,
                            padding: EdgeInsets.zero,
                            itemExtent: _rowHeight,
                            itemCount: _visibleLineCount(size.height),
                            itemBuilder: (context, index) {
                              final line = _screen.lineAt(index);
                              return Semantics(
                                label: line.text,
                                child: CustomPaint(
                                  painter: _RowPainter(line, cache, _hovered),
                                ),
                              );
                            },
                          ),
                        ),
                        IgnorePointer(
                          child: RepaintBoundary(
                            child: AnimatedBuilder(
                              animation: _overlayAnimation,
                              builder: (context, _) => _buildOverlay(
                                size,
                                cache,
                                theme.colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    return WindowsTextSelectionBridge.wrap(
      selectedText: () => _focused ? _selectionText() : null,
      changes: _imeFocus,
      child: surface,
    );
  }
}
