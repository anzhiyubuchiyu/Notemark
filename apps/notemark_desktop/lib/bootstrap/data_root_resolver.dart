import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:notemark_core/notemark_core.dart';

/// 解析 AI 配置根目录：命令行 `--ai-data-root=` 优先，其次环境变量，
/// 最后 `%APPDATA%\com.notemark`。
///
/// 该目录只保存 AI **配置**：助手偏好、供应商档案、技能与提示词。会话库、
/// Pi 会话文件与原始报文属于空间运行时数据，跟随内容数据根，不落在这里。
String resolveAiConfigRoot(List<String> arguments) {
  String? root;
  for (final String argument in arguments) {
    if (argument.startsWith('--ai-data-root=')) {
      root = argument.substring('--ai-data-root='.length);
    }
  }
  root ??= Platform.environment['NOTEMARK_AI_DATA_ROOT'];
  if (root == null || root.trim().isEmpty) {
    final String? appData = Platform.environment['APPDATA'];
    final String? userProfile = Platform.environment['USERPROFILE'];
    root = p.join(
      appData ?? userProfile ?? Directory.current.path,
      'com.notemark',
    );
  }
  return p.normalize(root);
}

/// 解析数据根目录：命令行 `--data-root=` 优先，其次环境变量，最后 `%APPDATA%\Notemark`。
AppEnvironment resolveEnvironment(List<String> arguments) {
  String? root;
  for (final String argument in arguments) {
    if (argument.startsWith('--data-root=')) {
      root = argument.substring('--data-root='.length);
    }
  }
  root ??= Platform.environment['NOTEMARK_DATA_ROOT'];
  if (root == null || root.trim().isEmpty) {
    final String? appData = Platform.environment['APPDATA'];
    final String? userProfile = Platform.environment['USERPROFILE'];
    root = p.join(appData ?? userProfile ?? Directory.current.path, 'Notemark');
  }
  return AppEnvironment(
    dataRoot: p.normalize(root),
    appVersion: '1.0.0',
    platformLabel: 'Windows x64',
    isDebug: kDebugMode,
  );
}
