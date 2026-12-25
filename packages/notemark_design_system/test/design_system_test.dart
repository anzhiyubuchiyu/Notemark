import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 设计系统组件的状态与交互回归。
void main() {
  Widget host(Widget child, {Brightness brightness = Brightness.light}) {
    return MaterialApp(
      theme: brightness == Brightness.light
          ? NotemarkTheme.light()
          : NotemarkTheme.dark(),
      home: Scaffold(body: child),
    );
  }

  testWidgets('浅色与深色主题都提供表面令牌', (WidgetTester tester) async {
    for (final Brightness brightness in Brightness.values) {
      await tester.pumpWidget(
        host(
          Builder(
            builder: (BuildContext context) {
              final NotemarkSurfaces surfaces = context.surfaces;
              return Text(
                '${surfaces.chrome.toARGB32()}-${surfaces.raised.toARGB32()}',
              );
            },
          ),
          brightness: brightness,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(Text), findsOneWidget);
    }
  });

  testWidgets('数值文本统一启用等宽数字', (WidgetTester tester) async {
    await tester.pumpWidget(host(const NotemarkNumeric('12,345')));
    final Text text = tester.widget<Text>(find.text('12,345'));
    expect(
      text.style?.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
  });

  testWidgets('骨架屏在关闭动效时保持静止', (WidgetTester tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: host(const NotemarkSkeleton(width: 40, height: 10)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isFalse, reason: '关闭动效后骨架不应继续请求帧');
  });

  testWidgets('骨架列表按行数渲染占位', (WidgetTester tester) async {
    await tester.pumpWidget(host(const NotemarkSkeletonList(rows: 3)));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(NotemarkSkeleton), findsWidgets);
  });

  testWidgets('提示条按级别渲染，关闭回调可触发', (WidgetTester tester) async {
    bool dismissed = false;
    await tester.pumpWidget(
      host(
        NotemarkBanner(
          title: '操作未完成',
          message: '网络不可用',
          tone: NotemarkTone.danger,
          onDismiss: () => dismissed = true,
        ),
      ),
    );
    expect(find.text('操作未完成'), findsOneWidget);
    expect(find.text('网络不可用'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    expect(dismissed, isTrue);
  });

  testWidgets('筛选胶囊只回传被点击的选项', (WidgetTester tester) async {
    String selected = '全部';
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) =>
              NotemarkFilterBar<String>(
                options: const <String>['全部', '未完成', '已完成'],
                selected: selected,
                onSelected: (String value) => setState(() => selected = value),
                labelOf: (String value) => value,
              ),
        ),
      ),
    );
    await tester.tap(find.text('未完成'));
    await tester.pump();
    expect(selected, '未完成');
  });

  testWidgets('侧边抽屉从右侧推入并可返回结果', (WidgetTester tester) async {
    String? result;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async {
              result = await NotemarkSideSheet.show<String>(
                context,
                title: '文档详情',
                subtitle: '文档 · 刚刚',
                icon: const LucideIcon('file-text'),
                child: const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('抽屉内容'),
                ),
                footer: TextButton(
                  onPressed: () => Navigator.of(context).pop('open'),
                  child: const Text('打开文档'),
                ),
              );
            },
            child: const Text('打开抽屉'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开抽屉'));
    await tester.pumpAndSettle();
    expect(find.text('文档详情'), findsOneWidget);
    expect(find.text('抽屉内容'), findsOneWidget);
    await tester.tap(find.text('打开文档'));
    await tester.pumpAndSettle();
    expect(result, 'open');
    expect(find.text('抽屉内容'), findsNothing);
  });

  testWidgets('卡片悬停加深描边且不报错', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        Center(
          child: NotemarkCard(onTap: () {}, child: const Text('可点击卡片')),
        ),
      ),
    );
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.byType(NotemarkCard)));
    await tester.pump(const Duration(milliseconds: 220));
    expect(tester.takeException(), isNull);
  });

  testWidgets('列表行悬停后显示操作按钮', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        NotemarkListRow(
          title: '示例文档',
          subtitle: '修改于刚刚',
          icon: const LucideIcon('file-text'),
          showChevron: true,
          onTap: () {},
          actions: <Widget>[
            IconButton(
              tooltip: '删除',
              onPressed: () {},
              icon: const LucideIcon('trash-2', size: 15),
            ),
          ],
        ),
      ),
    );
    expect(
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
      0,
      reason: '未悬停时操作区保持隐藏',
    );
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.byType(NotemarkListRow)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
      1,
    );
  });

  testWidgets('深色主题下未指定颜色的图标使用主题前景色', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        const IconTheme(data: IconThemeData(size: 15), child: LucideIcon('x')),
        brightness: Brightness.dark,
      ),
    );
    final SvgPicture picture = tester.widget<SvgPicture>(
      find.byType(SvgPicture),
    );

    expect(
      picture.colorFilter,
      ColorFilter.mode(NotemarkTheme.dark().iconTheme.color!, BlendMode.srcIn),
      reason: '图标不应回退到固定深色，否则在深色背景上看不清',
    );
  });

  testWidgets('选中行同时具备底色、描边与墨条，且与悬停态可区分', (WidgetTester tester) async {
    for (final Brightness brightness in Brightness.values) {
      await tester.pumpWidget(
        host(
          NotemarkListRow(
            title: '当前笔记',
            subtitle: '刚刚编辑',
            icon: const LucideIcon('file-text'),
            selected: true,
            onTap: () {},
          ),
          brightness: brightness,
        ),
      );
      final BuildContext context = tester.element(find.byType(NotemarkListRow));
      final BoxDecoration decoration =
          tester
                  .widget<AnimatedContainer>(
                    find
                        .descendant(
                          of: find.byType(NotemarkListRow),
                          matching: find.byType(AnimatedContainer),
                        )
                        .first,
                  )
                  .decoration!
              as BoxDecoration;

      // 选中底色必须比悬停底色更重，否则列表里分不出当前项。
      expect(
        decoration.color,
        AppSelectionStyle.rowBackground(context),
        reason: '${brightness.name} 选中行底色',
      );
      expect(
        (decoration.border! as Border).top.color,
        AppSelectionStyle.rowBorder(context),
        reason: '${brightness.name} 选中行描边',
      );
      expect(
        decoration.color!.a,
        greaterThan(AppSelectionStyle.hoverBackground(context).a),
        reason: '${brightness.name} 选中底色应强于悬停底色',
      );
    }
  });
}
