import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/attachments/attachments_page.dart';

void main() {
  final items = <AttachmentInventoryItem>[
    const AttachmentInventoryItem(
      file: FileObject(
        id: 'file-10-ab',
        createdMs: 10,
        localPath: 'C:/attachments/file-10-ab-方案.pdf',
        mimeType: 'application/pdf',
        byteSize: 2048,
      ),
      references: [],
      missing: false,
    ),
    const AttachmentInventoryItem(
      file: FileObject(
        id: 'file-20-cd',
        createdMs: 20,
        localPath: 'C:/attachments/file-20-cd-封面.png',
        mimeType: 'image/png',
        byteSize: 4096,
      ),
      references: [
        FileUsage(fileId: 'file-20-cd', entityType: 'body', entityId: 'doc-1'),
      ],
      missing: false,
      entityTitles: {'doc-1': '旅行计划'},
      entityKinds: {'doc-1': 'document'},
    ),
    const AttachmentInventoryItem(
      file: FileObject(
        id: 'file-30-ef',
        createdMs: 30,
        localPath: 'C:/attachments/file-30-ef-备忘.txt',
        mimeType: 'text/plain',
        byteSize: 10,
      ),
      references: [],
      missing: true,
    ),
  ];

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [attachmentInventoryProvider.overrideWith((ref) => items)],
        child: const MaterialApp(home: Scaffold(body: AttachmentsPage())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('附件按原文件名展示，可按引用来源标题查找', (tester) async {
    await pumpPage(tester);
    expect(find.text('方案.pdf'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '旅行计划');
    await tester.pumpAndSettle();
    expect(find.text('封面.png'), findsOneWidget);
    expect(find.text('方案.pdf'), findsNothing);
    await tester.tap(find.text('封面.png'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '旅行计划'), findsOneWidget);
    expect(find.byTooltip('附件仍有引用'), findsOneWidget);
  });

  testWidgets('筛选后批量清理只列出当前结果中的未引用文件', (tester) async {
    await pumpPage(tester);
    await tester.enterText(find.byType(TextField), '方案');
    await tester.pumpAndSettle();
    await tester.tap(find.text('清理当前结果（1）'));
    await tester.pumpAndSettle();
    expect(find.text('删除 1 个未引用附件？'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('方案.pdf'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('备忘.txt'),
      ),
      findsNothing,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('只允许选中未引用附件，引用中附件不能加入删除列表', (tester) async {
    await pumpPage(tester);
    final referenced = tester.widget<Checkbox>(
      find.byKey(const ValueKey('select:file-20-cd')),
    );
    expect(referenced.onChanged, isNull);
    await tester.tap(find.byKey(const ValueKey('select:file-10-ab')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除已选（1）'));
    await tester.pumpAndSettle();
    expect(find.text('删除 1 个未引用附件？'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('方案.pdf'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });
}
