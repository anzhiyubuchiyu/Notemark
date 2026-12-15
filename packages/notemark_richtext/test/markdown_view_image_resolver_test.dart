import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// [NotemarkMarkdownView.imageSourceResolver] 对图片块来源的解析行为。
void main() {
  Widget host(String markdown, {String Function(String)? resolver}) =>
      MaterialApp(
        home: Scaffold(
          body: NotemarkMarkdownView(
            key: const ValueKey<String>('view'),
            markdown: markdown,
            imageSourceResolver: resolver,
          ),
        ),
      );

  /// 取出图片实际使用的提供者：解码宽度受限时外层是 [ResizeImage]。
  ImageProvider<Object> providerOf(WidgetTester tester) {
    final Image image = tester.widget<Image>(find.byType(Image));
    final ImageProvider<Object> provider = image.image;
    return provider is ResizeImage ? provider.imageProvider : provider;
  }

  testWidgets('解析函数把相对来源换成可加载地址', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        '![图](pic.png)',
        resolver: (String source) =>
            source == 'pic.png' ? 'https://example.com/a.png' : source,
      ),
    );
    // 首帧只排正文，图片在下一帧挂上。
    await tester.pump();
    await tester.pump();

    final ImageProvider<Object> provider = providerOf(tester);
    expect(provider, isA<NetworkImage>());
    expect((provider as NetworkImage).url, 'https://example.com/a.png');
  });

  testWidgets('不传解析函数时按块内来源渲染', (WidgetTester tester) async {
    await tester.pumpWidget(host('![图](https://example.com/raw.png)'));
    await tester.pump();
    await tester.pump();

    final ImageProvider<Object> provider = providerOf(tester);
    expect(provider, isA<NetworkImage>());
    expect((provider as NetworkImage).url, 'https://example.com/raw.png');
  });

  testWidgets('解析函数变化后重新渲染，不复用旧图片', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        '![图](pic.png)',
        resolver: (String source) => 'https://example.com/one.png',
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      (providerOf(tester) as NetworkImage).url,
      'https://example.com/one.png',
    );

    // 内容不变、只换解析结果：缓存必须因解析函数而变化失效。
    await tester.pumpWidget(
      host(
        '![图](pic.png)',
        resolver: (String source) => 'https://example.com/two.png',
      ),
    );
    await tester.pump();
    expect(
      (providerOf(tester) as NetworkImage).url,
      'https://example.com/two.png',
    );
  });
}
