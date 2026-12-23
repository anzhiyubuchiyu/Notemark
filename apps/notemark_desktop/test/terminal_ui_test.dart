import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_task_tree.dart';
import 'package:notemark_desktop/features/terminal/ssh_connection_dialog.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_ime_client.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_page.dart';
import 'package:notemark_desktop/features/terminal/terminal_page_session_list.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_navigation_pane.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';
import 'package:notemark_desktop/features/terminal/terminal_view.dart';

/// 终端页与 SSH 对话框的界面回归，并把关键画面渲染到 dshtmp 供人工核对。
void main() {
  final GlobalKey boundaryKey = GlobalKey();
  final Directory output = Directory('../../dshtmp/terminal_visual');

  setUpAll(() async {
    output.createSync(recursive: true);
    await _loadFont('packages/notemark_design_system/NotoSansSC', <String>[
      '../../packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
      '../../packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
    ]);
    final String? mono = <String>[
      r'C:\Windows\Fonts\consola.ttf',
      r'C:\Windows\Fonts\CascadiaMono.ttf',
    ].where((String path) => File(path).existsSync()).firstOrNull;
    if (mono != null) {
      await _loadFont('Cascadia Mono', <String>[mono]);
    }
  });

  Widget harness(Widget home) {
    return ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: NotemarkTheme.dark(),
        builder: (BuildContext context, Widget? child) =>
            RepaintBoundary(key: boundaryKey, child: child),
        home: home,
      ),
    );
  }

  Future<void> pumpSurface(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const ui.Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(home));
    await tester.pump(const Duration(milliseconds: 120));
  }

  Future<void> capture(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage(pixelRatio: 1);
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      File('${output.path}/$name').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  List<MethodCall> recordChannel(WidgetTester tester, MethodChannel channel) {
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return calls;
  }

  Rect markedRect(List<MethodCall> calls) {
    final args =
        calls
                .lastWhere(
                  (call) => call.method == 'TextInput.setMarkedTextRect',
                )
                .arguments
            as Map;
    return Rect.fromLTWH(args['x'], args['y'], args['width'], args['height']);
  }

  testWidgets('只读查看保留后台终端尺寸，窄窗口可横向查看，接管后适应视口', (tester) async {
    final session = _RecordingSession()
      ..promoteToBackground(spaceId: 's', conversationId: 'c')
      ..output('prompt');
    addTearDown(session.dispose);
    await pumpSurface(
      tester,
      Scaffold(
        body: SizedBox(
          width: 260,
          height: 140,
          child: TerminalView(session: session),
        ),
      ),
    );
    await tester.pump();
    expect((session.columns, session.lines), (80, 24));
    final vertical = tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(vertical.offset, 0, reason: '底部的空行不应把提示符挤出可视范围');
    final horizontal = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(horizontal.scrollDirection, Axis.horizontal);
    expect(horizontal.controller!.position.maxScrollExtent, greaterThan(0));
    horizontal.controller!.jumpTo(80);
    await tester.pump();
    expect(horizontal.controller!.offset, 80);
    expect((session.columns, session.lines), (80, 24));
    session.markUserControl();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(session.columns, lessThan(80));
    expect(session.lines, lessThan(24));
    expect(find.byType(SingleChildScrollView), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('AI 终端的只读视图可选中复制，显式接管才连接输入法并上报焦点', (tester) async {
    final session = _RecordingSession()
      ..promoteToBackground(spaceId: 's', conversationId: 'c');
    session.output('abc\x1b[?1004;1003;1006h');
    final clipboard = recordChannel(tester, SystemChannels.platform);
    await pumpSurface(
      tester,
      ProviderScope(
        overrides: [
          terminalSessionsProvider.overrideWith(() => _TestSessions(session)),
        ],
        child: const Scaffold(
          body: SizedBox(width: 310, child: TerminalPage()),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('只读'), findsOneWidget);
    final TerminalImeClientState ime = tester.state(
      find.byType(TerminalImeClient),
    );
    expect(ime.hasInputConnection, isFalse);
    final start =
        tester.getTopLeft(find.byType(TerminalView)) + const Offset(11, 14);
    final mouse = await tester.startGesture(
      start,
      kind: ui.PointerDeviceKind.mouse,
    );
    await mouse.moveTo(start + const Offset(55, 0));
    await mouse.up();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(
      clipboard
          .where((call) => call.method == 'Clipboard.setData')
          .single
          .arguments['text']
          .trim(),
      'abc',
    );
    expect(session.bytes, isEmpty);
    expect(session.agentControlled, isTrue);
    await tester.tap(find.byKey(const ValueKey('terminal-take-over')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    expect(session.userControlled, isTrue);
    expect(find.textContaining('AI 可查看'), findsOneWidget);
    await tester.tap(find.byTooltip('断开 AI 关联'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(session.isAgentOwned, isFalse);
    expect(find.textContaining('用户独立控制'), findsOneWidget);
    expect(find.byTooltip('断开 AI 关联'), findsNothing);
    expect(ime.hasInputConnection, isTrue);
    expect(ascii.decode(session.bytes), '\x1b[I');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(session.bytes.last, 13);
    ime.updateEditingValue(
      const TextEditingValue(
        text: '中文',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    expect(session.textBuffer.toString(), '中文');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(ascii.decode(session.bytes), endsWith('\x1b[O'));
    session.dispose();
  });

  testWidgets('ConPTY 终端切换可见性时不会把焦点序列写进 shell 输入', (tester) async {
    final session = _RecordingSession()..screen.conPtyPadding = true;
    session.output('\x1b[?1004;1003h');
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump();
    expect(session.bytes, isEmpty);

    await tester.pumpWidget(
      harness(Scaffold(body: TerminalView(session: session, selected: false))),
    );
    await tester.pump();
    expect(session.bytes, isEmpty);

    await tester.pumpWidget(
      harness(Scaffold(body: TerminalView(session: session))),
    );
    await tester.pump();
    expect(session.bytes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('组字光标按选区移动，TUI 重绘期间锁定候选窗，组字按键与 AltGr 不泄漏', (tester) async {
    final calls = recordChannel(tester, SystemChannels.textInput);
    final session = _RecordingSession();
    session.output('\x1b[?25l\x1b[6;8H\x1b[7m \x1b[0m\x1b[H');
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump();
    final TerminalImeClientState ime = tester.state(
      find.byType(TerminalImeClient),
    );
    final start = markedRect(calls);
    expect(start.left, closeTo(start.width * 7, 0.01));
    expect(start.top, closeTo(start.height * 5, 0.01));
    TextEditingValue composing(int offset) => TextEditingValue(
      text: '已nihao中',
      selection: TextSelection.collapsed(offset: offset),
      composing: const TextRange(start: 1, end: 7),
    );
    ime.updateEditingValue(composing(6));
    await tester.pump();
    final right = markedRect(calls);
    expect(right.left, closeTo(start.left + start.width * 5, 0.01));
    ime.updateEditingValue(composing(3));
    await tester.pump();
    final left = markedRect(calls);
    expect(right.left - left.left, closeTo(3 * start.width, 0.01));
    session.output('\x1b[?2026h\x1b[2J\x1b[H\x1b[?2026l');
    await tester.pump(const Duration(milliseconds: 18));
    expect(markedRect(calls), left);
    ime.updateEditingValue(composing(7));
    await tester.pump();
    expect(markedRect(calls).left, closeTo(right.left + start.width * 2, 0.01));
    for (final key in [
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.backspace,
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.space,
    ]) {
      await tester.sendKeyEvent(key);
    }
    expect(session.bytes, isEmpty);
    expect(session.textBuffer.toString(), '已');
    const commit = TextEditingValue(
      text: '已你好中',
      selection: TextSelection.collapsed(offset: 4),
    );
    ime.updateEditingValue(commit);
    ime.updateEditingValue(commit);
    await tester.pump();
    expect(session.textBuffer.toString(), '已你好中');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(session.bytes, isEmpty);
    session.setInputOptions(mode: TerminalImeMode.fixed);
    await tester.pump();
    expect(markedRect(calls).bottom, closeTo(880, 0.01));
    ime.updateEditingValue(
      const TextEditingValue(text: '', composing: TextRange.collapsed(0)),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(session.bytes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('二十个汉字后的背景色位于第 40 列，与输入光标共用单元格宽度', (tester) async {
    final calls = recordChannel(tester, SystemChannels.textInput);
    final session = _RecordingSession();
    session.output('中' * 20 + '\x1b[48;2;250;10;50m \x1b[0m');
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump();
    final caret = markedRect(calls);
    expect(caret.left, closeTo(41 * caret.width, 0.01));
    await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final pixels = (await image.toByteData())!;
      int sample(int col) {
        final x = (10 + (col + 0.5) * caret.width).floor();
        return pixels.getUint32((image.width * 11 + x) * 4);
      }

      expect(sample(40), 0xfa0a32ff);
      expect(sample(39), isNot(0xfa0a32ff));
      expect(sample(41), isNot(0xfa0a32ff));
      image.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('鼠标跟随 TUI 协议上报，Shift 拖选和 Ctrl 点击链接保留本地处理', (tester) async {
    final session = _RecordingSession();
    final links = <Uri>[];
    session.output(
      '\x1b]8;;https://example.test/path\x07链接\x1b]8;;\x07\x1b[?1003;1006h',
    );
    final calls = recordChannel(tester, SystemChannels.textInput);
    await pumpSurface(
      tester,
      Scaffold(
        body: TerminalView(
          session: session,
          onOpenLink: (link) async => links.add(link),
        ),
      ),
    );
    await tester.pump();
    final size = markedRect(calls);
    Offset cell(int x, int y) =>
        Offset(10 + (x + 0.5) * size.width, 10 + (y + 0.5) * size.height);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: cell(0, 0));
    await mouse.moveTo(cell(2, 1));
    await mouse.down(cell(2, 1));
    await mouse.moveTo(cell(4, 2));
    await mouse.up();
    await tester.sendEventToBinding(
      PointerScrollEvent(
        kind: ui.PointerDeviceKind.mouse,
        position: cell(4, 2),
        scrollDelta: const Offset(0, -16),
      ),
    );
    expect(
      ascii.decode(session.bytes),
      '\x1b[<35;3;2M\x1b[<0;3;2M\x1b[<32;5;3M\x1b[<0;5;3m\x1b[<64;5;3M',
    );
    session.bytes.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.down(cell(0, 0));
    await mouse.moveTo(cell(3, 0));
    await mouse.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await mouse.down(cell(1, 0));
    await mouse.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(links.single.toString(), 'https://example.test/path');
    expect(session.bytes, isEmpty);
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('剪贴板默认拒绝，只有授权且聚焦的可写终端可以写入，隐藏时撤销输入连接', (tester) async {
    final session = _RecordingSession();
    final calls = recordChannel(tester, SystemChannels.platform);
    Widget view(bool selected) => Scaffold(
      body: TerminalView(session: session, selected: selected),
    );
    await pumpSurface(tester, view(true));
    await tester.pump();
    final TerminalImeClientState ime = tester.state(
      find.byType(TerminalImeClient),
    );
    final data = base64.encode(utf8.encode('已复制'));
    final write = '\x1b]52;c;$data\x07';
    session.output(write);
    expect(calls.where((call) => call.method == 'Clipboard.setData'), isEmpty);
    session.setInputOptions(clipboard: true);
    await tester.pump();
    session.output(write);
    await tester.pump();
    expect(
      calls
          .where((call) => call.method == 'Clipboard.setData')
          .single
          .arguments['text'],
      '已复制',
    );
    ime.updateEditingValue(
      const TextEditingValue(
        text: 'zhong',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pumpWidget(harness(view(false)));
    expect(ime.hasInputConnection, isFalse);
    session.output(write);
    ime.updateEditingValue(
      const TextEditingValue(
        text: '中',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    expect(session.textBuffer.toString(), isEmpty);
    await tester.pumpWidget(harness(view(true)));
    await tester.pump();
    expect(ime.hasInputConnection, isTrue);
    expect(ime.isComposing, isFalse);
    expect(
      calls.where((call) => call.method == 'Clipboard.setData'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('回滚写满后上翻、拖选、继续刷屏仍能复制原行，清屏后恢复跟随', (tester) async {
    final session = _RecordingSession();
    final calls = recordChannel(tester, SystemChannels.platform);
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump();
    final list = tester.widget<ListView>(find.byType(ListView));
    final scroll = list.controller!;
    final height = list.itemExtent!;
    session.output(List.generate(1400, (i) => 'row$i\r\n').join());
    await tester.pump();
    await tester.pump();
    expect(session.screen.scrollbackLength, session.screen.maxScrollback);
    expect(scroll.offset, scroll.position.maxScrollExtent);
    scroll.jumpTo(100 * height);
    await tester.pump();
    final expected = session.screen.lineAt(100).text;
    final mouse = await tester.startGesture(
      const Offset(11, 14),
      kind: ui.PointerDeviceKind.mouse,
    );
    await mouse.moveTo(const Offset(100, 14));
    await mouse.up();
    await tester.pump();
    session.output('more\r\n' * 20);
    await tester.pump();
    expect(scroll.offset, closeTo(80 * height, 0.1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.insert);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(
      calls
          .where((call) => call.method == 'Clipboard.setData')
          .single
          .arguments['text']
          .trim(),
      expected,
    );
    session.output('more\r\n' * 110);
    await tester.pump();
    expect(scroll.offset, 0);
    session.clearScreen();
    await tester.pump();
    session.output('new\r\n' * 100);
    await tester.pump();
    await tester.pump();
    expect(scroll.offset, scroll.position.maxScrollExtent);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('切换会话后丢弃迟到的粘贴和组字回调，新会话从空输入状态开始', (tester) async {
    final first = _RecordingSession();
    final second = _RecordingSession();
    final pending = Completer<Map<String, String>>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return pending.future;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await pumpSurface(tester, Scaffold(body: TerminalView(session: first)));
    await tester.pump();
    final TerminalImeClientState old = tester.state(
      find.byType(TerminalImeClient),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.insert);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    old.updateEditingValue(
      const TextEditingValue(
        text: 'pin',
        composing: TextRange(start: 0, end: 3),
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      harness(Scaffold(body: TerminalView(session: second))),
    );
    await tester.pump();
    pending.complete({'text': '迟到'});
    await tester.pump();
    expect(old.mounted, isFalse);
    final TerminalImeClientState ime = tester.state(
      find.byType(TerminalImeClient),
    );
    expect(ime.hasInputConnection, isTrue);
    expect(ime.isComposing, isFalse);
    ime.updateEditingValue(
      const TextEditingValue(
        text: '新',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    expect(first.textBuffer.toString(), isEmpty);
    expect(second.textBuffer.toString(), '新');
    await tester.pumpWidget(const SizedBox.shrink());
    first.dispose();
    second.dispose();
  });

  testWidgets('已保存的 SSH 主机常驻左侧导航面板，点击即用保存的连接建连', (WidgetTester tester) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    await repository.saveHost(
      SshHost(
        id: 'h1',
        name: '生产机',
        host: '10.0.0.1',
        userName: 'root',
        updatedMs: 200,
      ),
      password: 'pwd-a',
    );
    await repository.saveHost(
      SshHost(
        id: 'h2',
        name: '测试机',
        host: '10.0.0.2',
        userName: 'admin',
        allowAiAccess: true,
        updatedMs: 100,
      ),
      password: 'pwd-b',
    );

    tester.view.physicalSize = const ui.Size(1320, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sshHostRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: NotemarkTheme.dark(),
          home: const Scaffold(
            body: SizedBox(width: 280, child: TerminalNavigationPane()),
          ),
        ),
      ),
    );
    // 主机清单在首帧之后从仓储加载。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    // 会话建立后终端光标会持续闪烁，pumpAndSettle 会一直等下去，这里只推进固定帧。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已保存的连接'), findsOneWidget);
    // 默认折叠：标题与数量可见，主机行不在树中，点击标题才展开。
    expect(find.text('生产机'), findsNothing);
    expect(find.text('测试机'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-saved-hosts-toggle')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('生产机'), findsOneWidget);
    expect(find.text('测试机'), findsOneWidget);
    expect(find.text('root@10.0.0.1:22'), findsOneWidget);

    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(TerminalNavigationPane)),
    );
    expect(container.read(terminalSessionsProvider).sessions, isEmpty);

    // 点击已保存主机：直接用保存的连接建会话，不需要重新填一遍表单。
    await tester.tap(find.text('生产机'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final TerminalSessionsState sessions = container.read(
      terminalSessionsProvider,
    );
    expect(sessions.sessions, hasLength(1));
    expect(sessions.sessions.single.sshHost?.id, 'h1');
    expect(sessions.sessions.single.password, 'pwd-a');

    await tester.runAsync(
      () => container.read(terminalSessionsProvider.notifier).closeAll(),
    );
    await tester.pump();
  });

  testWidgets('会话列表在列表面板宽度下正常渲染', (WidgetTester tester) async {
    final TerminalSession running = TerminalSession(
      id: 'running',
      kind: TerminalKind.windowsPowerShell,
      title: 'Windows PowerShell',
      columns: 80,
      lines: 24,
    )..status = TerminalSessionStatus.running;
    final TerminalSession failed = TerminalSession(
      id: 'failed',
      kind: TerminalKind.ssh,
      title: '生产机',
      columns: 80,
      lines: 24,
      sshHost: const SshHost(
        id: 'h1',
        name: '生产机',
        host: '10.0.0.1',
        userName: 'root',
      ),
    )..status = TerminalSessionStatus.failed;
    addTearDown(running.dispose);
    addTearDown(failed.dispose);
    await pumpSurface(
      tester,
      Scaffold(
        body: SizedBox(
          width: AppLayout.listPanel,
          child: TerminalSessionList(
            sessions: <TerminalSession>[running, failed],
            activeId: 'failed',
            savedHosts: const <SshHost>[],
            newTerminalAnchor: GlobalKey(),
            onSelect: (String id) {},
            onClose: (String id) {},
            onNew: () {},
          ),
        ),
      ),
    );
    expect(find.text('Windows PowerShell'), findsWidgets);
    expect(find.text('生产机'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已保存主机悬停出现编辑与删除入口，点击触发对应回调', (WidgetTester tester) async {
    const SshHost saved = SshHost(
      id: 'h-edit',
      name: '待编辑主机',
      host: '10.0.0.9',
      userName: 'root',
    );
    SshHost? edited;
    SshHost? deleted;
    await pumpSurface(
      tester,
      Scaffold(
        body: SizedBox(
          width: AppLayout.listPanel,
          child: TerminalSessionList(
            sessions: const <TerminalSession>[],
            savedHosts: const <SshHost>[saved],
            newTerminalAnchor: GlobalKey(),
            onSelect: (String id) {},
            onClose: (String id) {},
            onNew: () {},
            onEditHost: (SshHost host) => edited = host,
            onDeleteHost: (SshHost host) => deleted = host,
          ),
        ),
      ),
    );
    expect(find.text('待编辑主机'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-saved-hosts-toggle')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('待编辑主机'), findsOneWidget);
    // 编辑与删除入口始终在树中（隐藏时淡出并让出指针）。直接调用其 onPressed
    // 验证回调绑定，避免依赖 hover 指针模拟（测试环境不稳）。
    final Finder editButton = find.byTooltip('编辑连接');
    final Finder deleteButton = find.byTooltip('删除连接');
    expect(editButton, findsOneWidget);
    expect(deleteButton, findsOneWidget);
    final IconButton edit = tester.widget<IconButton>(
      find.ancestor(of: editButton, matching: find.byType(IconButton)),
    );
    final IconButton delete = tester.widget<IconButton>(
      find.ancestor(of: deleteButton, matching: find.byType(IconButton)),
    );
    expect(edit.onPressed, isNotNull);
    expect(delete.onPressed, isNotNull);
    edit.onPressed!();
    delete.onPressed!();
    expect(edited?.id, 'h-edit');
    expect(deleted?.id, 'h-edit');
    expect(tester.takeException(), isNull);
  });

  testWidgets('终端导航面板点击编辑连接打开 SSH 对话框并定位到该主机', (WidgetTester tester) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    await repository.saveHost(
      SshHost(
        id: 'h-edit',
        name: '生产机',
        host: '10.0.0.1',
        userName: 'root',
        updatedMs: 200,
      ),
      password: 'pwd-a',
    );
    await repository.saveHost(
      SshHost(
        id: 'h-other',
        name: '测试机',
        host: '10.0.0.2',
        userName: 'admin',
        updatedMs: 100,
      ),
      password: 'pwd-b',
    );

    tester.view.physicalSize = const ui.Size(1320, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sshHostRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: NotemarkTheme.dark(),
          home: const Scaffold(
            body: SizedBox(width: 280, child: TerminalNavigationPane()),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-saved-hosts-toggle')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 点击第二行「测试机」的编辑入口：对话框直接定位到该主机，
    // 而不是列表首项「生产机」。
    final Finder editButtons = find.byTooltip('编辑连接');
    expect(editButtons, findsNWidgets(2));
    final IconButton second = tester.widget<IconButton>(
      find.ancestor(of: editButtons.at(1), matching: find.byType(IconButton)),
    );
    second.onPressed!();
    await tester.pumpAndSettle();

    expect(find.text('SSH 连接管理'), findsOneWidget);
    final TextField nameField = tester.widget<TextField>(
      find.byType(TextField).at(0),
    );
    expect(nameField.controller?.text, '测试机');
    final TextField hostField = tester.widget<TextField>(
      find.byType(TextField).at(1),
    );
    expect(hostField.controller?.text, '10.0.0.2');
  });

  testWidgets('已保存主机悬停出现删除入口，点击触发删除回调', (WidgetTester tester) async {
    const SshHost saved = SshHost(
      id: 'h-del',
      name: '待删除主机',
      host: '10.0.0.9',
      userName: 'root',
    );
    SshHost? deleted;
    await pumpSurface(
      tester,
      Scaffold(
        body: SizedBox(
          width: AppLayout.listPanel,
          child: TerminalSessionList(
            sessions: const <TerminalSession>[],
            savedHosts: const <SshHost>[saved],
            newTerminalAnchor: GlobalKey(),
            onSelect: (String id) {},
            onClose: (String id) {},
            onNew: () {},
            onDeleteHost: (SshHost host) => deleted = host,
          ),
        ),
      ),
    );
    expect(find.text('待删除主机'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-saved-hosts-toggle')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('待删除主机'), findsOneWidget);
    // 删除入口始终在树中（隐藏时淡出并让出指针）。直接调用其 onPressed
    // 验证回调绑定，避免依赖 hover 指针模拟（测试环境不稳）。
    final Finder deleteButton = find.byTooltip('删除连接');
    expect(deleteButton, findsOneWidget);
    final IconButton button = tester.widget<IconButton>(
      find.ancestor(of: deleteButton, matching: find.byType(IconButton)),
    );
    expect(button.onPressed, isNotNull);
    button.onPressed!();
    expect(deleted?.id, 'h-del');
    expect(tester.takeException(), isNull);
  });

  testWidgets('终端页空态与新建终端菜单', (WidgetTester tester) async {
    await pumpSurface(tester, const Scaffold(body: TerminalPage()));

    expect(find.byType(TerminalPage), findsOneWidget);
    expect(find.text('还没有终端'), findsOneWidget);
    expect(find.text('新建终端'), findsOneWidget);
    await capture(tester, 'terminal_empty.png');

    await tester.tap(find.text('新建终端'));
    await tester.pumpAndSettle();
    expect(find.text('选择终端类型'), findsOneWidget);
    for (final TerminalKind kind in TerminalKind.values) {
      expect(find.text(kind.menuLabel), findsOneWidget);
    }
    await capture(tester, 'terminal_type_menu.png');
    // 点击菜单外的遮罩关闭。
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.text('选择终端类型'), findsNothing);
  });

  testWidgets('终端画面渲染配色、中文与光标', (WidgetTester tester) async {
    final TerminalSession session = TerminalSession(
      id: 'demo',
      kind: TerminalKind.windowsPowerShell,
      title: 'Windows PowerShell',
      columns: 100,
      lines: 24,
      launchSpec: const TerminalLaunchSpec(executable: 'powershell.exe'),
    );
    session
      ..status = TerminalSessionStatus.running
      ..screen.write(
        utf8.encode(
          '\x1b[2J\x1b[H'
          '\x1b[38;2;255;153;51mNotemark\x1b[0m 终端 · PowerShell 7.4\r\n'
          '\x1b[38;2;153;153;153m────────────────────────────────────────\x1b[0m\r\n'
          'PS C:\\Users\\Administrator> \x1b[1;38;2;120;200;255mgit\x1b[0m status\r\n'
          '\x1b[32mOn branch main\x1b[0m\r\n'
          'Your branch is up to date with \x1b[36m\'origin/main\'\x1b[0m.\r\n'
          '\r\n'
          'Changes not staged for commit:\r\n'
          '  \x1b[31mmodified:   apps/notemark_desktop/lib/app/router.dart\x1b[0m\r\n'
          '  \x1b[31mmodified:   apps/notemark_desktop/lib/features/shell/desktop_destinations.dart\x1b[0m\r\n'
          '  \x1b[32mnew file:   apps/notemark_desktop/lib/features/terminal/terminal_page.dart\x1b[0m\r\n'
          '\r\n'
          'PS C:\\Users\\Administrator> \x1b[7m \x1b[0m',
        ),
      );

    await pumpSurface(
      tester,
      Scaffold(
        body: Column(
          children: <Widget>[
            Container(
              height: 42,
              color: const Color(0xFF0F1111),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: <Widget>[
                  const LucideIcon('terminal', size: 16),
                  const SizedBox(width: 8),
                  Text(
                    session.title,
                    style: const TextStyle(
                      color: Color(0xFFE8EBEC),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  NotemarkPill(
                    label: '运行中',
                    tone: AppPalette.darkSuccess,
                    toned: true,
                  ),
                ],
              ),
            ),
            Expanded(child: TerminalView(session: session)),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await capture(tester, 'terminal_view.png');
    session.dispose();
  });

  testWidgets('象限块按单元格几何铺满，不留下字体侧边距细缝', (tester) async {
    final _RecordingSession session = _RecordingSession();
    addTearDown(session.dispose);
    session.output(
      '\x1b[38;2;215;119;87m██\x1b[0m\r\n\r\n'
      '\x1b[38;2;215;119;87m█▛\x1b[0m',
    );
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump();

    final rows = <(int width, int pixels)>[];
    await tester.runAsync(() async {
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage();
      final ByteData data = (await image.toByteData())!;
      const int foreground = 0xd77757ff;
      int? top;
      int left = image.width;
      int right = -1;
      int pixels = 0;
      for (int y = 0; y < image.height; y += 1) {
        bool any = false;
        for (int x = 0; x < image.width; x += 1) {
          if (data.getUint32((y * image.width + x) * 4) != foreground) {
            continue;
          }
          any = true;
          if (x < left) left = x;
          if (x > right) right = x;
          pixels += 1;
        }
        if (any) {
          top ??= y;
        } else if (top != null) {
          rows.add((right - left + 1, pixels));
          top = null;
          left = image.width;
          right = -1;
          pixels = 0;
        }
      }
      if (top != null) rows.add((right - left + 1, pixels));
      image.dispose();
    });

    expect(rows, hasLength(2), reason: '两行图形应各自形成连续的着色行');
    expect(rows[1].$1, rows[0].$1, reason: '象限块必须与整块占满相同单元格宽度');
    expect(
      rows[1].$2 / rows[0].$2,
      closeTo(0.875, 0.03),
      reason: '▛ 应覆盖整块四分之三的面积',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('SSH 连接管理对话框：字段、校验、保存与清除', (WidgetTester tester) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    SshDialogOutcome? outcome;

    await pumpSurface(
      tester,
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: FilledButton(
              onPressed: () async {
                outcome = await showSshConnectionDialog(
                  context,
                  repository: repository,
                );
              },
              child: const Text('打开 SSH'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开 SSH'));
    await tester.pumpAndSettle();

    expect(find.text('SSH 连接管理'), findsOneWidget);
    expect(find.text('导入主机配置'), findsOneWidget);
    expect(find.text('导出主机配置'), findsOneWidget);
    expect(find.text('允许 AI 访问'), findsOneWidget);
    expect(find.text('连接名称'), findsOneWidget);
    expect(find.text('主机 / IP'), findsOneWidget);
    expect(find.text('用户名'), findsOneWidget);
    expect(find.text('认证方式'), findsOneWidget);
    expect(find.text('清除已保存密码'), findsOneWidget);
    expect(find.text('清除主机信任'), findsOneWidget);
    expect(find.text('保存并连接'), findsOneWidget);

    // 空表单直接保存会被拦下。
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('连接名称不能为空。'), findsOneWidget);

    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'autotrate');
    await tester.enterText(fields.at(1), '47.116.75.103');
    await tester.enterText(fields.at(2), 'Administrator');
    await tester.enterText(fields.at(3), '22');
    await tester.enterText(fields.at(4), 's3cret-pass');
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await capture(tester, 'ssh_dialog.png');

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(outcome?.action, SshDialogAction.saved);
    expect(repository.hosts, hasLength(1));
    expect(repository.hosts.single.name, 'autotrate');
    expect(repository.hosts.single.allowAiAccess, isTrue);
    expect(
      await repository.readPassword(repository.hosts.single.id),
      's3cret-pass',
    );
  });

  testWidgets('Windows 只在可见终端持有主焦点时拦截划词软件的复制键', (tester) async {
    final session = _RecordingSession();
    addTearDown(session.dispose);
    const channel = BasicMessageChannel<Object?>(
      'notemark/terminalFocus',
      StandardMessageCodec(),
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    final focus = <bool>[];
    messenger.setMockDecodedMessageHandler(channel, (value) async {
      focus.add(value! as bool);
      return null;
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler(channel, null));
    final calls = recordChannel(tester, SystemChannels.platform);
    Widget view(bool selected) => Scaffold(
      body: Column(
        children: [
          Expanded(
            child: TerminalView(session: session, selected: selected),
          ),
          const NotemarkSelectionArea(child: Text('ordinary page')),
        ],
      ),
    );
    await pumpSurface(tester, view(true));
    await tester.pump();
    final ime = tester.widget<TerminalImeClient>(
      find.byType(TerminalImeClient),
    );
    expect(ime.focusNode.hasPrimaryFocus, isTrue);

    final rect = tester.getRect(find.text('ordinary page'));
    final mouse = await tester.startGesture(
      rect.centerLeft + const Offset(1, 0),
      kind: ui.PointerDeviceKind.mouse,
    );
    await mouse.moveTo(rect.centerRight - const Offset(1, 0));
    await mouse.up();
    await tester.pump();
    expect(ime.focusNode.hasPrimaryFocus, isFalse);
    expect(focus, [true, false], reason: '终端仍挂载时，其他区域也应能划词');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    final writes = calls.where((call) => call.method == 'Clipboard.setData');
    expect(writes.single.arguments['text'], 'ordinary page');
    expect(session.bytes, isEmpty);

    await tester.tapAt(const Offset(40, 14), kind: ui.PointerDeviceKind.mouse);
    await tester.pump();
    expect(focus.last, isTrue);
    await tester.pumpWidget(harness(view(false)));
    expect(focus.last, isFalse, reason: '隐藏的终端不能拦截复制');
    await tester.pumpWidget(harness(view(true)));
    await tester.pump();
    expect(focus.last, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(focus.last, isFalse, reason: '关闭终端时解除拦截');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Windows 终端拖选供系统读取，复制不发送中断，取消选区后 Ctrl+C 保持中断', (tester) async {
    final session = _RecordingSession();
    final calls = recordChannel(tester, SystemChannels.platform);
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    session.output('alpha');
    await tester.pump();
    final mouse = await tester.startGesture(
      const Offset(11, 14),
      kind: ui.PointerDeviceKind.mouse,
    );
    await mouse.moveTo(const Offset(100, 14));
    await mouse.up();
    await tester.pump();
    final selected = find.semantics.byPredicate(
      (n) =>
          n.flagsCollection.isTextField &&
          n.flagsCollection.isFocused == ui.Tristate.isTrue &&
          n.textSelection?.isCollapsed == false,
    );
    expect(selected, findsOne);
    final node = selected.evaluate().single;
    final text = node.textSelection!.textInside(node.value);
    expect(text.trim(), 'alpha');
    final writes = calls.where((call) => call.method == 'Clipboard.setData');
    expect(writes, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.insert);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(writes.single.arguments['text'], text);
    expect(session.bytes, isEmpty);
    await tester.tapAt(const Offset(40, 14), kind: ui.PointerDeviceKind.mouse);
    await tester.pump();
    expect(selected, findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.insert);
    expect(writes, hasLength(1));
    expect(session.bytes, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(session.bytes, [0x03]);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('终端右键选区弹出复制菜单，点选后才写入剪贴板；选区外右键收起选区', (tester) async {
    final session = _RecordingSession();
    final calls = recordChannel(tester, SystemChannels.platform);
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    session.output('alpha');
    await tester.pump();
    final mouse = await tester.startGesture(
      const Offset(11, 14),
      kind: ui.PointerDeviceKind.mouse,
    );
    await mouse.moveTo(const Offset(100, 14));
    await mouse.up();
    await tester.pump();
    final writes = calls.where((call) => call.method == 'Clipboard.setData');
    expect(writes, isEmpty, reason: '拖选本身不复制');

    await tester.tapAt(
      const Offset(40, 14),
      kind: ui.PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsOneWidget);
    expect(writes, isEmpty, reason: '仅弹出菜单不复制');
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(writes.single.arguments['text'].trim(), 'alpha');
    expect(find.text('复制'), findsNothing);

    final selected = find.semantics.byPredicate(
      (n) =>
          n.flagsCollection.isTextField &&
          n.flagsCollection.isFocused == ui.Tristate.isTrue &&
          n.textSelection?.isCollapsed == false,
    );
    expect(selected, findsOne, reason: '复制后选区仍在');
    await tester.tapAt(
      const Offset(300, 14),
      kind: ui.PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsNothing, reason: '选区外右键不弹菜单');
    expect(selected, findsNothing, reason: '选区外右键收起选区');
    expect(writes, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('拖动终端滚动条只滚动视图，不会顺带拖出选区', (tester) async {
    final session = _RecordingSession();
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump();
    final list = tester.widget<ListView>(find.byType(ListView));
    final scroll = list.controller!;
    session.output(List.generate(400, (i) => 'row$i\r\n').join());
    await tester.pump();
    await tester.pump();
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pump();
    final scrollbar = find.byType(Scrollbar);
    expect(scrollbar, findsOne);
    final rect = tester.getRect(scrollbar);
    // 悬停在顶部让拇指显形，再按住拇指往下拖。
    final thumb = Offset(
      rect.right - AppScrollbar.thickness / 2,
      rect.top + AppScrollbar.endMargin + 12,
    );
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(() => mouse.removePointer());
    await mouse.moveTo(thumb);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    await mouse.down(thumb);
    await tester.pump(const Duration(milliseconds: 40));
    for (int step = 0; step < 4; step += 1) {
      await mouse.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await mouse.up();
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0), reason: '拖动滚动条时应滚动内容');
    final selected = find.semantics.byPredicate(
      (n) =>
          n.flagsCollection.isTextField &&
          n.flagsCollection.isFocused == ui.Tristate.isTrue &&
          n.textSelection?.isCollapsed == false,
    );
    expect(selected, findsNothing, reason: '拖滚动条不应拖出终端选区');
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('终端按键与输入法文本写入会话', (WidgetTester tester) async {
    final _RecordingSession session = _RecordingSession();
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump(const Duration(milliseconds: 200));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(session.bytes, <int>[0x1b, 0x5b, 0x41]);
    session.bytes.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(session.bytes, <int>[0x0d]);
    session.bytes.clear();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(session.bytes, <int>[0x03]);
    session.bytes.clear();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(session.bytes, <int>[0x0c]);
    session.bytes.clear();

    // 输入法组字阶段（拼音/候选词）不写会话，只有上屏文本才写入。
    final TerminalImeClientState ime = tester.state(
      find.byType(TerminalImeClient),
    );
    ime.updateEditingValue(
      const TextEditingValue(
        text: 'nihao',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pump();
    expect(session.textBuffer.toString(), isEmpty);

    ime.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    expect(session.textBuffer.toString(), '你好');

    // 连续两次上屏都按增量写入，第二次不会带上第一次的内容。
    ime.updateEditingValue(
      const TextEditingValue(
        text: 'shijie',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 0, end: 6),
      ),
    );
    await tester.pump();
    ime.updateEditingValue(
      const TextEditingValue(
        text: '世界',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    expect(session.textBuffer.toString(), '你好世界');
    session.dispose();
  });

  testWidgets('终端输入法建连带上视图 id 与可编辑几何', (WidgetTester tester) async {
    final calls = recordChannel(tester, SystemChannels.textInput);
    final _RecordingSession session = _RecordingSession();
    await pumpSurface(tester, Scaffold(body: TerminalView(session: session)));
    await tester.pump(const Duration(milliseconds: 200));

    // Windows 引擎靠 setClient 里的 viewId 找视图并创建输入模型；缺失时它会
    // 直接报错返回，之后所有字符都被丢弃（方向键等控制键仍走按键链路，
    // 所以只表现为「什么字符都打不进去」）。
    final MethodCall setClient = calls.firstWhere(
      (MethodCall call) => call.method == 'TextInput.setClient',
    );
    final List<dynamic> setClientArgs = setClient.arguments as List<dynamic>;
    final Map<String, dynamic> config =
        setClientArgs[1] as Map<String, dynamic>;
    expect(config['viewId'], isNotNull);
    expect(config['inputType'], isNotNull);

    // 可编辑区域几何与光标矩形也必须发出去，否则输入法候选窗口无法定位。
    expect(
      calls.map((MethodCall call) => call.method),
      containsAllInOrder(<String>[
        'TextInput.setEditableSizeAndTransform',
        'TextInput.setMarkedTextRect',
      ]),
    );

    // 输入法侧直接上屏的英文与中文都要写进会话。
    final TerminalImeClientState ime = tester.state(
      find.byType(TerminalImeClient),
    );
    ime.updateEditingValue(
      const TextEditingValue(
        text: 'abc',
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    await tester.pump();
    expect(session.textBuffer.toString(), 'abc');
    session.dispose();
  });

  testWidgets('SSH 认证方式可切换为自动 / 密钥 / Agent 并改用私钥字段', (
    WidgetTester tester,
  ) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    await pumpSurface(
      tester,
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: FilledButton(
              onPressed: () =>
                  showSshConnectionDialog(context, repository: repository),
              child: const Text('打开 SSH'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开 SSH'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('密码登录'));
    await tester.pumpAndSettle();
    expect(find.text('自动 / 密钥 / Agent'), findsOneWidget);
    await capture(tester, 'ssh_auth_menu.png');
    await tester.tap(find.text('自动 / 密钥 / Agent'));
    await tester.pumpAndSettle();

    expect(find.text('密码'), findsNothing);
    expect(find.text('私钥文件（可选）'), findsOneWidget);
    expect(find.text('留空则使用 ssh-agent 与本机默认密钥；需要口令时在终端输入。'), findsOneWidget);
    await capture(tester, 'ssh_dialog_auto.png');

    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'keyhost');
    await tester.enterText(fields.at(1), '10.0.0.8');
    await tester.enterText(fields.at(2), 'root');
    await tester.enterText(fields.at(3), '2222');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(repository.hosts, hasLength(1));
    expect(repository.hosts.single.authMethod, SshAuthMethod.auto);
    expect(repository.hosts.single.privateKeyPath, '');
    expect(await repository.readPassword(repository.hosts.single.id), isNull);
  });

  testWidgets('自动方式校验私钥文件存在，合法路径随主机保存', (WidgetTester tester) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    final Directory temp = Directory.systemTemp.createTempSync('ssh_key_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final File key = File('${temp.path}/id_ed25519')..writeAsStringSync('key');

    await pumpSurface(
      tester,
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: FilledButton(
              onPressed: () =>
                  showSshConnectionDialog(context, repository: repository),
              child: const Text('打开 SSH'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开 SSH'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('密码登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动 / 密钥 / Agent'));
    await tester.pumpAndSettle();

    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'keyhost');
    await tester.enterText(fields.at(1), '10.0.0.8');
    await tester.enterText(fields.at(2), 'root');
    await tester.enterText(fields.at(4), '${temp.path}/missing_key');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('私钥文件不存在'), findsOneWidget);
    expect(repository.hosts, isEmpty);

    await tester.enterText(fields.at(4), key.path);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(repository.hosts, hasLength(1));
    expect(repository.hosts.single.privateKeyPath, key.path);
  });

  testWidgets('AGENT 打开的后台终端行展示状态并可关闭', (WidgetTester tester) async {
    final TerminalSession session = TerminalSession(
      id: 'remote-1',
      kind: TerminalKind.ssh,
      title: 'autotrate',
      columns: 80,
      lines: 24,
      sshHost: const SshHost(
        id: 'host-1',
        name: 'autotrate',
        host: '47.116.75.103',
        userName: 'Administrator',
      ),
      origin: TerminalOrigin.agent,
      ownerConversationId: 'conv-1',
    )..status = TerminalSessionStatus.running;
    int stopped = 0;
    int opened = 0;
    await pumpSurface(
      tester,
      Scaffold(
        body: AssistantTerminalRow(
          session: session,
          onStop: () => stopped += 1,
          onOpen: () => opened += 1,
        ),
      ),
    );
    expect(find.text('autotrate'), findsOneWidget);
    expect(find.textContaining('运行中'), findsOneWidget);
    await capture(tester, 'remote_terminal_row.png');
    await tester.tap(find.byTooltip('关闭后台终端'));
    expect(stopped, 1);
    await tester.tap(find.text('autotrate'));
    expect(opened, 1);
    session.markUserControl();
    await pumpSurface(
      tester,
      Scaffold(
        body: AssistantTerminalRow(
          session: session,
          onStop: () => stopped += 1,
        ),
      ),
    );
    expect(find.byTooltip('关闭后台终端'), findsNothing);
    await tester.tap(find.byTooltip('断开 AI 关联'));
    expect(session.isAgentOwned, isFalse);
    expect(session.isRunning, isTrue);
    expect(stopped, 1);
    session.dispose();
  });

  testWidgets('SSH 对话框：已保存主机的清除密码与保存并连接', (WidgetTester tester) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    final SshHost host = SshHost(
      id: 'host-1',
      name: 'autotrate',
      host: '47.116.75.103',
      userName: 'Administrator',
      port: 22,
      updatedMs: 1,
    );
    await repository.saveHost(host, password: 'old-pass');
    SshDialogOutcome? outcome;

    await pumpSurface(
      tester,
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: FilledButton(
              onPressed: () async {
                outcome = await showSshConnectionDialog(
                  context,
                  repository: repository,
                );
              },
              child: const Text('打开 SSH'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开 SSH'));
    await tester.pumpAndSettle();
    expect(find.text('autotrate'), findsWidgets);
    expect(find.text('本机已保存这条连接的口令'), findsOneWidget);

    await tester.ensureVisible(find.text('清除已保存密码'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除已保存密码'));
    await tester.pumpAndSettle();
    expect(find.text('已清除本机保存的密码。'), findsOneWidget);
    expect(await repository.readPassword(host.id), isNull);

    await tester.tap(find.text('保存并连接'));
    await tester.pumpAndSettle();
    expect(outcome?.action, SshDialogAction.savedAndConnected);
    expect(outcome?.host?.name, 'autotrate');
  });

  testWidgets('校验失败时错误条固定在动作栏上方，窗口偏矮也可见', (WidgetTester tester) async {
    final _FakeSshHostRepository repository = _FakeSshHostRepository();
    // 真实应用的最小窗口高度。
    tester.view.physicalSize = const ui.Size(1320, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: NotemarkTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => Center(
                child: FilledButton(
                  onPressed: () =>
                      showSshConnectionDialog(context, repository: repository),
                  child: const Text('打开 SSH'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开 SSH'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final Finder error = find.text('连接名称不能为空。');
    expect(error, findsOneWidget);
    final Rect rect = tester.getRect(error);
    expect(
      rect.bottom,
      lessThanOrEqualTo(620),
      reason: '错误条不能被滚出视口，否则点保存看起来毫无反应',
    );
    expect(rect.top, greaterThanOrEqualTo(0));
  });
}

Future<void> _loadFont(String family, List<String> paths) async {
  final FontLoader loader = FontLoader(family);
  for (final String path in paths) {
    final File file = File(path);
    if (!file.existsSync()) {
      return;
    }
    loader.addFont(
      Future<ByteData>.value(ByteData.sublistView(file.readAsBytesSync())),
    );
  }
  await loader.load();
}

class _TestSessions extends TerminalSessionsController {
  _TestSessions(this.session);
  final TerminalSession session;
  @override
  TerminalSessionsState build() {
    TerminalSessionsState snapshot() =>
        TerminalSessionsState(sessions: [session], activeId: session.id);
    void refresh() => state = snapshot();
    session.addListener(refresh);
    ref.onDispose(() => session.removeListener(refresh));
    return snapshot();
  }
}

class _RecordingSession extends TerminalSession {
  _RecordingSession()
    : super(
        id: 'record',
        kind: TerminalKind.windowsPowerShell,
        title: 'Recording',
        columns: 80,
        lines: 24,
        launchSpec: const TerminalLaunchSpec(executable: 'powershell.exe'),
      ) {
    status = TerminalSessionStatus.running;
  }

  void output(String text) {
    screen.write(utf8.encode(text));
    if (!screen.synchronized) notifyListeners();
  }

  final List<int> bytes = <int>[];
  final StringBuffer textBuffer = StringBuffer();

  @override
  void writeBytes(List<int> data) {
    bytes.addAll(data);
  }

  @override
  void writeText(String text) {
    textBuffer.write(text);
  }

  @override
  void paste(String text) {
    textBuffer.write(text);
  }

  @override
  void resize(int columns, int lines) {
    this.columns = columns;
    this.lines = lines;
    screen.resize(columns, lines);
  }
}

class _FakeSshHostRepository implements SshHostRepository {
  final List<SshHost> hosts = <SshHost>[];
  final Map<String, String> passwords = <String, String>{};
  final Set<String> clearedTrust = <String>{};
  int _sequence = 1;

  @override
  Future<List<SshHost>> loadHosts() async =>
      List<SshHost>.of(hosts)
        ..sort((SshHost a, SshHost b) => b.updatedMs.compareTo(a.updatedMs));

  @override
  Future<void> saveHost(
    SshHost host, {
    String? password,
    bool clearPassword = false,
  }) async {
    hosts.removeWhere((SshHost item) => item.id == host.id);
    hosts.add(host);
    if (clearPassword) {
      passwords.remove(host.id);
    } else if (password != null && password.isNotEmpty) {
      passwords[host.id] = password;
    }
  }

  @override
  Future<void> deleteHost(String id) async {
    hosts.removeWhere((SshHost item) => item.id == id);
    passwords.remove(id);
    clearedTrust.add(id);
  }

  @override
  Future<String?> readPassword(String id) async => passwords[id];

  @override
  Future<void> clearPassword(String id) async => passwords.remove(id);

  @override
  String knownHostsPath(String id) => 'known-hosts/$id.known_hosts';

  @override
  Future<void> ensureKnownHostsDirectory() async {}

  @override
  Future<void> clearKnownHost(String id) async => clearedTrust.add(id);

  @override
  Future<String> exportHosts() async => jsonEncode(<String, Object?>{
    'version': 1,
    'hosts': <Map<String, dynamic>>[
      for (final SshHost host in hosts) host.toJson(),
    ],
  });

  @override
  Future<int> importHosts(String raw) async {
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['hosts'] is! List) {
      throw const FormatException('缺少 hosts');
    }
    int count = 0;
    for (final Object? item in decoded['hosts'] as List) {
      if (item is Map) {
        final SshHost host = SshHost.fromJson(Map<String, dynamic>.from(item))
            .copyWith(id: 'host-${_sequence++}');
        hosts.add(host);
        count += 1;
      }
    }
    return count;
  }
}
