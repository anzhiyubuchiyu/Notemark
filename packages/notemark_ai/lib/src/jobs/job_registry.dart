import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// 后台任务机制（对齐 dsh-jobs 的核心契约）。
///
/// 一条命令/长任务注册成一个 Job：有稳定 id（`<kind>-<short>`）、owner（会话，
/// 跨会话不可读/停）、有界输出环、状态机，以及结算事件。`done` 的来源是子进程
/// 退出，因此“完成”可靠。调用方可 `read(wait:)` 阻塞等待（≈同步），也可不等待、
/// 结算时收事件再处理（≈异步）——同一个 Job 既能同步也能异步，无需“转换”。
///
/// 进程根本没起来（可执行程序缺失、起始目录无效等）时不登记任务：`start` 返回
/// failed 投影供调用方当场报错，不广播结算事件，界面与任务列表都不会留下幽灵行。
///
/// 这是宿主/工具层共用的底座；把结算事件转成“会话内通知/唤醒”由上层接线。

/// 任务状态：运行→停止中→completed / killed / failed。
enum JobStatus {
  running('running'),
  stopping('stopping'),
  completed('completed'),
  killed('killed'),
  failed('failed');

  const JobStatus(this.wireName);

  /// 工具结果里回报的取值。
  ///
  /// 必须显式声明而不能取 [Enum.name]：启用 `--obfuscate` 后枚举名会被改写，
  /// 模型侧看到的任务状态将变成不可读的乱码。
  final String wireName;
}

/// 输出通道：stdout/stderr 进模型可见环。
enum JobChannel { stdout, stderr }

/// 一段输出。
class JobChunk {
  const JobChunk(this.channel, this.text, this.charOffset);
  final JobChannel channel;
  final String text;

  /// 该段在整条输出流中的起始字符偏移（用于按偏移续读）。
  final int charOffset;
}

/// 任务的可序列化投影（供工具/界面读取）。
class JobView {
  const JobView({
    required this.id,
    required this.kind,
    required this.label,
    required this.owner,
    required this.status,
    required this.startedAt,
    this.finishedAt,
    this.exitCode,
    this.detail,
  });

  final String id;
  final String kind;
  final String label;
  final String owner;
  final JobStatus status;
  final int startedAt;
  final int? finishedAt;
  final int? exitCode;
  final String? detail;

  bool get running =>
      status == JobStatus.running || status == JobStatus.stopping;

  JobView copyWith({
    JobStatus? status,
    int? finishedAt,
    int? exitCode,
    String? detail,
  }) => JobView(
    id: id,
    kind: kind,
    label: label,
    owner: owner,
    status: status ?? this.status,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
    exitCode: exitCode ?? this.exitCode,
    detail: detail ?? this.detail,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'job_id': id,
    'kind': kind,
    'label': label,
    'status': status.wireName,
    'started_at': startedAt,
    if (finishedAt != null) 'finished_at': finishedAt,
    if (exitCode != null) 'exit_code': exitCode,
    if (detail != null) 'detail': detail,
  };
}

/// 结算事件：任务进入终态时发出一次。
class JobSettled {
  const JobSettled(this.view);
  final JobView view;
}

/// 一次按偏移的读取结果。
class JobRead {
  const JobRead({
    required this.text,
    required this.nextOffset,
    required this.view,
  });
  final String text;

  /// 下次续读应传入的偏移。
  final int nextOffset;
  final JobView view;
}

/// 一条命令的任务声明。
///
/// [executable]/[arguments] 描述要运行的子进程；[owner] 为发起会话（用于隔离）。
class JobSpec {
  const JobSpec({
    required this.kind,
    required this.label,
    required this.executable,
    this.arguments = const <String>[],
    this.owner = '',
    this.workingDirectory,
    this.environment,
    this.maxRetainedChars = 262144,
  });

  final String kind;
  final String label;
  final String executable;
  final List<String> arguments;
  final String owner;
  final String? workingDirectory;
  final Map<String, String>? environment;

  /// 输出环最多保留的字符数，超出裁剪最旧的部分。
  final int maxRetainedChars;
}

class _Job {
  _Job({
    required this.id,
    required this.spec,
    required this.startedAt,
  }) : view = JobView(
         id: id,
         kind: spec.kind,
         label: spec.label,
         owner: spec.owner,
         status: JobStatus.running,
         startedAt: startedAt,
       );

  final String id;
  final JobSpec spec;
  final int startedAt;
  JobView view;
  Process? process;
  StreamSubscription<List<int>>? outSub;
  StreamSubscription<List<int>>? errSub;

  final List<JobChunk> chunks = <JobChunk>[];
  int earliestOffset = 0;
  int totalChars = 0;
  bool _settled = false;

  /// 等待“有新输出或结算”的等待者。
  final List<Completer<void>> waiters = <Completer<void>>[];

  /// 仅等待“结算”的等待者（sync 等待用）。
  final List<Completer<void>> settleWaiters = <Completer<void>>[];

  void append(JobChannel channel, String text) {
    if (text.isEmpty) return;
    chunks.add(JobChunk(channel, text, totalChars));
    totalChars += text.length;
    _trim();
    _wake();
  }

  void _trim() {
    final int cap = spec.maxRetainedChars;
    while (totalChars - earliestOffset > cap && chunks.isNotEmpty) {
      final JobChunk first = chunks.first;
      final int firstEnd = first.charOffset + first.text.length;
      if (totalChars - firstEnd >= cap) {
        chunks.removeAt(0);
        earliestOffset = firstEnd;
      } else {
        // 只裁掉首段的多余前缀。
        final int drop = (totalChars - earliestOffset) - cap;
        final String kept = first.text.substring(drop);
        chunks[0] = JobChunk(first.channel, kept, first.charOffset + drop);
        earliestOffset = chunks[0].charOffset;
        break;
      }
    }
  }

  String textFrom(int from) {
    final int start = from.clamp(earliestOffset, totalChars);
    final String joined = chunks.map((JobChunk c) => c.text).join();
    final int localIndex = start - earliestOffset;
    if (localIndex <= 0) return joined;
    if (localIndex >= joined.length) return '';
    return joined.substring(localIndex);
  }

  void _wake() {
    for (final Completer<void> waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    waiters.clear();
  }

  void settle(JobStatus status, {int? exitCode, String? detail}) {
    if (_settled) return;
    _settled = true;
    view = view.copyWith(
      status: status,
      finishedAt: DateTime.now().millisecondsSinceEpoch,
      exitCode: exitCode,
      detail: detail,
    );
    for (final Completer<void> waiter in settleWaiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    settleWaiters.clear();
    _wake();
  }
}

/// 进程内后台任务注册表：每条命令一个子进程。
class JobRegistry {
  final Map<String, _Job> _jobs = <String, _Job>{};
  final StreamController<JobSettled> _settledController =
      StreamController<JobSettled>.broadcast();
  final Random _random = Random();

  /// 结算事件流（终态各发一次）。
  Stream<JobSettled> get settled => _settledController.stream;

  /// 已被模型观测过终态的任务 id：结算后模型用过 `read`/`kill` 就记进来，
  /// 上层据此跳过对它的重复唤醒（模型已经知道它结束了）。
  final Set<String> _observedByModel = <String>{};

  void markObservedByModel(String id) {
    _observedByModel.add(id);
  }

  bool isObservedByModel(String id) => _observedByModel.contains(id);

  String _newId(String kind) {
    final String hex = List<String>.generate(
      16,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    return '$kind-$hex';
  }

  /// 启动一条任务，立即返回其投影（不阻塞模型）。
  ///
  /// 进程无法启动时返回 failed 投影（`detail` 带原因），但不登记任务、不广播
  /// 结算事件：调用方在本次工具结果里同步看到失败，不需要轮次结束后再被唤醒。
  Future<JobView> start(JobSpec spec) async {
    final String id = _newId(spec.kind);
    final _Job job = _Job(
      id: id,
      spec: spec,
      startedAt: DateTime.now().millisecondsSinceEpoch,
    );
    try {
      final Process process = await Process.start(
        spec.executable,
        spec.arguments,
        workingDirectory: spec.workingDirectory,
        environment: spec.environment,
        runInShell: false,
      );
      _jobs[id] = job;
      job.process = process;
      job.outSub = process.stdout.listen(
        (List<int> bytes) => job.append(
          JobChannel.stdout,
          utf8.decode(bytes, allowMalformed: true),
        ),
      );
      job.errSub = process.stderr.listen(
        (List<int> bytes) => job.append(
          JobChannel.stderr,
          utf8.decode(bytes, allowMalformed: true),
        ),
      );
      // 子进程退出即“完成”：这是可靠的完成判定来源。
      unawaited(
        process.exitCode.then((int code) {
          if (job.view.status == JobStatus.stopping) {
            job.settle(JobStatus.killed, exitCode: code, detail: job.view.detail);
          } else {
            job.settle(JobStatus.completed, exitCode: code);
          }
          _emitSettled(job);
        }),
      );
    } catch (error) {
      // 进程从未启动：不登记任务，也不广播结算事件——失败原因随返回的投影
      // 同步交给调用方，再补一条后台通知只会在轮次结束后把模型重复唤醒一次。
      job.settle(JobStatus.failed, detail: '$error');
    }
    return job.view;
  }

  void _emitSettled(_Job job) {
    if (_settledController.isClosed) return;
    _settledController.add(JobSettled(job.view));
  }

  /// 当前所有任务投影；按 owner 过滤。
  List<JobView> list({String? owner}) => <JobView>[
    for (final _Job job in _jobs.values)
      if (owner == null || job.view.owner == owner) job.view,
  ];

  JobView? view(String id) => _jobs[id]?.view;

  /// 读取输出。
  ///
  /// [from] 为起始偏移（上次读到的 [JobRead.nextOffset]）。给定 [wait] 时，若此刻
  /// 尚无新输出且任务未结算，最多等待 [wait]（≈同步等待）；不给定则只取当前快照
  /// （≈异步轮询一次）。
  Future<JobRead> read(String id, {int from = 0, Duration? wait}) async {
    final _Job? job = _jobs[id];
    if (job == null) {
      throw StateError('job not found: $id');
    }
    if (wait != null && job.view.running) {
      final Completer<void> waiter = Completer<void>();
      job.settleWaiters.add(waiter);
      try {
        await waiter.future.timeout(wait);
      } on TimeoutException {
        // 超时按当前快照返回。
      }
    }
    final JobView view = job.view;
    return JobRead(
      text: job.textFrom(from),
      nextOffset: job.totalChars,
      view: view,
    );
  }

  /// 请求结束一条任务：先置 stopping，再杀进程；进程退出后结算为 killed。
  Future<void> kill(String id, {String? reason}) async {
    final _Job? job = _jobs[id];
    if (job == null || !job.view.running) return;
    job.view = job.view.copyWith(status: JobStatus.stopping, detail: reason);
    job.process?.kill();
  }

  Future<void> dispose() async {
    for (final _Job job in _jobs.values) {
      await job.outSub?.cancel();
      await job.errSub?.cancel();
      job.process?.kill();
    }
    _jobs.clear();
    if (!_settledController.isClosed) {
      await _settledController.close();
    }
  }
}
