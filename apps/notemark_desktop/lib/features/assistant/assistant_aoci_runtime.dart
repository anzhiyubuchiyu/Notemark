import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;

import 'aoci_graph_source.dart';

final class AssistantAociProject {
  const AssistantAociProject({required this.root, required this.executable});

  final String root;
  final String executable;

  static const String serverId = 'aoci_project';
  static const String cliToolName = 'aoci_cli';

  static bool isTool(String name) => name.startsWith('aoci_');
  static const String installUrl =
      'https://github.com/aoci-spec/aoci-code/releases/tag/v0.2.0-rc2';
  static const String manifestName = 'aoci.txt';

  /// 仅开发构建允许从仓储的 `third_party` 目录回退；发布包只使用安装目录，
  /// 避免把当前工作目录里的同名程序当成随应用发布的引擎。
  static const bool _releaseBuild = bool.fromEnvironment('dart.vm.product');

  /// 随应用发布的 AOCI 程序；存在时无需用户另装。
  ///
  /// 安装目录下放在 `notemark_aoci/aoci.exe`；开发态回退到仓库内随源码保
  /// 留的 `third_party/aoci/aoci.exe`，debug 构建不必先安装。
  static List<String> bundledCandidates() {
    final String executableDirectory = File(
      Platform.resolvedExecutable,
    ).parent.path;
    return <String>[
      p.join(executableDirectory, 'notemark_aoci', _executableName),
      p.join(executableDirectory, 'data', 'notemark_aoci', _executableName),
      if (!_releaseBuild) ..._workspaceCandidates(),
    ];
  }

  static String get _executableName => Platform.isWindows ? 'aoci.exe' : 'aoci';

  static List<String> _workspaceCandidates() {
    final List<String> candidates = <String>[];
    Directory directory = Directory.current.absolute;
    for (var depth = 0; depth < 6; depth++) {
      candidates.add(
        p.join(directory.path, 'third_party', 'aoci', _executableName),
      );
      final Directory parent = directory.parent;
      if (parent.path == directory.path) break;
      directory = parent;
    }
    return candidates;
  }

  /// 找到内置或已安装的 AOCI 程序；没有则返回 null。
  static Future<String?>? _bundledLookup;

  static Future<String?> locateBundled() => _bundledLookup ??= _locateBundled();

  static Future<String?> _locateBundled() async {
    for (final String candidate in bundledCandidates()) {
      final String valid = await _verifiedExecutable(candidate);
      if (valid.isNotEmpty) return valid;
    }
    return null;
  }

  /// 目标路径若是可执行的 AOCI 原生程序就返回其真实路径，否则返回空串。
  static Future<String> _verifiedExecutable(String candidate) async {
    try {
      if (!await File(candidate).exists()) return '';
      final String resolved = await File(candidate).resolveSymbolicLinks();
      if (Platform.isWindows && p.extension(resolved).toLowerCase() != '.exe') {
        return '';
      }
      final ProcessResult result = await Process.run(resolved, const <String>[
        '--version',
      ], runInShell: false).timeout(const Duration(seconds: 20));
      final String output = '${result.stdout}${result.stderr}';
      return result.exitCode == 0 && output.contains('aoci version')
          ? resolved
          : '';
    } on Object {
      return '';
    }
  }

  static Future<AssistantAociProject> resolve(
    String root,
    String executable,
  ) async {
    if (!p.isAbsolute(root) || !p.isAbsolute(executable)) {
      throw const FormatException('请选择仓库根目录和 AOCI 程序的绝对路径。');
    }
    final String directory = await Directory(root).resolveSymbolicLinks();
    final String program = await File(executable).resolveSymbolicLinks();
    if (!await Directory(directory).exists() ||
        !await File(program).exists() ||
        (Platform.isWindows && p.extension(program).toLowerCase() != '.exe')) {
      throw const FormatException('请选择有效的仓库根目录和 AOCI 原生程序。');
    }
    return AssistantAociProject(root: directory, executable: program);
  }

  Future<void> validatePaths() async {
    final AssistantAociProject actual = await resolve(root, executable);
    if (!p.equals(root, actual.root) ||
        !p.equals(executable, actual.executable)) {
      throw const FormatException('仓库或 AOCI 程序路径已变化，请重新绑定。');
    }
  }

  AssistantMcpServer get server => AssistantMcpServer(
    id: serverId,
    name: 'AOCI 项目认知',
    transport: AssistantMcpTransportKind.stdio,
    command: executable,
    arguments: <String>['--repo', root, 'mcp'],
  );
}

/// AOCI 的项目设置和命令入口。认知、审批与事务状态由官方进程持有。
final class AssistantAociRuntime {
  AssistantAociRuntime(this.storage);

  final SecureStoragePort storage;
  final StreamController<void> _changes = StreamController<void>.broadcast();

  Stream<void> get changes => _changes.stream;

  void notifyChanged() {
    if (!_changes.isClosed) {
      _changes.add(null);
    }
  }

  void dispose() => unawaited(_changes.close());

  static const cliTool = AssistantTool(
    name: AssistantAociProject.cliToolName,
    description:
        '运行当前项目的官方 AOCI CLI。args 每项只放一个命令或参数，可传 --help；'
        '仓库和 JSON 模式由宿主固定。候选、完成、计划、预览或快照文件改用 json_inputs，'
        '键名用官方选项名。返回 exit_code、stdout、stderr。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'args': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
        },
        'json_inputs': <String, dynamic>{
          'type': 'object',
          'additionalProperties': <String, dynamic>{'type': 'string'},
        },
      },
      'required': <String>['args'],
      'additionalProperties': false,
    },
  );

  static const Set<String> _commands = <String>{
    'capabilities',
    'check',
    'cognition',
    'config',
    'database',
    'doctor',
    'index',
    'init',
    'remove-entry',
    'scan',
    'scope',
    'source',
    'status',
    'update-entry',
    'verify',
    'help',
    '--help',
  };

  static const String _configName = '.aoci/config.json';

  /// 显式初始化流程在这次进程内授权的空仓库。
  final Set<String> _bootstrapRoots = <String>{};

  /// 让一次显式初始化流程在当前进程内获得空仓库授权。
  ///
  /// 空目录没有可识别的 AOCI 文件，不能靠自动探测启用；用户在选择仓库并
  /// 校验官方引擎后进入初始化会话，下一次运行即可调用 `aoci init`。
  void authorizeBootstrap(AssistantAociProject project) {
    _bootstrapRoots.add(_normalizedRoot(project.root));
  }

  /// 依次检查会话工作目录与项目根；任一目录含有效 AOCI 根清单即自动接入。
  Future<AssistantAociProject?> detect({
    String workspaceDirectory = '',
    String projectRoot = '',
  }) async {
    final Set<String> seen = <String>{};
    for (final String candidate in <String>[workspaceDirectory, projectRoot]) {
      final String trimmed = candidate.trim();
      if (trimmed.isEmpty) continue;
      final String normalized = p.normalize(p.absolute(trimmed));
      if (!seen.add(normalized)) continue;
      final AssistantAociProject? project = await matchWorkspace(normalized);
      if (project != null) return project;
    }
    return null;
  }

  /// 工作目录对应的 AOCI 项目。
  ///
  /// 有效根清单是自动接入的权威证据；显式 bootstrap 只用于尚无根清单的
  /// 初始化场景。损坏的根清单不会回退成普通文本或其他仓库。
  Future<AssistantAociProject?> matchWorkspace(
    String workspaceDirectory,
  ) async {
    final String workspace = workspaceDirectory.trim();
    if (workspace.isEmpty) return null;
    final Directory directory = Directory(p.normalize(p.absolute(workspace)));
    if (!await directory.exists()) return null;
    final String root = await directory.resolveSymbolicLinks();

    final String? validIndex = await _validIndexPath(root);
    if (validIndex != null) {
      final String executable = await _bundledExecutable();
      if (executable.isEmpty) return null;
      return AssistantAociProject(root: root, executable: executable);
    }

    final File manifest = File(p.join(root, AssistantAociProject.manifestName));
    if (await FileSystemEntity.type(manifest.path, followLinks: false) ==
        FileSystemEntityType.file) {
      return null;
    }
    if (!_bootstrapRoots.contains(root)) return null;
    final String executable = await _bundledExecutable();
    if (executable.isEmpty) return null;
    return AssistantAociProject(root: root, executable: executable);
  }

  /// 当前项目根是否含可读取的 AOCI Volumes v1 根清单。
  Future<bool> hasValidIndex(String root) async =>
      await _validIndexPath(root) != null;

  static String _normalizedRoot(String root) =>
      p.normalize(p.absolute(root.trim()));

  Future<String> _bundledExecutable() async =>
      await AssistantAociProject.locateBundled() ?? '';

  Future<String?> _validIndexPath(String root) async {
    try {
      final String indexPath = await _indexPathForRoot(root);
      final FileSystemEntityType type = await FileSystemEntity.type(
        indexPath,
        followLinks: false,
      );
      if (type != FileSystemEntityType.file) return null;
      final String resolved = await File(indexPath).resolveSymbolicLinks();
      if (!p.equals(indexPath, resolved) || !p.isWithin(root, resolved)) {
        return null;
      }
      await AociGraphSource.requireVolumesRoot(File(resolved));
      return resolved;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<String> _indexPathForRoot(String root) async {
    final String normalized = await Directory(root).resolveSymbolicLinks();
    String relative = AssistantAociProject.manifestName;
    final File config = File(p.join(normalized, _configName));
    if (await FileSystemEntity.type(config.path, followLinks: false) ==
        FileSystemEntityType.file) {
      final String resolvedConfig = await config.resolveSymbolicLinks();
      if (!p.equals(resolvedConfig, config.path) ||
          !p.isWithin(normalized, resolvedConfig)) {
        throw const FormatException('AOCI 配置不能经过链接或指向仓库外。');
      }
      final Object? decoded = jsonDecode(
        await config.readAsString(encoding: utf8),
      );
      if (decoded is Map<String, dynamic> && decoded['index_path'] is String) {
        relative = (decoded['index_path'] as String).trim();
      } else if (decoded is Map && decoded['index_path'] is String) {
        relative = (decoded['index_path'] as String).trim();
      }
    }
    if (relative.isEmpty || !_isCanonicalRelativePath(relative)) {
      throw const FormatException('AOCI index_path 必须是仓库内的规范相对路径。');
    }
    final String indexPath = p.normalize(p.join(normalized, relative));
    if (!p.isWithin(normalized, indexPath)) {
      throw const FormatException('AOCI 索引需位于当前仓库目录内。');
    }
    return indexPath;
  }

  bool _isCanonicalRelativePath(String value) =>
      !p.isAbsolute(value) &&
      !value.contains(RegExp(r'[:\\\x00-\x1F\x7F]')) &&
      value
          .split('/')
          .every(
            (String part) => part.isNotEmpty && part != '.' && part != '..',
          );

  Future<({Map<String, dynamic> status, String indexPath})> inspect(
    AssistantAociProject project,
  ) async {
    final AssistantAociResult statusResult = await command(
      project,
      const <String>['status'],
    );
    final Map<String, dynamic>? status = statusResult.json;
    final Object? root = status?['root'];
    if (statusResult.exitCode != 0 ||
        status == null ||
        root is! String ||
        !p.equals(root, project.root)) {
      throw FormatException('AOCI 状态读取失败。${statusResult.stdout.trim()}');
    }
    final String indexPath = await _indexPathFor(project);
    await AociGraphSource.requireVolumesRoot(File(indexPath));
    return (status: status, indexPath: indexPath);
  }

  Future<void> validateProject(AssistantAociProject project) async {
    final File manifest = File(await _indexPathFor(project));
    if (await manifest.exists()) {
      await AociGraphSource.requireVolumesRoot(manifest);
    } else {
      await _validateEngine(project);
    }
  }

  Future<String> _indexPathFor(AssistantAociProject project) async {
    return _indexPathForRoot(project.root);
  }

  Future<void> _validateEngine(AssistantAociProject project) async {
    final AssistantAociResult result = await command(project, const [
      'capabilities',
    ]);
    final Map<String, dynamic>? capabilities = result.json;
    // A bootstrap can require recovery before it has published the Root.
    if (capabilities?['error_code'] == 'bootstrap_recovery_pending') return;
    final Object? strategy = capabilities?['compatibility_strategy'];
    if (result.exitCode != 0 ||
        strategy is! List ||
        !strategy.contains('volumes_v1_read_write')) {
      throw const FormatException('请选择支持读写 Volumes v1 的官方 AOCI 程序。');
    }
  }

  Future<String> call(
    AssistantAociProject project,
    AssistantToolCall call, {
    AssistantRunCancellation? cancellation,
  }) async {
    final Object? value = call.arguments['args'];
    if (value is! List || value.any((Object? item) => item is! String)) {
      return jsonEncode(<String, String>{'error': 'args 必须是由字符串组成的参数数组。'});
    }
    Directory? staging;
    try {
      final List<String> args = value.cast<String>().toList();
      final Object? inputs = call.arguments['json_inputs'];
      if (inputs != null) {
        const Set<String> fileFlags = <String>{
          '--candidate-file',
          '--completion-file',
          '--plan-file',
          '--preview-file',
          '--snapshot-file',
        };
        if (inputs is! Map<String, dynamic> ||
            inputs.entries.any(
              (entry) =>
                  !fileFlags.contains(entry.key) ||
                  entry.value is! String ||
                  args.any(
                    (arg) =>
                        arg == entry.key || arg.startsWith('${entry.key}='),
                  ),
            )) {
          throw const FormatException('json_inputs 的选项无效或已在参数中给出。');
        }
        if (inputs.isNotEmpty) {
          staging = await Directory.systemTemp.createTemp('notemark-aoci-');
          for (final MapEntry<String, dynamic> entry in inputs.entries) {
            final File file = File(
              p.join(staging.path, '${entry.key.substring(2)}.json'),
            );
            await file.writeAsString(entry.value as String, encoding: utf8);
            args.add('${entry.key}=${file.path}');
          }
        }
      }
      final AssistantAociResult result = await command(
        project,
        args,
        cancellation: cancellation,
      );
      return jsonEncode(result.toJson());
    } on FormatException catch (error) {
      return jsonEncode(<String, String>{'error': error.message});
    } on ProcessException catch (error) {
      return jsonEncode(<String, String>{'error': error.message});
    } on FileSystemException catch (error) {
      return jsonEncode(<String, String>{'error': error.message});
    } finally {
      // 此目录只包含本次命令交给官方引擎的输入。
      if (staging != null) {
        try {
          await staging.delete(recursive: true);
        } on FileSystemException {
          // 清理失败不改变已执行的 AOCI 事务结果。
        }
      }
    }
  }

  Future<AssistantAociResult> command(
    AssistantAociProject project,
    List<String> args, {
    AssistantRunCancellation? cancellation,
  }) {
    if (args.isEmpty ||
        !_commands.contains(args.first) ||
        args.any(
          (String item) =>
              item == '--repo' ||
              item.startsWith('--repo=') ||
              item.contains('\x00'),
        )) {
      throw const FormatException('请选择官方 AOCI 命令，仓库路径由 NoteMark 绑定。');
    }
    return _run(project, <String>[
      '--repo',
      project.root,
      '--json',
      ...args,
    ], cancellation: cancellation);
  }

  Future<AssistantAociResult> _run(
    AssistantAociProject project,
    List<String> args, {
    AssistantRunCancellation? cancellation,
  }) async {
    await project.validatePaths();
    if (cancellation?.isCancelled == true) {
      throw const FormatException('AOCI 命令已取消。');
    }
    final Process process = await Process.start(
      project.executable,
      args,
      workingDirectory: project.root,
      runInShell: false,
    );
    var finished = false;
    var timedOut = false;
    var oversized = false;
    const int outputLimit = 2 * 1024 * 1024;
    final BytesBuilder output = BytesBuilder(copy: false);
    final BytesBuilder errors = BytesBuilder(copy: false);
    Future<void> collect(Stream<List<int>> stream, BytesBuilder buffer) async {
      await for (final List<int> chunk in stream) {
        if (oversized ||
            output.length + errors.length + chunk.length > outputLimit) {
          oversized = true;
          process.kill();
          continue;
        }
        buffer.add(chunk);
      }
    }

    final Timer timer = Timer(const Duration(minutes: 3), () {
      if (finished) return;
      timedOut = true;
      process.kill();
    });
    if (cancellation != null) {
      unawaited(
        cancellation.whenCancelled.then((_) {
          if (!finished) process.kill();
        }),
      );
    }
    try {
      await process.stdin.close();
      final Future<void> drainOutput = collect(process.stdout, output);
      final Future<void> drainErrors = collect(process.stderr, errors);
      final int exitCode = await process.exitCode;
      await Future.wait(<Future<void>>[drainOutput, drainErrors]);
      if (cancellation?.isCancelled == true || timedOut || oversized) {
        final String reason = timedOut
            ? '耗时超限'
            : oversized
            ? '输出超限'
            : '运行已取消';
        throw FormatException('AOCI $reason。请重新读取官方 Guide 确认当前状态。');
      }
      return AssistantAociResult(
        exitCode: exitCode,
        stdout: utf8.decode(output.takeBytes(), allowMalformed: true),
        stderr: utf8.decode(errors.takeBytes(), allowMalformed: true),
      );
    } finally {
      finished = true;
      timer.cancel();
    }
  }
}

final class AssistantAociResult {
  const AssistantAociResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;

  Map<String, dynamic>? get json {
    try {
      final Object? decoded = jsonDecode(stdout);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'exit_code': exitCode,
    'stdout': json ?? stdout,
    if (stderr.trim().isNotEmpty) 'stderr': stderr,
  };
}

enum AssistantAociTask {
  initialize(
    '初始化索引',
    '''
请在此项目建立完整的 AOCI 项目认知；已有索引时按现有内容续建，不重建。尚无 AOCI 根清单时，先用官方 CLI `init --locale zh-CN` 建立骨架。读取当前状态和实时 Guide。只有 Guide 明确缺少首次 Baseline 时，查看 `scan --dry-run` 结果并依照项目范围运行普通 `scan`。已有 Baseline 时保留它。使用实时 Guide 与 `aoci_maintain` / `aoci_update_entry` 完成各批候选，并核对终态证明。''',
  ),
  rebuild(
    '重建索引',
    '''
请对此项目做一次全量重新维护，保留索引里已有的全部内容。先运行官方 `verify` 和 `check`，再读取实时 Guide。按实时 Guide 对当前全部候选走完整维护批次：用 `aoci_maintain` 取得当前计划，用 `aoci_update_entry` 提交完整批次，每批以 verify、check 与实时 Guide 收口并核对终态证明。全程不得删除任何卷、不得清空或重建索引、不得丢弃既有条目；Guide 要求删除条目时只作为剩余事项报告，不要自行删除。最后报告治理状态和剩余事项。''',
  );

  const AssistantAociTask(this.label, this.prompt);

  final String label;
  final String prompt;

  String draft(AssistantAociProject project) =>
      '$prompt\n\n仓库根：${jsonEncode(project.root)}。';
}
