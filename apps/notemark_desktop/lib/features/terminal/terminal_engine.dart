import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:xterm/core.dart';

part 'terminal_protocol.dart';

/// 单元格的属性位，与 xterm 引擎的编码一致。
///
/// 视图需要按属性快速筛选，用常量暴露以免在视图里出现魔法数字。
abstract final class TerminalAttribute {
  static const int bold = CellAttr.bold;
  static const int dim = CellAttr.faint;
  static const int italic = CellAttr.italic;
  static const int underline = CellAttr.underline;
  static const int blink = CellAttr.blink;
  static const int inverse = CellAttr.inverse;
  static const int hidden = CellAttr.invisible;
  static const int strikethrough = CellAttr.strikethrough;
}

/// 颜色键：默认色、命名/调色板色或 24 位真彩色。
///
/// 引擎把颜色压进单元格整数，颜色种类在最高两位：
/// `normal` 表示用主题默认色，`named`/`palette` 表示查色表，`rgb` 表示真彩色。
abstract final class TerminalColorKey {
  static const int defaultColor = 0;

  static bool isDefault(int key) =>
      key & CellColor.typeMask == CellColor.normal;

  static bool isPalette(int key) {
    final int type = key & CellColor.typeMask;
    return type == CellColor.named || type == CellColor.palette;
  }

  static bool isRgb(int key) => key & CellColor.typeMask == CellColor.rgb;

  static int paletteIndex(int key) => key & CellColor.valueMask;

  static int rgbValue(int key) => key & CellColor.valueMask;
}

/// 与缓冲区共用 xterm 的列宽表。探测行只读写一个单元格。
final BufferLine _widthProbe = BufferLine(1);
int terminalRuneWidth(int rune) {
  if (rune == 0) return 1;
  if (rune >= 32 && rune < 127) return 1;
  _widthProbe.setCodePoint(0, rune);
  return _widthProbe.getWidth(0);
}

enum TerminalCursorShape { block, underline, bar }

typedef TerminalCursorStyle = ({TerminalCursorShape shape, bool blink});
typedef _CellExtra = ({Uri? link, String? grapheme});

/// 由引擎解析器给出的响应回调签名：设备属性、光标位置等查询的回执。
typedef TerminalResponseHandler = void Function(String response);

/// 增量解码与协议适配。同步刷新期间查询回执读取实时缓冲，视图读取稳定画面。
class TerminalEngine {
  TerminalEngine({
    required int columns,
    required int lines,
    this.maxScrollback = 1200,
    this.onResponse,
    this.onBell,
    this.onSyncChanged,
    this.onClipboardWrite,
  }) {
    _terminal = _EngineTerminal(
      engine: this,
      maxLines: math.max(24, maxScrollback + lines.clamp(1, 500)),
      platform: TerminalTargetPlatform.windows,
      onBell: _handleBell,
      onTitleChange: _handleTitle,
      onOutput: _handleOutput,
    );
    _resize(columns.clamp(1, 1000), lines.clamp(1, 500));
  }

  final int maxScrollback;

  /// 是否由 ConPTY 后端驱动。
  ///
  /// ConPTY 启动时会无条件请求焦点上报（DECSET 1004），但它不会把宿主回写的
  /// 焦点事件还原成控制台输入事件。向输入流写 `ESC[I` / `ESC[O` 会被 shell
  /// 当成普通字符，切换界面时就在提示符后留下 `^[[I^[[O`。
  bool conPty = false;

  /// ConPTY 会用空格涂满行尾；读取整行时据此裁掉补白。
  bool get conPtyPadding => conPty;
  set conPtyPadding(bool value) => conPty = value;

  /// 查询回执（设备属性、光标位置）需要写回输入流。
  TerminalResponseHandler? onResponse;

  /// 响铃。
  void Function()? onBell;

  final void Function(bool enabled)? onSyncChanged;
  void Function(String text)? onClipboardWrite;
  late final _EngineTerminal _terminal;
  final StringBuffer _decoded = StringBuffer();
  late ByteConversionSink _decoder = _newDecoder();

  ByteConversionSink _newDecoder() =>
      StringConversionSink.fromStringSink(_decoded).asUtf8Sink(true);

  bool _synchronized = false;
  bool get synchronized => _synchronized;
  ({
    int row,
    int column,
    bool visible,
    bool alternate,
    int history,
    TerminalCursorStyle style,
    List<BufferLine> sources,
    List<BufferLine> rows,
  })?
  _frozen;

  static BufferLine _copyLine(BufferLine line) {
    final copy = BufferLine(line.length, isWrapped: line.isWrapped);
    copy.data.setRange(0, copy.data.length, line.data);
    return copy;
  }

  /// 历史行在滚动时整体移出缓冲，只有活动屏幕的单元格需要复制。
  void _sync(bool enabled) {
    if (_synchronized == enabled) return;
    _synchronized = enabled;
    if (enabled) {
      // 新的开始序列意味着上一帧已完整，即使 16ms 合并窗口还未结束。
      _frozen = null;
      final int history = scrollbackLength;
      final buffer = _terminal.buffer;
      _frozen = (
        row: cursorRow,
        column: cursorColumn,
        visible: cursorVisible,
        history: history,
        style: cursorStyle,
        alternate: isAlternateScreen,
        sources: buffer.lines.toList(),
        rows: List<BufferLine>.generate(
          lines,
          (i) => _copyLine(buffer.lines[history + i]),
          growable: false,
        ),
      );
      invalidateView();
    }
    // 会话在合并本帧的末尾输出后发布。单独使用的引擎立即发布。
    if (!enabled && onSyncChanged == null) publishFrame();
    onSyncChanged?.call(enabled);
  }

  void publishFrame() {
    _synchronized = false;
    if (_frozen == null) return;
    _frozen = null;
    invalidateView();
  }

  /// 进程退出时结束增量解码，尾部残片不会进入下一个进程。
  void finishOutput() {
    _decoder.close();
    _flushDecoded();
    _decoder = _newDecoder();
    publishFrame();
  }

  void resetConnection() {
    finishOutput();
    _terminal.resetProtocol();
    invalidateView();
  }

  /// 最近的窗口标题，由 OSC 0/2 设置。
  String? _title;

  /// 视图每帧读取的行视图缓存，行内容变化时整体失效。
  final Map<int, TerminalLine> _lineCache = <int, TerminalLine>{};

  int _revision = 0;
  int get revision => _revision;

  // 清屏只改变最新窗口的读取边界，用户滚动和显式分页仍可回看旧行。
  int _clearGeneration = 0;
  TerminalLine? _clearStart;
  int get clearGeneration => _clearGeneration;
  int get windowStart =>
      isAlternateScreen || _clearStart == null ? 0 : locate(_clearStart!) ?? 0;

  void _recordClear() {
    _clearGeneration++;
    if (_terminal.buffer == _terminal.altBuffer) return;
    final buffer = _terminal.mainBuffer;
    final first = buffer.lines[buffer.scrollBack];
    _clearStart = TerminalLine._(
      first,
      first,
      buffer.scrollBack,
      _terminal.extras,
    );
  }

  Terminal get terminal => _terminal;

  int get columns => _terminal.viewWidth;

  int get lines => _terminal.viewHeight;

  /// 光标所在行（视口内，0 起）。
  int get cursorRow => _frozen?.row ?? _terminal.buffer.cursorY;

  /// 光标所在列（0 起）。
  int get cursorColumn => _frozen?.column ?? _terminal.buffer.cursorX;

  bool get cursorVisible => _frozen?.visible ?? _terminal.cursorVisibleMode;

  TerminalCursorStyle get cursorStyle =>
      _frozen?.style ?? _terminal.cursorStyle;

  /// 当前程序是否请求焦点上报。
  ///
  /// 只在全屏或鼠标跟踪的交互界面里回写：普通 shell 提示符会把
  /// `ESC[I` / `ESC[O` 当成普通字符留在输入行；ConPTY 启动时还会无条件
  /// 打开 DECSET 1004，它的焦点回写同样会泄漏成 shell 输入。
  bool get reportFocus =>
      _terminal.reportFocusMode &&
      !conPty &&
      (isAlternateScreen || mouseTracking);
  bool get mouseTracking => _terminal.mouseMode != MouseMode.none;

  bool get autoWrap => _terminal.autoWrapMode;

  bool get applicationCursorKeys => _terminal.cursorKeysMode;

  bool get bracketedPaste => _terminal.bracketedPasteMode;

  bool get isAlternateScreen =>
      _frozen?.alternate ?? _terminal.isUsingAltBuffer;

  /// 回滚区行数。
  int get scrollbackLength {
    final int value = _frozen?.history ?? _terminal.buffer.scrollBack;
    return value < 0 ? 0 : value;
  }

  String? get title => _title;

  /// 屏幕与回滚区的纯文本（复制、导出用），行尾空白已裁掉。
  String get plainText {
    final buffer = StringBuffer();
    for (int index = 0; index < scrollbackLength + lines; index++) {
      buffer.writeln(lineAt(index).text);
    }
    return buffer.toString();
  }

  /// 全缓冲区（含回滚区）的第 [index] 行。
  TerminalLine lineAt(int index) {
    final int total = scrollbackLength + lines;
    if (index < 0 || index >= total) {
      return const TerminalLine.empty();
    }
    return _lineCache.putIfAbsent(index, () {
      final source = _sourceAt(index);
      final row = index - scrollbackLength;
      // 可视行可能在下一次刷新通知之前被原地覆盖。绘制、复制和语义读取同一份快照。
      final cells = row < 0 ? source : _frozen?.rows[row] ?? _copyLine(source);
      return TerminalLine._(cells, source, index, _terminal.extras);
    });
  }

  BufferLine _sourceAt(int index) =>
      _frozen?.sources[index] ?? _terminal.buffer.lines[index];

  /// 找到回看或选区对应的原行。满环滚动、清空历史后验证身份，避免指向替换它的新行。
  int? locate(TerminalLine line) {
    final source = line._source;
    if (source == null) return null;
    final count = scrollbackLength + lines;
    bool matches(int i) =>
        i >= 0 && i < count && identical(_sourceAt(i), source);
    if (matches(line.index)) return line.index;
    if (source.attached && matches(source.index)) return source.index;
    // trimStart 不更新旧行的索引，同步帧的行也可能已从实时缓冲区移出。
    if (source.attached || _frozen != null) {
      for (int i = 0; i < count; i++) {
        if (matches(i)) return i;
      }
    }
    return null;
  }

  void invalidateView() {
    _lineCache.clear();
    _revision++;
  }

  /// 仅在完整字符到达时交给解析器，保留跨块的 UTF-8 序列。
  String write(List<int> bytes) {
    _decoder.add(bytes);
    return _flushDecoded();
  }

  String _flushDecoded() {
    if (_decoded.isEmpty) return '';
    final String text = _decoded.toString();
    _decoded.clear();
    _terminal.write(text);
    if (_frozen == null) invalidateView();
    return text;
  }

  /// 区间按终端列取值，左右端点都包含。软换行与显式换行分别处理。
  String selectedText(
    int startRow,
    int startColumn,
    int endRow,
    int endColumn,
  ) {
    final result = StringBuffer();
    final int last = endRow.clamp(0, scrollbackLength + lines - 1);
    for (int i = startRow.clamp(0, last); i <= last; i++) {
      final line = lineAt(i);
      final from = i == startRow ? startColumn : 0;
      final to = i == last ? endColumn + 1 : line.columns;
      final nextWrapped = i < last && lineAt(i + 1).isWrapped;
      // ConPTY 可能用空格涂满行尾。整段补白不应将下一条命令拼到本行。
      final padded = conPtyPadding && line.hasTrailingPadding;
      result.write(line.slice(from, to, trim: !nextWrapped || padded));
      if (i < last && (!nextWrapped || padded)) result.writeln();
    }
    return result.toString();
  }

  void resize(int columns, int lines) {
    final int nextColumns = columns.clamp(1, 1000);
    final int nextLines = lines.clamp(1, 500);
    if (nextColumns == this.columns && nextLines == this.lines) {
      return;
    }
    publishFrame();
    _resize(nextColumns, nextLines);
    invalidateView();
  }

  // xterm 的容量包含可视行。环形缓冲区满后起点可能不为零，
  // 重排前规整到零，避免 replaceWith 按旧起点写入再从零开始读取。
  void _resize(int width, int height) {
    final capacity = math.max(maxScrollback, 0) + height;
    final buffer = _terminal.mainBuffer;
    final main = buffer.lines;
    final alt = _terminal.altBuffer.lines;
    final reflow = width != columns && width > 1;
    final history = buffer.scrollBack;
    final anchor = reflow
        ? buffer.currentLine.createAnchor(buffer.cursorX)
        : null;
    if (reflow) {
      // 同值赋值会被上游跳过。为重排临时预留一屏，避免未使用的空行挤走正文。
      main.maxLength = math.max(main.maxLength + 1, capacity + height);
    } else if (main.maxLength < capacity) {
      main.maxLength = capacity;
    }
    if (alt.maxLength < height) alt.maxLength = height;
    if (width > columns) {
      // BufferLine 缩短时保留底层存储。再次扩展前丢弃旧尾部，避免重排出重复文字。
      for (final buffer in [main, alt]) {
        buffer.forEach((line) {
          final old = line.length;
          line.resize(width);
          for (int col = old; col < width; col++) {
            line.resetCell(col);
          }
        });
      }
    }
    _terminal.reflowEnabled = width > 1;
    try {
      _terminal.resize(width, height);
      if (anchor != null && anchor.attached) {
        while (main.length > history + height && main.length > anchor.y + 1) {
          final last = main[main.length - 1];
          if (last.isWrapped || last.getTrimmedLength(width) != 0) break;
          main.pop();
        }
        buffer.setCursor(anchor.x, anchor.y - buffer.scrollBack);
        if (anchor.x == width) buffer.cursorGoForward();
      }
    } finally {
      anchor?.dispose();
    }
    if (main.length > capacity) main.trimStart(main.length - capacity);
    if (main.maxLength != capacity) main.maxLength = capacity;
  }

  /// 清空屏幕并把光标移到左上角，默认保留回滚区。
  void clear({bool includeScrollback = false}) {
    publishFrame();
    if (includeScrollback) {
      _terminal.buffer.clear();
    } else {
      _terminal.buffer.eraseDisplay();
    }
    _terminal.buffer.setCursor(0, 0);
    _recordClear();
    invalidateView();
  }

  void clearScrollback() {
    publishFrame();
    _terminal.buffer.clearScrollback();
    invalidateView();
  }

  /// 用户输入的文本直接写进引擎的输出流（可打印字符与输入法上屏）。
  void textInput(String text) => _terminal.textInput(text);

  /// 粘贴：启用括号粘贴模式时引擎自动用 200~/201~ 包裹。
  void paste(String text) => _terminal.paste(text);

  void _handleOutput(String data) => onResponse?.call(data);

  void _handleBell() => onBell?.call();

  void _handleTitle(String title) => _title = title;
}

/// 一行单元格的只读视图。
///
/// 按列读取单元格及其显示属性。
class TerminalLine {
  TerminalLine._(this._line, this._source, this.index, this._extras);

  const TerminalLine.empty()
    : _line = null,
      _source = null,
      _extras = const {},
      index = -1;

  final BufferLine? _line;
  final BufferLine? _source;
  final Map<int, _CellExtra> _extras;
  bool get isWrapped => _line?.isWrapped ?? false;

  /// 只比较绘制内容，光标移动和其他行的刷新不必重画此行。
  bool sameCells(TerminalLine other) =>
      identical(this, other) ||
      (columns == other.columns && listEquals(_line?.data, other._line?.data));

  _CellExtra? _extra(int column) {
    final id = (_line?.getAttributes(column) ?? 0) >> 8;
    return id == 0 ? null : _extras[id];
  }

  Uri? linkAt(int column) => column < 0 || column >= columns
      ? null
      : _extra(isContinuation(column) ? column - 1 : column)?.link;

  String glyphAt(int column) {
    final rune = runeAt(column);
    if (rune == 0) return ' ';
    return _extra(column)?.grapheme ?? String.fromCharCode(rune);
  }

  final int index;

  int get columns => _line?.length ?? 0;

  bool get isBlank {
    final BufferLine? line = _line;
    if (line == null) {
      return true;
    }
    for (int column = 0; column < line.length; column += 1) {
      if (line.getCodePoint(column) != 0 ||
          line.getBackground(column) & CellColor.typeMask != CellColor.normal) {
        return false;
      }
    }
    return true;
  }

  int runeAt(int column) {
    final BufferLine? line = _line;
    if (line == null || column < 0 || column >= line.length) {
      return 0;
    }
    return line.getCodePoint(column);
  }

  int widthAt(int column) {
    final BufferLine? line = _line;
    if (line == null || column < 0 || column >= line.length) {
      return 1;
    }
    return line.getWidth(column);
  }

  /// 该列是否是前一列宽字符的占位列。
  ///
  /// 引擎把空单元格与宽字符的续列编成同一组值（content=0、width=0），单看一列
  /// 无法区分；只能由「前一列宽度为 2」判定，否则绘制与复制会把续列当成空格，
  /// 中文之间的列数就会翻倍。
  bool isContinuation(int column) => column > 0 && widthAt(column - 1) == 2;

  int foregroundAt(int column) {
    final BufferLine? line = _line;
    if (line == null || column < 0 || column >= line.length) {
      return 0;
    }
    return line.getForeground(column);
  }

  int backgroundAt(int column) {
    final BufferLine? line = _line;
    if (line == null || column < 0 || column >= line.length) {
      return 0;
    }
    return line.getBackground(column);
  }

  int attributesAt(int column) {
    final BufferLine? line = _line;
    if (line == null || column < 0 || column >= line.length) {
      return 0;
    }
    return line.getAttributes(column) & 0xff;
  }

  String get text => slice(0, columns);

  bool get hasTrailingPadding =>
      columns >= 2 &&
      runeAt(columns - 1) == 0x20 &&
      runeAt(columns - 2) == 0x20;

  String slice(int start, int end, {bool trim = true}) {
    int from = start.clamp(0, columns);
    if (from < columns && isContinuation(from)) from--;
    int to = end.clamp(from, columns);
    // 宽字符在行尾放不下时，预留的空列没有实际字符，软换行也应跳过。
    if (to == columns) {
      while (to > from &&
          !isContinuation(to - 1) &&
          (runeAt(to - 1) == 0 || (trim && runeAt(to - 1) == 0x20))) {
        to--;
      }
    }
    final buffer = StringBuffer();
    for (int col = from; col < to; col++) {
      if (isContinuation(col)) continue;
      final grapheme = _extra(col)?.grapheme;
      if (grapheme != null) {
        buffer.write(grapheme);
      } else {
        final rune = runeAt(col);
        buffer.writeCharCode(rune == 0 ? 0x20 : rune);
      }
    }
    return buffer.toString();
  }
}
