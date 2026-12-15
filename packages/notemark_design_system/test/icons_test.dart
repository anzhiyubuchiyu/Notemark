import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  testWidgets('Lucide 图标可从资产加载并绘制', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: <Widget>[
              const LucideIcon('search', size: 20),
              const LucideIcon('plus', size: 20),
              const LucideIcon('settings', size: 20),
              const LucideIcon('file-text', size: 20),
              const LucideIcon('trash-2', size: 20),
              const LucideIcon('check', size: 20),
              const LucideIcon('chevron-down', size: 20),
              const LucideIcon('x', size: 20),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 图标组件应全部渲染成功（无异常）。
    expect(find.byType(LucideIcon), findsNWidgets(8));
    for (final String name in <String>[
      'search',
      'plus',
      'settings',
      'file-text',
      'trash-2',
      'check',
      'chevron-down',
      'x',
    ]) {
      expect(LucideIcons.contains(name), isTrue, reason: '$name 应已登记');
    }
  });

  test('图标资产路径指向包内 Lucide 目录', () {
    expect(
      LucideIcons.assetPath('search'),
      'packages/notemark_design_system/assets/icons/lucide/search.svg',
    );
  });

  testWidgets('const LucideIcon 随父级 IconTheme 颜色切换即时更新着色', (
    WidgetTester tester,
  ) async {
    final ValueNotifier<Color> color = ValueNotifier<Color>(Colors.red);
    addTearDown(color.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<Color>(
            valueListenable: color,
            builder: (BuildContext context, Color current, Widget? child) =>
                IconTheme(
                  data: IconThemeData(color: current, size: 16),
                  child: child!,
                ),
            child: const LucideIcon('file-text'),
          ),
        ),
      ),
    );
    await tester.pump();

    SvgPicture firstSvg = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(
      firstSvg.colorFilter,
      const ColorFilter.mode(Colors.red, BlendMode.srcIn),
    );

    color.value = Colors.blue;
    await tester.pump();

    SvgPicture secondSvg = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(
      secondSvg.colorFilter,
      const ColorFilter.mode(Colors.blue, BlendMode.srcIn),
    );
  });
}
