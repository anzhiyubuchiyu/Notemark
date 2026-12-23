import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

import 'agent_gateway.dart';
import 'attachment.dart';
import 'agent_runtime.dart';
import 'background_command.dart';
import 'cancellation.dart';
import 'command_tool_status.dart';
import 'gateway.dart';
import 'models.dart';
import 'permission.dart';
import 'pi_runtime_options.dart';
import 'providers.dart';
import 'skill_catalog.dart';
import 'slash_command.dart';
import 'wire_history.dart';
import 'workspace_file_writers.dart';

/// Pi 会话标识：一个 [conversationId] 对应 Pi 侧一个持久会话文件。
class AssistantPiSessionRef {
  const AssistantPiSessionRef({
    required this.conversationId,
    this.agentId,
    this.agentDir = '',
    this.cwd = '',
    this.sessionPath = '',
    this.ephemeral = false,
    this.skillRoots = const <String>[],
    this.skills = const <AssistantSkill>[],
    this.promptPaths = const <String>[],
    this.runtimeOptions,
  });

  /// 会话主键；Dart 侧唯一持久标识。
  final String conversationId;

  /// 子代理或团队成员的宿主标识。主代理使用会话标识。
  final String? agentId;

  /// Pi 会话根目录；由宿主提供，worker 在其下保存会话文件。
  final String agentDir;

  /// 工作目录；一次性会话没有 [agentDir] 时作为解析依据。
  final String cwd;

  /// worker 回报的会话文件路径，仅用于排障与展示。
  final String sessionPath;

  /// 一次性会话：不落盘，也不复用任何已存在的会话文件。
  final bool ephemeral;

  /// 本轮宿主按名读取技能的根目录，优先级与发现时一致，不发送给 worker。
  final List<String> skillRoots;

  /// 宿主已授权的技能。文件名、标题等回退名称与 skill 执行器使用同一来源。
  final List<AssistantSkill> skills;

  Map<String, String> get skillFiles => {
    for (final skill in skills) skill.path: skill.name,
  };

  /// 提示词模板根目录；Pi 据此把 `<名字>.md` 注册为 `/名字` 命令。
  final List<String> promptPaths;

  /// 本轮运行设置（MCP/缓存预热/开关）；随轮下发，避免多会话共享网关时互相串用。
  final AssistantPiRuntimeOptions? runtimeOptions;

  AssistantPiSessionRef copyWith({String? sessionPath}) =>
      AssistantPiSessionRef(
        conversationId: conversationId,
        agentId: agentId,
        agentDir: agentDir,
        cwd: cwd,
        sessionPath: sessionPath ?? this.sessionPath,
        ephemeral: ephemeral,
        skillRoots: skillRoots,
        skills: skills,
        promptPaths: promptPaths,
        runtimeOptions: runtimeOptions,
      );
}

/// 单次模型请求的用量；宿主按次累加。
class AssistantPiUsage {
  const AssistantPiUsage({
    this.input = 0,
    this.output = 0,
    this.cacheRead = 0,
    this.cacheWrite = 0,
    this.totalTokens = 0,
    this.costInput = 0,
    this.costOutput = 0,
    this.costCacheRead = 0,
    this.costCacheWrite = 0,
    this.costTotal = 0,
  });

  final int input;
  final int output;
  final int cacheRead;
  final int cacheWrite;
  final int totalTokens;
  final double costInput;
  final double costOutput;
  final double costCacheRead;
  final double costCacheWrite;
  final double costTotal;

  factory AssistantPiUsage.fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic> cost = Map<String, dynamic>.from(
      json['cost'] as Map? ?? const <String, dynamic>{},
    );
    double number(Object? value) => (value as num?)?.toDouble() ?? 0;
    int whole(Object? value) => (value as num?)?.toInt() ?? 0;
    // 费用既可能来自 usage.cost 子对象，也可能是 worker 的扁平分字段。
    double coin(String key) {
      final Object? nested = cost[key];
      if (nested != null) {
        return number(nested);
      }
      return number(json['cost${key[0].toUpperCase()}${key.substring(1)}']);
    }

    return AssistantPiUsage(
      input: whole(json['input']),
      output: whole(json['output']),
      cacheRead: whole(json['cacheRead']),
      cacheWrite: whole(json['cacheWrite']),
      totalTokens: whole(json['totalTokens']),
      costInput: coin('input'),
      costOutput: coin('output'),
      costCacheRead: coin('cacheRead'),
      costCacheWrite: coin('cacheWrite'),
      costTotal: coin('total'),
    );
  }
}

/// 期限的人类可读文本；不足 1 秒时用毫秒，避免出现「0 秒」这类误导文案。
String _durationText(Duration value) => value.inSeconds >= 1
    ? '${value.inSeconds} 秒'
    : '${value.inMilliseconds} 毫秒';

/// 私有 stdio IPC；Pi 内置工具按权限模式启用，领域工具由宿主权限执行器处理。
///
/// 会话上下文由 Pi 的 SessionManager 与其会话文件唯一持有：本网关只负责
/// 传递 [AssistantPiSessionRef.conversationId]、本轮输入与业务注入，不重建历史。
class PiWorkerGateway
    implements AssistantAgentGateway, AssistantSteeringGateway {
  PiWorkerGateway({
    required this.config,
    this.nodeExecutable,
    this.workerScript,
    this.workingDirectory,
    this.resolveApiKey,
    this.onWireRecord,
    this.onDiagnostic,
    this.toolTimeout = const Duration(minutes: 10),
    this.userQuestionTimeout = const Duration(hours: 24),
    this.requestTimeout = const Duration(minutes: 2),
    this.stallTimeout = const Duration(minutes: 15),
    this.cancelGrace = const Duration(seconds: 10),
    this.writeTimeout = const Duration(seconds: 30),
  });

  /// 默认配置：未显式传入 `requestConfig` 的运行使用它。
  ///
  /// 复用同一网关时宿主会更新该字段，保证配置切换后不再回落到旧地址。
  AiProviderConfig config;
  final String? nodeExecutable;
  final String? workerScript;
  final String? workingDirectory;

  /// 单次工具执行上限；超时后以工具错误回报并中止，避免卡片永久停在「调用中」。
  ///
  /// 该值同时下发 worker：内置 bash/powershell 没有默认超时，由 worker 侧按同一期限
  /// 终止进程树并产出工具结果。
  final Duration toolTimeout;

  /// 模型提问（`ask_user_question`）等待用户回答的上限。
  ///
  /// 等待用户输入与工具执行不同：用户可能离开很久才回到面板，因此这里用远长于
  /// [toolTimeout] 的期限；停止生成或关闭运行仍会立即结束本次等待。
  final Duration userQuestionTimeout;

  /// 非工具类宿主回调（注入、落库、收尾、wire、凭据）的上限。
  final Duration requestTimeout;

  /// 一轮运行完全没有收到 worker 帧的上限；超过即视为 worker 卡死并重置进程。
  final Duration stallTimeout;

  /// 取消后等待 worker 回 `end` 的宽限；逾期说明底层调用未真正中止，重置 worker。
  final Duration cancelGrace;

  /// 单帧写入 stdin 的上限；写入卡死会阻塞所有后续帧，按 worker 不可用处理。
  final Duration writeTimeout;

  /// 按本轮实际配置解析密钥；未提供时直接使用配置里的 apiKey。
  final Future<String> Function(AiProviderConfig config)? resolveApiKey;
  final Future<void> Function(
    String conversationId,
    AssistantWireRecord record,
  )?
  onWireRecord;

  /// 诊断行接收器：只在 worker 崩溃、协议错误与写入断管时产出。
  ///
  /// 内容是脱敏后的证据（最近写入帧的类型/长度/首尾、stderr 末几行与退出码），
  /// 供宿主落盘定位「哪一帧坏了」。正常轮次不调用，调用方负责做文件轮转。
  final void Function(String line)? onDiagnostic;

  /// worker 对标准协议统一使用的供应商 id。
  static const String providerId = 'notemark';

  /// Pi 内置工具中只读的一档。
  static const List<String> readOnlyBuiltinTools = <String>[
    'read',
    'grep',
    'find',
    'ls',
  ];

  /// 可写文件但不可执行命令的档位。
  static const List<String> editableBuiltinTools = <String>[
    ...readOnlyBuiltinTools,
    'write',
    'edit',
  ];

  /// 完全访问档位，额外开放命令类工具。
  static const List<String> fullBuiltinTools = <String>[
    ...editableBuiltinTools,
    'bash',
    'powershell',
  ];

  /// 按本轮权限模式计算 Pi 内置工具；默认模式仍需逐次确认，因此只开放只读工具。
  static List<String> builtinToolsFor(AiProviderConfig config) {
    if (!config.allowWrites || config.mode.isReadOnly) {
      return readOnlyBuiltinTools;
    }
    return switch (config.mode) {
      AssistantPermissionMode.readonly ||
      AssistantPermissionMode.defaultMode => readOnlyBuiltinTools,
      AssistantPermissionMode.acceptEdits => editableBuiltinTools,
      AssistantPermissionMode.bypassPermissions ||
      AssistantPermissionMode.fullAccess => fullBuiltinTools,
    };
  }

  /// 会话级运行设置：MCP 服务器、codemode / tool_search 开关与缓存预热模式。
  ///
  /// 这些值随每次运行下发，worker 侧据此装配 Pi 的原生扩展。改动会触发会话重建，
  /// 因此只在真正变化时下发。
  AssistantPiRuntimeOptions runtimeOptions = const AssistantPiRuntimeOptions();

  /// 更新运行设置；返回是否有变化（调用方据此决定是否让进行中的会话失效）。
  bool applyRuntimeOptions(AssistantPiRuntimeOptions options) {
    if (options == runtimeOptions) {
      return false;
    }
    runtimeOptions = options;
    return true;
  }

  Future<String> _apiKeyFor(AiProviderConfig active) async {
    final Future<String> Function(AiProviderConfig)? resolver = resolveApiKey;
    if (resolver == null) {
      return active.apiKey;
    }
    final String resolved = await resolver(active);
    return resolved.isEmpty ? active.apiKey : resolved;
  }

  final Map<String, _PiRun> _runs = {};
  Process? _process;
  Future<void>? _starting;
  StreamSubscription<String>? _stdout;
  StreamSubscription<String>? _stderr;
  var _closed = false;
  // 各空间的网关共享文件来源，运行标识在进程内不能重复。
  static int _sequence = 0;

  /// 最近写入 stdin 的帧摘要（类型、长度、首尾）；协议错误时说明坏在哪一行。
  static const int _recentFrameLimit = 8;
  final List<String> _recentFrames = <String>[];

  /// worker stderr 的末几行；崩溃与断管时随诊断一起交出。
  static const int _stderrLineLimit = 8;
  final List<String> _stderrLines = <String>[];

  /// 已取消但尚未收到 worker `end` 的运行 id → 强制重置计时器。
  final Map<String, Timer> _cancelWatch = <String, Timer>{};

  /// worker 是否仍在运行；供排障与测试确认重置是否真的释放了子进程。
  @visibleForTesting
  bool get workerRunning => _process != null;

  /// 当前登记中的运行数量；供测试确认失败/取消后没有残留。
  @visibleForTesting
  int get activeRunCount => _runs.length;

  /// 排障与测试用：关闭当前 worker 的 stdin，模拟「进程已死但宿主还没察觉」。
  ///
  /// 真实场景是 worker 异常退出或管道被外部关闭；这时进程句柄仍留在 _process，
  /// 下一次写入只会报错而不会重置网关，正是此前永久卡死的原因。
  @visibleForTesting
  Future<void> debugBreakWorkerTransport() async {
    await _process?.stdin.close();
  }

  static String _workerExeName() =>
      Platform.isWindows ? 'notemark_pi_worker.exe' : 'notemark_pi_worker';

  /// 随程序发布的单文件 worker；Node 运行时与其 bundle 已收在同一个可执行文件内。
  static String? _findExecutable() {
    final configured = Platform.environment['NOTEMARK_PI_WORKER'];
    final executableDirectory = File(Platform.resolvedExecutable).parent;
    final candidates = <String>[
      if (configured != null && configured.isNotEmpty) configured,
      '${executableDirectory.path}/notemark_pi_worker/${_workerExeName()}',
      '${executableDirectory.path}/data/notemark_pi_worker/${_workerExeName()}',
    ];
    return candidates.where((path) => File(path).existsSync()).firstOrNull;
  }

  /// 开发态回退：直接运行仓库内的 worker 源码，需要宿主提供 Node。
  static String? _findScript() {
    final configured = Platform.environment['NOTEMARK_PI_WORKER_SCRIPT'];
    final candidates = <String>[
      if (configured != null && configured.isNotEmpty) configured,
    ];
    var directory = Directory.current.absolute;
    for (var depth = 0; depth < 6; depth++) {
      candidates.add(
        '${directory.path}/packages/notemark_pi_worker/src/worker.mjs',
      );
      final parent = directory.parent;
      if (parent.path == directory.path) {
        break;
      }
      directory = parent;
    }
    return candidates.where((path) => File(path).existsSync()).firstOrNull;
  }

  String _nodeFor(String script) {
    final configured = nodeExecutable ?? Platform.environment['NOTEMARK_NODE'];
    if (configured != null && configured.isNotEmpty) {
      return configured;
    }
    final bundled =
        '${File(script).parent.path}/${Platform.isWindows ? 'node.exe' : 'node'}';
    return File(bundled).existsSync() ? bundled : 'node';
  }

  /// 拉起 worker 进程。
  ///
  /// 发布形态优先：随程序发布的 `notemark_pi_worker(.exe)` 自身带有 Node 运行时，
  /// 直接执行即可。只有找到源码脚本时才回退到“宿主 Node + worker.mjs”，
  /// 这是开发态与测试的路径。
  Future<Process> _startWorkerProcess() async {
    if (nodeExecutable != null || workerScript != null) {
      final script = workerScript ?? _findScript();
      if (script == null) {
        throw const AssistantChatException('找不到 Notemark Pi worker。');
      }
      return Process.start(
        _nodeFor(script),
        [File(script).absolute.path],
        workingDirectory: workingDirectory,
        runInShell: false,
      );
    }

    final executable = _findExecutable();
    if (executable != null) {
      return Process.start(
        executable,
        const <String>[],
        workingDirectory: workingDirectory,
        runInShell: false,
      );
    }

    final script = _findScript();
    if (script == null) {
      throw const AssistantChatException('找不到 Notemark Pi worker。');
    }
    return Process.start(
      _nodeFor(script),
      [File(script).absolute.path],
      workingDirectory: workingDirectory,
      runInShell: false,
    );
  }

  /// 拉起常驻 worker；启动失败后清除缓存，下一次运行可以重新拉起。
  Future<void> _start() {
    final Future<void>? pending = _starting;
    if (pending != null) {
      return pending;
    }
    // 常驻 worker 仍活着时不再拉起第二个：同一空间的会话共用这一个进程。
    if (_process != null) {
      return Future<void>.value();
    }
    final Future<void> launch = _launch();
    _starting = launch;
    // 拉起结束后清掉缓存，下一次运行重新按 `_process` 判断是否需要拉起：
    // 不清的话，写入失败留下的死句柄会让 _start 一直返回这个已完成的 future，
    // 网关就再也不会自行重启 worker。
    launch.then<void>(
      (_) {
        if (identical(_starting, launch)) {
          _starting = null;
        }
      },
      onError: (Object _) {
        if (identical(_starting, launch)) {
          _starting = null;
        }
      },
    );
    return launch;
  }

  Future<void> _launch() async {
    if (_closed) {
      throw const AssistantChatException('Pi worker 已关闭。');
    }
    final Process process;
    try {
      process = await _startWorkerProcess();
    } on AssistantChatException {
      rethrow;
    } on Object {
      throw const AssistantChatException(
        '无法启动 Notemark Pi worker，请检查随程序发布的运行时。',
      );
    }
    _process = process;
    if (_closed) {
      process.kill();
      return;
    }
    _diag('worker 启动 pid=${process.pid}');
    _stdout = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _handleLine,
          onError: (Object _) {
            if (!_closed && _process == process) {
              _failAll('Pi worker 返回了非法 IPC。');
            }
          },
          onDone: () {
            if (!_closed && _process == process) {
              _failAll('Pi worker 已退出。');
            }
          },
          cancelOnError: true,
        );
    // stderr 不转发到聊天，但保留末几行用于排障：崩溃/断管时随诊断一起交出。
    _stderr = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_handleStderr, onError: (Object _) {}, cancelOnError: false);
    // 进程退出是权威信号：无论退出码是否为 0，仍在等待的运行都必须立即失败，
    // 否则宿主会一直停在「调用中」。
    // 只处理仍然属于当前 worker 的退出：取消宽限期强制重置后，旧进程的退出回调
    // 可能晚于新 worker 启动才到达，那时它不该再影响新一轮运行。
    unawaited(
      process.exitCode.then((code) {
        if (!_closed && _process == process) {
          _failAll('Pi worker 退出（code $code）。');
        }
      }),
    );
  }

  /// 让所有在途运行以错误结束，并重置传输层。
  ///
  /// 进程退出、IPC 损坏、写入卡死与停滞看门狗都走这里：运行的错误必须到达宿主，
  /// 同时清掉订阅、启动缓存与子进程，下一次运行可重新拉起 worker。
  void _failAll(String error) {
    _diag('网关重置：$error', withState: true);
    final List<_PiRun> runs = _runs.values.toList();
    _runs.clear();
    for (final run in runs) {
      run.fail(error);
    }
    for (final Timer timer in _cancelWatch.values) {
      timer.cancel();
    }
    _cancelWatch.clear();
    if (_closed) {
      return;
    }
    _starting = null;
    final Process? process = _process;
    final StreamSubscription<String>? stdout = _stdout;
    final StreamSubscription<String>? stderr = _stderr;
    _process = null;
    _stdout = null;
    _stderr = null;
    process?.kill();
    if (stdout != null) {
      unawaited(stdout.cancel().catchError((Object _) {}));
    }
    if (stderr != null) {
      unawaited(stderr.cancel().catchError((Object _) {}));
    }
  }

  /// 取消后等待 worker 收尾；逾期仍未收到 `end` 时强制重置 worker。
  ///
  /// 用户点停止后界面立即结束本轮，但底层命令可能无法被 abort 终止（如继承 stdout
  /// 管道的后台进程）。不重置的话该会话的 Pi session 会一直处于 processing，后续
  /// 消息无法推进。
  void _watchCancel(_PiRun run) {
    if (_closed) {
      return;
    }
    _cancelWatch.remove(run.id)?.cancel();
    final Duration grace = cancelGrace;
    if (grace <= Duration.zero) {
      return;
    }
    _cancelWatch[run.id] = Timer(grace, () {
      _cancelWatch.remove(run.id);
      _failAll('运行取消后 Pi worker 未在 ${_durationText(grace)}内结束，已重置。');
    });
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) {
      return;
    }
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map ||
          decoded['version'] != 1 ||
          decoded['type'] is! String) {
        throw const FormatException('Invalid frame');
      }
      final frame = Map<String, dynamic>.from(decoded);
      final type = frame['type'];
      if (type == 'fatal') {
        // worker 说它解不开宿主写去的一行：把它的说法与最近帧一起交给诊断落盘，
        // 否则只剩「协议错误」四个字，无法定位是哪种帧坏了。
        _diag('worker 报告 fatal：${frame['error'] ?? '（无错误文案）'}');
        _failAll('Pi worker 协议错误。');
        return;
      }
      final String? frameId = frame['id'] as String?;
      // 心跳应答没有运行负载：直接忽略，不能落进下面的未知帧分支。
      if (type == 'pong') {
        return;
      }
      if (type == 'end' && frameId != null) {
        _cancelWatch.remove(frameId)?.cancel();
      }
      final run = _runs[frameId];
      if (run == null || !run.active) {
        return;
      }
      // 收到该运行的任何帧都说明 worker 仍在推进，刷新停滞看门狗。
      run.touch();
      switch (type) {
        case 'request':
          unawaited(_hostRequest(run, frame));
        case 'model_started':
          final payload = frame['payload'];
          if (payload is Map && payload['wire'] is Map<String, dynamic>) {
            run.pendingWire = payload['wire'] as Map<String, dynamic>;
          }
          run.onModelStarted?.call();
        case 'model_received':
          run.onModelReceived?.call();
        case 'event':
          final event = Map<String, dynamic>.from(frame['payload'] as Map);
          // 控制帧（后台命令查询与停止）自带应答形状，直接交给发起方解析。
          final control = run.onControlPayload;
          if (control != null) {
            run.controlResult = control(event);
          } else {
            final value = _runEvent(event, run.conversationId);
            run.events.add(value);
            run.done |= value.done;
          }
        case 'error':
          run.fail(_redact(frame['error'] as String? ?? 'Pi worker 出错。'));
        case 'end':
          run.finish();
        default:
          throw const FormatException('Unknown frame');
      }
    } on Object catch (error) {
      _diag('无法解析 worker 输出（$error）：${_clip(line)}');
      _failAll('Pi worker 返回了非法 IPC。');
    }
  }

  AssistantRunEvent _runEvent(
    Map<String, dynamic> event,
    String conversationId,
  ) {
    final Map<String, dynamic>? rawUsage = event['usage'] is Map
        ? Map<String, dynamic>.from(event['usage'] as Map)
        : null;
    final AssistantPiUsage? usage = rawUsage == null
        ? null
        : AssistantPiUsage.fromJson(rawUsage);
    final Map<String, dynamic>? compaction = event['compaction'] is Map
        ? Map<String, dynamic>.from(event['compaction'] as Map)
        : null;
    final Map<String, dynamic>? retry = event['retry'] is Map
        ? Map<String, dynamic>.from(event['retry'] as Map)
        : null;
    int whole(Object? value) => (value as num?)?.toInt() ?? 0;
    // 顶层计数是兼容别名；缺失时回退到完整 usage。
    final int prompt = whole(event['promptTokens']);
    final int completion = whole(event['completionTokens']);
    return AssistantRunEvent(
      text: event['text'] as String? ?? '',
      textReplacement: event['textReplacement'] as String?,
      reasoning: event['reasoning'] as String? ?? '',
      toolName: event['toolName'] as String? ?? '',
      toolCallId: event['toolCallId'] as String? ?? '',
      parentToolCallId: event['parentToolCallId'] as String? ?? '',
      toolArguments: event['toolArguments'] as String? ?? '',
      toolResult: event['toolResult'] as String? ?? '',
      elapsedMs: whole(event['elapsedMs']),
      // 命令工具的非零退出码只改界面文案，Pi 与 worker 的 isError 语义不变。
      toolStatus: commandToolStatus(
        event['toolStatus'] as String? ?? '',
        event['toolResult'] as String? ?? '',
      ),
      done: event['done'] == true,
      cancelled: event['cancelled'] == true,
      // 兼容别名：worker 同时给出顶层计数与完整 usage。
      promptTokens: prompt > 0 ? prompt : (usage?.input ?? 0),
      completionTokens: completion > 0 ? completion : (usage?.output ?? 0),
      cachedTokens:
          (event['cachedTokens'] as num?)?.toInt() ?? (usage?.cacheRead ?? 0),
      usage: usage,
      conversationId: (event['conversationId'] as String?) ?? conversationId,
      compacted: event['compacted'] == true,
      // Pi 运行中自动压缩：compaction_end 且未中止；手动压缩走上面的 compacted。
      autoCompacted: AssistantRunEvent.isAutoCompactionEnd(compaction),
      compactionReason: compaction?['reason'] as String?,
      // 顶层 tokensBefore/tokensAfter 是 compact 事件的直接字段，compaction 子对象为补充说明。
      tokensBefore: whole(event['tokensBefore']) != 0
          ? whole(event['tokensBefore'])
          : whole(compaction?['tokensBefore']),
      tokensAfter: whole(event['tokensAfter']) != 0
          ? whole(event['tokensAfter'])
          : whole(compaction?['tokensAfter']),
      retryAttempt: whole(retry?['attempt']),
      retryMaxAttempts: whole(retry?['maxAttempts']),
      retryDelayMs: whole(retry?['delayMs']),
      retryFinished: retry?['finished'] == true,
      retrySucceeded: retry?['success'] == true,
      retryError: retry?['error']?.toString() ?? '',
      sessionPath: event['sessionPath'] as String?,
      error: event['error'] as String?,
      // 提前收尾（轮次上限、重复调用保护）：不是失败，本轮回答仍然有效。
      stopKind: event['stop'] as String? ?? '',
      stopReason: event['stopReason'] as String? ?? '',
      // 工具/技能集合变化：worker 在上一次用户请求后重新装配能力，本例把差异带回。
      capabilityChange: event['capability'] is Map
          ? AssistantCapabilityChange.fromJson(
              Map<String, dynamic>.from(event['capability'] as Map),
            )
          : null,
      command: event['command'] is Map
          ? AssistantBackgroundCommand.fromJson(
              Map<String, dynamic>.from(event['command'] as Map),
            )
          : null,
    );
  }

  String _redact(String text) => config.apiKey.isEmpty
      ? text
      : text.replaceAll(config.apiKey, '<REDACTED>');

  /// 诊断文本的脱敏：网关配置与各在途运行的密钥、Bearer 令牌与常见前缀密钥。
  ///
  /// 诊断会落盘，因此这里比面向用户的 [_redact] 更严格：worker 的 stderr 里
  /// 可能带着供应商给出的一整行鉴权错误。
  String _diagnosticText(String text) {
    String value = text;
    for (final String key in <String>{
      config.apiKey,
      for (final _PiRun run in _runs.values)
        if (run.config != null) run.config!.apiKey,
    }) {
      if (key.length >= 8) {
        value = value.replaceAll(key, '<REDACTED>');
      }
    }
    value = value.replaceAll(RegExp(r'Bear[ea]r\s+\S+'), 'Bearer <REDACTED>');
    value = value.replaceAll(
      RegExp(r'\b(?:sk|pk|ak)-[A-Za-z0-9_\-]{8,}'),
      '<REDACTED>',
    );
    return value;
  }

  /// 诊断行出口：没接回调时什么都不做，正常路径零开销。
  void _diag(String message, {bool withState = false}) {
    final void Function(String line)? sink = onDiagnostic;
    if (sink == null) {
      return;
    }
    final StringBuffer buffer = StringBuffer(_diagnosticText(message));
    if (withState) {
      final Process? process = _process;
      buffer.write(
        '\n  worker: ${process == null ? '未运行' : 'pid=${process.pid}'}'
        '，在途运行=${_runs.length}',
      );
      if (_stderrLines.isNotEmpty) {
        buffer.write('\n  stderr（末 ${_stderrLines.length} 行）:');
        for (final String line in _stderrLines) {
          buffer.write('\n    $line');
        }
      }
      if (_recentFrames.isNotEmpty) {
        buffer.write('\n  最近写入（旧→新）:');
        for (final String frame in _recentFrames) {
          buffer.write('\n    $frame');
        }
      }
    }
    try {
      sink(buffer.toString());
    } on Object {
      /* 落盘失败不能反过来影响网关。 */
    }
  }

  /// 单行截断：只留首尾，中间报总长度，避免整帧写进诊断文件。
  String _clip(String text, {int head = 200, int tail = 80}) {
    if (text.length <= head + tail + 24) {
      return text;
    }
    return '${text.substring(0, head)}…（共 ${text.length} 字符）…'
        '${text.substring(text.length - tail)}';
  }

  /// 记录最近写入的帧摘要；fatal/非法 IPC 时用来说明「坏在哪一行」。
  void _rememberFrame(Map<String, dynamic> frame, String line) {
    // 文件来源只供模型使用，进程异常时也不将来源应答写入诊断。
    if (frame['result'] case {'source': String _}) return;
    _recentFrames.add(
      _diagnosticText('${frame['type']} len=${line.length} ${_clip(line)}'),
    );
    while (_recentFrames.length > _recentFrameLimit) {
      _recentFrames.removeAt(0);
    }
  }

  /// stderr 收口：只留末几行，进环前就脱敏与截断。
  void _handleStderr(String line) {
    final String text = _diagnosticText(_clip(line.trim()));
    if (text.isEmpty) {
      return;
    }
    // 先落盘再把摘要收进环：进程被杀时 stderr 往往早于退出回调，只留环会丢证据。
    _diag('stderr: $text');
    _stderrLines.add(text);
    while (_stderrLines.length > _stderrLineLimit) {
      _stderrLines.removeAt(0);
    }
  }

  /// 工具返回的 JSON 是否以 `ok:false` 声明失败。
  ///
  /// 只接受对象形态且 `ok` 显式为 false，避免把正常数据误判为错误。
  static bool _isStructuredFailure(String output) {
    final String text = output.trim();
    if (!text.startsWith('{') || !text.endsWith('}')) return false;
    try {
      final Object? decoded = jsonDecode(text);
      return decoded is Map && decoded['ok'] == false;
    } on FormatException {
      return false;
    }
  }

  /// 在 [limit] 内等待宿主回调；运行结束、取消或超时都立即以错误返回。
  ///
  /// 任何一条路径都不会让宿主请求永久悬挂：工具超时以工具错误结果回报，
  /// 其余宿主回调超时则让 worker 以运行错误收尾。
  Future<T> _awaitHostRequest<T>(
    _PiRun run,
    Duration limit,
    String timeoutMessage,
    Future<T> Function() task,
  ) {
    final Completer<T> completer = Completer<T>();
    Timer? timer;
    void fail(Object error, [StackTrace? stack]) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      completer.completeError(error, stack);
    }

    void succeed(T value) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      completer.complete(value);
    }

    timer = Timer(limit, () => fail(AssistantChatException(timeoutMessage)));
    run.whenSettled.then(
      (_) => fail(const AssistantChatException('运行已结束，宿主回调已中止。')),
    );
    final AssistantRunCancellation? cancellation = run.cancellation;
    if (cancellation != null) {
      cancellation.whenCancelled.then(
        (_) => fail(const AssistantChatException('运行已取消，宿主回调已中止。')),
      );
    }
    task().then(
      succeed,
      onError: (Object error, StackTrace stack) => fail(error, stack),
    );
    return completer.future;
  }

  // 本地取消或 worker 异常退出后不会再收到 wire 回调。
  Future<void> _recordInterruptedWire(_PiRun run) async {
    final wire = run.pendingWire;
    run.pendingWire = null;
    if (wire == null || onWireRecord == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final reason = run.cancellation?.isCancelled == true
        ? 'aborted'
        : 'interrupted';
    try {
      await onWireRecord!(
        run.conversationId,
        AssistantWireRecord.fromJson({
          ...wire,
          'createdMs': now,
          'diagnostics': {
            ...?wire['diagnostics'] as Map<String, dynamic>?,
            'stopReason': reason,
            'endedMs': now,
          },
        }),
      ).timeout(requestTimeout);
    } on Object {
      _diag('未能保存中断请求摘要。');
    }
  }

  Future<void> _hostRequest(_PiRun run, Map<String, dynamic> frame) async {
    final String method = frame['method'] as String? ?? '';
    final Map<String, dynamic> payload = Map<String, dynamic>.from(
      frame['payload'] as Map? ?? <String, dynamic>{},
    );
    // 工具执行由执行器决定耗时，使用工具期限；提问等待用户回答时使用更长的
    // 提问期限；其余宿主回调应在请求期限内返回。
    final bool isTool = method == 'tool';
    final bool isUserQuestion =
        isTool && (payload['name'] as String? ?? '') == 'ask_user_question';
    final Duration limit = isUserQuestion
        ? userQuestionTimeout
        : (isTool ? toolTimeout : requestTimeout);
    final String timeoutMessage = isUserQuestion
        ? '提问等待超时（${_durationText(limit)}未回答），已中止。'
        : (isTool
              ? '工具执行超时（${_durationText(limit)}未返回），已中止。'
              : '宿主回调 $method 超时（${_durationText(limit)}未返回）。');
    Object? result;
    String? error;
    try {
      switch (method) {
        case 'fileState':
          result = WorkspaceFileWriters.shared.lookup(
            payload['path'] as String,
            payload['sha256'] as String?,
            run.id,
          );
        case 'fileWritten':
          if (run.cancellation?.isCancelled == true) {
            throw const AssistantChatException('运行已取消。');
          }
          WorkspaceFileWriters.shared.recordAgent(
            payload['path'] as String,
            payload['sha256'] as String,
            run.agentId ?? run.conversationId,
            run.id,
          );
          result = const {'ok': true};
        case 'tool':
          if (run.cancellation?.isCancelled == true) {
            throw const AssistantChatException('运行已取消。');
          }
          final call = AssistantToolCall.fromJson(payload);
          if (!run.toolNames.contains(call.name)) {
            throw const AssistantChatException('工具不在当前请求白名单内。');
          }
          try {
            final String output = await _awaitHostRequest<String>(
              run,
              limit,
              timeoutMessage,
              () => run.executor.execute(call),
            );
            // 工具以结构化 JSON 声明失败时（{"ok":false,...}）同样标记为错误：
            // 否则模型会把「失败」当成成功结果，从而反复重试同一调用。
            result = <String, Object>{
              'text': output,
              if (_isStructuredFailure(output)) 'isError': true,
            };
          } on Object catch (exception) {
            // 超时、取消与执行异常都作为工具错误结果回报：UI 工具卡片拿到结果，
            // 模型也看到失败原因，不会停在「调用中」。
            result = {'text': _redact('$exception'), 'isError': true};
          }
        case 'message':
          final message = AssistantMessage.fromJson(
            Map<String, dynamic>.from(payload['message'] as Map),
          );
          // isNewInput 标记的是本轮 payload.input 产生的那条用户消息；
          // 宿主已在发送前写入会话存储，这里跳过以避免重复入库。
          if (payload['isNewInput'] != true) {
            await _awaitHostRequest<void>(run, limit, timeoutMessage, () async {
              await run.onMessage?.call(message);
            });
          }
          result = {'ok': true};
        case 'prepare':
          // 只做业务注入：附加上下文不进入 Pi canonical history。
          final inject = await _awaitHostRequest<List<AssistantMessage>>(
            run,
            limit,
            timeoutMessage,
            () async =>
                await run.prepareInject?.call() ?? const <AssistantMessage>[],
          );
          result = {'inject': inject.map(_messageJson).toList()};
        case 'finish':
          final next = await _awaitHostRequest<String?>(
            run,
            limit,
            timeoutMessage,
            () async {
              final checked = await run.finishCheck?.call(
                payload['reply'] as String? ?? '',
              );
              if (checked?.trim().isNotEmpty == true) {
                return checked;
              }
              return await run.goalContinuation?.nextMessage();
            },
          );
          result = {
            if (next != null && next.trim().isNotEmpty) 'message': next.trim(),
          };
        case 'wire':
          final record = AssistantWireRecord.fromJson({
            ...payload,
            'createdMs': DateTime.now().millisecondsSinceEpoch,
          });
          run.pendingWire = null;
          await _awaitHostRequest<void>(run, limit, timeoutMessage, () async {
            await onWireRecord?.call(run.conversationId, record);
          });
          result = {'ok': true};
        case 'credentials':
          // 真实 worker 会为所有已知供应商逐一探测凭据；只应答本轮配置对应的供应商，
          // 其他供应商返回空，避免把用户密钥交给不相干的 provider。
          // worker 把 ChatGPT 登录映射为 openai-codex，其余标准协议统一映射为 notemark。
          final AiProviderConfig active = run.config ?? config;
          final String asked = payload['providerId'] as String? ?? '';
          final Set<String> mine = <String>{
            active.providerId,
            if (active.providerId == 'chatgpt') 'openai-codex' else providerId,
          };
          if (asked.isEmpty || mine.contains(asked)) {
            result = <String, dynamic>{
              'apiKey': await _awaitHostRequest<String>(
                run,
                limit,
                timeoutMessage,
                () => _apiKeyFor(active),
              ),
            };
          } else {
            result = <String, dynamic>{};
          }
        default:
          throw const AssistantChatException('未知 Pi worker 宿主请求。');
      }
    } on Object catch (exception) {
      error = _redact('$exception');
    }
    if (_closed) {
      return;
    }
    try {
      final response = <String, dynamic>{
        'type': 'response',
        'id': run.id,
        'requestId': frame['requestId'],
        'ok': error == null,
      };
      if (error != null) {
        response['error'] = error;
      } else {
        response['result'] = result;
      }
      // 即使本轮已在本地结束（取消/失败），也把应答写回：worker 侧的 pending 回调
      // 因此能立即 settle，而不是等它自己超时或被 abort。
      await _send(response);
    } on Object {
      if (run.active) {
        run.fail('无法回复 Pi worker。');
      }
    }
  }

  /// 写帧串行化：worker 会并发发出多个宿主请求，`flush()` 不能并发执行。
  Future<void> _writeChain = Future<void>.value();

  Future<void> _send(Map<String, dynamic> frame) {
    final Future<void> next = _writeChain.then((_) => _writeFrame(frame));
    // 单个写失败不影响后续帧；调用方各自处理自己的异常。
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writeFrame(Map<String, dynamic> frame) async {
    final Process? process = _process;
    if (_closed || process == null) {
      throw const AssistantChatException('Pi worker 未运行。');
    }
    final String line = _wireLine(frame);
    _rememberFrame(frame, line);
    try {
      process.stdin.writeln(line);
      await process.stdin.flush().timeout(writeTimeout);
    } on TimeoutException {
      // 写入卡死意味着管道已不可用：不重置的话后续所有帧都会排在它后面永远不发出。
      _failAll('Pi worker 写入超时（${_durationText(writeTimeout)}），已重置。');
      throw const AssistantChatException('Pi worker 写入超时。');
    } on Object catch (error) {
      // 管道已断（worker 已死但退出回调还没到）时只抛出会把死句柄留在 _process，
      // 之后每一轮写入都失败、也永远不会重新拉起。先重置网关，下一轮才能自愈。
      _failAll('Pi worker 已断开，无法写入（$error）。');
      throw const AssistantChatException('Pi worker 已断开，无法写入。');
    }
  }

  /// 把一帧编码成单行 IPC。
  ///
  /// worker 用 Node 的 `readline` 读 stdin，它除了 `\n`/`\r` 还把 **U+2028 /
  /// U+2029** 当行分隔符；Dart 的 JSON 编码器不转义这两个字符（JSON 允许原样
  /// 出现），内容一旦带了它们，一帧就被切成多行，worker 拿到半截 JSON 报
  /// 「协议错误」，整轮直接失败。这里改写为等价的 `\u2028` / `\u2029` 转义：
  /// 解析结果不变，但整帧必然落在同一行。
  static String _wireLine(Map<String, dynamic> frame) =>
      jsonEncode(<String, dynamic>{'version': 1, ...frame})
          .replaceAll('\u2028', r'\u2028')
          .replaceAll('\u2029', r'\u2029');

  static Map<String, dynamic> _configJson(AiProviderConfig config) => {
    ...config.toJson(),
    // 下发给 worker 的推理强度是档位表里的「API 参数值」，而不是档位名。
    'reasoningEffort': config.effectiveReasoningEffort,
    'apiKey': config.apiKey,
  };

  static Map<String, dynamic> _messageJson(AssistantMessage message) => {
    ...message.toJson(),
    'textForModel': message.textForModel,
  };

  /// 本轮新输入：以 `text` 为主字段，附带入模图片。
  static Map<String, dynamic> _inputJson(
    AssistantMessage message,
    String? agentId,
  ) => {
    'text': message.textForModel,
    // 只在用户正文中识别点名，排除附加的文件引用、代理通知与团队事件。
    'userTextLength':
        agentId == null &&
            message.role == AssistantRole.user &&
            !message.isAgentNotice
        ? message.content.length
        : 0,
    if (message.images.isNotEmpty)
      'images': message.images
          .map(
            (image) => <String, dynamic>{
              'mimeType': image.mimeType,
              'dataBase64': image.dataBase64,
            },
          )
          .toList(),
  };

  /// 会话位置与授权资源在运行、压缩及斜杠补全中使用同一份清单。
  static Map<String, dynamic> _sessionJson(AssistantPiSessionRef session) => {
    'conversationId': session.conversationId,
    'agentDir': session.agentDir,
    if (session.cwd.isNotEmpty) 'cwd': session.cwd,
    if (session.ephemeral) 'ephemeral': true,
    if (session.skills.isNotEmpty) 'skillFiles': session.skillFiles,
    if (session.promptPaths.isNotEmpty) 'promptPaths': session.promptPaths,
  };

  static Map<String, dynamic> _requestJson(ChatRequest request) => {
    'model': request.model,
    'systemPrompt': request.systemPrompt,
    'maxTokens': request.maxTokens,
    'tools': request.tools
        .map(
          (tool) => {
            'name': tool.name,
            'description': tool.description,
            'parameters': tool.parameters,
            'discoveryGroup': ?tool.discoveryGroup,
          },
        )
        .toList(),
  };

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    // 通用单轮流：使用一次性会话，不写任何持久会话文件，也不影响业务会话。
    final String scratchId = 'ephemeral-${++_sequence}';
    try {
      await for (final event in runAgent(
        ChatRequest(
          model: request.model,
          messages: request.messages,
          systemPrompt: request.systemPrompt,
          maxTokens: request.maxTokens,
        ),
        executor: _NoopExecutor(),
        maxTurns: 1,
        maxRepeatedCalls: 1,
        session: AssistantPiSessionRef(
          conversationId: scratchId,
          cwd: Directory.current.path,
          ephemeral: true,
        ),
      )) {
        yield ChatChunk(
          text: event.text,
          textReplacement: event.textReplacement,
          reasoning: event.reasoning,
          done: event.done,
          cancelled: event.cancelled,
          promptTokens: event.promptTokens,
          completionTokens: event.completionTokens,
          cachedTokens: event.cachedTokens,
          cacheWriteTokens: event.usage?.cacheWrite ?? 0,
          retryAttempt: event.retryAttempt,
          retryMaxAttempts: event.retryMaxAttempts,
          retryDelayMs: event.retryDelayMs,
          retryFinished: event.retryFinished,
          retrySucceeded: event.retrySucceeded,
          retryError: event.retryError,
          error: event.error,
          stopReason: event.stopReason,
        );
      }
    } on AssistantChatException catch (error) {
      yield ChatChunk(error: error.message, done: true);
    }
  }

  /// 每次运行投递给 Pi 一次 start；会话内容由 Pi 按 [AssistantPiSessionRef] 恢复。
  ///
  /// [session] 与 [input] 必填；[requestConfig] 为本轮实际使用的供应商配置，
  /// 允许同一常驻 worker 依次服务不同配置（worker 内按模型签名重建模型）。
  @override
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxTurns,
    required int maxRepeatedCalls,
    AssistantRunCancellation? cancellation,
    AssistantGoalContinuation? goalContinuation,
    Future<String?> Function(String reply)? finishCheck,
    Future<List<AssistantMessage>> Function()? prepareInject,
    Future<void> Function(AssistantMessage)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    if (cancellation?.isCancelled == true) {
      yield const AssistantRunEvent(done: true, cancelled: true);
      return;
    }
    if (session == null || session.conversationId.isEmpty) {
      throw const AssistantChatException('缺少 Pi 会话标识，无法运行。');
    }
    await _start();
    late final _PiRun run;
    run = _PiRun(
      'run-${++_sequence}',
      conversationId: session.conversationId,
      agentId: session.agentId,
      executor: executor,
      toolNames: request.tools.map((tool) => tool.name).toSet(),
      config: requestConfig ?? config,
      cancellation: cancellation,
      goalContinuation: goalContinuation,
      finishCheck: finishCheck,
      prepareInject: prepareInject,
      onMessage: onMessage,
      onModelStarted: onModelStarted,
      onModelReceived: onModelReceived,
      watchdogTimeout: stallTimeout,
      onWatchdog: () => _failAll(
        'Pi worker 长时间没有进展（${_durationText(stallTimeout)}无响应），已重置运行环境。',
      ),
    );
    _runs[run.id] = run;
    run.touch();
    Future<void> cancel() async {
      if (!run.active || _closed) {
        return;
      }
      try {
        await _send({'type': 'cancel', 'id': run.id});
      } on Object {
        /* 退出路径由事件流统一结束。 */
      }
      // 取消不等 worker 自然结束：本地立即结束本轮并回报取消。
      if (run.active) {
        run.events.add(const AssistantRunEvent(done: true, cancelled: true));
        run.done = true;
        run.finish();
      }
      // 后台确认 worker 是否真的收尾；逾期未结束说明底层调用仍卡着，重置 worker。
      _watchCancel(run);
    }

    try {
      await _send({
        'type': 'start',
        'id': run.id,
        'payload': {
          ..._sessionJson(session),
          'config': _configJson(requestConfig ?? config),
          'request': {
            ..._requestJson(request),
            // 只在 Pi 侧尚无会话文件时作为历史种子；此后由 Pi 会话文件恢复。
            'messages': request.messages.map(_messageJson).toList(),
          },
          'input': input == null ? null : _inputJson(input, session.agentId),
          'maxTurns': maxTurns, 'maxRepeatedCalls': maxRepeatedCalls,
          // worker 侧据此为内置工具（bash/powershell）与宿主回调加统一期限。
          'toolTimeoutMs': toolTimeout.inMilliseconds,
          'hostTimeoutMs': requestTimeout.inMilliseconds,
          'builtinTools': session.ephemeral
              ? const <String>[]
              : builtinToolsFor(requestConfig ?? config),
          // MCP 服务器、codemode/tool_search 与缓存预热：由 worker 装配成 Pi 扩展。
          ...(session.runtimeOptions ?? runtimeOptions).toPayload(),
        },
      });
      if (cancellation != null) {
        unawaited(cancellation.whenCancelled.then((_) => cancel()));
      }
      yield* run.events.stream;
    } on Object catch (exception) {
      throw AssistantChatException(_redact('$exception'));
    } finally {
      if (run.active) {
        await cancel();
      }
      _runs.remove(run.id);
      run.finish();
      unawaited(_recordInterruptedWire(run));
    }
  }

  /// 走 Pi 官方 compact；[session] 不存在于内存时由 worker 从会话文件冷启动。
  ///
  /// [cancellation] 由用户「停止」触发：中断压缩并返回取消事件，不当作压缩失败。
  Future<AssistantRunEvent> compact(
    AssistantPiSessionRef session, {
    String instructions = '',
    AiProviderConfig? requestConfig,
    AssistantRunCancellation? cancellation,
  }) async {
    if (session.conversationId.isEmpty) {
      throw const AssistantChatException('缺少 Pi 会话标识，无法压缩。');
    }
    await _start();
    final requestId = ++_sequence;
    final run = _PiRun(
      'compact-$requestId',
      conversationId: session.conversationId,
      executor: _NoopExecutor(),
      toolNames: const <String>{},
      config: requestConfig ?? config,
    );
    _runs[run.id] = run;
    try {
      await _send({
        'type': 'compact',
        'id': run.id,
        'payload': {
          ..._sessionJson(session),
          'config': _configJson(requestConfig ?? config),
          if (instructions.trim().isNotEmpty)
            'instructions': instructions.trim(),
          ...(session.runtimeOptions ?? runtimeOptions).toPayload(),
        },
      });
      AssistantRunEvent? terminal;
      if (cancellation != null) {
        unawaited(
          cancellation.whenCancelled.then((_) async {
            if (!run.active || _closed) return;
            try {
              await _send({'type': 'cancel', 'id': run.id});
            } on Object {
              /* 退出路径由事件流统一结束。 */
            }
            if (run.active) {
              run.events.add(
                const AssistantRunEvent(done: true, cancelled: true),
              );
              run.done = true;
              run.finish();
            }
            _watchCancel(run);
          }),
        );
      }
      await for (final AssistantRunEvent event in run.events.stream) {
        if (event.error != null) {
          throw AssistantChatException(event.error!);
        }
        if (event.done) {
          terminal = event;
        }
      }
      return terminal ?? const AssistantRunEvent(done: true);
    } on AssistantChatException {
      rethrow;
    } on Object catch (exception) {
      throw AssistantChatException(_redact('$exception'));
    } finally {
      _runs.remove(run.id);
      run.finish();
      unawaited(_recordInterruptedWire(run));
    }
  }

  /// 重置某个会话的 Pi 侧上下文；`deleteFile` 为真时同时删除会话文件。
  ///
  /// 仅释放内存时无需启动 Worker。删除文件时允许从磁盘定位目标会话。
  Future<void> resetSession(
    AssistantPiSessionRef session, {
    bool deleteFile = true,
  }) async {
    if (session.conversationId.isEmpty) {
      throw const AssistantChatException('缺少 Pi 会话标识，无法重置。');
    }
    if (_closed) {
      throw const AssistantChatException('Pi worker 已关闭，无法重置会话。');
    }
    if (!deleteFile && _process == null && _starting == null) return;
    await _start();
    final requestId = ++_sequence;
    final run = _PiRun(
      'reset-$requestId',
      conversationId: session.conversationId,
      executor: _NoopExecutor(),
      toolNames: const <String>{},
    );
    _runs[run.id] = run;
    try {
      await _send({
        'type': 'reset',
        'id': run.id,
        'payload': {
          'conversationId': session.conversationId,
          'agentDir': session.agentDir,
          'deleteFile': deleteFile,
          if (session.cwd.isNotEmpty) 'cwd': session.cwd,
          if (session.ephemeral) 'ephemeral': true,
        },
      });
      String? failure;
      await for (final AssistantRunEvent event in run.events.stream) {
        if (event.error != null) {
          failure = event.error;
        }
      }
      if (failure != null) {
        throw AssistantChatException(_redact(failure));
      }
    } on AssistantChatException {
      rethrow;
    } on Object catch (exception) {
      throw AssistantChatException(_redact('$exception'));
    } finally {
      _runs.remove(run.id);
      run.finish();
    }
  }

  /// 只更新已启动的 worker。应用侧撤销授权不删除 Pi 的会话记录。
  Future<void> refreshToolPermissions({
    required AiProviderConfig settings,
    required List<String> disabledHostTools,
    required Map<String, String> prompts,
    required Iterable<AssistantTool> restrictedTools,
  }) async {
    if (_closed) return;
    if (_starting != null) await _starting;
    final process = _process;
    if (process == null || _closed) return;
    try {
      final refreshed = await _probeFrame<bool>(
        'control',
        {
          'action': 'toolPermissions',
          'builtinTools': builtinToolsFor(settings),
          'disabledHostTools': disabledHostTools,
          'restrictedTools': {
            for (final tool in restrictedTools)
              tool.name: {
                'description': tool.description,
                'parameters': tool.parameters,
              },
          },
          'prompts': prompts,
        },
        (payload) => payload['control']?['refreshed'] == true,
      ).timeout(const Duration(seconds: 5));
      if (!refreshed) throw const AssistantChatException('Pi 未确认工具权限更新。');
    } on Object {
      // 不允许持有旧授权的进程继续运行；下次请求从会话文件恢复。
      if (identical(process, _process) && !_closed) {
        _failAll('工具权限刷新失败，已停止当前运行。请重新发送请求。');
      }
      rethrow;
    }
  }

  /// 会话运行期控制：清队列、投递模式、重试/压缩开关、缓存预热与会话名。
  ///
  /// 这些操作就地生效，不会重建会话。返回 worker 回报的控制结果。
  Future<Map<String, dynamic>> control(
    AssistantPiSessionRef session, {
    required String action,
    Map<String, dynamic> parameters = const <String, dynamic>{},
  }) async {
    if (action.trim().isEmpty) {
      throw const AssistantChatException('缺少会话控制动作。');
    }
    // 控制是用户的显式操作：会话尚未在 worker 内存里时先拉起进程，
    // 让设置仍能落到 Pi 会话上，而不是只在界面上假改。
    await _start();
    return _probeFrame<Map<String, dynamic>>(
      'control',
      {
        'conversationId': session.conversationId,
        if (session.agentDir.isNotEmpty) 'agentDir': session.agentDir,
        if (session.cwd.isNotEmpty) 'cwd': session.cwd,
        'action': action,
        ...parameters,
      },
      (Map<String, dynamic> payload) => payload['control'] is Map
          ? Map<String, dynamic>.from(payload['control'] as Map)
          : const <String, dynamic>{},
    );
  }

  /// 向运行中的会话投递用户补充输入（引导）。
  ///
  /// 引导进入当前轮的下一步骤边界：Pi 把它作为一条真实 user 消息写进会话，
  /// 因此此后每次模型请求都看得到，不只是下一次。返回 Pi 给出的投递处置：
  /// `queued` 已入队、`handled` 被扩展或命令直接处理、`parked` 会话当前不在跑
  /// （宿主按排队项处理，不丢这次输入）。会话不存在时抛异常。
  @override
  Future<String> deliver(
    AssistantPiSessionRef session, {
    required String text,
    List<AssistantImage> images = const <AssistantImage>[],
  }) async {
    if (text.trim().isEmpty && images.isEmpty) {
      throw const AssistantChatException('投递内容不能为空。');
    }
    if (_closed || _process == null) {
      throw const AssistantChatException('Pi worker 未运行，无法投递补充指令。');
    }
    final String disposition = await _probeFrame<String>(
      'steer',
      {
        'conversationId': session.conversationId,
        if (session.agentDir.isNotEmpty) 'agentDir': session.agentDir,
        if (session.cwd.isNotEmpty) 'cwd': session.cwd,
        'text': text,
        if (images.isNotEmpty)
          'images': images
              .map(
                (AssistantImage image) => <String, dynamic>{
                  'mimeType': image.mimeType,
                  'dataBase64': image.dataBase64,
                },
              )
              .toList(),
      },
      (Map<String, dynamic> payload) {
        final String value = (payload['disposition'] as String?) ?? '';
        return value;
      },
    );
    return disposition;
  }

  /// 取回并清空尚未送达的引导。
  ///
  /// 本轮结束时 Pi 队列里残留的引导不会再有下一步骤可注入；把它们交回宿主
  /// 转成排队输入，用户这一次投递不会因为收尾时机而消失。
  @override
  Future<bool> dropPendingSteering(
    AssistantPiSessionRef session, {
    required String text,
  }) async {
    if (_closed || _process == null) return false;
    final Map<String, dynamic> result = await _probeFrame<Map<String, dynamic>>(
      'control',
      {
        'conversationId': session.conversationId,
        if (session.agentDir.isNotEmpty) 'agentDir': session.agentDir,
        if (session.cwd.isNotEmpty) 'cwd': session.cwd,
        'action': 'dropSteering',
        'text': text,
      },
      (Map<String, dynamic> payload) => payload['control'] is Map
          ? Map<String, dynamic>.from(payload['control'] as Map)
          : const <String, dynamic>{},
    );
    return (result['dropped'] as String? ?? '').isNotEmpty;
  }

  @override
  Future<List<String>> takePendingSteering(
    AssistantPiSessionRef session,
  ) async {
    if (_closed || _process == null) return const <String>[];
    final Map<String, dynamic> result = await _probeFrame<Map<String, dynamic>>(
      'control',
      {
        'conversationId': session.conversationId,
        if (session.agentDir.isNotEmpty) 'agentDir': session.agentDir,
        if (session.cwd.isNotEmpty) 'cwd': session.cwd,
        'action': 'clearSteering',
      },
      (Map<String, dynamic> payload) => payload['control'] is Map
          ? Map<String, dynamic>.from(payload['control'] as Map)
          : const <String, dynamic>{},
    );
    return <String>[
      for (final Object? item in result['steering'] as List? ?? <dynamic>[])
        if (item is String && item.trim().isNotEmpty) item,
    ];
  }

  /// 读取某会话的后台常驻命令；worker 未启动时不主动拉起进程，直接返回空列表。
  ///
  /// [session] 的 `conversationId` 即隔离键：worker 进程按空间共享一份记录表，
  /// 这里必须把真实会话传下去，否则会拿到同空间其它会话留下的常驻服务。
  /// 空串保留为「不过滤」，仅供诊断类调用使用。
  ///
  /// 面板刷新会周期性调用本接口，为它拉起 worker 只会让空闲状态也常驻一个 Node 进程。
  Future<List<AssistantBackgroundCommand>> backgroundCommands(
    AssistantPiSessionRef session,
  ) async {
    if (_closed || _process == null) {
      return const <AssistantBackgroundCommand>[];
    }
    final List<Map<String, dynamic>> rows = await _probeFrame(
      'commands',
      {
        'conversationId': session.conversationId,
        if (session.agentDir.isNotEmpty) 'agentDir': session.agentDir,
        if (session.cwd.isNotEmpty) 'cwd': session.cwd,
      },
      (Map<String, dynamic> payload) => <Map<String, dynamic>>[
        for (final Object? item in payload['commands'] as List? ?? <dynamic>[])
          if (item is Map) Map<String, dynamic>.from(item),
      ],
    );
    return <AssistantBackgroundCommand>[
      for (final Map<String, dynamic> row in rows)
        AssistantBackgroundCommand.fromJson(row),
    ];
  }

  /// 停止一条后台常驻命令：中断仍在执行的命令，并结束它留下的残留进程。
  ///
  /// 返回停止后的记录；记录已不存在、或不属于 [session] 的会话时返回 null
  /// （worker 侧按归属拦住跨会话的 id）。
  Future<AssistantBackgroundCommand?> stopBackgroundCommand(
    AssistantPiSessionRef session, {
    required String commandId,
  }) async {
    if (commandId.isEmpty) {
      throw const AssistantChatException('缺少后台命令标识。');
    }
    await _start();
    final AssistantBackgroundCommand? stopped = await _probeFrame(
      'killCommand',
      {
        'commandId': commandId,
        if (session.agentDir.isNotEmpty) 'agentDir': session.agentDir,
        // 归属校验键：worker 据此拒绝停止其它会话的命令。
        'conversationId': session.conversationId,
      },
      (Map<String, dynamic> payload) => payload['command'] is Map
          ? AssistantBackgroundCommand.fromJson(
              Map<String, dynamic>.from(payload['command'] as Map),
            )
          : null,
    );
    return stopped;
  }

  /// 发送一问一答的控制帧并解析首个事件；失败统一抛宿主异常。
  ///
  /// 控制帧的应答形状与运行事件不同，用一个不参与普通运行分发的占位运行承载：
  /// 收到 `event` 帧时由 [onControlPayload] 直接拿走整段载荷。
  Future<T> _probeFrame<T>(
    String type,
    Map<String, dynamic> payload,
    T Function(Map<String, dynamic> payload) parse,
  ) async {
    final T? result = await _probeFrameRaw(type, payload, parse);
    return result as T;
  }

  /// 控制帧的通用实现：返回解析结果，解析函数为空时返回原始载荷。
  Future<T?> _probeFrameRaw<T>(
    String type,
    Map<String, dynamic> payload, [
    T Function(Map<String, dynamic> payload)? parse,
  ]) async {
    final run = _PiRun(
      '$type-${++_sequence}',
      conversationId: payload['conversationId'] as String? ?? '',
      executor: _NoopExecutor(),
      toolNames: const <String>{},
    );
    // 解析函数为空时把整段载荷留给调用方按需读取。
    run.onControlPayload = parse == null
        ? (Map<String, dynamic> value) => value
        : (Map<String, dynamic> value) => parse(value);
    _runs[run.id] = run;
    try {
      await _send({'type': type, 'id': run.id, 'payload': payload});
      String? failure;
      await for (final AssistantRunEvent event in run.events.stream) {
        if (event.error != null) {
          failure = event.error;
        }
      }
      if (failure != null) {
        throw AssistantChatException(_redact(failure));
      }
      return run.controlResult as T?;
    } on AssistantChatException {
      rethrow;
    } on Object catch (exception) {
      throw AssistantChatException(_redact('$exception'));
    } finally {
      _runs.remove(run.id);
      run.finish();
    }
  }

  /// 读取某会话可用的斜杠命令与技能；worker 未启动时按宿主给的路径现场读取。
  ///
  /// 补全菜单会在输入 `/` 时调用本接口，因此它不能为了取清单而拉起 Node 进程。
  Future<List<AssistantSlashCommand>> slashCommands(
    AssistantPiSessionRef session,
  ) async {
    List<Map<String, dynamic>> collect(Map<String, dynamic> payload) {
      final Map<String, dynamic> listed = payload['slashCommands'] is Map
          ? Map<String, dynamic>.from(payload['slashCommands'] as Map)
          : const <String, dynamic>{};
      return <Map<String, dynamic>>[
        for (final Object? item in listed['prompts'] as List? ?? <dynamic>[])
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }

    List<Map<String, dynamic>> collectSkills(Map<String, dynamic> payload) {
      final Map<String, dynamic> listed = payload['slashCommands'] is Map
          ? Map<String, dynamic>.from(payload['slashCommands'] as Map)
          : const <String, dynamic>{};
      return <Map<String, dynamic>>[
        for (final Object? item in listed['skills'] as List? ?? <dynamic>[])
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }

    if (_closed || _process == null) {
      return const <AssistantSlashCommand>[];
    }
    final Map<String, dynamic>? payload =
        await _probeFrameRaw<Map<String, dynamic>>(
          'slashCommands',
          _sessionJson(session),
        );
    if (payload == null) return const <AssistantSlashCommand>[];
    return <AssistantSlashCommand>[
      for (final Map<String, dynamic> row in collect(payload))
        AssistantSlashCommand.fromJson(row),
      for (final Map<String, dynamic> row in collectSkills(payload))
        AssistantSlashCommand.fromSkillJson(row),
    ];
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    try {
      if (_process != null) {
        await _send({'type': 'close'});
      }
    } on Object {
      /* 进程已退出。 */
    }
    _closed = true;
    for (final Timer timer in _cancelWatch.values) {
      timer.cancel();
    }
    _cancelWatch.clear();
    for (final run in _runs.values.toList()) {
      if (run.active) {
        run.events.add(const AssistantRunEvent(done: true, cancelled: true));
        run.done = true;
        run.finish();
      }
    }
    _runs.clear();
    await _starting?.onError((_, _) {});
    final process = _process;
    if (process != null) {
      try {
        await process.stdin.close();
      } on Object {
        /* 管道已关闭。 */
      }
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        process.kill();
        await process.exitCode;
      }
    }
    await _stdout?.cancel();
    await _stderr?.cancel();
    _process = null;
  }
}

class _PiRun {
  _PiRun(
    this.id, {
    required this.conversationId,
    this.agentId,
    required this.executor,
    required this.toolNames,
    this.config,
    this.cancellation,
    this.goalContinuation,
    this.finishCheck,
    this.prepareInject,
    this.onMessage,
    this.onModelStarted,
    this.onModelReceived,
    this.watchdogTimeout,
    this.onWatchdog,
  });

  final String id;
  final String conversationId;
  final String? agentId;
  final AssistantToolExecutor executor;
  final Set<String> toolNames;

  /// 本轮实际使用的供应商配置；用于应答凭据查询与脱敏。
  final AiProviderConfig? config;
  final AssistantRunCancellation? cancellation;
  final AssistantGoalContinuation? goalContinuation;
  final Future<String?> Function(String)? finishCheck;
  final Future<List<AssistantMessage>> Function()? prepareInject;
  final Future<void> Function(AssistantMessage)? onMessage;
  final void Function()? onModelStarted, onModelReceived;
  Map<String, dynamic>? pendingWire;

  /// 无帧进展的最长等待；为空表示不启用停滞看门狗（如 compact / reset）。
  final Duration? watchdogTimeout;
  final void Function()? onWatchdog;

  final events = StreamController<AssistantRunEvent>();
  final Completer<void> _settled = Completer<void>();
  Timer? _watchdog;
  var active = true, done = false;

  /// 控制帧的事件解析器；非空时 `event` 帧不走普通运行事件分发。
  Object? Function(Map<String, dynamic> payload)? onControlPayload;

  /// 控制帧的解析结果，由 [_probeFrame] 读取。
  Object? controlResult;

  /// 运行结束（完成、失败或取消）时完成；挂起的宿主回调据此立即中止。
  Future<void> get whenSettled => _settled.future;

  /// 刷新停滞看门狗：收到该运行的任一帧都说明 worker 仍在推进。
  void touch() {
    final Duration? timeout = watchdogTimeout;
    if (!active || timeout == null) {
      return;
    }
    _watchdog?.cancel();
    _watchdog = Timer(timeout, () {
      if (!active) {
        return;
      }
      onWatchdog?.call();
    });
  }

  void fail(String error) {
    if (!active) {
      return;
    }
    events.add(AssistantRunEvent(error: error, done: true));
    done = true;
    finish();
  }

  void finish() {
    if (!active) {
      return;
    }
    _watchdog?.cancel();
    _watchdog = null;
    if (!done) {
      events.add(const AssistantRunEvent(done: true));
    }
    active = false;
    if (!_settled.isCompleted) {
      _settled.complete();
    }
    unawaited(events.close());
  }
}

class _NoopExecutor implements AssistantToolExecutor {
  @override
  Future<String> execute(AssistantToolCall call) =>
      throw const AssistantChatException('独立模型请求不执行工具。');
}
