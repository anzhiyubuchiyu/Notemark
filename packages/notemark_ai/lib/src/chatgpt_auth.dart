import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'gateway.dart';

/// ChatGPT 设备码授权信息。
class ChatGptDeviceCode {
  const ChatGptDeviceCode({
    required this.deviceAuthId,
    required this.userCode,
    required this.verificationUri,
    required this.intervalSeconds,
    required this.expiresInSeconds,
  });

  final String deviceAuthId;
  final String userCode;
  final String verificationUri;
  final int intervalSeconds;
  final int expiresInSeconds;
}

/// ChatGPT 授权结果。
class ChatGptAuthResult {
  const ChatGptAuthResult({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAtMs,
  });

  final String accessToken;
  final String refreshToken;
  final int expiresAtMs;

  bool get expired =>
      expiresAtMs > 0 && DateTime.now().millisecondsSinceEpoch >= expiresAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAtMs': expiresAtMs,
  };

  factory ChatGptAuthResult.fromJson(Map<String, dynamic> json) =>
      ChatGptAuthResult(
        accessToken: (json['accessToken'] as String?) ?? '',
        refreshToken: (json['refreshToken'] as String?) ?? '',
        expiresAtMs: (json['expiresAtMs'] as num?)?.toInt() ?? 0,
      );
}

/// ChatGPT 设备码 OAuth 客户端（向 OpenAI 授权，非 Notemark 账号体系）。
class ChatGptAuthService {
  ChatGptAuthService({
    this.baseUrl = 'https://auth.openai.com',
    this.clientId = 'notemark',
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final String clientId;
  final Duration timeout;
  final http.Client _client;

  Uri get _deviceCodeUri =>
      Uri.parse('$baseUrl/api/accounts/deviceauth/usercode');

  Uri get _pollUri => Uri.parse('$baseUrl/api/accounts/deviceauth/token');

  Uri get _tokenUri => Uri.parse('$baseUrl/oauth/token');

  Future<ChatGptDeviceCode> requestDeviceCode() async {
    final http.Response response;
    try {
      response = await _client
          .post(
            _deviceCodeUri,
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, dynamic>{'client_id': clientId}),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
    } on http.ClientException {
      throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
    }
    if (response.statusCode != 200) {
      throw AssistantChatException(
        'ChatGPT 令牌交换失败（HTTP ${response.statusCode}）。',
      );
    }
    final Object? decoded = _decode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
    }
    final String deviceAuthId = (decoded['device_auth_id'] as String?) ?? '';
    final String userCode = (decoded['user_code'] as String?) ?? '';
    if (deviceAuthId.isEmpty || userCode.isEmpty) {
      throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
    }
    return ChatGptDeviceCode(
      deviceAuthId: deviceAuthId,
      userCode: userCode,
      verificationUri:
          (decoded['verification_uri'] as String?) ??
          'https://auth.openai.com/codex/device',
      intervalSeconds: (decoded['interval'] as num?)?.toInt() ?? 5,
      expiresInSeconds: (decoded['expires_in'] as num?)?.toInt() ?? 600,
    );
  }

  /// 轮询设备码授权结果。
  ///
  /// [intervalOverride] 仅用于测试，覆盖服务端返回的轮询间隔。
  Future<ChatGptAuthResult> pollToken(
    ChatGptDeviceCode code, {
    Duration? intervalOverride,
  }) async {
    final DateTime deadline = DateTime.now().add(
      Duration(seconds: code.expiresInSeconds),
    );
    final Duration interval =
        intervalOverride ?? Duration(seconds: code.intervalSeconds);
    while (DateTime.now().isBefore(deadline)) {
      final http.Response response;
      try {
        response = await _client
            .post(
              _pollUri,
              headers: <String, String>{'Content-Type': 'application/json'},
              body: jsonEncode(<String, dynamic>{
                'device_auth_id': code.deviceAuthId,
                'user_code': code.userCode,
              }),
            )
            .timeout(timeout);
      } on TimeoutException {
        await Future<void>.delayed(interval);
        continue;
      } on http.ClientException {
        await Future<void>.delayed(interval);
        continue;
      }
      if (response.statusCode == 428 || response.statusCode == 403) {
        await Future<void>.delayed(interval);
        continue;
      }
      if (response.statusCode == 404 || response.statusCode == 410) {
        throw const AssistantChatException('ChatGPT 登录已过期');
      }
      if (response.statusCode != 200) {
        throw AssistantChatException(
          'ChatGPT 令牌交换失败（HTTP ${response.statusCode}）。',
        );
      }
      final Object? decoded = _decode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
      }
      final String accessToken = (decoded['access_token'] as String?) ?? '';
      if (accessToken.isNotEmpty) {
        return _resultOf(decoded);
      }
      final String authorizationCode =
          (decoded['authorization_code'] as String?) ?? '';
      if (authorizationCode.isNotEmpty) {
        return _exchangeCode(
          authorizationCode,
          (decoded['code_verifier'] as String?) ?? '',
        );
      }
      throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
    }
    throw const AssistantChatException('ChatGPT 登录已过期');
  }

  Future<ChatGptAuthResult> _exchangeCode(String code, String verifier) async {
    final http.Response response;
    try {
      response = await _client
          .post(
            _tokenUri,
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, dynamic>{
              'grant_type': 'authorization_code',
              'code': code,
              'code_verifier': verifier,
              'client_id': clientId,
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const AssistantChatException('ChatGPT 令牌交换失败（HTTP 超时）。');
    }
    if (response.statusCode != 200) {
      throw AssistantChatException(
        'ChatGPT 令牌交换失败（HTTP ${response.statusCode}）。',
      );
    }
    final Object? decoded = _decode(response.body);
    if (decoded is! Map<String, dynamic> ||
        ((decoded['access_token'] as String?) ?? '').isEmpty) {
      throw const AssistantChatException('ChatGPT 授权服务返回无效数据。');
    }
    return _resultOf(decoded);
  }

  ChatGptAuthResult _resultOf(Map<String, dynamic> json) {
    final int expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
    return ChatGptAuthResult(
      accessToken: (json['access_token'] as String?) ?? '',
      refreshToken: (json['refresh_token'] as String?) ?? '',
      expiresAtMs: expiresIn <= 0
          ? 0
          : DateTime.now().millisecondsSinceEpoch + expiresIn * 1000,
    );
  }

  Object? _decode(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }

  Future<void> close() async => _client.close();
}
