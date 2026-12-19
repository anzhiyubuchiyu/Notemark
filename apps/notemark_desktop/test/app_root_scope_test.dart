import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/app/app_root_scope.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  testWidgets('应用根拖动期间悬停主题被压掉，松手恢复且拖选照常', (WidgetTester tester) async {
    SelectedContent? selected;
    const Color idleHover = Color(0x22000000);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light().copyWith(hoverColor: idleHover),
        builder: (BuildContext context, Widget? child) =>
            NotemarkRootScope(child: child ?? const SizedBox.shrink()),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 500,
              height: 160,
              child: NotemarkSelectionArea(
                onSelectionChanged: (SelectedContent? content) =>
                    selected = content,
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Drag selectable text across this surface.',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Color readHoverColor() =>
        Theme.of(tester.element(find.byType(Scaffold))).hoverColor;

    final Offset start = tester.getTopLeft(
      find.textContaining('Drag selectable'),
    );
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(NotemarkDragSession.isDragging, isTrue);
    expect(
      readHoverColor(),
      Colors.transparent,
      reason: '按下即进入悬停抑制：主题过渡层内部也必须叠上抑制主题',
    );

    await gesture.moveTo(start + const Offset(110, 6));
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isSuppressing, isTrue);
    expect(
      readHoverColor(),
      Colors.transparent,
      reason: '主题过渡层内部也必须叠上抑制主题，页面实际使用的悬停色透明',
    );

    await gesture.moveTo(start + const Offset(220, 6));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(NotemarkDragSession.isSuppressing, isFalse);
    expect(readHoverColor(), idleHover, reason: '松手后恢复页面主题的悬停色');
    expect(
      selected?.plainText.trim() ?? '',
      isNotEmpty,
      reason: '拖动期间的悬停抑制不能截断拖选',
    );
  });
}