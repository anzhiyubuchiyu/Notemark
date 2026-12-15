import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_worklist_card.dart';

class _WorklistService extends Fake implements AssistantService {
  final changes = StreamController<void>.broadcast();
  final reads = <Completer<AssistantWorklist?>>[];

  @override
  Stream<void> worklistChanges(String spaceId, String conversationId) =>
      changes.stream;

  @override
  Future<AssistantWorklist?> readWorklist(
    String spaceId,
    String conversationId,
  ) {
    final read = Completer<AssistantWorklist?>();
    reads.add(read);
    return read.future;
  }
}

void main() {
  AssistantWorklist buildList(List<AssistantWorkItem> items) =>
      AssistantWorklist(goalId: '', items: items, updatedMs: 1);

  testWidgets('工作清单卡片展示步骤与完成计数', (WidgetTester tester) async {
    final worklist = buildList(<AssistantWorkItem>[
      const AssistantWorkItem(
        title: '定位问题',
        status: AssistantWorkStatus.completed,
      ),
      const AssistantWorkItem(
        title: '修复代码',
        status: AssistantWorkStatus.inProgress,
      ),
      const AssistantWorkItem(title: '验证', status: AssistantWorkStatus.pending),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantWorklistCard(worklist: worklist)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('工作清单'), findsOneWidget);
    expect(find.textContaining('1/3'), findsOneWidget);
    // 默认收起：步骤不可见，当前步骤显示在标题栏。
    // 收起态仍显示进度和当前步骤（修复代码），其余步骤不可见。
    expect(find.text('修复代码'), findsOneWidget);
    expect(find.text('定位问题'), findsNothing);
    expect(find.text('验证'), findsNothing);
  });

  testWidgets('点击标题折叠与展开步骤', (WidgetTester tester) async {
    final worklist = buildList(<AssistantWorkItem>[
      const AssistantWorkItem(title: '唯一步骤'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantWorklistCard(worklist: worklist, onOpen: null),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认收起，点击标题展开。
    expect(find.text('唯一步骤'), findsNothing);
    await tester.tap(find.text('工作清单'));
    await tester.pumpAndSettle();
    expect(find.text('唯一步骤'), findsOneWidget);
    // 再点一次折叠。
    await tester.tap(find.text('工作清单'));
    await tester.pumpAndSettle();
    expect(find.text('唯一步骤'), findsNothing);
  });

  testWidgets('面板入口独立，收起后只跟随当前步骤与计数', (tester) async {
    var opened = 0;
    Widget build(int index) => MaterialApp(
      home: Scaffold(
        body: AssistantWorklistCard(
          worklist: buildList([
            for (int i = 0; i < 3; i++)
              AssistantWorkItem(
                title: '步骤 $i',
                status: i < index
                    ? AssistantWorkStatus.completed
                    : i == index
                    ? AssistantWorkStatus.inProgress
                    : AssistantWorkStatus.pending,
              ),
          ]),
          onOpen: () => opened++,
        ),
      ),
    );
    await tester.pumpWidget(build(1));
    await tester.pumpAndSettle();
    final card = find.byType(AssistantWorklistCard);
    final collapsedHeight = tester.getSize(card).height;
    expect(opened, 0);
    // 收起态只显示当前步骤与计数。
    expect(find.textContaining('1/3'), findsOneWidget);
    expect(find.text('步骤 1'), findsOneWidget);
    expect(find.text('步骤 0'), findsNothing);
    // 点击展开，高度增加并显示所有步骤。
    await tester.tap(find.text('工作清单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    final during = tester.getSize(card).height;
    await tester.pumpAndSettle();
    expect(during, inExclusiveRange(collapsedHeight, tester.getSize(card).height));
    expect(find.text('步骤 0'), findsOneWidget);
    expect(opened, 0);
    // 切换数据后仍保持展开，当前步骤更新。
    await tester.pumpWidget(build(2));
    await tester.pumpAndSettle();
    expect(find.textContaining('2/3'), findsOneWidget);
    expect(find.text('步骤 2'), findsOneWidget);
    expect(find.text('步骤 1'), findsOneWidget);
    await tester.tap(find.byTooltip('打开目标与工作清单'));
    expect(opened, 1);
  });

  testWidgets('窄窗长清单保留当前项，减少动效时立即收起', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 540),
              textScaler: TextScaler.linear(1.4),
              disableAnimations: true,
            ),
            child: SizedBox(
              width: 232,
              child: AssistantWorklistCard(
                onOpen: () {},
                worklist: buildList([
                  for (int i = 0; i < 20; i++)
                    AssistantWorkItem(
                      title: '核对窗口布局与图片预览 $i',
                      status: i == 18
                          ? AssistantWorkStatus.inProgress
                          : AssistantWorkStatus.pending,
                    ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(AssistantWorklistCard)).height,
      lessThan(210),
    );
    expect(find.text('核对窗口布局与图片预览 18').hitTestable(), findsOneWidget);
    // 默认收起：点击标题展开完整清单。
    await tester.tap(find.text('工作清单'));
    await tester.pumpAndSettle();
    expect(find.text('核对窗口布局与图片预览 19'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('写入即时刷新，切换会话后丢弃旧请求和旧步骤', (tester) async {
    final service = _WorklistService();
    addTearDown(service.changes.close);
    Widget build(String id) => MaterialApp(
      home: Scaffold(
        body: AssistantWorklistCard(
          service: service,
          spaceId: 'space',
          conversationId: id,
        ),
      ),
    );
    await tester.pumpWidget(build('a'));
    service.reads.single.complete(
      buildList([const AssistantWorkItem(title: '检查图片')]),
    );
    await tester.pumpAndSettle();
    // 自加载完成后默认收起，pending 步骤不可见；点击标题展开后可见。
    expect(find.text('检查图片'), findsNothing);
    await tester.tap(find.text('工作清单'));
    await tester.pumpAndSettle();
    expect(find.text('检查图片'), findsOneWidget);
    service.changes.add(null);
    await tester.pump();
    expect(service.reads, hasLength(2));
    await tester.pumpWidget(build('b'));
    expect(find.text('检查图片'), findsNothing);
    service.reads.last.complete(
      buildList([
        const AssistantWorkItem(
          title: '验证清单',
          status: AssistantWorkStatus.inProgress,
        ),
      ]),
    );
    service.reads[1].complete(
      buildList([const AssistantWorkItem(title: '旧请求')]),
    );
    await tester.pumpAndSettle();
    // 切换会话后保持收起，当前步骤仍显示在标题栏。
    expect(find.text('验证清单'), findsOneWidget);
    expect(find.text('旧请求'), findsNothing);
  });

  testWidgets('空清单不渲染卡片', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: AssistantWorklistCard(worklist: null))),
    );
    await tester.pumpAndSettle();
    expect(find.text('工作清单'), findsNothing);
  });
}
