import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AiProviderConfig _config({
  AiProtocol protocol = AiProtocol.chatCompletions,
  String baseUrl = 'https://api.example.test/v1',
  String apiKey = 'sk-test',
}) => AiProviderConfig(
  providerId: 'custom',
  protocol: protocol,
  baseUrl: baseUrl,
  model: 'demo',
  apiKey: apiKey,
);

void main() {
  test('Chat Completions 模型列表：拼接 /models 并带 Bearer 认证', () async {
    late http.Request captured;
    final MockClient client = MockClient((http.Request request) async {
      captured = request;
      return http.Response(
        jsonEncode(<String, dynamic>{
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'gpt-5'},
            <String, dynamic>{'id': 'gpt-5-mini'},
            <String, dynamic>{'id': 'gpt-5'},
          ],
        }),
        200,
      );
    });

    final List<String> models = await const AssistantModelCatalog().listModels(
      _config(),
      client: client,
    );

    expect(captured.url.toString(), 'https://api.example.test/v1/models');
    expect(captured.headers['Authorization'], 'Bearer sk-test');
    expect(models, <String>['gpt-5', 'gpt-5-mini']);
  });

  test('服务地址带接口后缀时先去掉再拼接模型列表路径', () async {
    final List<String> paths = <String>[];
    final MockClient client = MockClient((http.Request request) async {
      paths.add(request.url.toString());
      return http.Response('{"data":[]}', 200);
    });

    await expectLater(
      const AssistantModelCatalog().listModels(
        _config(baseUrl: 'https://api.example.test/v1/chat/completions/'),
        client: client,
      ),
      throwsA(isA<AssistantChatException>()),
    );
    await expectLater(
      const AssistantModelCatalog().listModels(
        _config(protocol: AiProtocol.responses, baseUrl: 'https://x.test/v1/responses'),
        client: client,
      ),
      throwsA(isA<AssistantChatException>()),
    );
    await expectLater(
      const AssistantModelCatalog().listModels(
        _config(protocol: AiProtocol.messages, baseUrl: 'https://x.test/messages'),
        client: client,
      ),
      throwsA(isA<AssistantChatException>()),
    );

    expect(paths, <String>[
      'https://api.example.test/v1/models',
      'https://x.test/v1/models',
      'https://x.test/v1/models',
    ]);
  });

  test('Messages 协议用 x-api-key 与 anthropic-version 认证', () async {
    late http.Request captured;
    final MockClient client = MockClient((http.Request request) async {
      captured = request;
      return http.Response(
        jsonEncode(<String, dynamic>{
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'claude-sonnet-4-5', 'display_name': 'Sonnet'},
          ],
        }),
        200,
      );
    });

    final List<String> models = await const AssistantModelCatalog().listModels(
      _config(protocol: AiProtocol.messages, baseUrl: 'https://api.anthropic.test'),
      client: client,
    );

    expect(captured.url.toString(), 'https://api.anthropic.test/v1/models');
    expect(captured.headers['x-api-key'], 'sk-test');
    expect(captured.headers['anthropic-version'], '2023-06-01');
    expect(captured.headers.containsKey('Authorization'), isFalse);
    expect(models, <String>['claude-sonnet-4-5']);
  });

  test('密钥为空时不带认证头', () async {
    late http.Request captured;
    final MockClient client = MockClient((http.Request request) async {
      captured = request;
      return http.Response('{"models":["local-model"]}', 200);
    });

    final List<String> models = await const AssistantModelCatalog().listModels(
      _config(apiKey: '  '),
      client: client,
    );

    expect(captured.headers.containsKey('Authorization'), isFalse);
    expect(models, <String>['local-model']);
  });

  test('解析兼容 data、models、顶层数组与字符串项', () {
    expect(
      AssistantModelCatalog.parseModels('{"data":[{"id":"a"},{"name":"b"}]}'),
      <String>['a', 'b'],
    );
    expect(
      AssistantModelCatalog.parseModels('{"models":[{"model":"c"}]}'),
      <String>['c'],
    );
    expect(AssistantModelCatalog.parseModels('["d","e","d"]'), <String>[
      'd',
      'e',
    ]);
    expect(AssistantModelCatalog.parseModels('{"data":[]}'), isEmpty);
  });

  test('无法解析的响应体与空列表都给出中文错误', () {
    expect(
      () => AssistantModelCatalog.parseModels('not json'),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException e) => e.message,
          'message',
          contains('无法解析'),
        ),
      ),
    );
    expect(
      () => AssistantModelCatalog.parseModels('{"object":"list"}'),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException e) => e.message,
          'message',
          contains('格式无法识别'),
        ),
      ),
    );
  });

  test('认证失败与缺少接口的错误提示带状态码', () async {
    final MockClient unauthorized = MockClient(
      (http.Request request) async => http.Response('{}', 401),
    );
    final MockClient missing = MockClient(
      (http.Request request) async => http.Response('{}', 404),
    );

    await expectLater(
      const AssistantModelCatalog().listModels(_config(), client: unauthorized),
      throwsA(
        isA<AssistantChatException>()
            .having((AssistantChatException e) => e.statusCode, 'status', 401)
            .having(
              (AssistantChatException e) => e.message,
              'message',
              contains('API Key'),
            ),
      ),
    );
    await expectLater(
      const AssistantModelCatalog().listModels(_config(), client: missing),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException e) => e.message,
          'message',
          contains('手动填写'),
        ),
      ),
    );
  });

  test('服务地址为空时拒绝发起请求', () async {
    await expectLater(
      const AssistantModelCatalog().listModels(_config(baseUrl: '  ')),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException e) => e.message,
          'message',
          contains('服务地址'),
        ),
      ),
    );
    expect(AssistantModelCatalog.modelsUri(_config(baseUrl: '')), isNull);
  });
}
