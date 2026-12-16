import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 动效组件的状态与「减少动态效果」回归。
void main() {
  testWidgets('短加载不闪转圈，减少动态效果时占位与按键保持可用', (tester) async {
    int taps = 0;
    Widget harness(bool reduced) => MaterialApp(
      theme: NotemarkTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Scaffold(
          body: Column(
            children: [
              const NotemarkLoading(),
              const NotemarkSkeletonList(rows: 2),
              NotemarkPressScale(onTap: () => taps++, child: const Text('打开')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(harness(false));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump(AppDuration.normal);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(NotemarkSkeletonGroup), findsOneWidget);
    expect(find.byType(NotemarkSkeleton), findsNWidgets(6));
    await tester.pumpWidget(harness(true));
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  Widget host(Widget child, {bool reduced = false}) {
    return MaterialApp(
      theme: NotemarkTheme.light(),
      home: Builder(
        builder: (BuildContext context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: Scaffold(body: child),
        ),
      ),
    );
  }

  test('已登记的图标名都有对应资产文件', () {
    for (final String name in LucideIcons.names) {
      final File asset = File('assets/icons/lucide/$name.svg');
      expect(asset.existsSync(), isTrue, reason: '$name.svg 缺失');
    }
  });

  testWidgets('减少动态效果下交叉淡入直接切换内容', (WidgetTester tester) async {
    String text = '第一页';
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  update = setState;
                  return NotemarkFadeSwitcher(
                    child: Text(text, key: ValueKey<String>(text)),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('第一页'), findsOneWidget);

    update(() => text = '第二页');
    await tester.pump();
    expect(find.text('第一页'), findsNothing, reason: '减少动效时不保留淡出中的旧内容');
    expect(find.text('第二页'), findsOneWidget);
  });

  testWidgets('内容切换时新旧内容交叉淡入，过渡结束后只剩新内容', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        NotemarkFadeSwitcher(
          child: const Text('第一页', key: ValueKey<String>('a')),
        ),
      ),
    );
    await tester.pumpWidget(
      host(
        NotemarkFadeSwitcher(
          child: const Text('第二页', key: ValueKey<String>('b')),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('第一页'), findsOneWidget, reason: '旧内容应在淡出中');
    expect(find.text('第二页'), findsOneWidget, reason: '新内容应在淡入中');
    await tester.pumpAndSettle();
    expect(find.text('第一页'), findsNothing);
    expect(find.text('第二页'), findsOneWidget);
  });

  testWidgets('可收起槽位隐藏时不挂载子件，展开时淡入', (WidgetTester tester) async {
    Widget build(bool visible) => host(
      NotemarkAnimatedRevealSlot(
        visible: visible,
        child: const TextField(decoration: InputDecoration(hintText: '查找')),
      ),
    );
    await tester.pumpWidget(build(false));
    expect(find.byType(TextField), findsNothing, reason: '隐藏的查找栏不应占资源');
    await tester.pumpWidget(build(true));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget, reason: '展开后查找栏出现');
    await tester.pumpWidget(build(false));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing, reason: '收起后查找栏卸载');
  });

  testWidgets('可折叠区域收起后仍保留子件状态', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        Column(
          children: <Widget>[
            NotemarkAnimatedExpand(
              expanded: true,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) =>
                    const Text('折叠内容'),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      host(
        Column(
          children: <Widget>[
            NotemarkAnimatedExpand(
              expanded: false,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) =>
                    const Text('折叠内容'),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 收起后子件仍在树上（保持状态），但可视高度归零、不可交互。
    expect(find.text('折叠内容'), findsOneWidget);
    expect(tester.getSize(find.byType(NotemarkAnimatedExpand)).height, 0);
  });

  testWidgets('伸展容器按终态尺寸布局并在收起后停止占用宽度', (WidgetTester tester) async {
    Widget build(bool visible) => host(
      Row(
        children: <Widget>[
          NotemarkAnimatedExtent(
            visible: visible,
            extent: 220,
            duration: AppDuration.normal,
            child: const SizedBox.expand(child: Text('列表面板')),
          ),
          const Expanded(child: ColoredBox(color: Color(0xFFEEEEEE))),
        ],
      ),
    );
    await tester.pumpWidget(build(true));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(NotemarkAnimatedExtent)).width, 220);
    expect(find.text('列表面板'), findsOneWidget);

    await tester.pumpWidget(build(false));
    await tester.pump(const Duration(milliseconds: 100));
    final double midway = tester
        .getSize(find.byType(NotemarkAnimatedExtent))
        .width;
    expect(midway, greaterThan(0));
    expect(midway, lessThan(220));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(NotemarkAnimatedExtent)).width, 0);
    expect(find.text('列表面板'), findsOneWidget, reason: '收起后保留子件状态');
  });

  testWidgets('减少动态效果下伸展容器直达终态', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        Row(
          children: <Widget>[
            NotemarkAnimatedExtent(
              visible: false,
              extent: 220,
              child: const SizedBox.expand(),
            ),
          ],
        ),
        reduced: true,
      ),
    );
    await tester.pump();
    expect(tester.getSize(find.byType(NotemarkAnimatedExtent)).width, 0);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('减少动态效果下展开容器直达终态', (WidgetTester tester) async {
    bool expanded = true;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  update = setState;
                  return NotemarkAnimatedExpand(
                    expanded: expanded,
                    child: const SizedBox(height: 40, width: 120),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.getSize(find.byType(NotemarkAnimatedExpand)).height, 40);

    update(() => expanded = false);
    await tester.pump();
    expect(tester.getSize(find.byType(NotemarkAnimatedExpand)).height, 0);
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('减少动态效果下可展开槽位直接出现与消失', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        NotemarkAnimatedRevealSlot(visible: false, child: const Text('查找栏')),
        reduced: true,
      ),
    );
    expect(find.text('查找栏'), findsNothing);
    await tester.pumpWidget(
      host(
        NotemarkAnimatedRevealSlot(visible: true, child: const Text('查找栏')),
        reduced: true,
      ),
    );
    await tester.pump();
    expect(find.text('查找栏'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '零时长不应触发 AnimatedSize 布局断言');
    await tester.pumpWidget(
      host(
        NotemarkAnimatedRevealSlot(visible: false, child: const Text('查找栏')),
        reduced: true,
      ),
    );
    await tester.pump();
    expect(find.text('查找栏'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('交互区把悬停与按住翻译成进度值', (WidgetTester tester) async {
    double hover = 0;
    double press = 0;
    await tester.pumpWidget(
      host(
        NotemarkInteractive(
          onTap: () {},
          builder: (BuildContext context, NotemarkInteractionState state) {
            hover = state.hover;
            press = state.press;
            return const SizedBox(width: 80, height: 40);
          },
        ),
      ),
    );
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(() => mouse.removePointer());
    await mouse.moveTo(tester.getCenter(find.byType(NotemarkInteractive)));
    await tester.pumpAndSettle();
    expect(hover, closeTo(1, 0.001));

    await mouse.down(tester.getCenter(find.byType(NotemarkInteractive)));
    await tester.pump();
    await tester.pump(AppDuration.fast);
    expect(press, closeTo(1, 0.001));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(press, closeTo(0, 0.001));
  });

  testWidgets('图标切换与展开箭头在减少动态效果下直接到达终态', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        Column(
          children: <Widget>[
            const NotemarkIconSwap(name: 'sun', size: 16),
            const NotemarkChevron(expanded: false, size: 16),
          ],
        ),
        reduced: true,
      ),
    );
    expect(find.byType(NotemarkIconSwap), findsOneWidget);
    expect(find.byType(NotemarkChevron), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('对话框入口返回结果并带过渡', (WidgetTester tester) async {
    String? result;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async {
              result = await showNotemarkDialog<String>(
                context: context,
                builder: (BuildContext dialogContext) => AlertDialog(
                  content: const Text('弹层内容'),
                  actions: <Widget>[
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop('ok'),
                      child: const Text('确定'),
                    ),
                  ],
                ),
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    expect(find.text('弹层内容'), findsOneWidget);
    await tester.pumpAndSettle();
    // 对话框必须带深色遮罩，否则浮层与底下的页面糊在一起。
    expect(
      tester
          .widgetList<ModalBarrier>(find.byType(ModalBarrier))
          .any((ModalBarrier barrier) => barrier.color != null),
      isTrue,
      reason: '对话框应带遮罩色',
    );
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, 'ok');
    expect(find.text('弹层内容'), findsNothing);
  });
}
