import 'dart:async';

import 'cancellation.dart';

/// 同一项目、模块按消息创建时间串行；未知模块与项目内所有模块互斥。
class AssistantModuleQueue {
  final List<_QueuedAssistantRun> _pending = <_QueuedAssistantRun>[];
  final List<_QueuedAssistantRun> _active = <_QueuedAssistantRun>[];
  var _sequence = 0;
  var _scheduled = false;

  bool isBlocked(String projectId, String? modulePath) {
    final String? path = _normalize(modulePath);
    return <_QueuedAssistantRun>[
      ..._active,
      ..._pending,
    ].any((_QueuedAssistantRun run) => _conflicts(run, projectId, path));
  }

  Future<AssistantModuleLease?> acquire({
    required String projectId,
    required int createdMs,
    String? modulePath,
    AssistantRunCancellation? cancellation,
  }) {
    if (cancellation?.isCancelled ?? false) return Future.value();
    final _QueuedAssistantRun run = _QueuedAssistantRun(
      projectId,
      _normalize(modulePath),
      createdMs,
      _sequence++,
    );
    _pending.add(run);
    cancellation?.whenCancelled.then((_) {
      if (_pending.remove(run)) {
        run.completer.complete();
        _schedule();
      }
    });
    _schedule();
    return run.completer.future;
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      _drain();
    });
  }

  void _drain() {
    _pending.sort((_QueuedAssistantRun a, _QueuedAssistantRun b) {
      final int time = a.createdMs.compareTo(b.createdMs);
      return time == 0 ? a.sequence.compareTo(b.sequence) : time;
    });
    final List<_QueuedAssistantRun> earlier = <_QueuedAssistantRun>[];
    for (final _QueuedAssistantRun run in List<_QueuedAssistantRun>.of(
      _pending,
    )) {
      final bool blocked = <_QueuedAssistantRun>[..._active, ...earlier].any(
        (_QueuedAssistantRun other) =>
            _conflicts(other, run.projectId, run.modulePath),
      );
      if (blocked) {
        earlier.add(run);
        continue;
      }
      _pending.remove(run);
      _active.add(run);
      run.completer.complete(
        AssistantModuleLease._(() {
          _active.remove(run);
          _schedule();
        }),
      );
    }
  }

  static bool _conflicts(
    _QueuedAssistantRun run,
    String projectId,
    String? path,
  ) =>
      run.projectId == projectId &&
      (run.modulePath == null || path == null || run.modulePath == path);

  static String? _normalize(String? path) {
    final String result = (path ?? '')
        .trim()
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+'), '/')
        .replaceAll(RegExp(r'^/|/$'), '');
    return result.isEmpty ? null : result;
  }
}

/// 运行退出时释放；异常和取消均须在 finally 中释放。
class AssistantModuleLease {
  AssistantModuleLease._(this._release);
  final void Function() _release;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _release();
  }
}

class _QueuedAssistantRun {
  _QueuedAssistantRun(
    this.projectId,
    this.modulePath,
    this.createdMs,
    this.sequence,
  );
  final String projectId;
  final String? modulePath;
  final int createdMs;
  final int sequence;
  final Completer<AssistantModuleLease?> completer =
      Completer<AssistantModuleLease?>();
}
