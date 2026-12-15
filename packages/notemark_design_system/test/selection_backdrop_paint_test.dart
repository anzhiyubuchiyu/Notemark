import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 选区高亮层的绘制约束回归测试。
///
/// 高亮是「先于文字绘制的叠加层」：它在 [CustomPaint.paint] 里画在字形之下。
/// 因此这一层只要抛异常，后面的 child（文字本体）就不再绘制——文字全部消失，
/// 而高度是排版阶段定下的，界面上表现为「占着高度却一个字都没有」。
///
/// 这里守住两件事：
/// 1. 高亮层只用正式版同样有效的 API（见静态扫描用例）；
/// 2. 高亮层存在时文字确实被画出来了（见像素用例）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('选区高亮层不得依赖调试专用 API', () {
    // RenderObject 的 debug* getter 内部用 assert 给 late 变量赋值：
    //   bool get debugNeedsLayout { late bool result; assert(() { result = ...; }()); return result; }
    // 正式版断言被剥离后取值直接抛 LateInitializationError。绘制阶段抛异常会
    // 中断整块绘制，文字连同高亮一起消失，而布局高度仍在——这是线上才会出现
    // 的「空白且没有文字」。测试环境断言开启，行为正常，所以必须静态扫描兜住。
    final RegExp debugOnlyApi = RegExp(
      r'\.debug(?:NeedsLayout|NeedsPaint|Disposed|DoingThisLayout|'
      r'DoingThisPaint|CanLayout|CanPaint|Creator|Layer)\b',
    );

    test('设计系统源码不调用 RenderObject.debug*', () {
      final Directory lib = Directory('lib');
      expect(lib.existsSync(), isTrue, reason: '需在包根目录下运行');
      final List<String> offenders = <String>[];
      for (final FileSystemEntity entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        // 先剥掉注释：说明性文字里提到这个 API 名字是正常的，真正要拦的是调用。
        final String code = _stripComments(entity.readAsStringSync());
        for (final RegExpMatch match in debugOnlyApi.allMatches(code)) {
          final int line = '\n'.allMatches(code.substring(0, match.start)).length +
              1;
          offenders.add('${entity.path}:$line  ${match.group(0)}');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            '这些 getter 只在 assert 开启时有值，正式版会抛 LateInitializationError。'
            '改用 hasSize / size 等正式版有效的 API：\n${offenders.join('\n')}',
      );
    });
  });

  testWidgets('高亮层包住文字后，文字仍然被绘制出来', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const Key captureKey = ValueKey<String>('backdrop-capture');
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          // 纯白底：任何被绘制的字形都会留下非白像素。
          backgroundColor: const Color(0xFFFFFFFF),
          body: Center(
            child: RepaintBoundary(
              key: captureKey,
              child: Container(
                color: const Color(0xFFFFFFFF),
                padding: const EdgeInsets.all(16),
                child: const NotemarkSelectionArea(
                  child: SizedBox(
                    width: 200,
                    child: NotemarkSelectionBackdrop(
                      child: Text(
                        '这段文字必须被绘制出来',
                        style: TextStyle(fontSize: 16, height: 1.6),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 绘制阶段不能抛异常：高亮层在字形之下，一抛异常文字就整块消失。
    expect(tester.takeException(), isNull);

    // 文字确实画到了画布上：统计非白像素。
    final int? nonWhite = await tester.runAsync<int?>(() async {
      final RenderRepaintBoundary boundary =
          tester.renderObject<RenderRepaintBoundary>(find.byKey(captureKey));
      final ui.Image image = await boundary.toImage();
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      image.dispose();
      if (data == null) return null;
      int count = 0;
      for (int i = 0; i < data.lengthInBytes; i += 4) {
        final int r = data.getUint8(i);
        final int g = data.getUint8(i + 1);
        final int b = data.getUint8(i + 2);
        if (r < 240 || g < 240 || b < 240) count++;
      }
      return count;
    });

    expect(
      nonWhite,
      isNotNull,
      reason: '未能读取绘制结果',
    );
    expect(
      nonWhite!,
      greaterThan(0),
      reason: '高亮层存在时文字必须仍然被绘制；0 个非白像素说明字形没画出来',
    );
  });

  testWidgets('选中后高亮层绘制，且文字仍在', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: NotemarkSelectionArea(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: SizedBox(
                width: 260,
                child: NotemarkSelectionBackdrop(
                  child: Text(
                    '选中这一段文字',
                    style: TextStyle(fontSize: 16, height: 1.6),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect rect = tester.getRect(find.byType(Text));
    final TestGesture gesture = await tester.startGesture(
      Offset(rect.left + 2, rect.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.right - 2, rect.center.dy));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // 选区命中时高亮层进入绘制分支（会真正取框并画矩形），这条路径同样不能抛。
    expect(tester.takeException(), isNull);
  });
}

/// 剥掉 `//`、`///` 行注释与 `/* */` 块注释，保留换行以维持行号。
String _stripComments(String source) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  while (i < source.length) {
    if (source.startsWith('//', i)) {
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (source.startsWith('/*', i)) {
      i += 2;
      while (i < source.length && !source.startsWith('*/', i)) {
        if (source[i] == '\n') out.write('\n');
        i++;
      }
      i += 2;
      continue;
    }
    out.write(source[i]);
    i++;
  }
  return out.toString();
}
