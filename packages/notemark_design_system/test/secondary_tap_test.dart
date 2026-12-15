import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  testWidgets('次级按键拦截层只吞右键，左键点击照常传下去', (WidgetTester tester) async {
    final List<String> events = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkSecondaryTapInterceptor(
            behavior: HitTestBehavior.opaque,
            onSecondaryTap: (Offset position) => events.add('secondary'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => events.add('primary'),
              child: const SizedBox(
                key: ValueKey<String>('surface'),
                width: 300,
                height: 120,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey<String>('surface'))),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(events, <String>['primary'], reason: '左键不能被拦截层吃掉');

    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey<String>('surface'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(events, <String>['primary', 'secondary'], reason: '右键只报给拦截层');
  });

  testWidgets('选区右键菜单给复制与全选，复制取的是拖选内容', (WidgetTester tester) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: SelectionArea(
              onSelectionChanged: (SelectedContent? content) =>
                  selected = content?.plainText,
              child: NotemarkSelectionCopyMenu(
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('第一段文本内容'),
                    SizedBox(height: 24),
                    Text('第二段文本内容'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Offset first = tester.getTopLeft(find.text('第一段文本内容'));
    final TestGesture gesture = await tester.startGesture(
      first + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(first + const Offset(80, 6));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, isNotEmpty);

    final Offset second = tester.getTopLeft(find.text('第二段文本内容'));
    await tester.tapAt(
      second + const Offset(40, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(selected, '第一段文本内', reason: '右键不得折叠已有选区');
  });

  testWidgets('没有选区时右键菜单不提供复制', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: SelectionArea(
              child: NotemarkSelectionCopyMenu(
                child: const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('一段没有选中的文本'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tapAt(
      tester.getCenter(find.text('一段没有选中的文本')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsNothing, reason: '没有选中内容就没有复制操作');
    expect(find.text('全选'), findsOneWidget);
  });
}
