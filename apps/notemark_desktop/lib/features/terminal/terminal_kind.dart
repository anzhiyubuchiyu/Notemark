import 'dart:io';

import 'terminal_pty.dart';

/// 可新建的终端类型。
///
/// [menuLabel] 与「选择终端类型」菜单里的文案一一对应：不可用的类型
/// 在文案里直接标注（需安装），点击时给出明确原因。
enum TerminalKind {
  systemDefault('system-default', '系统默认 · PowerShell', 'monitor'),
  windowsPowerShell('windows-powershell', 'Windows PowerShell', 'terminal'),
  powerShell7('powershell-7', 'PowerShell 7（需安装）', 'terminal'),
  commandPrompt('command-prompt', '命令提示符 CMD', 'terminal'),
  wsl('wsl', 'WSL（需安装并配置发行版）', 'terminal'),
  ssh('ssh', 'SSH · 远程连接', 'network');

  const TerminalKind(this.wireName, this.menuLabel, this.icon);

  final String wireName;
  final String menuLabel;
  final String icon;

  /// 会话默认标题（同类会话自动追加序号）。
  String get defaultTitle => switch (this) {
    TerminalKind.systemDefault => 'PowerShell',
    TerminalKind.windowsPowerShell => 'Windows PowerShell',
    TerminalKind.powerShell7 => 'PowerShell 7',
    TerminalKind.commandPrompt => '命令提示符',
    TerminalKind.wsl => 'WSL',
    TerminalKind.ssh => 'SSH',
  };

  static TerminalKind fromWire(String? value) {
    for (final TerminalKind kind in values) {
      if (kind.wireName == value) {
        return kind;
      }
    }
    return TerminalKind.systemDefault;
  }
}

/// 本机可执行文件的探测与本地终端启动参数。
abstract final class TerminalLauncher {
  /// PATH 中查找第一个存在的可执行文件。
  static String? findExecutable(List<String> candidates) {
    final Map<String, String> environment = Platform.environment;
    final String path = environment['PATH'] ?? '';
    final List<String> suffixes = <String>['', '.exe', '.cmd', '.bat'];
    for (final String candidate in candidates) {
      if (candidate.contains(r'\') || candidate.contains('/')) {
        if (File(candidate).existsSync()) {
          return candidate;
        }
        continue;
      }
      for (final String directory in path.split(';')) {
        final String trimmed = directory.trim();
        if (trimmed.isEmpty) {
          continue;
        }
        for (final String suffix in suffixes) {
          final String full = '$trimmed\\$candidate$suffix';
          if (File(full).existsSync()) {
            return full;
          }
        }
      }
    }
    return null;
  }

  static String? executableFor(TerminalKind kind) {
    return switch (kind) {
      TerminalKind.systemDefault => findExecutable(<String>[
        'pwsh',
        'powershell',
      ]),
      TerminalKind.windowsPowerShell => findExecutable(<String>['powershell']),
      TerminalKind.powerShell7 => findExecutable(<String>['pwsh']),
      TerminalKind.commandPrompt => findExecutable(<String>['cmd']),
      TerminalKind.wsl => findExecutable(<String>['wsl']),
      TerminalKind.ssh => findExecutable(<String>['ssh']),
    };
  }

  static bool isAvailable(TerminalKind kind) {
    if (!Platform.isWindows) {
      return kind == TerminalKind.windowsPowerShell
          ? findExecutable(<String>['pwsh', 'powershell']) != null
          : false;
    }
    return executableFor(kind) != null;
  }

  /// 本地终端的启动参数；SSH 不走这里（需要主机配置与口令）。
  ///
  /// [workingDirectory] 为显式起始目录（AGENT 打开后台终端时传入工作区）；
  /// 省略时回退用户主目录。
  static TerminalLaunchSpec? localSpec(
    TerminalKind kind, {
    String? workingDirectory,
    bool disableGitPager = false,
  }) {
    final String? executable = executableFor(kind);
    if (executable == null) {
      return null;
    }
    final List<String> arguments = switch (kind) {
      TerminalKind.systemDefault => <String>['-NoLogo'],
      TerminalKind.windowsPowerShell => <String>['-NoLogo', '-NoProfile'],
      TerminalKind.powerShell7 => <String>['-NoLogo'],
      TerminalKind.commandPrompt => const <String>[],
      TerminalKind.wsl => const <String>[],
      TerminalKind.ssh => const <String>[],
    };
    final String? directory = workingDirectory?.trim().isNotEmpty == true
        ? workingDirectory
        : _defaultWorkingDirectory();
    return TerminalLaunchSpec(
      executable: executable,
      arguments: arguments,
      workingDirectory: directory,
      environment: <String, String>{
        'TERM': 'xterm-256color',
        'COLORTERM': 'truecolor',
        if (disableGitPager) 'GIT_PAGER': 'cat',
        if (disableGitPager && kind == TerminalKind.wsl)
          'WSLENV': [
            ...?Platform.environment['WSLENV']
                ?.split(':')
                .where(
                  (entry) =>
                      entry.isNotEmpty && entry.split('/').first != 'GIT_PAGER',
                ),
            'GIT_PAGER',
          ].join(':'),
      },
    );
  }

  static String? _defaultWorkingDirectory() {
    final String? profile = Platform.environment['USERPROFILE'];
    if (profile != null && Directory(profile).existsSync()) {
      return profile;
    }
    return null;
  }
}
