import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

class _Measurements {
  int builds = 0;
  int layouts = 0;
  int ticks = 0;
  double width = 0;
}

class _PageProbe extends StatefulWidget {
  const _PageProbe({required this.measurements, super.key});

  final _Measurements measurements;

  @override
  State<_PageProbe> createState() => _PageProbeState();
}

class _PageProbeState extends State<_PageProbe>
    with SingleTickerProviderStateMixin {
  final TextEditingController text = TextEditingController();
  late final AnimationController animation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..addListener(() => widget.measurements.ticks++);

  @override
  void initState() {
    super.initState();
    animation.repeat();
  }

  @override
  void dispose() {
    animation.dispose();
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.measurements.builds++;
    widget.measurements.width = MediaQuery.sizeOf(context).width;
    return _LayoutProbe(
      measurements: widget.measurements,
      child: TextField(controller: text),
    );
  }
}

class _LayoutProbe extends SingleChildRenderObjectWidget {
  const _LayoutProbe({required this.measurements, required super.child});

  final _Measurements measurements;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLayoutProbe(measurements);
}

class _RenderLayoutProbe extends RenderProxyBox {
  _RenderLayoutProbe(this.measurements);

  final _Measurements measurements;

  @override
  void performLayout() {
    measurements.layouts++;
    super.performLayout();
  }
}

void main() {
  Future<void> mount(
    WidgetTester tester,
    ValueNotifier<bool> visible,
    Widget page,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: visible,
            child: page,
            builder: (BuildContext context, bool value, Widget? child) => Stack(
              fit: StackFit.expand,
              children: <Widget>[
                NotemarkRetainedPage(visible: value, child: child!),
              ],
            ),
          ),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  }

  testWidgets('尚未显示的页面不创建子树', (WidgetTester tester) async {
    final ValueNotifier<bool> visible = ValueNotifier<bool>(false);
    addTearDown(visible.dispose);
    final _Measurements measurements = _Measurements();
    await mount(tester, visible, _PageProbe(measurements: measurements));
    expect(measurements.builds, 0);
    expect(measurements.layouts, 0);
    visible.value = true;
    await tester.pump();
    expect(measurements.builds, 1);
  });

  testWidgets('连续缩放窗口不重排已隐藏的页面，恢复时保留输入状态', (WidgetTester tester) async {
    final ValueNotifier<bool> visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    final _Measurements measurements = _Measurements();
    final GlobalKey<_PageProbeState> key = GlobalKey<_PageProbeState>();
    await mount(
      tester,
      visible,
      _PageProbe(key: key, measurements: measurements),
    );
    final _PageProbeState original = key.currentState!;
    original.text.text = '尚未发送的草稿';
    visible.value = false;
    await tester.pump();
    final int layouts = measurements.layouts;
    final int builds = measurements.builds;
    for (int frame = 1; frame <= 20; frame++) {
      tester.view.physicalSize = Size(1000 + frame * 10, 700 + frame * 2);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(measurements.layouts, layouts, reason: '隐藏页面不应参与 20 次窗口缩放布局');
    expect(measurements.builds, builds, reason: '窗口尺寸变化不应唤醒隐藏页面');
    visible.value = true;
    await tester.pump();
    expect(key.currentState, same(original));
    expect(original.text.text, '尚未发送的草稿');
    expect(measurements.width, 1200);
    expect(measurements.layouts, greaterThan(layouts));
  });

  testWidgets('隐藏页面停止视觉 ticker，恢复时继续动画', (WidgetTester tester) async {
    final ValueNotifier<bool> visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    final _Measurements measurements = _Measurements();
    await mount(tester, visible, _PageProbe(measurements: measurements));
    await tester.pump(const Duration(milliseconds: 32));
    visible.value = false;
    await tester.pump();
    final int ticks = measurements.ticks;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(measurements.ticks, ticks);
    visible.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(measurements.ticks, greaterThan(ticks));
  });
}
