import 'dart:convert';

import 'package:xterm/core.dart' show MouseMode, MouseReportMode;

import 'terminal_engine.dart';

enum TerminalMouseAction { press, release, move, wheel }

/// xterm 4 只提供按下和释放的接口。这里按终端协商的模式编码整套鼠标事件，
/// 普通模式的坐标直接写单字节，不能再次经 UTF-8 编码。
List<int>? terminalMouseReport(
  TerminalEngine screen, {
  required TerminalMouseAction action,
  required int button,
  required int column,
  required int row,
  bool alt = false,
  bool control = false,
}) {
  final mode = screen.terminal.mouseMode;
  if (mode == MouseMode.none ||
      (mode == MouseMode.clickOnly && action != TerminalMouseAction.press) ||
      column < 0 ||
      row < 0 ||
      column >= screen.columns ||
      row >= screen.lines) {
    return null;
  }
  if (action == TerminalMouseAction.move &&
      mode != MouseMode.upDownScrollMove &&
      !(mode == MouseMode.upDownScrollDrag && button != 3)) {
    return null;
  }
  final x = column + 1;
  final y = row + 1;
  final flags =
      (alt ? 8 : 0) |
      (control ? 16 : 0) |
      (action == TerminalMouseAction.move ? 32 : 0);
  final release = action == TerminalMouseAction.release;
  final code = (release ? 3 : button) | flags;
  switch (screen.terminal.mouseReportMode) {
    case MouseReportMode.sgr:
      return ascii.encode(
        '\x1b[<${button | flags};$x;$y${release ? 'm' : 'M'}',
      );
    case MouseReportMode.urxvt:
      return ascii.encode('\x1b[${code + 32};$x;${y}M');
    case MouseReportMode.normal:
      if (x > 223 || y > 223) return null;
      return [27, 91, 77, code + 32, x + 32, y + 32];
    case MouseReportMode.utf:
      if (x > 2015 || y > 2015) return null;
      return utf8.encode(
        String.fromCharCodes([27, 91, 77, code + 32, x + 32, y + 32]),
      );
  }
}
