import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// [NotemarkBlockSelection] 与 [NotemarkSelectionTrim]：跨块复制按块分行、
/// 末尾不多出空行。
void main() {
  String? clipboard;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboard =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Widget block(String text) => NotemarkBlockSelection(child: Text(text));

  Widget build({required bool inlineLast}) => MaterialApp(
    home: Scaffold(
      body: NotemarkSelectionArea(
        autoScroll: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            block('第一段文字内容'),
            block('第二段文字内容'),
            if (inlineLast)
              NotemarkBlockSelection(
                trailingNewline: false,
                child: const Text('第三段文字内容'),
              )
            else
              block('第三段文字内容'),
          ],
        ),
      ),
    ),
  );

  Future<void> dragCopy(WidgetTester tester, Finder from, Finder to) async {
    final Rect a = tester.getRect(from);
    final Rect b = tester.getRect(to);
    final TestGesture gesture = await tester.startGesture(
      Offset(a.left + 2, a.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await gesture.moveTo(
        Offset.lerp(
          Offset(a.left + 2, a.center.dy),
          Offset(b.right - 2, b.center.dy),
          i / 10,
        )!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    clipboard = null;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('跨块复制按块分行，末尾不留空行', (WidgetTester tester) async {
    await tester.pumpWidget(build(inlineLast: false));
    await tester.pumpAndSettle();
    await dragCopy(tester, find.text('第一段文字内容'), find.text('第三段文字内容'));
    expect(clipboard, '第一段文字内容\n第二段文字内容\n第三段文字内容');
  });

  testWidgets('只选一块时复制内容不带多余换行', (WidgetTester tester) async {
    await tester.pumpWidget(build(inlineLast: false));
    await tester.pumpAndSettle();
    final Rect second = tester.getRect(find.text('第二段文字内容'));
    final TestGesture gesture = await tester.startGesture(
      Offset(second.left + 2, second.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(
        Offset.lerp(
          Offset(second.left + 2, second.center.dy),
          Offset(second.right - 2, second.center.dy),
          i / 8,
        )!,
      );
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    clipboard = null;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(clipboard, '第二段文字内容');
  });

  testWidgets('末尾块不补换行时也不会粘连', (WidgetTester tester) async {
    await tester.pumpWidget(build(inlineLast: true));
    await tester.pumpAndSettle();
    await dragCopy(tester, find.text('第一段文字内容'), find.text('第三段文字内容'));
    expect(clipboard, endsWith('第三段文字内容'));
    expect(clipboard, contains('第二段文字内容'));
    expect(clipboard!.contains('\n\n'), isFalse, reason: '不出现空行');
  });
}
