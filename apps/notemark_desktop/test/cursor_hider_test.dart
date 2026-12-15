import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_input.dart';
import 'package:notemark_desktop/features/assistant/assistant_slash_menu.dart';
import 'package:notemark_desktop/app/cursor_hider.dart';

void main() {
  final NotemarkCursorHider hider = NotemarkCursorHider.instance;
  final List<bool> systemCursor = <bool>[];
  setUp(() {
    systemCursor.clear();
    hider.debugSetSystemCursor(systemCursor.add);
  });
  tearDown(() {
    hider.reveal();
    hider.debugSetSystemCursor(null);
  });

  testWidgets('斜杠菜单保留输入焦点，移动后才切换高亮，键盘导航重新隐藏指针', (tester) async {
    final text = TextEditingController();
    final slash = AssistantSlashController(
      sessionCommands: const [
        AssistantSlashCommand(name: 'compact'),
        AssistantSlashCommand(name: 'summarize', argumentHint: '<内容>'),
      ],
    );
    addTearDown(text.dispose);
    addTearDown(slash.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            NotemarkCursorHideLayer(controller: hider, child: child!),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 220,
              child: AssistantComposerInput(
                controller: text,
                enabled: true,
                hintText: '',
                slashController: slash,
                onSubmit: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final input = find.byType(EditableText);
    await tester.tap(input);
    await tester.pump();
    final state = tester.state<EditableTextState>(input);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(input));
    await tester.enterText(input, '/');
    await tester.pumpAndSettle();
    expect(systemCursor, [false]);
    expect(
      tester.binding.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.none,
    );
    expect(tester.state<EditableTextState>(input), same(state));
    expect(state.widget.focusNode.hasFocus, isTrue);
    expect(slash.activeIndex, 0);
    final second = tester.getCenter(find.text('/summarize'));
    await mouse.moveTo(second);
    await tester.pumpAndSettle();
    expect(hider.hidden.value, isFalse);
    expect(slash.activeIndex, 1);
    text.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();
    expect(hider.hidden.value, isFalse);
    expect(slash.activeIndex, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(hider.hidden.value, isTrue);
    expect(slash.activeIndex, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(systemCursor, [false, true, false, true]);
    expect(slash.isOpen, isFalse);
    await tester.enterText(input, '/s');
    await tester.pumpAndSettle();
    expect(hider.hidden.value, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(text.text, '/summarize ');
    expect(hider.hidden.value, isFalse);
    await tester.enterText(input, '/');
    await tester.pumpAndSettle();
    expect(find.text('/summarize'), findsOneWidget);
    expect(tester.getRect(find.text('/summarize')).contains(second), isTrue);
    expect(slash.activeIndex, 0);
    expect(hider.hidden.value, isTrue);
    await mouse.down(second);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(text.text, '/summarize ');
    expect(state.widget.focusNode.hasFocus, isTrue);
    expect(hider.hidden.value, isFalse);
    await mouse.removePointer();
  });

  testWidgets('敲 / 后光标切到 none，指针移动即恢复，且不吞点击', (WidgetTester tester) async {
    int taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkCursorHideLayer(
            controller: hider,
            child: GestureDetector(
              onTap: () => taps++,
              child: const Center(child: Text('tap me')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认不挂覆盖层，光标由控件自己决定。
    expect(find.byType(Text), findsOneWidget);
    expect(hider.hidden.value, isFalse);

    // 输入 `/`：覆盖层 mount，光标设为 none，且真正隐藏系统光标。
    hider.hide();
    await tester.pumpAndSettle();
    expect(hider.hidden.value, isTrue);
    expect(systemCursor, <bool>[false], reason: '敲 / 必须调用系统 API 真正隐藏光标');
    final MouseRegion region = tester.widget<MouseRegion>(
      find.byWidgetPredicate(
        (Widget w) => w is MouseRegion && w.cursor == SystemMouseCursors.none,
      ),
    );
    expect(region.opaque, isFalse, reason: '覆盖层不能吞掉底下的点击与手势');

    // 覆盖层不吞点击：底下的 GestureDetector 仍收到 tap。
    await tester.tap(find.text('tap me'));
    await tester.pump();
    expect(taps, 1);

    expect(hider.hidden.value, isFalse);
    hider.hide();
    await tester.pump();
    // 指针移动：onHover 触发 reveal，覆盖层撤掉，光标恢复。
    // 鼠标手势先落到一点，再移到另一点，onHover 才会派发。
    final Offset center = tester.getCenter(find.text('tap me'));
    final TestGesture hover = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await hover.moveTo(center);
    await tester.pump();
    await hover.moveTo(center + const Offset(8, 0));
    await tester.pumpAndSettle();
    await hover.removePointer();
    expect(hider.hidden.value, isFalse);
    expect(systemCursor.last, isTrue, reason: '指针移动后必须真正恢复系统光标');
  });

  test('reveal/hide 幂等', () {
    hider.reveal();
    hider.reveal();
    expect(hider.hidden.value, isFalse);
    hider.hide();
    hider.hide();
    expect(hider.hidden.value, isTrue);
  });
}
