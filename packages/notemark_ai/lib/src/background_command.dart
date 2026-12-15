/// 后台常驻命令：命令类工具启动后仍在运行的服务。
///
/// 普通命令（构建、测试、查询）跑完就结束，不产生这里的记录；只有真正常驻的才登记：
/// 仍在执行超过判定期，或命令已返回但它启动的进程仍在运行。界面据此把它们列进
/// 后台任务并提供停止入口。
library;

/// 后台命令状态。
enum AssistantCommandStatus {
  /// 命令仍在执行（已持续到判定期，属于常驻命令）。
  running('running'),

  /// 命令已返回；可能仍有残留进程。
  done('done'),

  /// 命令执行失败。
  failed('failed'),

  /// 命令被用户停止。
  killed('killed');

  const AssistantCommandStatus(this.wireName);

  /// worker 与宿主之间传递的取值。
  ///
  /// 必须显式声明而不能取 [Enum.name]：启用 `--obfuscate` 后枚举名会被改写，
  /// 与 worker 的 `status` 字面量将无法对齐。
  final String wireName;

  static AssistantCommandStatus fromWire(String? value) {
    for (final AssistantCommandStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantCommandStatus.done;
  }

  /// 命令进程是否仍在执行。
  bool get isRunning => this == AssistantCommandStatus.running;
}

/// 命令启动的、仍在运行的子孙进程。
class AssistantCommandProcess {
  const AssistantCommandProcess({required this.pid, this.name = ''});

  final int pid;
  final String name;

  factory AssistantCommandProcess.fromJson(Map<String, dynamic> json) =>
      AssistantCommandProcess(
        pid: (json['pid'] as num?)?.toInt() ?? 0,
        name: (json['name'] as String?) ?? '',
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'pid': pid,
    'name': name,
  };
}

/// 一条后台常驻命令记录。
class AssistantBackgroundCommand {
  const AssistantBackgroundCommand({
    required this.id,
    this.conversationId = '',
    this.toolName = '',
    this.command = '',
    this.cwd = '',
    this.startedAtMs = 0,
    this.endedAtMs = 0,
    this.status = AssistantCommandStatus.done,
    this.shellPid = 0,
    this.leftovers = const <AssistantCommandProcess>[],
  });

  final String id;
  final String conversationId;
  final String toolName;
  final String command;
  final String cwd;
  final int startedAtMs;
  final int endedAtMs;
  final AssistantCommandStatus status;

  /// 执行本命令的 shell 进程号；0 表示当时未能定位。
  final int shellPid;

  /// 命令结束后仍在运行的子孙进程。
  final List<AssistantCommandProcess> leftovers;

  int get leftoverCount => leftovers.length;

  /// 命令已经不再执行，但仍占据后台（有残留进程）。
  bool get hasLeftovers => leftovers.isNotEmpty;

  /// 是否还需要用户处理：仍在执行，或仍有残留进程。
  bool get isActive => status.isRunning || hasLeftovers;

  int get elapsedMs => (endedAtMs > 0 ? endedAtMs : startedAtMs) - startedAtMs;

  /// 命令首行，用列表展示；过长时截断。
  String get summary {
    final String first = command
        .split('\n')
        .map((String line) => line.trim())
        .firstWhere((String line) => line.isNotEmpty, orElse: () => '');
    return first.length > 80 ? '${first.substring(0, 80)}…' : first;
  }

  static List<AssistantCommandProcess> _processes(Object? raw) => <
    AssistantCommandProcess
  >[
    for (final Object? item in raw as List? ?? <dynamic>[])
      if (item is Map)
        AssistantCommandProcess.fromJson(Map<String, dynamic>.from(item)),
  ];

  factory AssistantBackgroundCommand.fromJson(Map<String, dynamic> json) =>
      AssistantBackgroundCommand(
        id: (json['id'] as String?) ?? '',
        conversationId: (json['conversationId'] as String?) ?? '',
        toolName: (json['toolName'] as String?) ?? '',
        command: (json['command'] as String?) ?? '',
        cwd: (json['cwd'] as String?) ?? '',
        startedAtMs: (json['startedAtMs'] as num?)?.toInt() ?? 0,
        endedAtMs: (json['endedAtMs'] as num?)?.toInt() ?? 0,
        status: AssistantCommandStatus.fromWire(json['status'] as String?),
        shellPid: (json['shellPid'] as num?)?.toInt() ?? 0,
        leftovers: _processes(json['leftovers']),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'conversationId': conversationId,
    'toolName': toolName,
    'command': command,
    'cwd': cwd,
    'startedAtMs': startedAtMs,
    'endedAtMs': endedAtMs,
    'status': status.wireName,
    'shellPid': shellPid,
    'leftovers': <Map<String, dynamic>>[
      for (final AssistantCommandProcess process in leftovers) process.toJson(),
    ],
  };

  AssistantBackgroundCommand copyWith({
    int? endedAtMs,
    AssistantCommandStatus? status,
    List<AssistantCommandProcess>? leftovers,
  }) => AssistantBackgroundCommand(
    id: id,
    conversationId: conversationId,
    toolName: toolName,
    command: command,
    cwd: cwd,
    startedAtMs: startedAtMs,
    endedAtMs: endedAtMs ?? this.endedAtMs,
    status: status ?? this.status,
    shellPid: shellPid,
    leftovers: leftovers ?? this.leftovers,
  );
}
