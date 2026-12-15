import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'gateway.dart';
import 'models.dart';
import 'providers.dart';

/// 供应商模型清单查询：按接口协议请求 `models` 端点，取出可选的模型标识。
///
/// Chat Completions 与 Responses 走 OpenAI 风格 `GET <服务地址>/models`，
/// 认证用 `Authorization: Bearer <密钥>`；Messages 走 Anthropic 风格
/// `GET <服务地址>/v1/models`，认证用 `x-api-key` 与 `anthropic-version`。
/// 服务地址里若已带该协议的接口后缀（`/chat/completions`、`/responses`、
/// `/messages`）会先去掉，再拼接模型列表路径。
class AssistantModelCatalog {
  const AssistantModelCatalog({this.timeout = const Duration(seconds: 20)});

  /// 单次查询的总超时。
  final Duration timeout;

  /// Anthropic 要求的接口版本头。
  static const String anthropicVersion = '2023-06-01';

  /// 由供应商配置推导模型列表地址；服务地址为空时返回 null。
  static Uri? modelsUri(AiProviderConfig config) {
    final String base = baseUrlOf(config);
    if (base.isEmpty) return null;
    final String path = config.protocol == AiProtocol.messages
        ? '$base/v1/models'
        : '$base/models';
    return Uri.tryParse(path);
  }

  /// 去掉服务地址里该协议的接口后缀与尾部斜杠。
  static String baseUrlOf(AiProviderConfig config) {
    String value = config.baseUrl.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    value = switch (config.protocol) {
      AiProtocol.chatCompletions => _trimSuffix(value, '/chat/completions'),
      AiProtocol.responses => _trimSuffix(value, '/responses'),
      AiProtocol.messages => _trimSuffix(
        _trimSuffix(value, '/messages'),
        '/v1',
      ),
    };
    return value;
  }

  /// 查询可用模型标识；结果按服务端顺序去重。
  ///
  /// [client] 供测试注入；为 null 时自行创建并在结束后关闭。
  Future<List<String>> listModels(
    AiProviderConfig config, {
    http.Client? client,
  }) async {
    final Uri? uri = modelsUri(config);
    if (uri == null || !uri.hasScheme) {
      throw const AssistantChatException('请先填写有效的服务地址。');
    }
    final bool ownsClient = client == null;
    final http.Client httpClient = client ?? http.Client();
    final http.Response response;
    try {
      response = await httpClient
          .get(uri, headers: headersOf(config))
          .timeout(timeout);
    } on TimeoutException {
      throw const AssistantChatException('获取模型列表超时，请检查服务地址与网络。');
    } on http.ClientException catch (error) {
      throw AssistantChatException('获取模型列表失败：${error.message}');
    } finally {
      if (ownsClient) httpClient.close();
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw AssistantChatException(
        '认证失败（HTTP ${response.statusCode}），请检查 API Key。',
        statusCode: response.statusCode,
      );
    }
    if (response.statusCode == 404) {
      throw AssistantChatException(
        '该供应商没有模型列表接口（HTTP 404），请手动填写模型名。',
        statusCode: 404,
      );
    }
    if (response.statusCode != 200) {
      throw AssistantChatException(
        '获取模型列表失败（HTTP ${response.statusCode}）。',
        statusCode: response.statusCode,
      );
    }
    final List<String> models = parseModels(response.body);
    if (models.isEmpty) {
      throw const AssistantChatException('供应商返回的模型列表为空。');
    }
    return models;
  }

  /// 按协议生成请求头；密钥为空时不带认证头。
  static Map<String, String> headersOf(AiProviderConfig config) {
    final String key = config.apiKey.trim();
    if (config.protocol == AiProtocol.messages) {
      return <String, String>{
        'Accept': 'application/json',
        'anthropic-version': anthropicVersion,
        if (key.isNotEmpty) 'x-api-key': key,
      };
    }
    return <String, String>{
      'Accept': 'application/json',
      if (key.isNotEmpty) 'Authorization': 'Bearer $key',
    };
  }

  /// 解析模型清单响应体。
  ///
  /// 兼容 `{"data": [...]}`、`{"models": [...]}` 与顶层数组三种形态；
  /// 列表项可以是字符串，也可以是带 `id`、`name` 或 `model` 字段的对象。
  static List<String> parseModels(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw const AssistantChatException('供应商返回的模型列表无法解析。');
    }
    final Object? rawList = switch (decoded) {
      List<Object?> value => value,
      Map<String, dynamic> value => value['data'] ?? value['models'],
      _ => null,
    };
    if (rawList is! List) {
      throw const AssistantChatException('供应商返回的模型列表格式无法识别。');
    }
    final List<String> models = <String>[];
    final Set<String> seen = <String>{};
    for (final Object? item in rawList) {
      final String id = switch (item) {
        String value => value.trim(),
        Map<dynamic, dynamic> value => _idOf(value),
        _ => '',
      };
      if (id.isEmpty || !seen.add(id)) continue;
      models.add(id);
    }
    return models;
  }

  static String _idOf(Map<dynamic, dynamic> item) {
    for (final String key in const <String>['id', 'name', 'model']) {
      final Object? value = item[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return '';
  }

  static String _trimSuffix(String value, String suffix) =>
      value.endsWith(suffix) ? value.substring(0, value.length - suffix.length) : value;
}
