import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 渐进渐隐遮罩的分布与合成回归。
void main() {
  Widget host(Widget child, {Brightness brightness = Brightness.light}) {
    return MaterialApp(
      theme: brightness == Brightness.light
          ? NotemarkTheme.light()
          : NotemarkTheme.dark(),
      home: Scaffold(body: child),
    );
  }

  /// 取样：把 [stop] 映射为渐变在该位置上的 alpha。
  double alphaAt(LinearGradient gradient, double stop) {
    final List<double> stops = gradient.stops!;
    for (int i = 1; i < stops.length; i++) {
      final double from = stops[i - 1];
      final double to = stops[i];
      if (stop > to) continue;
      final double span = to - from;
      final double t = span <= 0 ? 0 : ((stop - from) / span).clamp(0.0, 1.0);
      final Color a = gradient.colors[i - 1];
      final Color b = gradient.colors[i];
      return (a.a + (b.a - a.a) * t).toDouble();
    }
    return gradient.colors.last.a.toDouble();
  }

  test('渐隐带内 alpha 单调递减到透明，带外完全不透明', () {
    final LinearGradient gradient = NotemarkContentFade.gradientFor(
      bounds: const Size(400, 400),
      extent: 100,
    );
    // 渐隐带之外（上方四分之三）完全不受影响。
    expect(alphaAt(gradient, 0), closeTo(1, 0.001));
    expect(alphaAt(gradient, 0.5), closeTo(1, 0.001));
    expect(alphaAt(gradient, 0.75), closeTo(1, 0.001));
    // 底边（输入区一侧）必须透明，否则会出现硬边裁切。
    expect(alphaAt(gradient, 1), closeTo(0, 0.001));

    double previous = 1.0;
    for (double stop = 0.75; stop <= 1.0001; stop += 0.02) {
      final double alpha = alphaAt(gradient, stop.clamp(0.0, 1.0));
      expect(
        alpha,
        lessThanOrEqualTo(previous + 0.001),
        reason: 'stop=$stop 处 alpha 不应回升',
      );
      previous = alpha;
    }
  });

  test('渐隐带高度按 extent / 高度 折算，超出内容高度时整块渐变', () {
    final LinearGradient quarter = NotemarkContentFade.gradientFor(
      bounds: const Size(300, 400),
      extent: 100,
    );
    expect(alphaAt(quarter, 0.74), closeTo(1, 0.001));
    expect(alphaAt(quarter, 0.88), lessThan(0.9));
    expect(alphaAt(quarter, 1), closeTo(0, 0.001));

    // 内容比渐隐带还矮：整块从透明渐变到不透明，不出现除零或非法 stop。
    final LinearGradient tiny = NotemarkContentFade.gradientFor(
      bounds: const Size(300, 20),
      extent: 200,
    );
    expect(tiny.stops!.first, 0);
    expect(tiny.stops!.last, 1);
    expect(alphaAt(tiny, 0), closeTo(1, 0.001));
    expect(alphaAt(tiny, 1), closeTo(0, 0.001));
  });

  test('顶部渐隐与底部渐隐方向相反、分布一致', () {
    final LinearGradient bottom = NotemarkContentFade.gradientFor(
      bounds: const Size(300, 300),
      extent: 90,
    );
    final LinearGradient top = NotemarkContentFade.gradientFor(
      bounds: const Size(300, 300),
      extent: 90,
      edge: NotemarkFadeEdge.top,
    );
    expect(bottom.begin, Alignment.topCenter);
    expect(bottom.end, Alignment.bottomCenter);
    expect(top.begin, Alignment.bottomCenter);
    expect(top.end, Alignment.topCenter);
    expect(top.stops, bottom.stops);
  });

  testWidgets('extent 为 0 时不产生遮罩合成层', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        const NotemarkContentFade(
          extent: 0,
          child: SizedBox(height: 40, width: 40),
        ),
      ),
    );
    expect(find.byType(ShaderMask), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深浅主题下都渲染出遮罩并保留子内容', (WidgetTester tester) async {
    for (final Brightness brightness in Brightness.values) {
      await tester.pumpWidget(
        host(
          NotemarkContentFade(
            extent: AppContentFade.conversation,
            child: ListView(
              children: <Widget>[
                for (int i = 0; i < 20; i++)
                  SizedBox(height: 24, child: Text('第 $i 行正文')),
              ],
            ),
          ),
          brightness: brightness,
        ),
      );
      expect(find.byType(ShaderMask), findsOneWidget);
      expect(find.text('第 0 行正文'), findsOneWidget);
      final ShaderMask mask = tester.widget<ShaderMask>(
        find.byType(ShaderMask),
      );
      expect(mask.blendMode, BlendMode.dstIn, reason: '只乘 alpha，不改内容颜色');
      expect(
        mask.shaderCallback(const Rect.fromLTWH(0, 0, 300, 400)),
        isA<Shader>(),
      );
      expect(tester.takeException(), isNull);
    }
  });
}
