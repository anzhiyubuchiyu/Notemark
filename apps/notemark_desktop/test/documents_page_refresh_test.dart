import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/documents/documents_page.dart';

ContentEntity _document(String id, String title) => ContentEntity(
  id: id,
  kind: ContentKind.document,
  title: title,
  createdMs: 1,
  updatedMs: 1,
);

void main() {
  testWidgets('目录索引刷新时沿用旧列表，不闪加载骨架', (WidgetTester tester) async {
    bool firstBuild = true;
    Completer<List<ContentEntity>>? refreshGate;
    final ProviderContainer container = ProviderContainer(
      overrides: [
        documentIndexProvider.overrideWith((Ref ref) {
          if (firstBuild) {
            firstBuild = false;
            return <ContentEntity>[_document('a', '季度复盘')];
          }
          refreshGate = Completer<List<ContentEntity>>();
          return refreshGate!.future;
        }),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 380,
              height: 700,
              child: const DocumentsPage(compact: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('季度复盘'), findsOneWidget);

    // 重新查询目录索引：数据尚未回来时继续显示旧列表，不出现加载骨架或转圈。
    container.invalidate(documentIndexProvider);
    await tester.pump();
    await tester.pump();
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: '刷新期间不应闪出加载指示',
    );
    expect(find.text('季度复盘'), findsOneWidget);

    refreshGate!.complete(<ContentEntity>[
      _document('a', '季度复盘'),
      _document('b', '新增笔记'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('新增笔记'), findsOneWidget);
  });
}
