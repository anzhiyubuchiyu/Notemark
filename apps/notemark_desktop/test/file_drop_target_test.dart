import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show DropRegion;
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/shared/file_drop_target.dart';

/// 接收域关闭时本区域根本不挂原生拖放目标。
///
/// 桌面拖放由平台广播给窗口，任何挂载中的 [DropRegion] 都参与命中的候选。
/// 隐藏页面（后台标签、收起的列表面板）只要还挂着目标，文件就会被它接走，
/// 所以「不接受」必须表现为**没有目标**，而不是目标存在但被禁用。
void main() {
  Widget wrap({required bool accepted, required Widget child}) => MaterialApp(
    home: NotemarkDropAcceptance(accepted: accepted, child: child),
  );

  Widget target({bool enabled = true}) => NotemarkFileDropTarget(
    enabled: enabled,
    onDragDone: (_) {},
    child: const SizedBox(width: 100, height: 100),
  );

  testWidgets('接收域关闭时不向平台注册拖放目标', (WidgetTester tester) async {
    await tester.pumpWidget(wrap(accepted: false, child: target()));
    expect(
      find.byType(DropRegion),
      findsNothing,
      reason: '隐藏页面不能继续接收外部拖入，否则文件会落进看不见的标签',
    );
  });

  testWidgets('接收域开启时正常注册，并随声明变化热切换', (WidgetTester tester) async {
    await tester.pumpWidget(wrap(accepted: true, child: target()));
    expect(find.byType(DropRegion), findsOneWidget);

    await tester.pumpWidget(wrap(accepted: false, child: target()));
    expect(find.byType(DropRegion), findsNothing);
  });

  testWidgets('区域自身禁用时不注册，与接收域取交集', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(accepted: true, child: target(enabled: false)),
    );
    expect(find.byType(DropRegion), findsNothing);
  });

  testWidgets('不接受拖放的区域仍渲染内容', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        accepted: false,
        child: const NotemarkFileDropTarget(
          onDragDone: null,
          child: SizedBox(width: 100, height: 100, key: ValueKey<String>('inner')),
        ),
      ),
    );
    expect(find.byKey(const ValueKey<String>('inner')), findsOneWidget);
  });
}
