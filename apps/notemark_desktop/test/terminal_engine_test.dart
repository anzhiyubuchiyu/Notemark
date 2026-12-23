import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/terminal/terminal_engine.dart';
import 'package:notemark_desktop/features/terminal/terminal_mouse.dart';

/// 终端引擎（xterm）在本项目里的行为约束。
///
/// 这里只断言会话与视图真正依赖的语义：颜色编码、光标与擦除、宽字符占列、
/// 回滚区、替代屏幕、查询回执、括号粘贴与跨块 UTF-8。更细的 VT 兼容性由上游
/// 实现负责，不在本仓库重复测试。
void main() {
  TerminalEngine engine({
    int columns = 20,
    int lines = 5,
    int maxScrollback = 100,
  }) => TerminalEngine(
    columns: columns,
    lines: lines,
    maxScrollback: maxScrollback,
  );

  void write(TerminalEngine engine, String text) =>
      engine.write(utf8.encode(text));

  String lineText(TerminalEngine engine, int row) =>
      engine.lineAt(engine.scrollbackLength + row).text;

  test('SGR 颜色与重置', () {
    final TerminalEngine e = engine();
    write(e, '\x1b[31mR\x1b[0mD');
    final TerminalLine line = e.lineAt(e.scrollbackLength);
    expect(TerminalColorKey.isPalette(line.foregroundAt(0)), isTrue);
    expect(TerminalColorKey.paletteIndex(line.foregroundAt(0)), 1);
    expect(TerminalColorKey.isDefault(line.foregroundAt(1)), isTrue);
    expect(line.text, 'RD');
  });

  test('256 色与真彩色', () {
    final TerminalEngine e = engine();
    write(e, '\x1b[38;5;196mA\x1b[48;2;1;2;3mB\x1b[0m');
    final TerminalLine line = e.lineAt(e.scrollbackLength);
    expect(TerminalColorKey.paletteIndex(line.foregroundAt(0)), 196);
    expect(TerminalColorKey.isRgb(line.backgroundAt(1)), isTrue);
    expect(TerminalColorKey.rgbValue(line.backgroundAt(1)), 0x010203);
  });

  test('光标定位与擦除', () {
    final TerminalEngine e = engine();
    write(e, 'abc\x1b[2;3Hxy');
    expect(lineText(e, 1), '  xy');
    write(e, '\x1b[K');
    expect(lineText(e, 1), '  xy');
    write(e, '\x1b[2J');
    expect(lineText(e, 0), '');
    expect(lineText(e, 1), '');
    write(e, '\x1b[5;5H中');
    expect(e.cursorRow, 4);
    expect(e.cursorColumn, 6);
    expect(lineText(e, 4), '    中');
  });

  test('自动换行与回滚区', () {
    final TerminalEngine e = engine(columns: 10, lines: 3);
    write(e, '123456789012345');
    expect(lineText(e, 0), '1234567890');
    expect(lineText(e, 1), '12345');
    write(e, '\r\n4\r\n5\r\n6');
    expect(e.scrollbackLength, greaterThan(0));
  });

  test('宽字符占两列', () {
    final TerminalEngine e = engine();
    write(e, '中A');
    final TerminalLine line = e.lineAt(e.scrollbackLength);
    expect(line.widthAt(0), 2);
    expect(line.widthAt(1), 0);
    expect(line.widthAt(2), 1);
    expect(line.text, '中A');
    expect(e.cursorColumn, 3);
    write(e, '\r\x1b[1X');
    // 擦掉第 0 列后宽字符连同它的占位列一起消失，只剩后面的 A。
    expect(lineText(e, 0).trim(), 'A');
  });

  test('回滚区与清屏保留回滚', () {
    final TerminalEngine e = engine(columns: 12, lines: 2);
    write(e, 'one\r\ntwo\r\nthree');
    expect(e.scrollbackLength, 1);
    expect(e.lineAt(0).text, 'one');
    e.clear();
    expect(e.scrollbackLength, 1);
    expect(lineText(e, 0), '');
  });

  test('清空回滚区不影响屏幕内容', () {
    final TerminalEngine e = engine(columns: 12, lines: 2);
    write(e, 'one\r\ntwo\r\nthree');
    expect(e.scrollbackLength, 1);
    e.clearScrollback();
    expect(e.scrollbackLength, 0);
    expect(lineText(e, 0), 'two');
  });

  test('替代屏幕进入与退出', () {
    final TerminalEngine e = engine();
    write(e, 'main');
    write(e, '\x1b[?1049h');
    expect(e.isAlternateScreen, isTrue);
    expect(lineText(e, 0), '');
    write(e, 'alt');
    expect(lineText(e, 0), 'alt');
    write(e, '\x1b[?1049l');
    expect(e.isAlternateScreen, isFalse);
    expect(lineText(e, 0), 'main');
  });

  test('设备状态查询与光标位置回执', () {
    final List<String> responses = <String>[];
    final TerminalEngine e = engine()
      ..onResponse = (String value) => responses.add(value);
    write(e, '\x1b[6n');
    expect(responses.last, '\x1b[1;1R');
    write(e, '\x1b[3;7H\x1b[6n');
    expect(responses.last, '\x1b[3;7R');
    write(e, '\x1b[c');
    expect(responses.last, '\x1b[?1;2c');
  });

  test('OSC 标题与括号粘贴模式', () {
    final TerminalEngine e = engine();
    e.write(<int>[...utf8.encode('\x1b]0;claude'), 0x07]);
    expect(e.title, 'claude');
    expect(e.bracketedPaste, isFalse);
    write(e, '\x1b[?2004h');
    expect(e.bracketedPaste, isTrue);
  });

  test('跨数据块的半个 UTF-8 字符不丢字', () {
    final TerminalEngine e = engine();
    final List<int> bytes = utf8.encode('中文');
    e.write(<int>[bytes[0], bytes[1]]);
    expect(lineText(e, 0), '');
    e.write(bytes.sublist(2));
    expect(lineText(e, 0), '中文');
  });

  test('插入与删除字符', () {
    final TerminalEngine e = engine();
    write(e, 'abcdef\x1b[1;3H\x1b[2@');
    expect(lineText(e, 0), 'ab  cdef');
    write(e, '\x1b[1;1H\x1b[2P');
    expect(lineText(e, 0), '  cdef');
  });

  test('插入行与删除行', () {
    final TerminalEngine e = engine(columns: 10, lines: 4);
    write(e, 'a\r\nb\r\nc\r\nd');
    write(e, '\x1b[2;1H\x1b[1L');
    expect(lineText(e, 0), 'a');
    expect(lineText(e, 1), '');
    expect(lineText(e, 2), 'b');
    write(e, '\x1b[2;1H\x1b[1M');
    expect(lineText(e, 1), 'b');
  });

  test('滚屏区内的换行只滚动区域', () {
    final TerminalEngine e = engine(columns: 10, lines: 4);
    write(e, 'a\r\nb\r\nc\r\nd');
    write(e, '\x1b[2;3r');
    write(e, '\x1b[3;1H\r\nx');
    expect(e.scrollbackLength, 0);
    expect(lineText(e, 0), 'a');
    // 区域第 1 行被滚出后只剩空白，原来的第 3 行上移。
    expect(lineText(e, 1), 'c');
    expect(lineText(e, 2), 'x');
    expect(lineText(e, 3), 'd');
  });

  test('CSI 参数按多位数字解析', () {
    final TerminalEngine e = engine(columns: 40, lines: 30);
    write(e, '\x1b[13;7Hx');
    expect(e.cursorRow, 12);
    expect(e.cursorColumn, 7);
    expect(lineText(e, 12), '      x');
  });

  test('plainText 保留列位置', () {
    final TerminalEngine e = engine(columns: 12, lines: 2);
    write(e, 'ab\x1b[5Gc');
    expect(e.plainText.split('\n').first, 'ab  c');
  });

  test('调整尺寸后列宽跟着变，光标不越界', () {
    final TerminalEngine e = engine(columns: 20, lines: 5);
    write(e, 'abcdefghij');
    e.resize(8, 3);
    expect(e.columns, 8);
    expect(e.lines, 3);
    expect(e.cursorColumn, lessThan(8));
    expect(e.cursorRow, lessThan(3));
  });

  test('同步帧对读屏和光标原子可见，跨块查询读取实时协议状态', () {
    final responses = <String>[];
    final e = engine()..onResponse = responses.add;
    write(e, '中A\x1b[?202');
    write(e, '6h\rB\x1b[?25l\x1b[6n\x1b[?2026\$p');
    expect(e.synchronized, isTrue);
    expect(lineText(e, 0), '中A');
    expect(e.cursorColumn, 3);
    expect(e.cursorVisible, isTrue);
    expect(responses, ['\x1b[1;2R', '\x1b[?2026;1\$y']);
    write(e, '\x1b[K\x1b[?2026l\x1b[?2026\$p');
    expect(e.synchronized, isFalse);
    expect(lineText(e, 0), 'B');
    expect(e.cursorVisible, isFalse);
    expect(responses.last, '\x1b[?2026;2\$y');
  });

  test('光标形状保留 CSI 中间空格，区分闪烁、稳定与其他 q 序列', () {
    final e = engine();
    write(e, '🙂\x1b[5 ');
    write(e, 'q');
    expect(e.cursorStyle, (shape: TerminalCursorShape.bar, blink: true));
    write(e, '\x1b[4 q\x1b[1q');
    expect(e.cursorStyle, (shape: TerminalCursorShape.underline, blink: false));
    write(e, '\x1b[ q');
    expect(e.cursorStyle.shape, TerminalCursorShape.block);
  });

  test('链接跟随宽字符、颜色变化、覆盖与擦除，拒绝非网页地址', () {
    final e = engine();
    const address = 'https://example.test/a;b?q=1';
    write(e, '\x1b]8;id=item;$address\x1b');
    write(e, '\\中\x1b[31mA\x1b]8;;\x07B');
    final line = e.lineAt(0);
    for (final column in [0, 1, 2]) {
      expect(line.linkAt(column).toString(), address);
    }
    expect(line.linkAt(3), isNull);
    write(e, '\rX\x1b[K');
    expect(e.lineAt(0).linkAt(0), isNull);
    expect(e.lineAt(0).linkAt(2), isNull);
    write(e, '\r\x1b]8;;file:///test\x07X');
    expect(e.lineAt(0).linkAt(0), isNull);
  });

  test('剪贴板只接受有效且有界的纯文本写入，查询不回传', () {
    final writes = <String>[];
    final responses = <String>[];
    final e = engine()
      ..onClipboardWrite = writes.add
      ..onResponse = responses.add;
    final encoded = base64.encode(utf8.encode('中文'));
    write(e, '\x1b]52;c;$encoded\x1b\\');
    for (final payload in ['?', '', 'bad!', '/w==', 'A' * 88000]) {
      write(e, '\x1b]52;c;$payload\x07');
    }
    write(e, '\x1b]52;s;$encoded\x07');
    expect(writes, ['中文']);
    expect(responses, isEmpty);
  });

  test('鼠标模式按视口一基坐标编码，移动和拖动分开处理', () {
    final e = engine(columns: 160);
    List<int>? report(TerminalMouseAction action, int button, [int x = 0]) =>
        terminalMouseReport(
          e,
          action: action,
          button: button,
          column: x,
          row: 0,
        );
    expect(report(TerminalMouseAction.press, 0), isNull);
    write(e, '\x1b[?1000h');
    expect(report(TerminalMouseAction.press, 0, 100), [
      27,
      91,
      77,
      32,
      133,
      33,
    ]);
    expect(report(TerminalMouseAction.move, 0), isNull);
    write(e, '\x1b[?1002;1006h');
    expect(report(TerminalMouseAction.move, 0), ascii.encode('\x1b[<32;1;1M'));
    expect(report(TerminalMouseAction.move, 3), isNull);
    expect(
      report(TerminalMouseAction.release, 0),
      ascii.encode('\x1b[<0;1;1m'),
    );
    expect(
      report(TerminalMouseAction.wheel, 64),
      ascii.encode('\x1b[<64;1;1M'),
    );
    write(e, '\x1b[?1003h');
    expect(report(TerminalMouseAction.move, 3), ascii.encode('\x1b[<35;1;1M'));
    expect(report(TerminalMouseAction.press, 0, 160), isNull);
  });

  test('自动折行连续复制，补白与显式换行保留行界，宽字符续列可起选', () {
    final e = engine(columns: 6)..conPtyPadding = true;
    write(e, '中abcd继续\r\nxy    next');
    expect(e.selectedText(0, 1, 3, 5), '中abcd继续\nxy\nnext');
    expect(e.selectedText(0, 1, 0, 1), '中');
  });

  test('中文在尾端整体换行时不复制预留空列，普通软换行保留真实空格', () {
    final e = engine(columns: 6);
    write(e, 'abcde中A');
    expect(e.selectedText(0, 0, 1, 2), 'abcde中A');
    e.resize(12, 5);
    expect(e.lineAt(0).text, 'abcde中A');
    e.resize(6, 5);
    expect(e.selectedText(0, 0, 1, 2), 'abcde中A');
    e.clear();
    write(e, 'abcd  继续');
    expect(e.selectedText(0, 0, 1, 3), 'abcd  继续');
  });

  test('关闭自动换行后反复刷新末列不滚屏，重新开启后可正常换行', () {
    final e = engine(columns: 5, lines: 2);
    write(e, '\x1b[?7labcdefg');
    expect(e.lineAt(0).text, 'abcdg');
    expect(e.cursorRow, 0);
    write(e, '中\x1b[?7h\r\n中文');
    expect(e.scrollbackLength, 0);
    expect(e.lineAt(1).text, '中文');
  });

  test('跨块字素和尾部宽字符不多占一列', () {
    final e = engine(columns: 6);
    for (final byte in utf8.encode('é👩‍💻ab中')) {
      e.write([byte]);
    }
    expect(e.lineAt(0).text, 'é👩‍💻ab');
    expect(e.lineAt(1).text, '中');
    expect(e.cursorColumn, 2);
  });

  test('环形回滚区到上限再重排、切换备用屏幕、清空时不串行', () {
    final e = engine(columns: 9, lines: 3, maxScrollback: 2);
    for (int i = 0; i < 50; i++) {
      write(e, 'row$i\r\n');
    }
    expect(e.scrollbackLength, 2);
    expect(e.lineAt(0).text, 'row46');
    e.resize(12, 3);
    expect(e.lineAt(3).text, 'row49');
    write(e, '\x1b[?1049hother\x1b[?1049l');
    expect(e.lineAt(3).text, 'row49');
    e.clearScrollback();
    e.resize(8, 5);
    expect(e.scrollbackLength, 0);
    expect(e.lineAt(1).text, 'row49');
  });

  test('输出来临时保留旧画面，回看行跨同步帧移动，淘汰后失效', () {
    final e = engine(columns: 8, lines: 2, maxScrollback: 2);
    write(e, 'A\r\nB\r\nC\r\nD');
    final b = e.lineAt(1);
    final d = e.lineAt(3);
    write(e, '\rX\x1b[?2026h\r\nE\r\nF');
    expect(d.text, 'D');
    expect(e.lineAt(3).text, 'X');
    expect(e.locate(b), 1);
    expect(e.locate(d), 3);
    write(e, '\x1b[?2026l');
    expect(e.locate(b), isNull);
    expect(e.locate(d), 1);
    final last = e.lineAt(3);
    e.clearScrollback();
    expect(e.locate(last), 1);
    write(e, '\r\nG');
    expect(e.locate(last), 1);
  });

  test('反复缩放不复活已重排的尾部，零历史和一列窗口不越界', () {
    final e = engine(columns: 12, lines: 4, maxScrollback: 0);
    write(e, 'abcdefgh');
    e.resize(5, 4);
    expect(e.selectedText(0, 0, 1, 4), 'abcdefgh');
    e.resize(12, 4);
    expect(e.lineAt(0).text, 'abcdefgh');
    e.resize(1, 2);
    write(e, '中abc中');
    expect(e.scrollbackLength, 0);
    expect(e.cursorColumn, 0);
    e.resize(10, 10);
    expect(e.scrollbackLength, 0);
    expect(e.lineAt(9).columns, 10);
  });

  test('退出和重连清理半个 UTF-8、未完成的转义以及连接级模式', () {
    final e = engine();
    write(e, '\x1b[?1004;1003;2004;2026h\x1b[?25l');
    e.write([0xe4]);
    e.finishOutput();
    expect(e.lineAt(0).text, '�');
    write(e, '\x1b[3');
    e.resetConnection();
    write(e, 'ABC');
    expect(e.lineAt(0).text, endsWith('ABC'));
    expect(
      e.synchronized || e.reportFocus || e.mouseTracking || e.bracketedPaste,
      isFalse,
    );
    expect(e.cursorVisible, isTrue);
  });

  test('ConPTY 不把焦点上报回写成 shell 输入', () {
    final e = engine()..conPtyPadding = true;
    write(e, '\x1b[?1004;1003h');
    expect(e.reportFocus, isFalse);

    final plain = engine();
    write(plain, '\x1b[?1004;1003h');
    expect(plain.reportFocus, isTrue);
  });

  test('响铃回调透传', () {
    int bells = 0;
    final TerminalEngine e = engine()..onBell = () => bells += 1;
    write(e, '\x07');
    expect(bells, 1);
  });
}
