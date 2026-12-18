import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 协议请求和响应原文；认证请求头与 URL 凭据不写入留存记录。
class AssistantWireRecord {
  const AssistantWireRecord({
    required this.createdMs,
    required this.method,
    required this.url,
    required this.requestHeaders,
    required this.requestBody,
    required this.responseBody,
    this.statusCode,
    this.responseHeaders = const <String, String>{},
    this.diagnostics,
    this.error,
  });
  final int createdMs;
  final String method;
  final String url;
  final Map<String, String> requestHeaders;
  final String requestBody;
  final int? statusCode;
  final Map<String, String> responseHeaders;
  final String responseBody;
  final String? error;

  /// Pi 请求与执行摘要。没有原始响应流时 responseBody 保持为空。
  final Map<String, dynamic>? diagnostics;

  Map<String, Object?> toJson() => <String, Object?>{
    'createdMs': createdMs,
    'method': method,
    'url': url,
    'requestHeaders': requestHeaders,
    if (diagnostics != null) 'diagnostics': diagnostics,
    'requestBody': requestBody,
    'statusCode': statusCode,
    'responseHeaders': responseHeaders,
    'responseBody': responseBody,
    if (error != null) 'error': error,
  };

  factory AssistantWireRecord.fromJson(Map<String, dynamic> json) =>
      AssistantWireRecord(
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        method: json['method'] as String? ?? 'POST',
        url: json['url'] as String? ?? '',
        requestHeaders: Map<String, String>.from(
          json['requestHeaders'] as Map? ?? <String, String>{},
        ),
        requestBody: json['requestBody'] as String? ?? '',
        statusCode: (json['statusCode'] as num?)?.toInt(),
        responseHeaders: Map<String, String>.from(
          json['responseHeaders'] as Map? ?? <String, String>{},
        ),
        responseBody: json['responseBody'] as String? ?? '',
        error: json['error'] as String?,
        diagnostics: json['diagnostics'] as Map<String, dynamic>?,
      );
}

/// 在原始 HTTP 流上旁路留存，不解析或改写 SSE 内容。
class AssistantWireRecordingClient extends http.BaseClient {
  AssistantWireRecordingClient({required this.onRecord, http.Client? inner})
    : _inner = inner ?? http.Client();
  final http.Client _inner;
  final Future<void> Function(AssistantWireRecord record) onRecord;

  static Map<String, String> _safeHeaders(Map<String, String> headers) =>
      <String, String>{
        for (final MapEntry<String, String> header in headers.entries)
          if (!<String>{
            'authorization',
            'proxy-authorization',
            'api-key',
            'x-api-key',
            'cookie',
            'set-cookie',
          }.contains(header.key.toLowerCase()))
            header.key: header.value,
      };

  static String _safeUrl(Uri url) => url
      .replace(
        userInfo: '',
        queryParameters: <String, String>{
          for (final MapEntry<String, String> parameter
              in url.queryParameters.entries)
            parameter.key:
                <String>{
                  'key',
                  'api_key',
                  'api-key',
                  'apikey',
                  'access_token',
                  'token',
                  'auth',
                }.contains(parameter.key.toLowerCase())
                ? '[已隐藏]'
                : parameter.value,
        },
      )
      .toString();

  static String _safeError(Object error, http.BaseRequest request) {
    var result = '$error'.replaceAll(
      request.url.toString(),
      _safeUrl(request.url),
    );
    final Set<String> secrets = <String>{
      if (request.url.userInfo.isNotEmpty) request.url.userInfo,
      ...request.url.userInfo.split(':'),
      for (final MapEntry<String, String> entry
          in request.url.queryParameters.entries)
        if (<String>{
          'key',
          'api_key',
          'api-key',
          'apikey',
          'access_token',
          'token',
          'auth',
        }.contains(entry.key.toLowerCase()))
          entry.value,
      for (final MapEntry<String, String> entry in request.headers.entries)
        if (<String>{
          'authorization',
          'proxy-authorization',
          'api-key',
          'x-api-key',
          'cookie',
        }.contains(entry.key.toLowerCase())) ...<String>[
          entry.value,
          if (entry.value.toLowerCase().startsWith('bearer '))
            entry.value.substring(7),
        ],
    }..removeWhere((String value) => value.isEmpty);
    final List<String> ordered = secrets.toList()
      ..sort((String a, String b) => b.length.compareTo(a.length));
    for (final String secret in ordered) {
      result = result
          .replaceAll(secret, '[已隐藏]')
          .replaceAll(Uri.encodeComponent(secret), '[已隐藏]');
    }
    return result;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final int createdMs = DateTime.now().millisecondsSinceEpoch;
    final Uint8List body = request is http.Request
        ? request.bodyBytes
        : await request.finalize().toBytes();
    final http.Request forwarded = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = body
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
    http.StreamedResponse response;
    try {
      response = await _inner.send(forwarded);
    } catch (error) {
      await onRecord(
        AssistantWireRecord(
          createdMs: createdMs,
          method: request.method,
          url: _safeUrl(request.url),
          requestHeaders: _safeHeaders(request.headers),
          requestBody: utf8.decode(body, allowMalformed: true),
          responseBody: '',
          error: _safeError(error, request),
        ),
      );
      rethrow;
    }
    Stream<List<int>> record() async* {
      final BytesBuilder received = BytesBuilder(copy: false);
      String? error;
      try {
        await for (final List<int> chunk in response.stream) {
          received.add(chunk);
          yield chunk;
        }
      } catch (failure) {
        error = _safeError(failure, request);
        rethrow;
      } finally {
        await onRecord(
          AssistantWireRecord(
            createdMs: createdMs,
            method: request.method,
            url: _safeUrl(request.url),
            requestHeaders: _safeHeaders(request.headers),
            requestBody: utf8.decode(body, allowMalformed: true),
            statusCode: response.statusCode,
            responseHeaders: _safeHeaders(response.headers),
            responseBody: utf8.decode(
              received.takeBytes(),
              allowMalformed: true,
            ),
            error: error,
          ),
        );
      }
    }

    return http.StreamedResponse(
      record(),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}
