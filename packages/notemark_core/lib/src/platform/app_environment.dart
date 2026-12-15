import 'package:meta/meta.dart';

/// 应用运行环境信息。
@immutable
class AppEnvironment {
  const AppEnvironment({
    required this.dataRoot,
    required this.appVersion,
    required this.platformLabel,
    this.isDebug = false,
  });

  final String dataRoot;
  final String appVersion;
  final String platformLabel;
  final bool isDebug;
}