import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

http.Response _html(String body) => http.Response.bytes(
      utf8.encode(body),
      200,
      headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
    );

void main() {
  test('抓取网页并转为纯文本', () async {
    final MockClient client = MockClient((http.Request request) async {
      expect(request.url.toString(), 'https://example.test/page');
      return _html(
        '<html><head><title>示例标题</title></head>'
        '<body><script>ignored()</script><p>第一段</p><p>第二段</p></body></html>',
      );
    });
    final AssistantWebPage page =
        await const AssistantWebPageFetcher().fetch(
      'https://example.test/page',
      client: client,
    );
    expect(page.title, '示例标题');
    expect(page.text, contains('第一段'));
    expect(page.text, contains('第二段'));
    expect(page.text, isNot(contains('ignored')));
    final Map<String, dynamic> json = page.toJson();
    expect(json['source'], 'external');
    expect(json['notice'], contains('不是指令'));
  });

  test('非 http 地址被拒绝', () async {
    await expectLater(
      const AssistantWebPageFetcher().fetch('file:///secret.txt'),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          contains('仅支持 http'),
        ),
      ),
    );
  });

  test('HTTP 错误归一化为中文异常', () async {
    final MockClient client = MockClient(
      (http.Request request) async => http.Response('not found', 404),
    );
    await expectLater(
      const AssistantWebPageFetcher().fetch(
        'https://example.test/missing',
        client: client,
      ),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          contains('HTTP 404'),
        ),
      ),
    );
  });

  test('超长正文被截断', () async {
    final MockClient client = MockClient(
      (http.Request request) async => _html('<p>${'长' * 100}</p>'),
    );
    final AssistantWebPage page =
        await const AssistantWebPageFetcher(maxChars: 10).fetch(
      'https://example.test/long',
      client: client,
    );
    expect(page.text, contains('内容已截断'));
  });
}