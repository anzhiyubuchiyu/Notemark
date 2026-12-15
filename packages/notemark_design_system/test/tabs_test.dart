import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  ThemeData themeOf() => NotemarkTheme.light();

  /// 装饰底部描边：BoxDecoration.border 是 BoxBorder，只有 Border 才有四边。
  BorderSide? bottomOf(BoxDecoration decoration) =>
      (decoration.border as Border?)?.bottom;

  ({Color? color, BorderSide? bottom}) decorationOf(Widget widget) {
    final BoxDecoration? decoration =
        (widget as Container).decoration as BoxDecoration?;
    return (
      color: decoration?.color,
      bottom: decoration == null ? null : bottomOf(decoration),
    );
  }

  testWidgets('AppTabStyle 聚焦、非聚焦、悬停与非活动四态取值互不相同', (WidgetTester tester) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: themeOf(),
        home: Builder(
          builder: (BuildContext context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final ColorScheme scheme = themeOf().colorScheme;

    expect(AppTabStyle.labelColor(captured, active: true), scheme.primary);
    expect(AppTabStyle.iconColor(captured, active: true), scheme.primary);
    expect(
      bottomOf(AppTabStyle.decoration(captured, active: true))?.color,
      scheme.primary,
    );

    // 非聚焦分栏的活动标签：仍是主题色系但明显弱化，且不等于「非活动」的次级灰。
    final Color weakLabel = AppTabStyle.labelColor(
      captured,
      active: true,
      focused: false,
    );
    final Color weakIcon = AppTabStyle.iconColor(
      captured,
      active: true,
      focused: false,
    );
    expect(weakLabel, isNot(scheme.onSurfaceVariant));
    expect(weakLabel, isNot(scheme.primary));
    expect(weakIcon, isNot(scheme.primary));
    expect(weakIcon, isNot(scheme.onSurfaceVariant));
    expect(
      bottomOf(
        AppTabStyle.decoration(captured, active: true, focused: false),
      )?.color,
      isNot(scheme.primary),
    );

    // 悬停非活动标签：只有文字提亮，图标不动，避免第三种「像被选中」。
    expect(
      AppTabStyle.labelColor(captured, active: false, hovered: true),
      scheme.onSurface,
    );
    expect(
      AppTabStyle.iconColor(captured, active: false),
      scheme.onSurfaceVariant,
    );
    expect(
      AppTabStyle.labelColor(captured, active: false),
      scheme.onSurfaceVariant,
    );
    expect(bottomOf(AppTabStyle.decoration(captured, active: false)), isNull);

    // 运行中的会话即使不是活动标签，图标也取主题色。
    expect(
      AppTabStyle.iconColor(captured, active: false, running: true),
      scheme.primary,
    );
  });

  testWidgets('NotemarkTabBar 以主色下划线标出当前分区', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: themeOf(),
        home: const Scaffold(
          body: DefaultTabController(
            length: 3,
            child: NotemarkTabBar(
              tabs: <Widget>[
                Tab(height: 40, text: '信息'),
                Tab(height: 40, text: '笔记'),
                Tab(height: 40, text: '文件'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final TabBar bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.indicatorColor, themeOf().colorScheme.primary);
    expect(bar.labelColor, themeOf().colorScheme.primary);
    expect(bar.unselectedLabelColor, themeOf().colorScheme.onSurfaceVariant);
    expect(bar.indicatorWeight, AppTabStyle.indicatorWidth);
    // 区块分隔线由外层容器给出，TabBar 自身不叠一条重复分割。
    expect(bar.dividerColor, Colors.transparent);
    expect(find.text('信息'), findsOneWidget);
    expect(find.text('笔记'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
  });

  testWidgets('NotemarkTabStripItem 活动项只有下划线、悬停不改变占位', (
    WidgetTester tester,
  ) async {
    bool active = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: themeOf(),
        home: Scaffold(
          body: StatefulBuilder(
            builder:
                (
                  BuildContext context,
                  void Function(void Function()) setState,
                ) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    NotemarkTabStripItem(
                      label: '活动项',
                      active: active,
                      onTap: () => setState(() => active = false),
                      onClose: () {},
                      closeTooltip: '关闭活动项',
                    ),
                    NotemarkTabStripItem(
                      label: '普通项',
                      active: false,
                      onTap: () {},
                    ),
                  ],
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder itemOf(String label) => find.byWidgetPredicate(
      (Widget widget) =>
          widget is NotemarkTabStripItem && widget.label == label,
    );
    Container containerOf(Finder item) => tester.widget<Container>(
      find.descendant(of: item, matching: find.byType(Container)).first,
    );

    final ({Color? color, BorderSide? bottom}) activeDecoration = decorationOf(
      containerOf(itemOf('活动项')),
    );
    // 扁平风格：活动项不放底色块，只用底部指示线表达当前项。
    expect(activeDecoration.color, isNull);
    expect(activeDecoration.bottom?.width, AppTabStyle.indicatorWidth);
    expect(activeDecoration.bottom?.color, themeOf().colorScheme.primary);

    final ({Color? color, BorderSide? bottom}) idleDecoration = decorationOf(
      containerOf(itemOf('普通项')),
    );
    expect(idleDecoration.bottom, isNull);

    // 悬停不改变占位尺寸。
    final Size before = tester.getSize(itemOf('活动项'));
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: tester.getCenter(itemOf('活动项')));
    await tester.pump();
    expect(tester.getSize(itemOf('活动项')), before, reason: '悬停不应改变标签占位');
    expect(find.byTooltip('关闭活动项'), findsOneWidget);
    await mouse.removePointer();
    await tester.pump();

    // 点击后取消活动：下划线随之消失。
    await tester.tap(itemOf('活动项'));
    await tester.pumpAndSettle();
    final ({Color? color, BorderSide? bottom}) afterDecoration = decorationOf(
      containerOf(itemOf('活动项')),
    );
    expect(afterDecoration.bottom, isNull, reason: '取消活动后下划线应消失');
  });
}
