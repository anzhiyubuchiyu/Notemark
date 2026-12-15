import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// 终端的启动参数：可执行程序、参数与环境变量。
class TerminalLaunchSpec {
  const TerminalLaunchSpec({
    required this.executable,
    this.arguments = const <String>[],
    this.environment = const <String, String>{},
    this.workingDirectory,
  });

  final String executable;
  final List<String> arguments;
  final Map<String, String> environment;
  final String? workingDirectory;

  /// Windows 命令行：CreateProcess 需要一整条可写命令行，参数按空格拼接，
  /// 含空格或引号时加双引号并转义。
  String get commandLine {
    final StringBuffer buffer = StringBuffer(_quote(executable));
    for (final String argument in arguments) {
      buffer.write(' ');
      buffer.write(_quote(argument));
    }
    return buffer.toString();
  }

  static String _quote(String value) {
    if (value.isEmpty) {
      return '""';
    }
    if (!value.contains(RegExp(r'[\s"]'))) {
      return value;
    }
    final String escaped = value.replaceAll('\\"', '\\\\"');
    return '"${escaped.replaceAll('"', '\\"')}"';
  }
}

/// 启动终端失败：可执行程序缺失、伪终端不可用或系统调用失败。
class TerminalStartException implements Exception {
  const TerminalStartException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 输出轮询档位：界面可见且刚有活动时为活跃档，不可见或长期静默后逐级降频。
enum TerminalPollingTier {
  /// 界面可见且刚有输出/输入：最快节奏，输入与输出的往返延迟最低。
  active,

  /// 界面可见、已静默一段时间：降低轮询频率。
  quiet,

  /// 界面不可见但仍有活动：后台节奏。
  background,

  /// 界面不可见且长时间无输出无输入：最低心跳，只探测可读字节与退出状态。
  idle,
}

/// 终端轮询与空闲策略：所有时间阈值集中在这里，避免散落魔法数。
class TerminalLifecyclePolicy {
  const TerminalLifecyclePolicy({
    this.activeInterval = const Duration(milliseconds: 8),
    this.quietInterval = const Duration(milliseconds: 32),
    this.backgroundInterval = const Duration(milliseconds: 160),
    this.idleInterval = const Duration(seconds: 1),
    this.quietAfter = const Duration(seconds: 1),
    this.idleAfter = const Duration(seconds: 60),
    this.idleCloseAfter = const Duration(minutes: 30),
  });

  /// 各档位的轮询间隔；空闲档只做 Peek 与退出检查，不读取输出。
  final Duration activeInterval;
  final Duration quietInterval;
  final Duration backgroundInterval;
  final Duration idleInterval;

  /// 可见终端静默多久后从活跃档降到安静档。
  final Duration quietAfter;

  /// 不可见终端静默多久后进入空闲档。
  final Duration idleAfter;

  /// AGENT 后台终端隐藏空闲多久后被回收；null 关闭自动回收。
  final Duration? idleCloseAfter;

  Duration intervalFor(TerminalPollingTier tier) => switch (tier) {
    TerminalPollingTier.active => activeInterval,
    TerminalPollingTier.quiet => quietInterval,
    TerminalPollingTier.background => backgroundInterval,
    TerminalPollingTier.idle => idleInterval,
  };
}

/// 终端进程后端：负责启动进程、转发输入、接收输出、调整窗口尺寸与结束进程。
abstract interface class TerminalBackend {
  /// 输出字节流（原始 VT 序列，未解码）。
  Stream<Uint8List> get output;

  int? get exitCode;

  bool get isRunning;

  void writeBytes(List<int> data);

  void resize(int columns, int lines);

  /// 调整轮询档位与间隔；空闲档只探测可读字节与退出状态，不读取不解析。
  void setPolling({
    required TerminalPollingTier tier,
    required Duration interval,
  });

  /// 立即排空一次已到达的输出（界面恢复可见或用户输入时调用）。
  void wake();

  /// 结束进程并返回退出码；重复调用返回同一个结果。
  Future<int?> stop();

  void dispose();
}

/// 后端工厂：Windows 优先用 ConPTY 真伪终端，其余情况退回管道模式。
abstract final class TerminalBackendFactory {
  static Future<TerminalBackend> start(
    TerminalLaunchSpec spec, {
    required int columns,
    required int lines,
    Map<String, String> environment = const <String, String>{},
  }) async {
    if (Platform.isWindows) {
      try {
        return ConPtyTerminalBackend.start(
          spec,
          columns: columns,
          lines: lines,
          environment: environment,
        );
      } catch (error) {
        // 伪终端不可用（旧系统或被策略禁用）时退回管道模式，
        // 至少保证命令仍可执行；交互式 TUI 会降级。
        return PipedTerminalBackend.start(
          spec,
          columns: columns,
          lines: lines,
          environment: environment,
        );
      }
    }
    return PipedTerminalBackend.start(
      spec,
      columns: columns,
      lines: lines,
      environment: environment,
    );
  }
}

// ───────────────────────────── ConPTY 后端 ─────────────────────────────

const int _procThreadAttributePseudoConsole = 0x00020016;
const int _extendedStartupInfoPresent = 0x00080000;
const int _createUnicodeEnvironment = 0x00000400;
const int _stillActive = 259;
const int _heapZeroMemory = 0x00000008;

typedef _CreatePipeNative =
    Int32 Function(
      Pointer<IntPtr> hRead,
      Pointer<IntPtr> hWrite,
      Pointer<Void> attributes,
      Uint32 size,
    );
typedef _CreatePipeDart =
    int Function(
      Pointer<IntPtr> hRead,
      Pointer<IntPtr> hWrite,
      Pointer<Void> attributes,
      int size,
    );

typedef _CreatePseudoConsoleNative =
    Int32 Function(
      Int64 size,
      IntPtr hInput,
      IntPtr hOutput,
      Uint32 flags,
      Pointer<IntPtr> phPC,
    );
typedef _CreatePseudoConsoleDart =
    int Function(
      int size,
      int hInput,
      int hOutput,
      int flags,
      Pointer<IntPtr> phPC,
    );

typedef _PseudoConsoleResizeNative = Int32 Function(IntPtr hPC, Int64 size);
typedef _PseudoConsoleResizeDart = int Function(int hPC, int size);

typedef _PseudoConsoleCloseNative = Void Function(IntPtr hPC);
typedef _PseudoConsoleCloseDart = void Function(int hPC);

typedef _HandleNative = Int32 Function(IntPtr handle);
typedef _HandleDart = int Function(int handle);

typedef _InitializeAttributeListNative =
    Int32 Function(
      Pointer<Void> list,
      IntPtr count,
      Uint32 flags,
      Pointer<IntPtr> size,
    );
typedef _InitializeAttributeListDart =
    int Function(
      Pointer<Void> list,
      int count,
      int flags,
      Pointer<IntPtr> size,
    );

typedef _UpdateAttributeNative =
    Int32 Function(
      Pointer<Void> list,
      Uint32 flags,
      IntPtr attribute,
      Pointer<Void> value,
      IntPtr size,
      Pointer<Void> previous,
      Pointer<IntPtr> returnedSize,
    );
typedef _UpdateAttributeDart =
    int Function(
      Pointer<Void> list,
      int flags,
      int attribute,
      Pointer<Void> value,
      int size,
      Pointer<Void> previous,
      Pointer<IntPtr> returnedSize,
    );

typedef _CreateProcessNative =
    Int32 Function(
      Pointer<Uint16> applicationName,
      Pointer<Uint16> commandLine,
      Pointer<Void> processAttributes,
      Pointer<Void> threadAttributes,
      Int32 inheritHandles,
      Uint32 flags,
      Pointer<Uint16> environment,
      Pointer<Uint16> currentDirectory,
      Pointer<Uint8> startupInfo,
      Pointer<Uint8> processInformation,
    );
typedef _CreateProcessDart =
    int Function(
      Pointer<Uint16> applicationName,
      Pointer<Uint16> commandLine,
      Pointer<Void> processAttributes,
      Pointer<Void> threadAttributes,
      int inheritHandles,
      int flags,
      Pointer<Uint16> environment,
      Pointer<Uint16> currentDirectory,
      Pointer<Uint8> startupInfo,
      Pointer<Uint8> processInformation,
    );

typedef _ReadFileNative =
    Int32 Function(
      IntPtr handle,
      Pointer<Uint8> buffer,
      Uint32 toRead,
      Pointer<Uint32> read,
      Pointer<Void> overlapped,
    );
typedef _ReadFileDart =
    int Function(
      int handle,
      Pointer<Uint8> buffer,
      int toRead,
      Pointer<Uint32> read,
      Pointer<Void> overlapped,
    );

typedef _WriteFileNative =
    Int32 Function(
      IntPtr handle,
      Pointer<Uint8> buffer,
      Uint32 toWrite,
      Pointer<Uint32> written,
      Pointer<Void> overlapped,
    );
typedef _WriteFileDart =
    int Function(
      int handle,
      Pointer<Uint8> buffer,
      int toWrite,
      Pointer<Uint32> written,
      Pointer<Void> overlapped,
    );

typedef _PeekNamedPipeNative =
    Int32 Function(
      IntPtr pipe,
      Pointer<Void> buffer,
      Uint32 bufferSize,
      Pointer<Uint32> bytesRead,
      Pointer<Uint32> bytesAvailable,
      Pointer<Uint32> left,
    );
typedef _PeekNamedPipeDart =
    int Function(
      int pipe,
      Pointer<Void> buffer,
      int bufferSize,
      Pointer<Uint32> bytesRead,
      Pointer<Uint32> bytesAvailable,
      Pointer<Uint32> left,
    );

typedef _ExitCodeNative = Int32 Function(IntPtr process, Pointer<Uint32> code);
typedef _ExitCodeDart = int Function(int process, Pointer<Uint32> code);

typedef _TerminateProcessNative =
    Int32 Function(IntPtr process, Uint32 exitCode);
typedef _TerminateProcessDart = int Function(int process, int exitCode);

typedef _HeapAllocNative =
    Pointer<Void> Function(IntPtr heap, Uint32 flags, IntPtr bytes);
typedef _HeapAllocDart = Pointer<Void> Function(int heap, int flags, int bytes);

typedef _HeapFreeNative =
    Int32 Function(IntPtr heap, Uint32 flags, Pointer<Void> memory);
typedef _HeapFreeDart = int Function(int heap, int flags, Pointer<Void> memory);

/// Windows 伪终端（ConPTY）后端。
///
/// 通过 CreatePseudoConsole 建立真 PTY：子进程看到的是一个控制台窗口，
/// PSReadLine、ssh 口令提示、vim/less/Claude Code 这类全屏 TUI 都能正常工作。
/// 输出按原样以 UTF-8 字节送入 [output]。
class ConPtyTerminalBackend implements TerminalBackend {
  ConPtyTerminalBackend._(
    this._pseudoConsole,
    this._processHandle,
    this._threadHandle,
    this._inputHandle,
    this._outputHandle,
    this._controller,
  );

  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final _CreatePipeDart _createPipe = _kernel32
      .lookupFunction<_CreatePipeNative, _CreatePipeDart>('CreatePipe');
  static final _CreatePseudoConsoleDart _createPseudoConsole = _kernel32
      .lookupFunction<_CreatePseudoConsoleNative, _CreatePseudoConsoleDart>(
        'CreatePseudoConsole',
      );
  static final _PseudoConsoleResizeDart _resizePseudoConsole = _kernel32
      .lookupFunction<_PseudoConsoleResizeNative, _PseudoConsoleResizeDart>(
        'ResizePseudoConsole',
      );
  static final _PseudoConsoleCloseDart _closePseudoConsole = _kernel32
      .lookupFunction<_PseudoConsoleCloseNative, _PseudoConsoleCloseDart>(
        'ClosePseudoConsole',
      );
  static final _HandleDart _closeHandle = _kernel32
      .lookupFunction<_HandleNative, _HandleDart>('CloseHandle');
  static final _InitializeAttributeListDart _initializeAttributeList = _kernel32
      .lookupFunction<
        _InitializeAttributeListNative,
        _InitializeAttributeListDart
      >('InitializeProcThreadAttributeList');
  static final _UpdateAttributeDart _updateAttribute = _kernel32
      .lookupFunction<_UpdateAttributeNative, _UpdateAttributeDart>(
        'UpdateProcThreadAttribute',
      );
  static final _CreateProcessDart _createProcess = _kernel32
      .lookupFunction<_CreateProcessNative, _CreateProcessDart>(
        'CreateProcessW',
      );
  static final _ReadFileDart _readFile = _kernel32
      .lookupFunction<_ReadFileNative, _ReadFileDart>('ReadFile');
  static final _WriteFileDart _writeFile = _kernel32
      .lookupFunction<_WriteFileNative, _WriteFileDart>('WriteFile');
  static final _PeekNamedPipeDart _peekNamedPipe = _kernel32
      .lookupFunction<_PeekNamedPipeNative, _PeekNamedPipeDart>(
        'PeekNamedPipe',
      );
  static final _ExitCodeDart _getExitCodeProcess = _kernel32
      .lookupFunction<_ExitCodeNative, _ExitCodeDart>('GetExitCodeProcess');
  static final _TerminateProcessDart _terminateProcess = _kernel32
      .lookupFunction<_TerminateProcessNative, _TerminateProcessDart>(
        'TerminateProcess',
      );
  static final _HeapAllocDart _heapAlloc = _kernel32
      .lookupFunction<_HeapAllocNative, _HeapAllocDart>('HeapAlloc');
  static final _HeapFreeDart _heapFree = _kernel32
      .lookupFunction<_HeapFreeNative, _HeapFreeDart>('HeapFree');
  static final Pointer<Void> Function() _getProcessHeap = _kernel32
      .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
        'GetProcessHeap',
      );

  final int _pseudoConsole;
  final int _processHandle;
  final int _threadHandle;
  final int _inputHandle;
  final int _outputHandle;
  final StreamController<Uint8List> _controller;

  static const int _chunkCapacity = 65536;

  /// 退出码检查的最短间隔：与输出轮询共用同一个定时器，按档位累计。
  static const int _exitCheckIntervalMs = 200;

  Timer? _pumpTimer;
  TerminalPollingTier _pollingTier = TerminalPollingTier.active;
  Duration _pollInterval = const Duration(milliseconds: 8);
  int _msSinceExitCheck = 0;
  int? _pendingExit;
  int _drainTicks = 0;
  int _quietTicks = 0;
  int? _exitCode;
  bool _disposed = false;
  bool _finished = false;
  bool _pumping = false;
  bool _buffersReleased = false;
  bool _ioHandlesClosed = false;
  bool _processHandlesClosed = false;

  // 轮询与退出检查共用的固定缓冲：不再每个 tick 向进程堆申请内存。
  Pointer<Uint32>? _availablePtr;
  Pointer<Uint32>? _readPtr;
  Pointer<Uint32>? _exitCodePtr;
  Pointer<Uint8>? _chunkPtr;

  static ConPtyTerminalBackend start(
    TerminalLaunchSpec spec, {
    required int columns,
    required int lines,
    Map<String, String> environment = const <String, String>{},
  }) {
    final int heap = _getProcessHeap().address;
    final List<int> allocations = <int>[];

    Pointer<Uint8> allocate(int bytes) {
      final Pointer<Void> pointer = _heapAlloc(heap, _heapZeroMemory, bytes);
      if (pointer.address == 0) {
        throw const TerminalStartException('终端初始化失败：内存不足。');
      }
      allocations.add(pointer.address);
      return pointer.cast<Uint8>();
    }

    try {
      final Pointer<IntPtr> inputRead = allocate(8).cast<IntPtr>();
      final Pointer<IntPtr> inputWrite = allocate(8).cast<IntPtr>();
      final Pointer<IntPtr> outputRead = allocate(8).cast<IntPtr>();
      final Pointer<IntPtr> outputWrite = allocate(8).cast<IntPtr>();
      if (_createPipe(inputRead, inputWrite, Pointer<Void>.fromAddress(0), 0) ==
              0 ||
          _createPipe(
                outputRead,
                outputWrite,
                Pointer<Void>.fromAddress(0),
                0,
              ) ==
              0) {
        throw const TerminalStartException('终端初始化失败：无法创建管道。');
      }

      final Pointer<IntPtr> pseudoConsole = allocate(8).cast<IntPtr>();
      final int size = ((lines & 0xFFFF) << 16) | (columns & 0xFFFF);
      final int result = _createPseudoConsole(
        size,
        inputRead.value,
        outputWrite.value,
        0,
        pseudoConsole,
      );
      if (result != 0) {
        throw const TerminalStartException('终端初始化失败：伪终端不可用。');
      }

      // 进程属性列表：只放伪终端句柄，CreateProcess 时交给子进程。
      final Pointer<IntPtr> attributeSize = allocate(8).cast<IntPtr>();
      _initializeAttributeList(
        Pointer<Void>.fromAddress(0),
        1,
        0,
        attributeSize,
      );
      final Pointer<Uint8> attributeList = allocate(attributeSize.value);
      if (_initializeAttributeList(
            attributeList.cast<Void>(),
            1,
            0,
            attributeSize,
          ) ==
          0) {
        throw const TerminalStartException('终端初始化失败：无法创建进程属性。');
      }
      if (_updateAttribute(
            attributeList.cast<Void>(),
            0,
            _procThreadAttributePseudoConsole,
            Pointer<Void>.fromAddress(pseudoConsole.value),
            8,
            Pointer<Void>.fromAddress(0),
            Pointer<IntPtr>.fromAddress(0),
          ) ==
          0) {
        throw const TerminalStartException('终端初始化失败：无法绑定伪终端。');
      }

      // STARTUPINFOEXW：STARTUPINFOW 104 字节 + lpAttributeList 指针。
      const int startupInfoSize = 112;
      final Pointer<Uint8> startupInfo = allocate(startupInfoSize);
      startupInfo.cast<Uint32>().value = startupInfoSize;
      // 子进程必须显式拿到伪终端的输入/输出句柄（STARTF_USESTDHANDLES），
      // 否则它会连回宿主控制台，伪终端属性被忽略。
      (startupInfo + 60).cast<Uint32>().value = 0x00000100;
      (startupInfo + 80).cast<IntPtr>().value = inputRead.value;
      (startupInfo + 88).cast<IntPtr>().value = outputWrite.value;
      (startupInfo + 96).cast<IntPtr>().value = outputWrite.value;
      (startupInfo + 104).cast<IntPtr>().value = attributeList.address;

      final Pointer<Uint8> processInformation = allocate(24);
      final Pointer<Uint16> commandLine = _utf16(allocate, spec.commandLine);
      final Map<String, String> mergedEnvironment = <String, String>{
        ...Platform.environment,
        ...spec.environment,
        ...environment,
      };
      final Pointer<Uint16> environmentBlock = _buildEnvironmentBlock(
        allocate,
        mergedEnvironment,
      );
      final Pointer<Uint16> workingDirectory = spec.workingDirectory == null
          ? Pointer<Uint16>.fromAddress(0)
          : _utf16(allocate, spec.workingDirectory!);

      final int created = _createProcess(
        Pointer<Uint16>.fromAddress(0),
        commandLine,
        Pointer<Void>.fromAddress(0),
        Pointer<Void>.fromAddress(0),
        0,
        _extendedStartupInfoPresent | _createUnicodeEnvironment,
        environmentBlock,
        workingDirectory,
        startupInfo,
        processInformation,
      );
      if (created == 0) {
        throw TerminalStartException(
          '启动失败：无法运行 ${spec.executable}（错误码 ${_lastError()}）。',
        );
      }
      // 伪终端已接管输入/输出的另一端，父进程不再需要这两个句柄。
      _closeHandle(inputRead.value);
      _closeHandle(outputWrite.value);

      final StreamController<Uint8List> controller =
          StreamController<Uint8List>();
      final ConPtyTerminalBackend backend = ConPtyTerminalBackend._(
        pseudoConsole.value,
        processInformation.cast<IntPtr>().value,
        (processInformation + 8).cast<IntPtr>().value,
        inputWrite.value,
        outputRead.value,
        controller,
      );
      backend._startPumps();
      return backend;
    } finally {
      for (final int address in allocations) {
        _heapFree(heap, 0, Pointer<Void>.fromAddress(address));
      }
    }
  }

  static Pointer<Uint16> _utf16(
    Pointer<Uint8> Function(int bytes) allocate,
    String value,
  ) {
    final Uint16List units = value.codeUnits.isEmpty
        ? Uint16List(0)
        : Uint16List.fromList(value.codeUnits);
    final Pointer<Uint16> pointer = allocate(
      (units.length + 1) * 2,
    ).cast<Uint16>();
    pointer.asTypedList(units.length + 1).setAll(0, units);
    return pointer;
  }

  static Pointer<Uint16> _buildEnvironmentBlock(
    Pointer<Uint8> Function(int bytes) allocate,
    Map<String, String> environment,
  ) {
    final List<String> keys = environment.keys.toList()
      ..sort(
        (String a, String b) => a.toUpperCase().compareTo(b.toUpperCase()),
      );
    final List<int> units = <int>[];
    for (final String key in keys) {
      units.addAll(key.codeUnits);
      units.add(0x3D);
      units.addAll(environment[key]!.codeUnits);
      units.add(0);
    }
    units.add(0);
    final Pointer<Uint16> pointer = allocate(units.length * 2).cast<Uint16>();
    pointer.asTypedList(units.length).setAll(0, units);
    return pointer;
  }

  static int _lastError() {
    final int Function() getLastError = _kernel32
        .lookupFunction<Uint32 Function(), int Function()>('GetLastError');
    return getLastError();
  }

  void _startPumps() {
    _allocateBuffers();
    _schedulePump(immediate: true);
  }

  void _allocateBuffers() {
    if (_chunkPtr != null) {
      return;
    }
    final int heap = _getProcessHeap().address;
    _availablePtr = _heapAlloc(heap, _heapZeroMemory, 4).cast<Uint32>();
    _readPtr = _heapAlloc(heap, _heapZeroMemory, 4).cast<Uint32>();
    _exitCodePtr = _heapAlloc(heap, _heapZeroMemory, 4).cast<Uint32>();
    _chunkPtr = _heapAlloc(heap, _heapZeroMemory, _chunkCapacity).cast<Uint8>();
  }

  void _releaseBuffers() {
    if (_buffersReleased) {
      return;
    }
    _buffersReleased = true;
    final int heap = _getProcessHeap().address;
    for (final Pointer<Uint32>? pointer in <Pointer<Uint32>?>[
      _availablePtr,
      _readPtr,
      _exitCodePtr,
    ]) {
      if (pointer != null && pointer.address != 0) {
        _heapFree(heap, 0, pointer.cast<Void>());
      }
    }
    final Pointer<Uint8>? chunk = _chunkPtr;
    if (chunk != null && chunk.address != 0) {
      _heapFree(heap, 0, chunk.cast<Void>());
    }
    _availablePtr = null;
    _readPtr = null;
    _exitCodePtr = null;
    _chunkPtr = null;
  }

  /// 按当前档位重排下一次轮询；[immediate] 用于唤醒时立刻排空已到达的输出。
  void _schedulePump({bool immediate = false}) {
    _pumpTimer?.cancel();
    _pumpTimer = null;
    if (_disposed || _finished) {
      return;
    }
    if (immediate) {
      _pump();
      if (_disposed || _finished) {
        return;
      }
    }
    _pumpTimer = Timer(
      _pendingExit == null ? _pollInterval : const Duration(milliseconds: 12),
      _onPumpTick,
    );
  }

  void _onPumpTick() {
    _pumpTimer = null;
    if (_disposed || _finished) {
      return;
    }
    // ConPTY 的最后一批绘制可能晚于进程退出。等连续两轮无数据再收尾，
    // 并限制等待时间，防止子进程持有句柄让会话一直处于运行中。
    if (_pendingExit case final code?) {
      final available = _peekAvailable();
      if (available > 0) _drain();
      _quietTicks = available > 0 ? 0 : _quietTicks + 1;
      _drainTicks++;
      if (available < 0 || _quietTicks >= 2 || _drainTicks >= 40) {
        _completeExit(code);
      } else {
        _schedulePump();
      }
      return;
    }
    if (_pollingTier == TerminalPollingTier.idle) {
      // 空闲档只做 Peek 与退出检查：没有输出时不进入 Read 与 VT 解析。
      // 一旦发现可读字节就立刻排空，避免管道写满卡住子进程；档位与间隔由
      // 会话收到输出后重新下发，这里不写死间隔。
      if (_peekAvailable() > 0) {
        _drain();
        if (_disposed || _finished) {
          return;
        }
      }
    } else {
      _drain();
      if (_disposed || _finished) {
        return;
      }
    }
    _msSinceExitCheck += _pollInterval.inMilliseconds;
    if (_msSinceExitCheck >= _exitCheckIntervalMs) {
      _msSinceExitCheck = 0;
      _checkExit();
      if (_disposed || _finished) {
        return;
      }
    }
    _schedulePump();
  }

  /// 探测当前可读字节数；管道不可用返回 -1。
  int _peekAvailable() {
    final Pointer<Uint32>? available = _availablePtr;
    if (available == null) {
      return -1;
    }
    available.value = 0;
    final int peeked = _peekNamedPipe(
      _outputHandle,
      Pointer<Void>.fromAddress(0),
      0,
      Pointer<Uint32>.fromAddress(0),
      available,
      Pointer<Uint32>.fromAddress(0),
    );
    if (peeked == 0) {
      return -1;
    }
    return available.value;
  }

  /// 读取当前所有可读字节并以块为单位送入输出流。
  void _drain() {
    final Pointer<Uint32>? available = _availablePtr;
    final Pointer<Uint32>? read = _readPtr;
    final Pointer<Uint8>? chunk = _chunkPtr;
    if (_disposed ||
        _finished ||
        _pumping ||
        available == null ||
        read == null ||
        chunk == null) {
      return;
    }
    _pumping = true;
    try {
      int budget = 512 * 1024;
      while (budget > 0) {
        final int bytes = _peekAvailable();
        if (bytes <= 0) {
          return;
        }
        final int chunkBytes = bytes > _chunkCapacity ? _chunkCapacity : bytes;
        read.value = 0;
        final int ok = _readFile(
          _outputHandle,
          chunk,
          chunkBytes,
          read,
          Pointer<Void>.fromAddress(0),
        );
        if (ok == 0) {
          return;
        }
        final int readBytes = read.value;
        if (readBytes <= 0) {
          return;
        }
        budget -= readBytes;
        final Uint8List copy = Uint8List.fromList(chunk.asTypedList(readBytes));
        if (!_controller.isClosed) {
          _controller.add(copy);
        }
      }
    } finally {
      _pumping = false;
    }
  }

  void _pump() {
    _drain();
  }

  void _checkExit() {
    final Pointer<Uint32>? code = _exitCodePtr;
    if (_disposed || _finished || code == null) {
      return;
    }
    code.value = 0;
    if (_getExitCodeProcess(_processHandle, code) == 0) {
      return;
    }
    final int value = code.value;
    if (value == _stillActive) {
      return;
    }
    _pendingExit = value;
  }

  void _completeExit(int code) {
    if (_exitCode != null) {
      return;
    }
    _pump();
    _exitCode = code;
    _finished = true;
    _pumpTimer?.cancel();
    _pumpTimer = null;
    _releaseBuffers();
    _releaseIoHandles();
    if (!_controller.isClosed) {
      _controller.close();
    }
    // ClosePseudoConsole 会等待控制台宿主退出，放到下一拍执行，避免阻塞当前回调。
    Timer(Duration.zero, _releaseProcessHandles);
  }

  void _releaseIoHandles() {
    if (_ioHandlesClosed) {
      return;
    }
    _ioHandlesClosed = true;
    _closeHandle(_inputHandle);
    _closeHandle(_outputHandle);
  }

  void _releaseProcessHandles() {
    if (_processHandlesClosed) {
      return;
    }
    _processHandlesClosed = true;
    _closeHandle(_threadHandle);
    _closeHandle(_processHandle);
    _closePseudoConsole(_pseudoConsole);
  }

  @override
  Stream<Uint8List> get output => _controller.stream;

  @override
  int? get exitCode => _exitCode;

  @override
  bool get isRunning => _exitCode == null && !_disposed;

  @override
  void writeBytes(List<int> data) {
    if (_disposed ||
        data.isEmpty ||
        _exitCode != null ||
        _pendingExit != null) {
      return;
    }
    final int heap = _getProcessHeap().address;
    final Pointer<Uint8> buffer = _heapAlloc(
      heap,
      _heapZeroMemory,
      data.length,
    ).cast<Uint8>();
    if (buffer.address == 0) {
      return;
    }
    final Pointer<Uint8> written = _heapAlloc(
      heap,
      _heapZeroMemory,
      4,
    ).cast<Uint8>();
    try {
      buffer.asTypedList(data.length).setAll(0, data);
      _writeFile(
        _inputHandle,
        buffer,
        data.length,
        written.cast<Uint32>(),
        Pointer<Void>.fromAddress(0),
      );
    } finally {
      _heapFree(heap, 0, buffer.cast<Void>());
      _heapFree(heap, 0, written.cast<Void>());
    }
  }

  @override
  void resize(int columns, int lines) {
    if (_disposed || _exitCode != null) {
      return;
    }
    _resizePseudoConsole(
      _pseudoConsole,
      ((lines & 0xFFFF) << 16) | (columns & 0xFFFF),
    );
  }

  @override
  void setPolling({
    required TerminalPollingTier tier,
    required Duration interval,
  }) {
    if (_disposed || _finished) {
      return;
    }
    final Duration next = interval < const Duration(milliseconds: 1)
        ? const Duration(milliseconds: 1)
        : interval;
    if (tier == _pollingTier && next == _pollInterval && _pumpTimer != null) {
      return;
    }
    _pollingTier = tier;
    _pollInterval = next;
    _schedulePump();
  }

  @override
  void wake() {
    if (_disposed || _finished) {
      return;
    }
    _schedulePump(immediate: true);
  }

  @override
  Future<int?> stop() async {
    if (_disposed) return _exitCode;
    _drain();
    _finished = true;
    _disposed = true;
    _pumpTimer?.cancel();
    _pumpTimer = null;
    _releaseBuffers();
    if (_exitCode == null && _pendingExit == null) {
      _terminateProcess(_processHandle, 0);
    }
    // 关掉输入/输出管道让子进程先结束，再收回句柄。
    _releaseIoHandles();
    final int code = _exitCode ?? _pendingExit ?? 0;
    _exitCode = code;
    if (!_controller.isClosed) {
      _controller.close();
    }
    // ClosePseudoConsole 会等待控制台宿主退出，放到事件循环下一拍执行，
    // 关闭会话时不阻塞界面；进程句柄随伪终端一起释放。
    Timer(const Duration(milliseconds: 1), _releaseProcessHandles);
    return code;
  }

  @override
  void dispose() {
    unawaited(stop());
  }
}

// ───────────────────────────── 管道回退后端 ─────────────────────────────

/// 管道后端：非 Windows 平台或伪终端不可用时的降级方案。
///
/// 子进程的 stdin/stdout/stderr 都是管道，能执行绝大多数命令行工具；
/// 需要真终端的交互式全屏程序会降级。
class PipedTerminalBackend implements TerminalBackend {
  PipedTerminalBackend._(this._process) {
    for (final stream in [_process.stdout, _process.stderr]) {
      _subscriptions.add(
        stream.listen(
          (data) {
            if (!_controller.isClosed) {
              _controller.add(Uint8List.fromList(data));
            }
          },
          onError: (Object error) {
            if (!_controller.isClosed) _controller.addError(error);
          },
          onDone: () {
            _openPipes--;
            _finishIfDrained();
          },
        ),
      );
    }
    unawaited(_process.stdin.done.catchError((Object _) {}));
    unawaited(
      _process.exitCode.then((int code) {
        _exitCode = code;
        _finishIfDrained();
        if (!_disposed && _openPipes != 0) {
          // 后代进程可能继承管道而长期不关闭，退出后只给尾部输出有限的等待时间。
          _drainTimeout = Timer(const Duration(seconds: 1), () {
            for (final sub in _subscriptions) {
              unawaited(sub.cancel());
            }
            if (!_controller.isClosed) unawaited(_controller.close());
          });
        }
      }),
    );
  }

  // 进程退出事件可能先于 stdout 和 stderr 尾部数据到达。
  int _openPipes = 2;
  Timer? _drainTimeout;

  void _finishIfDrained() {
    if (_exitCode != null && _openPipes == 0 && !_controller.isClosed) {
      _drainTimeout?.cancel();
      unawaited(_controller.close());
    }
  }

  final Process _process;
  final StreamController<Uint8List> _controller = StreamController<Uint8List>();
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  int? _exitCode;
  bool _disposed = false;

  static Future<PipedTerminalBackend> start(
    TerminalLaunchSpec spec, {
    required int columns,
    required int lines,
    Map<String, String> environment = const <String, String>{},
  }) async {
    final Process process = await Process.start(
      spec.executable,
      spec.arguments,
      workingDirectory: spec.workingDirectory,
      environment: <String, String>{
        ...Platform.environment,
        ...spec.environment,
        ...environment,
      },
      runInShell: false,
    );
    return PipedTerminalBackend._(process);
  }

  @override
  Stream<Uint8List> get output => _controller.stream;

  @override
  int? get exitCode => _exitCode;

  @override
  bool get isRunning => _exitCode == null && !_disposed;

  @override
  void writeBytes(List<int> data) {
    if (_disposed || data.isEmpty || _exitCode != null) {
      return;
    }
    try {
      _process.stdin.add(data);
    } catch (_) {
      // 子进程已退出时写入会抛异常：忽略，退出状态会另行上报。
    }
  }

  @override
  void resize(int columns, int lines) {
    // 管道模式没有窗口尺寸可调整。
  }

  @override
  void setPolling({
    required TerminalPollingTier tier,
    required Duration interval,
  }) {
    // 管道后端由进程 stdout/stderr 事件驱动，没有轮询可调节。
  }

  @override
  void wake() {
    // 管道后端不需要唤醒排空。
  }

  @override
  Future<int?> stop() async {
    if (_disposed) {
      return _exitCode;
    }
    _disposed = true;
    _drainTimeout?.cancel();
    await _process.stdin.close().catchError((Object _) {});
    _process.kill(ProcessSignal.sigkill);
    final int code = await _process.exitCode;
    for (final StreamSubscription<dynamic> subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    if (!_controller.isClosed) {
      _controller.close();
    }
    _exitCode = code;
    return code;
  }

  @override
  void dispose() {
    unawaited(stop());
  }
}
