import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  final selected = find.semantics.byPredicate(
    (node) =>
        node.flagsCollection.isTextField &&
        node.flagsCollection.isFocused == ui.Tristate.isTrue &&
        node.textSelection?.isCollapsed == false,
  );

  for (final reverse in [false, true]) {
    testWidgets('Windows 只读选区与复制内容一致，保留控件且清空后撤下（反向：$reverse）', (tester) async {
      final writes = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            writes.add(call.arguments['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotemarkSelectionArea(
              autoScroll: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const NotemarkBlockSelection(child: Text('alpha')),
                  const NotemarkBlockSelection(
                    trailingNewline: false,
                    child: Text('中文😀'),
                  ),
                  const NotemarkBlockSelection(child: Text('bravo')),
                  SelectionContainer.disabled(
                    child: TextButton(
                      onPressed: () {},
                      child: const Text('操作'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(selected, findsNothing);
      final a =
          tester.getRect(find.text('alpha')).centerLeft + const Offset(1, 0);
      final b =
          tester.getRect(find.text('bravo')).centerRight - const Offset(1, 0);
      final drag = await tester.startGesture(
        reverse ? b : a,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      for (int i = 1; i <= 10; i++) {
        await drag.moveTo(Offset.lerp(a, b, reverse ? 1 - i / 10 : i / 10)!);
        await tester.pump();
      }
      const expected = 'alpha\n中文😀bravo';
      expect(selected, findsOne);
      final node = selected.evaluate().single;
      expect(node.flagsCollection.isReadOnly, isTrue);
      expect(node.textSelection!.textInside(node.value), expected);
      await drag.up();
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      expect(find.byType(EditableText), findsNothing);
      expect(
        find.semantics.byPredicate(
          (n) => n.flagsCollection.isButton && n.label == '操作',
        ),
        findsOne,
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(
        reverse ? LogicalKeyboardKey.insert : LogicalKeyboardKey.keyC,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(writes, [expected]);
      tester
          .state<SelectionAreaState>(find.byType(SelectionArea))
          .selectableRegion
          .clearSelection();
      await tester.pump();
      expect(selected, findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }
}
