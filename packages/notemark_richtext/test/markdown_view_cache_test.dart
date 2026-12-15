import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// [NotemarkMarkdownView] 的缓存与重建行为测试。
void main() {
  Widget wrap(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  /// 用固定 key 挂载，便于在同一 State 上更新 markdown 触发重建。
  Widget host(String markdown) => wrap(
    NotemarkMarkdownView(
      key: const ValueKey<String>('view'),
      markdown: markdown,
    ),
  );

  testWidgets('文本未变时重建不改变渲染结果', (WidgetTester tester) async {
    await tester.pumpWidget(host('# 标题\n\n正文内容'));
    await tester.pumpAndSettle();

    expect(find.textContaining('标题'), findsWidgets);
    expect(find.textContaining('正文内容'), findsWidgets);

    // 重复 pump 触发 rebuild，缓存应命中且输出稳定。
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('标题'), findsWidgets);
    expect(find.textContaining('正文内容'), findsWidgets);
    expect(find.textContaining('# '), findsNothing);
  });

  testWidgets('父级因窗口尺寸变化重建时复用已渲染子树（正文样式用等值新实例）', (WidgetTester tester) async {
    // 模拟真实对话：父级每次 build 都传入新的、但取值相等的 baseStyle，
    // 并通过宽度变化模拟窗口拉伸导致的父级重建。
    Widget page(double width) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: NotemarkMarkdownView(
              key: const ValueKey<String>('view'),
              markdown: '# 标题\n\n正文内容',
              baseStyle: TextStyle(fontSize: 14, height: 1.5),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(page(600));
    await tester.pumpAndSettle();
    final Text before = tester.widget<Text>(
      find
          .descendant(
            of: find.byType(NotemarkMarkdownView),
            matching: find.byType(Text),
          )
          .first,
    );

    // 窗口变窄触发父级重建，内容与样式不变：不应重建 Markdown 渲染树。
    await tester.pumpWidget(page(480));
    await tester.pump();
    final Text after = tester.widget<Text>(
      find
          .descendant(
            of: find.byType(NotemarkMarkdownView),
            matching: find.byType(Text),
          )
          .first,
    );

    expect(
      identical(before, after),
      isTrue,
      reason: '窗口尺寸变化、内容与样式不变时应复用已渲染子 widget',
    );
  });

  testWidgets('文本增长后重新解析并展示新内容', (WidgetTester tester) async {
    await tester.pumpWidget(host('第一段'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第一段'), findsWidgets);

    await tester.pumpWidget(host('第一段\n\n第二段'));
    await tester.pumpAndSettle();

    expect(find.textContaining('第一段'), findsWidgets);
    expect(find.textContaining('第二段'), findsWidgets);
  });

  testWidgets('流式增长过程中不出现 Markdown 标记', (WidgetTester tester) async {
    // 模拟逐段到达的流式输出。
    const List<String> steps = <String>[
      '## 环境里有什么',
      '## 环境里有什么\n\n| 类别 | 结果 |',
      '## 环境里有什么\n\n| 类别 | 结果 |\n|---|---|\n| 文档 | 0 篇 |',
    ];
    for (final String step in steps) {
      await tester.pumpWidget(host(step));
      await tester.pump();
      expect(find.textContaining('## '), findsNothing);
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('文档'), findsWidgets);
  });

  testWidgets('未闭合代码围栏不抛异常', (WidgetTester tester) async {
    await tester.pumpWidget(host('```dart\nvoid main()'));
    await tester.pumpAndSettle();

    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('内容清空后回到占位符', (WidgetTester tester) async {
    await tester.pumpWidget(host('有内容'));
    await tester.pumpAndSettle();
    expect(find.textContaining('有内容'), findsWidgets);

    await tester.pumpWidget(host(''));
    await tester.pumpAndSettle();
    expect(find.textContaining('有内容'), findsNothing);
  });
}
