import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

/// 端到端复核：真实会话里的超长思考正文，展开后必须在画布上留下字形。
///
/// 这条路径正是线上出问题的那条：分析块展开 → 思考正文进
/// [NotemarkSelectionBackdrop] → 高亮层先于文字绘制。只要高亮层抛异常，
/// 文字就整块消失、高度仍在（`CustomPaint` 的尺寸来自 layout）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 推进一段展开过渡。
  ///
  /// 展开前有 [kAssistantExpandBuffer] 的起播延迟，动画由延迟结束后的 Timer
  /// 驱动；单帧大跨度不足以推进动画，因此按「跨过延迟 → 走完动画」分两次推进。
  Future<void> advanceExpand(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump(const Duration(milliseconds: 320));
  }

  setUpAll(() async {
    final FontLoader body = FontLoader(NotemarkTheme.bodyFont)
      ..addFont(
        rootBundle.load(
          'packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
        ),
      )
      ..addFont(
        rootBundle.load(
          'packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
        ),
      );
    await body.load();
  });

  testWidgets('超长思考正文展开后文字真的被绘制', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 造一段多行、足够长的思考正文：真实会话里这类块有数千到数万字。
    final String reasoning = <String>[
      for (int i = 0; i < 40; i++)
        '第 $i 行思考内容：这里检查高亮层是否影响文字绘制，需要足够多的行来覆盖滚动区域。',
    ].join('\n');

    const Key captureKey = ValueKey<String>('turn-capture');
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          backgroundColor: const Color(0xFFFFFFFF),
          body: SingleChildScrollView(
            child: RepaintBoundary(
              key: captureKey,
              child: Container(
                color: const Color(0xFFFFFFFF),
                padding: const EdgeInsets.all(16),
                child: AssistantTurnView(
                  messages: <AssistantMessage>[
                    AssistantMessage(
                      role: AssistantRole.assistant,
                      content: '',
                      reasoning: reasoning,
                      model: 'deepseek-v4.1-flash',
                      createdMs: 1763000000000,
                      toolCalls: <AssistantToolCall>[
                        AssistantToolCall(
                          id: 'call-1',
                          name: 'read',
                          argumentsJson: '{"path":"lib/src/foo.dart"}',
                        ),
                      ],
                    ),
                  ],
                  toolResults: <String, String>{'call-1': '文件内容'},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 分析块折叠态下文字不该参与绘制，但布局正常、无异常。
    expect(tester.takeException(), isNull);

    // 2. 展开分析块：点块内最外层的折叠头（第一个 InkWell）。
    await tester.tap(
      find
          .descendant(
            of: find.byType(AssistantAnalysisBlock),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await advanceExpand(tester);
    expect(tester.takeException(), isNull, reason: '展开动画期间不得抛异常');

    // 3. 展开思考步骤行，露出正文。
    final Finder thinkingRow = find.textContaining('思考 · 第 0 行');
    expect(thinkingRow, findsOneWidget, reason: '步骤行应显示思考摘要');
    await tester.tap(thinkingRow);
    await advanceExpand(tester);
    expect(
      tester.takeException(),
      isNull,
      reason: '展开思考正文时高亮层进入绘制分支，不得抛异常',
    );

    // 4. 关键断言：画布上必须有字形墨迹。
    final int? ink = await tester.runAsync<int?>(() async {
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
        if (data.getUint8(i) < 240 ||
            data.getUint8(i + 1) < 240 ||
            data.getUint8(i + 2) < 240) {
          count++;
        }
      }
      return count;
    });
    expect(ink, isNotNull, reason: '未能读取绘制结果');
    expect(
      ink!,
      greaterThan(0),
      reason: '展开后思考正文必须被绘制；0 个非白像素说明文字整块没画出来',
    );

    // 5. 再确认正文文本本身确实在树里（排除「字没了但 widget 在」的假阳性）。
    expect(
      find.text(reasoning),
      findsOneWidget,
      reason: '思考正文 widget 必须在树里且带完整内容',
    );
  });
}
