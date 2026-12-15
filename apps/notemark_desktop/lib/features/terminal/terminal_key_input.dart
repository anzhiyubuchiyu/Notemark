import 'dart:convert';

import 'package:flutter/services.dart';

/// 把 Flutter 按键翻译成 VT 终端的输入字节。
///
/// 普通可打印字符由终端的输入法连接（IME）送出，
/// 这样中文、拼音组字与粘贴都走同一条路径。这里只负责控制键、方向键、
/// 功能键与修饰键组合，序列遵循 xterm 约定。
abstract final class TerminalKeyEncoder {
  /// Windows 将 AltGr 表示为左 Ctrl 和右 Alt 的组合。
  static bool isAltGraph(HardwareKeyboard keyboard) =>
      keyboard.logicalKeysPressed.contains(LogicalKeyboardKey.altGraph) ||
      (keyboard.isControlPressed &&
          keyboard.physicalKeysPressed.contains(PhysicalKeyboardKey.altRight));

  /// 返回要写入终端的字节；返回 null 表示交给输入法处理（可打印字符）。
  static List<int>? encode(
    KeyEvent event, {
    required bool applicationCursorKeys,
  }) {
    if (event is KeyUpEvent) {
      return null;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (isAltGraph(keyboard)) {
      return null;
    }
    final bool control = keyboard.isControlPressed;
    final bool alt = keyboard.isAltPressed;
    final bool shift = keyboard.isShiftPressed;
    final LogicalKeyboardKey key = event.logicalKey;
    final String? character = event.character;

    String modified(String base, String code) {
      // xterm 修饰键参数：2=Shift、3=Alt、5=Ctrl；组合值按位或后加 1。
      int value = 1;
      if (shift) value += 1;
      if (alt) value += 2;
      if (control) value += 4;
      if (value == 1) {
        return base;
      }
      final String suffix = base.endsWith('~')
          ? '~'
          : base.substring(base.length - 1);
      return '\x1b[$code;${value.toString()}$suffix';
    }

    switch (key) {
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        return utf8.encode('\r');
      case LogicalKeyboardKey.backspace:
        return utf8.encode(control ? '\x08' : '\x7f');
      case LogicalKeyboardKey.tab:
        return utf8.encode(shift ? '\x1b[Z' : '\t');
      case LogicalKeyboardKey.escape:
        return utf8.encode('\x1b');
      case LogicalKeyboardKey.arrowUp:
        return utf8.encode(
          modified(applicationCursorKeys ? '\x1bOA' : '\x1b[A', '1'),
        );
      case LogicalKeyboardKey.arrowDown:
        return utf8.encode(
          modified(applicationCursorKeys ? '\x1bOB' : '\x1b[B', '1'),
        );
      case LogicalKeyboardKey.arrowRight:
        return utf8.encode(
          modified(applicationCursorKeys ? '\x1bOC' : '\x1b[C', '1'),
        );
      case LogicalKeyboardKey.arrowLeft:
        return utf8.encode(
          modified(applicationCursorKeys ? '\x1bOD' : '\x1b[D', '1'),
        );
      case LogicalKeyboardKey.home:
        return utf8.encode(modified('\x1b[H', '1'));
      case LogicalKeyboardKey.end:
        return utf8.encode(modified('\x1b[F', '1'));
      case LogicalKeyboardKey.insert:
        return utf8.encode(modified('\x1b[2~', '2'));
      case LogicalKeyboardKey.delete:
        return utf8.encode(modified('\x1b[3~', '3'));
      case LogicalKeyboardKey.pageUp:
        return utf8.encode(modified('\x1b[5~', '5'));
      case LogicalKeyboardKey.pageDown:
        return utf8.encode(modified('\x1b[6~', '6'));
      case LogicalKeyboardKey.f1:
        return utf8.encode(modified('\x1bOP', '1'));
      case LogicalKeyboardKey.f2:
        return utf8.encode(modified('\x1bOQ', '1'));
      case LogicalKeyboardKey.f3:
        return utf8.encode(modified('\x1bOR', '1'));
      case LogicalKeyboardKey.f4:
        return utf8.encode(modified('\x1bOS', '1'));
      case LogicalKeyboardKey.f5:
        return utf8.encode(modified('\x1b[15~', '15'));
      case LogicalKeyboardKey.f6:
        return utf8.encode(modified('\x1b[17~', '17'));
      case LogicalKeyboardKey.f7:
        return utf8.encode(modified('\x1b[18~', '18'));
      case LogicalKeyboardKey.f8:
        return utf8.encode(modified('\x1b[19~', '19'));
      case LogicalKeyboardKey.f9:
        return utf8.encode(modified('\x1b[20~', '20'));
      case LogicalKeyboardKey.f10:
        return utf8.encode(modified('\x1b[21~', '21'));
      case LogicalKeyboardKey.f11:
        return utf8.encode(modified('\x1b[23~', '23'));
      case LogicalKeyboardKey.f12:
        return utf8.encode(modified('\x1b[24~', '24'));
      default:
        break;
    }

    if (control) {
      final String? letter = _controlLetter(key);
      if (letter != null) {
        return <int>[letter.codeUnitAt(0) & 0x1F];
      }
      if (key == LogicalKeyboardKey.space) {
        return const <int>[0x00];
      }
      if (key == LogicalKeyboardKey.bracketLeft) {
        return const <int>[0x1B];
      }
      if (key == LogicalKeyboardKey.backslash) {
        return const <int>[0x1C];
      }
      if (key == LogicalKeyboardKey.bracketRight) {
        return const <int>[0x1D];
      }
      return null;
    }

    if (alt && character != null && character.isNotEmpty) {
      return <int>[...utf8.encode('\x1b'), ...utf8.encode(character)];
    }
    return null;
  }

  static String? _controlLetter(LogicalKeyboardKey key) {
    final String label = key.keyLabel.toLowerCase();
    if (label.length == 1) {
      final int code = label.codeUnitAt(0);
      if (code >= 0x61 && code <= 0x7A) {
        return label;
      }
    }
    return null;
  }
}
