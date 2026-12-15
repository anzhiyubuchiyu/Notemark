import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/app/app_theme_transition.dart';

class _Measurements {
  int builds = 0;
  int taps = 0;
}

class _ThemeProbe extends StatefulWidget {
  const _ThemeProbe({required this.measurements, super.key});

  final _Measurements measurements;

  @override
  State<_ThemeProbe> createState() => _ThemeProbeState();
}

class _ThemeProbeState extends State<_ThemeProbe> {
  final TextEditingController text = TextEditingController();

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.measurements.builds++;
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(
        children: <Widget>[
          TextField(controller: text),
          TextButton(
            onPressed: () => widget.measurements.taps++,
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}

void main() {
  final Finder overlay = find.byKey(
    const ValueKey<String>('app-theme-transition-overlay'),
  );

  Future<void> mount(
    WidgetTester tester,
    ValueNotifier<ThemeData> theme,
    Widget child,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ValueListenableBuilder<ThemeData>(
        valueListenable: theme,
        child: child,
        builder: (BuildContext context, ThemeData value, Widget? child) =>
            MaterialApp(
              theme: value,
              themeAnimationDuration: Duration.zero,
              builder: (BuildContext context, Widget? child) =>
                  AppThemeTransition(theme: Theme.of(context), child: child!),
              home: child,
            ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  }

  Future<void> capture(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
  }

  testWidgets('主题过渡的逐帧动画不重建页面且不阻断输入', (WidgetTester tester) async {
    final ValueNotifier<ThemeData> theme = ValueNotifier<ThemeData>(
      NotemarkTheme.light(),
    );
    addTearDown(theme.dispose);
    final _Measurements measurements = _Measurements();
    final GlobalKey<_ThemeProbeState> key = GlobalKey<_ThemeProbeState>();
    await mount(
      tester,
      theme,
      _ThemeProbe(key: key, measurements: measurements),
    );
    final _ThemeProbeState original = key.currentState!;
    original.text.text = '切换前的草稿';
    theme.value = NotemarkTheme.dark();
    await capture(tester);
    expect(overlay, findsOneWidget);
    expect(Theme.of(key.currentContext!).brightness, Brightness.dark);
    final int builds = measurements.builds;
    for (int frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(measurements.builds, builds, reason: '过渡帧只更新合成层');
    await tester.tap(find.text('保存'));
    expect(measurements.taps, 1, reason: '截图覆盖层不参与命中测试');
    expect(key.currentState, same(original));
    expect(original.text.text, '切换前的草稿');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(overlay, findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('同一明暗模式下更换配色也进行整体过渡', (WidgetTester tester) async {
    final ValueNotifier<ThemeData> theme = ValueNotifier<ThemeData>(
      NotemarkTheme.light(),
    );
    addTearDown(theme.dispose);
    final GlobalKey<_ThemeProbeState> key = GlobalKey<_ThemeProbeState>();
    await mount(
      tester,
      theme,
      _ThemeProbe(key: key, measurements: _Measurements()),
    );
    theme.value = NotemarkTheme.light(seed: Colors.indigo);
    await capture(tester);
    expect(overlay, findsOneWidget);
    expect(Theme.of(key.currentContext!).colorScheme.primary, Colors.indigo);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(overlay, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续切换主题以最后一次选择为准并释放旧画面', (WidgetTester tester) async {
    final ThemeData light = NotemarkTheme.light();
    final ThemeData dark = NotemarkTheme.dark();
    final ValueNotifier<ThemeData> theme = ValueNotifier<ThemeData>(light);
    addTearDown(theme.dispose);
    final GlobalKey<_ThemeProbeState> key = GlobalKey<_ThemeProbeState>();
    await mount(
      tester,
      theme,
      _ThemeProbe(key: key, measurements: _Measurements()),
    );
    theme.value = dark;
    await capture(tester);
    await tester.pump(const Duration(milliseconds: 48));
    theme.value = light;
    await tester.pump();
    theme.value = dark;
    await capture(tester);
    theme.value = light;
    await capture(tester);
    expect(Theme.of(key.currentContext!).brightness, Brightness.light);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(overlay, findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('过渡期间缩放窗口立即适配尺寸并取消旧画面', (WidgetTester tester) async {
    final ValueNotifier<ThemeData> theme = ValueNotifier<ThemeData>(
      NotemarkTheme.light(),
    );
    addTearDown(theme.dispose);
    final GlobalKey<_ThemeProbeState> key = GlobalKey<_ThemeProbeState>();
    await mount(
      tester,
      theme,
      _ThemeProbe(key: key, measurements: _Measurements()),
    );
    theme.value = NotemarkTheme.dark();
    await capture(tester);
    expect(overlay, findsOneWidget);
    tester.view.physicalSize = const Size(1100, 760);
    await tester.pump();
    expect(overlay, findsNothing);
    expect(Theme.of(key.currentContext!).brightness, Brightness.dark);
    expect(tester.getSize(find.byType(Scaffold)), const Size(1100, 760));
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开的对话框与主界面共享同一次主题切换', (WidgetTester tester) async {
    final ValueNotifier<ThemeData> theme = ValueNotifier<ThemeData>(
      NotemarkTheme.light(),
    );
    addTearDown(theme.dispose);
    final GlobalKey<_ThemeProbeState> key = GlobalKey<_ThemeProbeState>();
    await mount(
      tester,
      theme,
      _ThemeProbe(key: key, measurements: _Measurements()),
    );
    final dialog = showDialog<void>(
      context: key.currentContext!,
      builder: (BuildContext context) =>
          const AlertDialog(title: Text('主题对话框')),
    );
    await tester.pumpAndSettle();
    theme.value = NotemarkTheme.dark();
    await capture(tester);
    expect(overlay, findsOneWidget);
    expect(
      Theme.of(tester.element(find.byType(AlertDialog))).brightness,
      Brightness.dark,
    );
    expect(Theme.of(key.currentContext!).brightness, Brightness.dark);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(overlay, findsNothing);
    Navigator.of(key.currentContext!).pop();
    await tester.pumpAndSettle();
    await dialog;
    expect(tester.takeException(), isNull);
  });

  testWidgets('过渡期间启用减少动态效果立即完成主题切换', (WidgetTester tester) async {
    final ValueNotifier<ThemeData> theme = ValueNotifier<ThemeData>(
      NotemarkTheme.light(),
    );
    addTearDown(theme.dispose);
    final GlobalKey<_ThemeProbeState> key = GlobalKey<_ThemeProbeState>();
    await mount(
      tester,
      theme,
      _ThemeProbe(key: key, measurements: _Measurements()),
    );
    theme.value = NotemarkTheme.dark();
    await capture(tester);
    expect(overlay, findsOneWidget);
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await tester.pump();
    expect(overlay, findsNothing);
    expect(Theme.of(key.currentContext!).brightness, Brightness.dark);
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });
}
