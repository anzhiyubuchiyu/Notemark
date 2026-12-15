import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 行内网址与文件路径识别测试。
void main() {
  test('网址识别：http(s) 与 mailto 归类为链接', () {
    final InlineToken token = InlineTokens.classify(
      'https://localhost:9527/api/health',
    )!;
    expect(token.kind, InlineTokenKind.url);
    expect(token.target, 'https://localhost:9527/api/health');
    expect(InlineTokens.classify('mailto:a@b.com')!.kind, InlineTokenKind.url);
    expect(
      InlineTokens.classify('http://localhost:6866')!.target,
      'http://localhost:6866',
    );
  });

  test('文件路径识别：相对、绝对与行号后缀', () {
    expect(
      InlineTokens.classify('target/logs/get-jobs.log')!.kind,
      InlineTokenKind.file,
    );
    expect(
      InlineTokens.classify('bin/kill-services.bat')!.kind,
      InlineTokenKind.file,
    );
    expect(
      InlineTokens.classify(r'C:\workspace\app\main.dart')!.kind,
      InlineTokenKind.file,
    );
    final InlineToken withLine = InlineTokens.classify('src/main.dart:12:3')!;
    expect(withLine.kind, InlineTokenKind.file);
    expect(withLine.target, 'src/main.dart');
    expect(InlineTokens.classify('lib/a.dart#L20')!.target, 'lib/a.dart');
  });

  test('普通代码、带空格文本与裸文件名不识别', () {
    expect(InlineTokens.classify('npm install'), isNull);
    expect(InlineTokens.classify('{"status":"UP",...}'), isNull);
    expect(InlineTokens.classify('README.md'), isNull);
    expect(InlineTokens.classify('   '), isNull);
  });

  test('正则与转义片段不识别为文件路径，UNC 路径仍识别', () {
    expect(InlineTokens.classify(r'\w'), isNull);
    expect(InlineTokens.classify(r'\p{L}\p{N}'), isNull);
    expect(InlineTokens.classify(r'\n'), isNull);
    final InlineToken unc = InlineTokens.classify(r'\\server\share\a.txt')!;
    expect(unc.kind, InlineTokenKind.file);
  });

  test('裸网址扫描：返回原文区间与点击目标', () {
    const String source = '先看 https://a.dev/x 再看 http://b.dev/y 结束';
    final List<InlineToken> matches = InlineTokens.findUrls(source);
    expect(matches, hasLength(2));
    expect(matches.first.target, 'https://a.dev/x');
    expect(matches.first.textIn(source), 'https://a.dev/x');
    expect(matches.last.target, 'http://b.dev/y');
    expect(matches.last.textIn(source), 'http://b.dev/y');
  });
}
