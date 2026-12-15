import 'dart:io';

/// 定位可以运行 `.dart` 夹具脚本的 Dart 可执行文件。
///
/// 不能直接用 `Platform.resolvedExecutable`：在 `flutter test` 下它是
/// `flutter_tester.exe`，无法执行 Dart 脚本——它会把错误写到 stdout，
/// 让 MCP 帧解析读到非 JSON 内容。这里优先取真正的 VM，再从 PATH 与
/// Flutter SDK 布局兜底。
String resolveDartVm() {
  if (!Platform.isWindows) return Platform.resolvedExecutable;

  final List<String> candidates = <String>[];
  final Directory executableDir = File(Platform.resolvedExecutable).parent;
  candidates.add('${executableDir.path}\\dartvm.exe');
  candidates.add('${executableDir.path}\\dart.exe');

  // `dart.exe` 与 `dartvm.exe` 同在 dart-sdk/bin 下；PATH 里的 dart 常是
  // Flutter 的批处理包装，因此按目录推导更可靠。
  for (final String rawPath
      in (Platform.environment['PATH'] ?? '').split(';')) {
    final String path = rawPath.replaceAll('"', '').trim();
    if (path.isEmpty) continue;
    candidates.add('$path\\dart.exe');
    candidates.add('$path\\dartvm.exe');
    // Flutter 安装通常把 dart 放在 <flutter>/bin/cache/dart-sdk/bin。
    candidates.add('$path\\cache\\dart-sdk\\bin\\dart.exe');
  }

  for (final String candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return Platform.resolvedExecutable;
}
