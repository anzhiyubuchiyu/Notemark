import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/app/router.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/note_graph/note_graph_layout.dart';
import 'package:notemark_desktop/features/note_graph/note_graph_page.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 关系图谱页：列表与图谱两视图、可折叠分组与上下文选择。
void main() {
  Future<ProviderContainer> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_note_graph_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDiagnostics diagnostics = AppDiagnostics();
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        diagnostics,
      ),
    ))!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          workbenchInitialSessionProvider.overrideWithValue(null),
        ],
        child: const NotemarkApp(),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return ProviderScope.containerOf(tester.element(find.byType(DesktopShell)));
  }

  Future<SpaceSessionHandle> openSession(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    final SpaceSessionHandle? session = await tester
        .runAsync<SpaceSessionHandle?>(
          () => container.read(activeSpaceSessionProvider.future),
        );
    expect(session, isNotNull);
    return session!;
  }

  ContentEntity note(String id, String title, {ContentKind? kind}) {
    return ContentEntity(
      id: id,
      kind: kind ?? ContentKind.document,
      title: title,
      createdMs: 1000,
      updatedMs: 1000,
    );
  }

  Future<void> seedGraph(
    WidgetTester tester,
    SpaceSessionHandle session, {
    required List<ContentEntity> contents,
    required List<ContentLink> links,
  }) async {
    await tester.runAsync(() async {
      for (final ContentEntity content in contents) {
        await session.content.insert(content);
      }
      for (final ContentLink link in links) {
        await session.links.addLink(link);
      }
    });
  }

  /// 打开关系图谱：只有从笔记进入的入口带 [contentId]。
  Future<void> openNoteGraph(WidgetTester tester, {String? contentId}) async {
    final String route = contentId == null || contentId.isEmpty
        ? AppRoutes.noteGraph
        : '${AppRoutes.noteGraph}?contentId=${Uri.encodeQueryComponent(contentId)}';
    appRouter.go(route);
    for (int index = 0; index < 12; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> tapView(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// 等图谱画布出现并完成自动取景。
  ///
  /// 整库并发跑测试时真实数据库读取可能慢于固定轮数：这里按真实时间轮询画布，
  /// 再多推一帧让布局后的自动取景落到变换控制器上。
  Future<void> waitForGraphView(WidgetTester tester) async {
    for (int round = 0; round < 40; round += 1) {
      await tester.pump();
      if (find.byType(InteractiveViewer).evaluate().isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 等到某段文案出现：正文索引重建与数据读取在并发跑测试时慢于固定轮数。
  Future<void> waitForText(WidgetTester tester, String text) async {
    for (int round = 0; round < 80; round += 1) {
      await tester.pump();
      if (find.text(text).evaluate().isNotEmpty) {
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  testWidgets('默认列表视图，可与图谱视图互相切换', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记', kind: ContentKind.note),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
        const ContentLink(
          sourceId: 'graph-c',
          targetId: 'graph-a',
          kind: 'reference',
          createdMs: 2000,
        ),
      ],
    );
    await openNoteGraph(tester, contentId: 'graph-a');

    expect(find.byType(NoteGraphPage), findsOneWidget);
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('反向链接（1）'), findsOneWidget);
    expect(find.text('当前笔记'), findsOneWidget);
    expect(find.text('Alpha 笔记'), findsOneWidget, reason: '按钮显示当前笔记');
    expect(
      find.descendant(
        of: find.byType(NoteGraphPage),
        matching: find.byType(InteractiveViewer),
      ),
      findsNothing,
      reason: '列表视图不渲染图谱画布',
    );

    await tapView(tester, '图谱');
    expect(
      find.descendant(
        of: find.byType(NoteGraphPage),
        matching: find.byType(InteractiveViewer),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('放大'), findsOneWidget);
    expect(find.byTooltip('适应窗口'), findsWidgets);
    expect(find.textContaining('个节点'), findsOneWidget);

    await tapView(tester, '列表');
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NoteGraphPage),
        matching: find.byType(InteractiveViewer),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('分组标题带计数，可逐组折叠与全部展开/折叠', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记', kind: ContentKind.note),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
        const ContentLink(
          sourceId: 'graph-c',
          targetId: 'graph-a',
          kind: 'reference',
          createdMs: 2000,
        ),
      ],
    );
    await openNoteGraph(tester, contentId: 'graph-a');

    // 从 Alpha 笔记进入：出链 Beta、入链 Gamma。
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('反向链接（1）'), findsOneWidget);
    expect(find.text('Beta 笔记'), findsOneWidget);
    expect(find.text('Gamma 笔记'), findsOneWidget);

    await tester.tap(find.text('引用的笔记（1）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('Beta 笔记'), findsNothing, reason: '折叠后隐藏出链行');
    expect(find.text('Gamma 笔记'), findsOneWidget);

    await tester.tap(find.text('引用的笔记（1）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Beta 笔记'), findsOneWidget);

    await tester.tap(find.byTooltip('折叠全部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('反向链接（1）'), findsOneWidget);
    expect(find.text('Beta 笔记'), findsNothing);
    expect(find.text('Gamma 笔记'), findsNothing);

    await tester.tap(find.byTooltip('展开全部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Beta 笔记'), findsOneWidget);
    expect(find.text('Gamma 笔记'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空分组展开给空提示，选择笔记后列表跟随', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-d', 'Delta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester, contentId: 'graph-a');

    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('反向链接（0）'), findsOneWidget);
    expect(find.text('暂无其他内容指向它。'), findsOneWidget);

    await tester.tap(find.text('Alpha 笔记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.tap(find.text('Delta 笔记').last);
    await tester.pumpAndSettle();

    expect(find.text('Delta 笔记'), findsOneWidget, reason: '选择器显示当前笔记');
    expect(find.text('引用的笔记（0）'), findsOneWidget);
    expect(find.text('反向链接（0）'), findsOneWidget);
    expect(find.text('还没有引用其他内容。'), findsOneWidget);
    expect(find.text('暂无其他内容指向它。'), findsOneWidget);
    expect(find.text('Beta 笔记'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击引用行打开对应文档', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester, contentId: 'graph-a');

    await tester.tap(find.text('Beta 笔记'));
    await tester.pump();
    for (int index = 0; index < 8; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    expect(
      router.routeInformationProvider.value.uri.path,
      AppRoutes.document('graph-b'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('图谱点选节点后列表视图跟随该节点', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
        const ContentLink(
          sourceId: 'graph-c',
          targetId: 'graph-a',
          kind: 'reference',
          createdMs: 2000,
        ),
      ],
    );
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await tester.pump(const Duration(milliseconds: 200));

    final Finder viewerFinder = find.descendant(
      of: find.byType(NoteGraphPage),
      matching: find.byType(InteractiveViewer),
    );
    final InteractiveViewer viewer = tester.widget<InteractiveViewer>(
      viewerFinder,
    );
    final Matrix4 transform = viewer.transformationController!.value;
    final NoteGraphNode gamma = await _layoutNode(tester, session, 'graph-c');
    final Offset canvasPoint = Offset(gamma.x, gamma.y);
    final Offset tapPoint =
        tester.getTopLeft(viewerFinder) +
        MatrixUtils.transformPoint(transform, canvasPoint);
    await tester.tapAt(tapPoint);
    await tester.pump();

    expect(find.text('Gamma 笔记'), findsOneWidget, reason: '信息条显示点选节点');
    expect(find.text('在列表中查看'), findsOneWidget);

    await tapView(tester, '列表');
    expect(find.text('Gamma 笔记'), findsOneWidget, reason: '选择器跟随图谱选中');
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('Alpha 笔记'), findsOneWidget);
    expect(find.text('反向链接（0）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有引用时分组计数为 0，图谱默认显示孤立节点', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: const <ContentLink>[],
    );
    await openNoteGraph(tester, contentId: 'graph-a');

    expect(find.text('引用的笔记（0）'), findsOneWidget);
    expect(find.text('反向链接（0）'), findsOneWidget);
    expect(find.text('还没有引用其他内容。'), findsOneWidget);
    expect(find.text('暂无其他内容指向它。'), findsOneWidget);
    expect(find.text('2 个节点'), findsOneWidget, reason: '默认显示全部节点');
    expect(find.text('0 条引用'), findsOneWidget);

    // 图谱默认把两篇没有引用的内容都画出来，右上角是「隐藏孤立节点」图标。
    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    expect(
      find.descendant(
        of: find.byType(NoteGraphPage),
        matching: find.byType(InteractiveViewer),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('隐藏孤立节点'), findsOneWidget);

    // 隐藏孤立节点后没有可画的内容：回到空状态，按钮变成「显示孤立节点」。
    await tester.tap(find.byKey(noteGraphIsolatedToggleKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('还没有建立引用'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NoteGraphPage),
        matching: find.byType(InteractiveViewer),
      ),
      findsNothing,
    );
    expect(find.byTooltip('显示孤立节点'), findsOneWidget);
    expect(find.text('0 个节点'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('适应窗口按当前显示的节点取景，缩放百分比同步', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    // 只有 Alpha → Beta 一条引用，其余 4 篇是孤立节点：默认全部显示时按全部取景，
    // 隐藏孤立节点后取景范围只围着这两篇转。
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
        note('graph-d', 'Delta 笔记'),
        note('graph-e', 'Epsilon 笔记'),
        note('graph-f', 'Zeta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await waitForGraphView(tester);

    final Finder viewerFinder = find.descendant(
      of: find.byType(NoteGraphPage),
      matching: find.byType(InteractiveViewer),
    );
    final Rect canvas = tester.getRect(viewerFinder);
    final TransformationController controller = tester
        .widget<InteractiveViewer>(viewerFinder)
        .transformationController!;
    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    final Set<String> linked = <String>{'graph-a', 'graph-b'};
    final Set<String> all = <String>{
      for (final NoteGraphNode node in nodes) node.id,
    };

    // 默认显示全部节点：进入图谱即按全部节点取景。
    expect(find.text('6 个节点'), findsOneWidget);
    expect(
      controller.value.storage[0],
      closeTo(
        _expectedFitScale(canvas.size, _canvasBoundsOf(nodes, all)),
        0.002,
      ),
    );
    _expectFitCentered(canvas, controller.value, nodes, all);

    // 右上角图标隐藏孤立节点：只剩两篇，再适应窗口只围着这两篇。
    await tester.tap(find.byKey(noteGraphIsolatedToggleKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('2 个节点'), findsOneWidget);
    await tester.tap(find.text('适应窗口'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final double expectedLinked = _expectedFitScale(
      canvas.size,
      _canvasBoundsOf(nodes, linked),
    );
    expect(controller.value.storage[0], closeTo(expectedLinked, 0.002));
    expect(
      find.text('${(controller.value.storage[0] * 100).round()}%'),
      findsOneWidget,
    );
    _expectFitCentered(canvas, controller.value, nodes, linked);

    // 手动缩放平移后，点「适应窗口」立即回到当前显示范围的取景结果。
    controller.value = Matrix4.identity()
      ..translateByDouble(-420, -300, 0, 1)
      ..scaleByDouble(2.4, 2.4, 1, 1);
    await tester.pump();
    expect(find.text('240%'), findsOneWidget);
    await tester.tap(find.text('适应窗口'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.value.storage[0], closeTo(expectedLinked, 0.002));
    _expectFitCentered(canvas, controller.value, nodes, linked);

    // 再次显示孤立节点：取景范围回到全部节点。
    await tester.tap(find.byKey(noteGraphIsolatedToggleKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('适应窗口'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      controller.value.storage[0],
      closeTo(
        _expectedFitScale(canvas.size, _canvasBoundsOf(nodes, all)),
        0.002,
      ),
    );
    _expectFitCentered(canvas, controller.value, nodes, all);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动缩放平移后切换视图不会被自动拉回', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await waitForGraphView(tester);

    final Finder viewerFinder = find.descendant(
      of: find.byType(NoteGraphPage),
      matching: find.byType(InteractiveViewer),
    );
    final TransformationController controller = tester
        .widget<InteractiveViewer>(viewerFinder)
        .transformationController!;
    controller.value = Matrix4.identity()
      ..translateByDouble(-321, -222, 0, 1)
      ..scaleByDouble(1.7, 1.7, 1, 1);
    await tester.pump();
    final List<double> manual = List<double>.of(controller.value.storage);

    // 列表与图谱之间来回切换：没有重新布局也没有首次加载，视图保持手动位置。
    await tapView(tester, '列表');
    await tapView(tester, '图谱');
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.value.storage, manual, reason: '切换视图不把视图拉回取景位置');
    expect(tester.takeException(), isNull);
  });

  testWidgets('只有两个节点一条引用时聚在画布中部', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await waitForGraphView(tester);

    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    final NoteGraphNode alpha = nodes.firstWhere(
      (NoteGraphNode node) => node.id == 'graph-a',
    );
    final NoteGraphNode beta = nodes.firstWhere(
      (NoteGraphNode node) => node.id == 'graph-b',
    );
    // 两个节点不再被摊到画布两端：距离只占画布短边的一半上下，包围盒居中。
    final double distance = math.sqrt(
      math.pow(alpha.x - beta.x, 2) + math.pow(alpha.y - beta.y, 2),
    );
    expect(distance, lessThan(1100 * 0.8), reason: '两点聚在画布中部，不是一条长线');
    expect((alpha.x + beta.x) / 2, closeTo(1600 / 2, 1));
    expect((alpha.y + beta.y) / 2, closeTo(1100 / 2, 1));

    // 取景后两节点都在画布内、留白对称，圆点在屏幕上仍有可见的直径。
    final Finder viewerFinder = find.descendant(
      of: find.byType(NoteGraphPage),
      matching: find.byType(InteractiveViewer),
    );
    final Rect canvas = tester.getRect(viewerFinder);
    final TransformationController controller = tester
        .widget<InteractiveViewer>(viewerFinder)
        .transformationController!;
    final Set<String> visible = <String>{'graph-a', 'graph-b'};
    _expectFitCentered(canvas, controller.value, nodes, visible);
    expect(
      _nodeRadius(alpha) * controller.value.storage[0],
      greaterThanOrEqualTo(5),
      reason: '小图下圆点仍看得清',
    );

    // 手动缩小后点「适应窗口」：立即回到两节点的取景结果并居中。
    controller.value = Matrix4.identity()
      ..translateByDouble(-120, -90, 0, 1)
      ..scaleByDouble(0.5, 0.5, 1, 1);
    await tester.pump();
    await tester.tap(find.text('适应窗口'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      controller.value.storage[0],
      closeTo(
        _expectedFitScale(canvas.size, _canvasBoundsOf(nodes, visible)),
        0.002,
      ),
    );
    _expectFitCentered(canvas, controller.value, nodes, visible);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有 contentId 时保持未选中笔记，列表给空态提示', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);

    // 没有上下文：不自动挑一篇笔记，列表给出空态提示，选择入口仍可点。
    expect(find.text('未选中笔记'), findsOneWidget);
    expect(
      find.text('从一篇笔记打开关系图谱，或在上方「选择笔记」里挑一篇，查看它的引用与反向链接。'),
      findsOneWidget,
    );
    expect(find.text('当前笔记'), findsOneWidget);
    expect(find.text('选择笔记'), findsOneWidget, reason: '未选中时按钮显示占位文案');
    expect(find.text('引用的笔记（1）'), findsNothing);

    // 图谱视图同样没有选中：信息条不出现，节点仍可点选。
    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    expect(find.text('打开文档'), findsNothing, reason: '未选中不显示信息条');
    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    final NoteGraphNode alpha = nodes.firstWhere(
      (NoteGraphNode node) => node.id == 'graph-a',
    );
    final Finder viewerFinder = find.descendant(
      of: find.byType(NoteGraphPage),
      matching: find.byType(InteractiveViewer),
    );
    final Matrix4 transform = tester
        .widget<InteractiveViewer>(viewerFinder)
        .transformationController!
        .value;
    await tester.tapAt(
      tester.getTopLeft(viewerFinder) +
          MatrixUtils.transformPoint(transform, Offset(alpha.x, alpha.y)),
    );
    await tester.pump();
    expect(find.text('Alpha 笔记'), findsOneWidget, reason: '点选后信息条出现');
    expect(find.text('打开文档'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带 contentId 进入选中该笔记，切换视图不自动补选', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
        const ContentLink(
          sourceId: 'graph-c',
          targetId: 'graph-a',
          kind: 'reference',
          createdMs: 2000,
        ),
      ],
    );
    await openNoteGraph(tester, contentId: 'graph-a');

    // 入口带回的笔记即初始选中；按钮显示它的标题。
    expect(find.text('Alpha 笔记'), findsOneWidget);
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(find.text('反向链接（1）'), findsOneWidget);

    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    expect(find.text('打开文档'), findsOneWidget, reason: '图谱沿用同一选中项');
    await tapView(tester, '列表');
    expect(find.text('引用的笔记（1）'), findsOneWidget);

    // 入口带回的内容不存在：保持未选中，不自动补选别的笔记。
    // 换上下文会新开一个标签，旧标签不参与断言，这里只看新入口的页面。
    appRouter.go('${AppRoutes.noteGraph}?contentId=missing-id');
    await waitForText(tester, '未选中笔记');
    final Finder missing = find.byWidgetPredicate(
      (Widget widget) =>
          widget is NoteGraphPage && widget.contentId == 'missing-id',
    );
    expect(missing, findsOneWidget);
    expect(
      find.descendant(of: missing, matching: find.text('未选中笔记')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: missing, matching: find.text('选择笔记')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: missing, matching: find.text('引用的笔记（1）')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('选择笔记弹窗：搜索过滤、点选、Esc 与空结果', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);

    // 打开弹窗：搜索框 + 全部候选，列表是固定行高的虚拟化列表。
    await tester.tap(find.text('选择笔记'));
    await tester.pumpAndSettle();
    final Finder dialog = find.byType(Dialog);
    expect(dialog, findsOneWidget);
    expect(find.text('搜索笔记标题、类型或标签'), findsOneWidget);
    expect(find.text('Alpha 笔记'), findsOneWidget);
    expect(find.text('Beta 笔记'), findsOneWidget);
    expect(find.text('Gamma 笔记'), findsOneWidget);
    expect(
      tester
          .widget<ListView>(
            find.descendant(of: dialog, matching: find.byType(ListView)),
          )
          .itemExtent,
      44,
      reason: '行高 44 的虚拟化列表',
    );

    // 搜索即时过滤。
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      'Beta',
    );
    await tester.pump();
    expect(find.text('Beta 笔记'), findsOneWidget);
    expect(find.text('Alpha 笔记'), findsNothing);
    expect(find.text('Gamma 笔记'), findsNothing);

    // 点选一行：关闭弹窗并切到该笔记。
    await tester.tap(find.text('Beta 笔记'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text('Beta 笔记'), findsOneWidget, reason: '按钮显示选中的笔记');

    // 空结果提示。
    await tester.tap(find.text('Beta 笔记'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      '没有这样的笔记',
    );
    await tester.pump();
    expect(find.text('没有匹配的笔记'), findsOneWidget);

    // Esc 关闭，选中项不变。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Beta 笔记'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从笔记编辑器进入时地址带 contentId 并选中该笔记', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    appRouter.go(AppRoutes.document('graph-a'));
    for (int index = 0; index < 16; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    final Finder graphButton = find.byTooltip('关系图谱');
    expect(graphButton, findsOneWidget);
    await tester.tap(graphButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.noteGraph);
    expect(
      router.routeInformationProvider.value.uri.queryParameters['contentId'],
      'graph-a',
      reason: '编辑器入口带回当前笔记',
    );
    // 图谱要先读完正文索引才渲染：按真实时间等入口带回的笔记被选中。
    await waitForText(tester, '引用的笔记（1）');
    expect(
      find.descendant(
        of: find.byType(NoteGraphPage),
        matching: find.text('Alpha 笔记'),
      ),
      findsOneWidget,
      reason: '按钮显示入口带回的笔记',
    );
    expect(find.text('引用的笔记（1）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从笔记进入时高亮入口笔记与直连节点，其余淡化', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    // 从 Alpha 笔记进入：Alpha 与它的出链 Beta 最亮，无关的 Gamma 淡化。
    await openNoteGraph(tester, contentId: 'graph-a');
    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    NoteGraphNode nodeOf(String id) =>
        nodes.firstWhere((NoteGraphNode node) => node.id == id);

    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-a')),
      greaterThan(200),
      reason: '入口带回的笔记本身不淡化',
    );
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-b')),
      greaterThan(200),
      reason: '直接相连的节点同样高亮',
    );
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-c')),
      inInclusiveRange(40, 140),
      reason: '无关节点淡化到约 0.3 不透明度',
    );

    // 点空白取消选中：主次消失，所有节点回到同一亮度。
    final Matrix4 transform = tester
        .widget<InteractiveViewer>(_viewerFinder())
        .transformationController!
        .value;
    await tester.tapAt(
      _blankScreenPoint(tester, nodes: nodes, transform: transform),
    );
    await tester.pumpAndSettle();
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-c')),
      greaterThan(200),
      reason: '取消选中后不再分主次',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('悬停节点高亮它的关系，移开恢复', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    // 没有 contentId：进入时不分主次，所有节点同一亮度。
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    NoteGraphNode nodeOf(String id) =>
        nodes.firstWhere((NoteGraphNode node) => node.id == id);
    final Matrix4 transform = tester
        .widget<InteractiveViewer>(_viewerFinder())
        .transformationController!
        .value;
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-c')),
      greaterThan(200),
      reason: '不分主次时节点等亮',
    );

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(
      _screenOf(nodeOf('graph-a'), transform, tester.getRect(_viewerFinder())),
    );
    await tester.pumpAndSettle();
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-c')),
      inInclusiveRange(40, 140),
      reason: '悬停 Alpha 时无关的 Gamma 淡化',
    );
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-b')),
      greaterThan(200),
      reason: '直连的 Beta 保持明亮',
    );

    await mouse.moveTo(
      _blankScreenPoint(tester, nodes: nodes, transform: transform),
    );
    await tester.pumpAndSettle();
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-c')),
      greaterThan(200),
      reason: '鼠标移开后恢复',
    );
    await mouse.removePointer();
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖拽节点移动它，拖拽空白仍平移画布，重新布局清零位移', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    final NoteGraphNode alpha = nodes.firstWhere(
      (NoteGraphNode node) => node.id == 'graph-a',
    );
    final TransformationController controller = tester
        .widget<InteractiveViewer>(_viewerFinder())
        .transformationController!;
    final List<double> beforeTransform = List<double>.of(
      controller.value.storage,
    );
    final Offset alphaScreen = _screenOf(
      alpha,
      controller.value,
      tester.getRect(_viewerFinder()),
    );

    // 按住节点圆点拖动：节点跟着走，画布不动，也不触发点选。
    // 拖向画布内侧，保证松手后节点仍在视口里可点选。
    const Offset delta = Offset(-80, -70);
    final TestGesture drag = await tester.startGesture(
      alphaScreen,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(4, 0));
    await drag.moveBy(delta);
    await tester.pump();
    expect(find.text('打开文档'), findsNothing, reason: '拖节点过程中不呈现选中态');
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.value.storage, beforeTransform, reason: '拖节点只移动节点，不平移画布');
    expect(find.text('打开文档'), findsNothing, reason: '拖节点不触发点选');

    // 节点确实移到指针处：在新位置点选能选中它。
    await tester.tapAt(alphaScreen + delta);
    await tester.pumpAndSettle();
    expect(find.text('打开文档'), findsOneWidget, reason: '拖动后的位置可点选');
    expect(find.text('Alpha 笔记'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 空白处拖动仍然平移画布。
    final Offset blank = _blankScreenPoint(
      tester,
      nodes: nodes,
      transform: controller.value,
    );
    final TestGesture pan = await tester.startGesture(
      blank,
      kind: PointerDeviceKind.mouse,
    );
    await pan.moveBy(const Offset(4, 0));
    await pan.moveBy(const Offset(-50, -30));
    await pan.up();
    await tester.pumpAndSettle();
    expect(
      controller.value.storage,
      isNot(beforeTransform),
      reason: '空白拖动平移画布',
    );

    // 重新布局：手动拖动的位移清零，节点回到新种子的布局位置。
    await tester.tap(find.text('重新布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final (List<NoteGraphNode> relaid, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session, seed: 18);
    final NoteGraphNode alphaAfter = relaid.firstWhere(
      (NoteGraphNode node) => node.id == 'graph-a',
    );
    final TransformationController afterController = tester
        .widget<InteractiveViewer>(_viewerFinder())
        .transformationController!;
    await tester.tapAt(
      _screenOf(
        alphaAfter,
        afterController.value,
        tester.getRect(_viewerFinder()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Alpha 笔记'), findsOneWidget, reason: '重新布局后节点回到新布局的位置');
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动效时高亮直接落位，不经过过渡', (WidgetTester tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle session = await openSession(tester, container);
    await seedGraph(
      tester,
      session,
      contents: <ContentEntity>[
        note('graph-a', 'Alpha 笔记'),
        note('graph-b', 'Beta 笔记'),
        note('graph-c', 'Gamma 笔记'),
      ],
      links: <ContentLink>[
        const ContentLink(
          sourceId: 'graph-a',
          targetId: 'graph-b',
          kind: 'reference',
          createdMs: 1000,
        ),
      ],
    );
    await openNoteGraph(tester);
    await tapView(tester, '图谱');
    await waitForGraphView(tester);
    final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) =
        await _layoutGraph(tester, session);
    NoteGraphNode nodeOf(String id) =>
        nodes.firstWhere((NoteGraphNode node) => node.id == id);
    final Matrix4 transform = tester
        .widget<InteractiveViewer>(_viewerFinder())
        .transformationController!
        .value;

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(
      _screenOf(nodeOf('graph-a'), transform, tester.getRect(_viewerFinder())),
    );
    // 只推一帧：开启「减少动效」后淡化立即落位，不等 160ms 过渡。
    await tester.pump();
    expect(
      await _canvasNodeAlpha(tester, nodeOf('graph-c')),
      inInclusiveRange(40, 140),
      reason: '减少动效时不经过过渡，高亮与淡化直接落位',
    );
    await mouse.removePointer();
    expect(tester.takeException(), isNull);
  });
}

/// 按页面使用的布局参数复算图谱：节点与边都与页面加载的数据一致。
Future<(List<NoteGraphNode>, List<NoteGraphEdge>)> _layoutGraph(
  WidgetTester tester,
  SpaceSessionHandle session, {
  int seed = 17,
}) async {
  final List<ContentEntity>? contents = await tester.runAsync(
    () => session.content.list(limit: 600),
  );
  final List<ContentLink>? links = await tester.runAsync(
    () => session.links.allLinks(),
  );
  final Set<String> existing = <String>{
    for (final ContentEntity item in contents!)
      if (item.kind != ContentKind.folder) item.id,
  };
  final List<NoteGraphEdge> edges = <NoteGraphEdge>[];
  final Set<String> seen = <String>{};
  for (final ContentLink link in links!) {
    if (link.sourceId == link.targetId) {
      continue;
    }
    if (!existing.contains(link.sourceId) ||
        !existing.contains(link.targetId)) {
      continue;
    }
    final String key = '${link.sourceId}>${link.targetId}';
    if (!seen.add(key)) {
      continue;
    }
    edges.add(NoteGraphEdge(sourceId: link.sourceId, targetId: link.targetId));
  }
  final List<NoteGraphNode> nodes = <NoteGraphNode>[
    for (final ContentEntity item in contents)
      NoteGraphNode(
        id: item.id,
        title: item.title.trim().isEmpty ? '未命名内容' : item.title.trim(),
        kind: item.kind.wireName,
      ),
  ];
  NoteGraphLayout.compute(nodes, edges, width: 1600, height: 1100, seed: seed);
  return (nodes, edges);
}

/// 按页面使用的布局参数复算节点坐标，供画布点选定位。
Future<NoteGraphNode> _layoutNode(
  WidgetTester tester,
  SpaceSessionHandle session,
  String id,
) async {
  final (List<NoteGraphNode> nodes, List<NoteGraphEdge> _) = await _layoutGraph(
    tester,
    session,
  );
  return nodes.firstWhere((NoteGraphNode node) => node.id == id);
}

/// 页面的节点半径规则：孤立节点更小，连接度越高越大（上限 8 度）。
double _nodeRadius(NoteGraphNode node) =>
    node.degree == 0 ? 6 : (6 + math.min(node.degree, 8) * 1.4);

/// 一组节点在画布坐标系里的包围盒（含节点半径）。
Rect _canvasBoundsOf(List<NoteGraphNode> nodes, Set<String> ids) {
  double left = double.infinity;
  double top = double.infinity;
  double right = -double.infinity;
  double bottom = -double.infinity;
  for (final NoteGraphNode node in nodes) {
    if (!ids.contains(node.id)) {
      continue;
    }
    final double radius = _nodeRadius(node);
    left = math.min(left, node.x - radius);
    top = math.min(top, node.y - radius);
    right = math.max(right, node.x + radius);
    bottom = math.max(bottom, node.y + radius);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

/// 页面「适应窗口」的缩放：可见节点包围盒四周各留 48px，缩放夹在 0.2–2.6。
double _expectedFitScale(ui.Size viewport, Rect bounds) => math
    .min(
      math.max(viewport.width - 96, 1) / math.max(bounds.width, 1),
      math.max(viewport.height - 96, 1) / math.max(bounds.height, 1),
    )
    .clamp(0.2, 2.6);

/// 可见节点在画布视口里的屏幕包围盒（节点圆心 ± 半径按缩放换算）。
Rect _screenBoundsOf(
  Rect canvas,
  Matrix4 transform,
  List<NoteGraphNode> nodes,
  Set<String> ids,
) {
  final double scale = transform.storage[0].abs();
  double left = double.infinity;
  double top = double.infinity;
  double right = -double.infinity;
  double bottom = -double.infinity;
  for (final NoteGraphNode node in nodes) {
    if (!ids.contains(node.id)) {
      continue;
    }
    final Offset center =
        canvas.topLeft +
        MatrixUtils.transformPoint(transform, Offset(node.x, node.y));
    final double radius = _nodeRadius(node) * scale;
    left = math.min(left, center.dx - radius);
    top = math.min(top, center.dy - radius);
    right = math.max(right, center.dx + radius);
    bottom = math.max(bottom, center.dy + radius);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

/// 取景结果：可见节点都在画布内，且上下、左右留白对称。
void _expectFitCentered(
  Rect canvas,
  Matrix4 transform,
  List<NoteGraphNode> nodes,
  Set<String> ids,
) {
  final Rect screen = _screenBoundsOf(canvas, transform, nodes, ids);
  expect(
    screen.left,
    greaterThanOrEqualTo(canvas.left - 0.5),
    reason: '可见节点在画布内',
  );
  expect(screen.right, lessThanOrEqualTo(canvas.right + 0.5));
  expect(screen.top, greaterThanOrEqualTo(canvas.top - 0.5));
  expect(screen.bottom, lessThanOrEqualTo(canvas.bottom + 0.5));
  expect(
    screen.left - canvas.left,
    closeTo(canvas.right - screen.right, 1.5),
    reason: '左右留白对称',
  );
  expect(
    screen.top - canvas.top,
    closeTo(canvas.bottom - screen.bottom, 1.5),
    reason: '上下留白对称',
  );
}

/// 关系图谱画布视口的查找器。
Finder _viewerFinder() => find.descendant(
  of: find.byType(NoteGraphPage),
  matching: find.byType(InteractiveViewer),
);

/// 节点圆心在屏幕上的坐标：画布视口左上角叠加当前变换。
Offset _screenOf(NoteGraphNode node, Matrix4 transform, Rect canvas) =>
    canvas.topLeft +
    MatrixUtils.transformPoint(transform, Offset(node.x, node.y));

/// 画布绘制区（1600×1100）里某个画布坐标的像素 Alpha（0–255）。
///
/// 画布内的底色透明：节点填充的不透明度直接体现在像素 Alpha 上，
/// 1.0 约 255、淡化后的 0.3 约 76。
Future<int> _canvasAlphaAt(WidgetTester tester, Offset canvasPoint) async {
  final RenderRepaintBoundary boundary = tester.renderObject(
    find.byKey(noteGraphCanvasBoundaryKey),
  );
  final int? alpha = await tester.runAsync<int?>(() async {
    final ui.Image image = await boundary.toImage();
    try {
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null) {
        return null;
      }
      final int x = canvasPoint.dx.round().clamp(0, image.width - 1);
      final int y = canvasPoint.dy.round().clamp(0, image.height - 1);
      return data.getUint8((y * image.width + x) * 4 + 3);
    } finally {
      image.dispose();
    }
  });
  expect(alpha, isNotNull);
  return alpha!;
}

/// 节点圆心处的像素 Alpha：用来判断该节点当前是否被淡化。
Future<int> _canvasNodeAlpha(WidgetTester tester, NoteGraphNode node) =>
    _canvasAlphaAt(tester, Offset(node.x, node.y));

/// 画布内容里一块空白的屏幕坐标：不在任何节点（含半径 + 10）与右下角缩放条上。
Offset _blankScreenPoint(
  WidgetTester tester, {
  required List<NoteGraphNode> nodes,
  required Matrix4 transform,
}) {
  final Rect canvas = tester.getRect(_viewerFinder());
  final Rect zoomBar = Rect.fromLTWH(
    canvas.right - 220,
    canvas.bottom - 60,
    220,
    60,
  );
  final Matrix4 inverse = Matrix4.inverted(transform);
  for (double dy = 10; dy < canvas.height - 10; dy += 12) {
    for (double dx = 10; dx < canvas.width - 10; dx += 12) {
      final Offset screen = canvas.topLeft + Offset(dx, dy);
      if (zoomBar.contains(screen)) {
        continue;
      }
      final Offset point = MatrixUtils.transformPoint(
        inverse,
        screen - canvas.topLeft,
      );
      if (point.dx < 0 || point.dy < 0 || point.dx > 1600 || point.dy > 1100) {
        continue;
      }
      final bool onNode = nodes.any(
        (NoteGraphNode node) =>
            (Offset(node.x, node.y) - point).distance <= _nodeRadius(node) + 10,
      );
      if (onNode) {
        continue;
      }
      return screen;
    }
  }
  fail('画布内没有可用的空白位置');
}
