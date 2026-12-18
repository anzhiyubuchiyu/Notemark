part of 'sub_agent_registry.dart';

/// 从同一轮的工具开始和结束事件提取证据。临时索引只记路径或验证命令名。
class _RunEvidence {
  final _pending = <String, _Operation>{};
  final _finished = <String>{};
  final _files = <String>{};
  final _checks = <({String command, int exitCode})>[];

  _RunEvidence();

  _RunEvidence.restore(Map<String, dynamic> data) {
    _files.addAll(
      (data['changed_files'] as List? ?? const []).whereType<String>(),
    );
    for (final item in data['verification'] as List? ?? const []) {
      _checks.add((
        command: item['command'] as String,
        exitCode: item['exit_code'] as int,
      ));
    }
  }

  Map<String, dynamic> info() => {
    'changed_files': _files.toList(),
    'verification': [
      for (final check in _checks)
        {'command': check.command, 'exit_code': check.exitCode},
    ],
  };

  void observe(AssistantRunEvent event, {required bool finished}) {
    final id = event.toolCallId;
    if (_finished.contains(id) || !_Operation.tools.contains(event.toolName)) {
      return;
    }
    if (event.toolArguments.isNotEmpty) {
      final op = _Operation.parse(event.toolName, event.toolArguments);
      if (op == null) {
        _pending.remove(id);
      } else {
        _pending[id] = op;
      }
    }
    if (!finished) return;
    _finished.add(id);
    final op = _pending.remove(id);
    if (op == null ||
        op.tool != event.toolName ||
        event.cancelled ||
        event.error != null) {
      return;
    }
    final success = event.toolStatus.startsWith('工具完成');
    if (op.command != null) {
      final code = _exitCode(event);
      if (code == null) return;
      if (event.toolStatus.startsWith('工具退出码') || (code == 0) == success) {
        _checks.add((command: op.command!, exitCode: code));
      }
    } else if (success) {
      final result = _object(event.toolResult);
      if (result?['ok'] == false ||
          result?['success'] == false ||
          result?['isError'] == true ||
          result?['error'] != null) {
        return;
      }
      _files.addAll(op.paths);
    }
  }

  static Map<String, dynamic>? _object(String value) {
    if (!value.trimLeft().startsWith('{')) return null;
    try {
      final data = jsonDecode(value);
      if (data is Map<String, dynamic>) return data;
    } on FormatException {
      return null;
    }
    return null;
  }

  /// 命令退出码只认工具状态、结构化回执或 Pi 结尾的退出码行。
  static int? _exitCode(AssistantRunEvent event) {
    final status = event.toolStatus;
    if (status.startsWith('工具取消') || status.startsWith('工具中止')) return null;
    final explicit = RegExp(r'^工具退出码 (-?\d+)(?:：|$)').firstMatch(status);
    if (explicit != null) return int.tryParse(explicit[1]!);
    final result = event.toolResult.trimRight();
    final receipt = _object(result);
    final code = receipt?['exit_code'] ?? receipt?['exitCode'];
    if (code is int) return code;
    final footer = result.substring(result.lastIndexOf('\n') + 1);
    final match = RegExp(
      r'^(?:Command exited with code (-?\d+)|\[exit code: (-?\d+)\])$',
    ).firstMatch(footer);
    return match == null ? null : int.tryParse(match[1] ?? match[2]!);
  }
}

/// 运行快照保留调用身份与状态。命令、改写正文和原始输出仅用于实时展示。
Map<String, dynamic> _snapshotEvent(AssistantSubAgentEvent event) {
  final data = event.toJson();
  if (_Operation.tools.contains(event.toolName)) {
    data.remove('toolArguments');
    data.remove('toolResult');
  }
  return data;
}

Map<String, dynamic> _snapshotMessage(AssistantMessage message) {
  final data = message.toJson();
  if (message.role == AssistantRole.tool &&
      _Operation.tools.contains(message.toolName)) {
    data['content'] = '';
    data.remove('providerMetadata');
  }
  for (final call in data['toolCalls'] as List? ?? const []) {
    if (_Operation.tools.contains(call['name'])) {
      call['arguments'] = '{}';
      data.remove('providerMetadata');
    }
  }
  return data;
}

class _Operation {
  _Operation(this.tool, {this.command, this.paths = const []});
  final String tool;
  final String? command;
  final List<String> paths;

  static const tools = {
    'write',
    'edit',
    'manage_file',
    'move_file',
    'delete_file',
    'bash',
    'powershell',
  };

  // 仅保留可识别的验证动作。参数、环境、输出与复合脚本不进入验证记录。
  static final _check = RegExp(
    r'^(?:rtk +)?((?:dart|flutter) +(?:test|analyze|build)|(?:npm|pnpm|yarn) +(?:run +)?(?:test|lint|build|check|typecheck)|node +--test|(?:python3? +-m +)?pytest|cargo +(?:test|check|clippy|build)|go +(?:test|vet|build)|dotnet +(?:test|build)|git +diff +--check)(?: +|$)',
  );

  static _Operation? parse(String tool, String arguments) {
    final args = _RunEvidence._object(arguments);
    if (args == null) return null;
    if (tool == 'bash' || tool == 'powershell') {
      final raw = args['command'];
      if (raw is! String || raw.contains(RegExp(r'[\r\n;&|<>`$]'))) return null;
      final command = _check.firstMatch(raw.trim())?[1];
      return command == null ? null : _Operation(tool, command: command);
    }
    final action = tool == 'manage_file' ? args['action'] : tool;
    final keys = switch (action) {
      'move' || 'move_file' => ['from', 'to'],
      'write' || 'edit' || 'delete' || 'delete_file' => ['path'],
      _ => const <String>[],
    };
    final paths = <String>[];
    for (final key in keys) {
      final path = args[key];
      if (path is! String ||
          path.trim().isEmpty ||
          path.contains(RegExp(r'[\r\n]'))) {
        return null;
      }
      paths.add(path);
    }
    return paths.isEmpty ? null : _Operation(tool, paths: paths);
  }
}
