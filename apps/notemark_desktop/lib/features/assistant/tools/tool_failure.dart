import 'dart:convert';

/// Pi 网关按顶层 ok 判定宿主调用是否失败。
String toolFailure(String code, String error, {bool retriable = false}) =>
    jsonEncode({
      'ok': false,
      'code': code,
      'error': error,
      'retriable': retriable,
    });
