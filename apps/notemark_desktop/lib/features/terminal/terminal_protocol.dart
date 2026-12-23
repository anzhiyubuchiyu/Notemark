part of 'terminal_engine.dart';

/// 扩展 xterm 的公开解析回调。解析、光标移动、滚屏与重排由同一个内核处理。
class _EngineTerminal extends Terminal {
  _EngineTerminal({
    required this.engine,
    super.maxLines,
    super.onBell,
    super.onTitleChange,
    super.onOutput,
    super.platform,
  });

  final TerminalEngine engine;
  static const _defaultStyle = (shape: TerminalCursorShape.block, blink: true);
  TerminalCursorStyle cursorStyle = _defaultStyle;

  // xterm 的 unknownCSI 只提供结束字节，通过公开的 token 范围还原参数和中间字节。
  late EscapeParser _parser = EscapeParser(this);
  String _chunk = '';
  int _base = 0;
  static final _cursorCommand = RegExp(r'^\x1b\[([0-6]?) q$');

  @override
  void write(String data) {
    _chunk += data;
    _parser.write(data);
    final consumed = _parser.tokenEnd - _base;
    _base = _parser.tokenEnd;
    _chunk = _parser.tokenBegin == _parser.tokenEnd
        ? String.fromCharCodes(_chunk.runes.skip(consumed))
        : '';
    // 只保留一个有界的未完成序列，避免异常输出长期占用内存。
    if (_chunk.length > 96 * 1024) _resetParser();
    notifyListeners();
  }

  void _resetParser() {
    _parser = EscapeParser(this);
    _chunk = '';
    _base = 0;
    _lastEnd = -1;
    _linkId = 0;
  }

  void resetProtocol() {
    _resetParser();
    cursorStyle = _defaultStyle;
    useMainBuffer();
    resetCursorStyle();
    setOriginMode(false);
    setAutoWrapMode(true);
    setInsertMode(false);
    setLineFeedMode(false);
    setAppKeypadMode(false);
    setCursorBlinkMode(true);
    buffer.resetVerticalMargins();
    setMouseMode(MouseMode.none);
    setMouseReportMode(MouseReportMode.normal);
    setReportFocusMode(false);
    setCursorVisibleMode(true);
    setBracketedPasteMode(false);
    setCursorKeysMode(false);
  }

  @override
  void unknownCSI(int finalByte) {
    if (finalByte != 0x71 && finalByte != 0x70) return;
    final command = String.fromCharCodes(
      _chunk.runes
          .skip(_parser.tokenBegin - _base)
          .take(_parser.tokenEnd - _parser.tokenBegin),
    );
    if (command == '\x1b[?2026\$p') {
      onOutput?.call('\x1b[?2026;${engine.synchronized ? 1 : 2}\$y');
      return;
    }
    final match = _cursorCommand.firstMatch(command);
    if (match == null) return;
    final value = int.tryParse(match[1]!) ?? 0;
    cursorStyle = (
      shape: switch (value) {
        3 || 4 => TerminalCursorShape.underline,
        5 || 6 => TerminalCursorShape.bar,
        _ => TerminalCursorShape.block,
      },
      blink: value == 0 || value.isOdd,
    );
  }

  @override
  void setUnknownDecMode(int mode, bool enabled) {
    if (mode == 2026) engine._sync(enabled);
  }

  @override
  void setCursorBlinkMode(bool enabled) {
    super.setCursorBlinkMode(enabled);
    cursorStyle = (shape: cursorStyle.shape, blink: enabled);
  }

  @override
  void eraseDisplay() {
    super.eraseDisplay();
    engine._recordClear();
  }

  @override
  void eraseDisplayBelow() {
    super.eraseDisplayBelow();
    if (buffer.cursorX == 0 && buffer.cursorY == 0) engine._recordClear();
  }

  @override
  void sendCursorPosition() {
    onOutput?.call('\x1b[${buffer.cursorY + 1};${buffer.cursorX + 1}R');
  }

  @override
  void unknownOSC(String ps, List<String> pt) {
    if (ps == '8') {
      _linkId = 0;
      if (pt.length < 2) return;
      final raw = pt.skip(1).join(';');
      if (raw.isEmpty || raw.length > 4096) return;
      final uri = Uri.tryParse(raw);
      if (uri != null &&
          (uri.isScheme('https') || uri.isScheme('http')) &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        _linkId = _remember((link: uri, grapheme: null));
      }
      return;
    }
    if (ps == '52') {
      // 仅接受系统剪贴板的纯文本写入。查询、其他选择区与超长内容均忽略。
      if (engine.onClipboardWrite == null ||
          pt.length != 2 ||
          (pt[0].isNotEmpty && pt[0] != 'c') ||
          pt[1].isEmpty ||
          pt[1] == '?' ||
          pt[1].length > 87384) {
        return;
      }
      try {
        final bytes = base64.decode(pt[1]);
        if (bytes.isEmpty || bytes.length > 65536) return;
        final text = utf8.decode(bytes);
        if (!text.contains('\x00')) engine.onClipboardWrite?.call(text);
      } on FormatException {
        return;
      }
      return;
    }
    super.unknownOSC(ps, pt);
  }

  // xterm 4 的 CellAttr 占低 8 位。高位索引与单元格一起移动、重排、擦除；
  // 淘汰的索引不复用，避免旧文本指向新的链接。
  final extras = <int, _CellExtra>{};
  int _nextId = 0;
  int _linkId = 0;
  int _lastEnd = -1;
  int _lastColumn = 0;
  bool _joined = false;

  int _remember(_CellExtra extra) {
    if (_nextId >= 0xffffff) return 0;
    if (extras.length >= 4096) extras.remove(extras.keys.first);
    extras[++_nextId] = extra;
    return _nextId;
  }

  @override
  void writeChar(int char) {
    var width = terminalRuneWidth(char);
    if (width == 2 &&
        (viewWidth == 1 ||
            (!autoWrapMode && buffer.cursorX == viewWidth - 1))) {
      char = 0xfffd;
      width = 1;
    }
    final contiguous = _lastEnd == _parser.tokenBegin;
    _lastEnd = _parser.tokenEnd;
    final joined = _joined && contiguous;
    _joined = char == 0x200d;
    if (contiguous &&
        (width == 0 || joined || char >= 0x1f000) &&
        _lastColumn < buffer.currentLine.length) {
      final line = buffer.currentLine;
      final attrs = line.getAttributes(_lastColumn);
      final prev = extras[attrs >> 8];
      final base =
          prev?.grapheme ?? String.fromCharCode(line.getCodePoint(_lastColumn));
      final next = base + String.fromCharCode(char);
      if (next.length <= 64 && next.characters.length == 1) {
        final id = _remember((link: prev?.link, grapheme: next));
        line.setAttributes(_lastColumn, (attrs & 0xff) | (id << 8));
        return;
      }
    }
    if (width == 0) return;
    // 关闭自动换行的全屏程序可能反复覆盖最右列，清掉内核的待换行位置。
    if (!autoWrapMode && buffer.cursorX == viewWidth - 1) {
      buffer.setCursorX(viewWidth - 1);
    }
    // 宽字符必须整体换行，不能把占位列落在下一行。
    if (width == 2 &&
        viewWidth > 1 &&
        buffer.cursorX == viewWidth - 1 &&
        autoWrapMode) {
      buffer.index();
      buffer.setCursorX(0);
      buffer.currentLine.isWrapped = true;
    }
    final start = buffer.cursorX;
    final style = cursor.attrs;
    cursor.attrs = style | (_linkId << 8);
    super.writeChar(char);
    cursor.attrs = style;
    _lastColumn = buffer.cursorX < start ? 0 : start;
  }
}
