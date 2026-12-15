import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

/// 用系统默认程序打开外部链接或本地文件（Windows）。
class ExternalLinkLauncher implements ExternalLinkPort {
  ExternalLinkLauncher({
    Future<ProcessResult> Function(List<String> command)? runner,
  }) : _runner = runner ?? _runCommand;

  final Future<ProcessResult> Function(List<String> command) _runner;

  static Future<ProcessResult> _runCommand(List<String> command) =>
      Process.run(command.first, command.sublist(1), runInShell: true);

  @override
  Future<void> open(Uri uri) async {
    final String scheme = uri.scheme.toLowerCase();
    const Set<String> allowed = <String>{'http', 'https', 'mailto', 'file'};
    if (!allowed.contains(scheme)) {
      throw ArgumentError('不支持的外部链接协议：$scheme');
    }
    if (!Platform.isWindows) {
      throw UnsupportedError('当前平台不支持打开外部链接：${Platform.operatingSystem}');
    }
    final ProcessResult result = await _runner(<String>[
      'cmd',
      '/c',
      'start',
      '',
      uri.toString(),
    ]);
    if (result.exitCode != 0) {
      throw StateError('打开外部链接失败（退出码 ${result.exitCode}）。');
    }
  }
}
