import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_images.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

/// 1×1 透明 PNG：真实可解码的字节，保证缩略图走 Image.memory 绘制分支。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAE'
  'hQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  testWidgets('消息图片缩略图完整显示、不裁剪边缘', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantMessageImages(
            images: <AssistantImage>[
              AssistantImage(
                mimeType: 'image/png',
                dataBase64: base64Encode(_tinyPng),
                name: 'wide-screenshot.png',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Image image = tester.widget<Image>(find.byType(Image));
    expect(image.fit, BoxFit.contain, reason: '缩略图必须完整显示图片内容，宽屏截图不能只留中心一块');
  });

  testWidgets('折叠摘要默认只显示计数，点开才铺开缩略图', (WidgetTester tester) async {
    final List<AssistantImage> images = <AssistantImage>[
      AssistantImage(
        mimeType: 'image/png',
        dataBase64: base64Encode(_tinyPng),
        name: 'shot.png',
      ),
      AssistantImage(
        mimeType: 'image/png',
        dataBase64: base64Encode(_tinyPng),
        name: 'shot2.png',
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantImageSummary(images: images)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已查看 2 张图像'), findsOneWidget);
    expect(find.byType(Image), findsNothing, reason: '折叠时不应渲染缩略图');

    await tester.tap(find.text('已查看 2 张图像'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNWidgets(2));
    await tester.tap(find.byTooltip('shot2.png'));
    await tester.pumpAndSettle();
    expect(find.text('shot2.png'), findsOneWidget);
    expect(find.byTooltip('另存为'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已查看 2 张图像'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('读取图片沿用工具顺序，流式转历史不重复、保留展开选择', (tester) async {
    final images = [
      for (final name in ['a.png', 'b.png'])
        AssistantImage(
          name: name,
          mimeType: 'image/png',
          dataBase64: base64Encode(_tinyPng),
        ),
    ];
    Widget build({required bool live}) => MaterialApp(
      home: Scaffold(
        body: AssistantAnalysisExpansionHost(
          child: AssistantTimelineView(
            key: ValueKey(live),
            identity: live ? 'stream' : 'history',
            entries: [
              for (int i = 0; i < images.length; i++)
                AssistantTimelineEntry.tool(
                  AssistantActivity(toolName: 'read', toolCallId: 'read-$i'),
                  images: live ? [images[i]] : const [],
                ),
            ],
            toolImages: {
              'read-1': [images.last],
              'read-0': [images.first],
            },
          ),
        ),
      ),
    );
    await tester.pumpWidget(build(live: true));
    expect(find.text('已搜索代码并读取文件'), findsNothing);
    await tester.tap(find.text('已查看 2 张图像'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(build(live: false));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.byTooltip('a.png')).dx,
      lessThan(tester.getTopLeft(find.byTooltip('b.png')).dx),
    );
  });

  testWidgets('图像摘要位于对应读取之后、下一步思考之前', (tester) async {
    for (final live in [true, false]) {
      final images = [
        AssistantImage(
          mimeType: 'image/png',
          dataBase64: base64Encode(_tinyPng),
        ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AssistantTimelineView(
              key: ValueKey(live),
              identity: live ? 'stream' : 'history',
              entries: [
                AssistantTimelineEntry.tool(
                  const AssistantActivity(toolName: 'read', toolCallId: 'shot'),
                  images: live ? images : const [],
                ),
                const AssistantTimelineEntry.thinking('检查文档'),
              ],
              toolImages: live ? const {} : {'shot': images},
            ),
          ),
        ),
      );
      await tester.tap(find.text('已思考'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已查看 1 张图像'));
      await tester.pumpAndSettle();
      final y = tester.getTopLeft(find.text('已查看 1 张图像')).dy;
      expect(
        tester
            .getTopLeft(find.textContaining('读取', findRichText: true).first)
            .dy,
        lessThan(y),
      );
      expect(
        tester
            .getTopLeft(find.textContaining('检查文档', findRichText: true).first)
            .dy,
        greaterThan(y),
      );
      expect(find.byType(Image), findsOneWidget);
    }
  });

  testWidgets('混合分析的图片摘要可单独展开，坏图保留位置', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 180,
            child: AssistantAnalysisBlock(
              steps: [
                AssistantTimelineEntry.thinking('读取截图'),
                AssistantTimelineEntry.tool(
                  AssistantActivity(toolName: 'read', toolCallId: 'shot'),
                  images: [
                    AssistantImage(mimeType: 'image/png', dataBase64: '%'),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('已查看 1 张图像'));
    await tester.pumpAndSettle();
    expect(find.text('图片数据无效'), findsOneWidget);
    expect(find.text('读取截图'), findsNothing);
    await tester.tap(find.text('已思考'));
    await tester.pumpAndSettle();
    expect(find.text('图片数据无效'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
