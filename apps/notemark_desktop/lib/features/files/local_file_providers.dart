import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/local_file_workspace.dart';

final localFileWorkspaceProvider = FutureProvider<LocalFileWorkspace?>((
  ref,
) async {
  final session = await ref.watch(activeSpaceSessionProvider.future);
  if (session == null || !ref.mounted) return null;
  final dependencies = ref.read(appDependenciesProvider);
  final workspace = LocalFileWorkspace(
    stateFile: p.join(
      dependencies.paths.spaceRoot(session.space.id),
      'local-files.json',
    ),
  );
  ref.onDispose(() => unawaited(workspace.dispose()));
  await workspace.load();
  if (ref.mounted) await workspace.enableWatching();
  return workspace;
});

final localFileWorkspaceChangesProvider = StreamProvider<int>((ref) async* {
  final workspace = await ref.watch(localFileWorkspaceProvider.future);
  if (workspace == null) return;
  yield 0;
  yield* workspace.changes;
});

/// Markdown 文件的三种查看方式：源码、预览、富文本编辑。
///
/// 纯文本文件只能停留在 [source]，预览与编辑只对 Markdown 开放。
enum LocalFileEditorMode { source, preview, edit }

/// 当前活动的本地文件富文本控制器。
///
/// 本地文件页用 IndexedStack 承载所有已打开的文件，非活动文件的编辑器仍在树上。
/// 窗口层的全局撤销只能作用在「用户正在看的那个文件」上，所以由本地文件页
/// 在活动文件或其模式变化时登记，切换文件即覆盖；值变为 null 表示不再适用。
final activeLocalFileEditorProvider =
    NotifierProvider<ActiveLocalFileEditor, NotemarkRichTextController?>(
      ActiveLocalFileEditor.new,
    );

class ActiveLocalFileEditor extends Notifier<NotemarkRichTextController?> {
  @override
  NotemarkRichTextController? build() => null;

  void set(NotemarkRichTextController? controller) {
    if (identical(state, controller)) return;
    state = controller;
  }
}

class LocalFileBuffer {
  const LocalFileBuffer({
    required this.document,
    required this.text,
    this.mode = LocalFileEditorMode.source,
    this.saving = false,
    this.externalChanged = false,
  });
  final LocalFileDocument document;
  final String text;
  final LocalFileEditorMode mode;
  final bool saving;
  final bool externalChanged;
  String get path => document.path;
  bool get dirty =>
      document.editable && (document.recovered || text != document.text);
  LocalFileBuffer copyWith({
    LocalFileDocument? document,
    String? text,
    LocalFileEditorMode? mode,
    bool? saving,
    bool? externalChanged,
  }) => LocalFileBuffer(
    document: document ?? this.document,
    text: text ?? this.text,
    mode: mode ?? this.mode,
    saving: saving ?? this.saving,
    externalChanged: externalChanged ?? this.externalChanged,
  );
}

class LocalFilesState {
  const LocalFilesState({this.files = const [], this.activePath, this.error});
  final List<LocalFileBuffer> files;
  final String? activePath;
  final String? error;
  LocalFileBuffer? get active =>
      files.where((item) => item.path == activePath).firstOrNull;
  bool get dirty => files.any((file) => file.dirty || file.saving);
}

final localFilesControllerProvider =
    NotifierProvider<LocalFilesController, LocalFilesState>(
      LocalFilesController.new,
    );

class LocalFilesController extends Notifier<LocalFilesState> {
  final _draftTimers = <String, Timer>{};
  final _draftWrites = <String, Future<void>>{};
  @override
  LocalFilesState build() {
    ref.watch(localFileWorkspaceProvider);
    ref.onDispose(() {
      for (final timer in _draftTimers.values) {
        timer.cancel();
      }
      _draftTimers.clear();
    });
    return const LocalFilesState();
  }

  bool _current(LocalFileWorkspace workspace) =>
      ref.mounted &&
      identical(ref.read(localFileWorkspaceProvider).value, workspace);
  void _replace(LocalFileBuffer file, {String? error}) {
    state = LocalFilesState(
      files: [
        for (final old in state.files)
          if (old.path == file.path) file else old,
      ],
      activePath: state.activePath,
      error: error,
    );
  }

  void clearError() {
    state = LocalFilesState(files: state.files, activePath: state.activePath);
  }

  void activate(String path) {
    state = LocalFilesState(files: state.files, activePath: path);
  }

  Future<void> open(String path) async {
    final workspace = await ref.read(localFileWorkspaceProvider.future);
    if (workspace == null) throw StateError('请先打开数据空间。');
    final target = workspace.normalize(path);
    final existing = state.files
        .where((file) => p.equals(file.path, target))
        .firstOrNull;
    if (existing != null) {
      activate(existing.path);
      return;
    }
    final document = await workspace.readFile(target);
    if (!_current(workspace)) return;
    final disk = document.recovered
        ? await workspace.readFile(target, recoverDraft: false)
        : document;
    if (!_current(workspace)) return;
    final file = LocalFileBuffer(
      document: document,
      text: document.text,
      externalChanged: disk.fingerprint != document.fingerprint,
      // Markdown 默认进预览：打开文件先看到渲染结果，需要改文字再切源码或编辑。
      mode: document.kind == LocalFileKind.markdown
          ? LocalFileEditorMode.preview
          : LocalFileEditorMode.source,
    );
    final opened = state.files
        .where((item) => p.equals(item.path, target))
        .firstOrNull;
    if (opened != null) {
      activate(opened.path);
      return;
    }
    state = LocalFilesState(files: [...state.files, file], activePath: target);
  }

  void edit(String path, String text) {
    final file = state.files.where((item) => item.path == path).firstOrNull;
    if (file == null || !file.document.editable) return;
    final edited = file.copyWith(text: text);
    _replace(edited);
    _draftTimers.remove(path)?.cancel();
    _draftTimers[path] = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_writeDraft(path)),
    );
  }

  Future<void> _writeDraft(String path) async {
    final workspace = ref.read(localFileWorkspaceProvider).value;
    final file = state.files.where((item) => item.path == path).firstOrNull;
    if (workspace == null || file == null || !file.document.editable) return;
    final previous = _draftWrites[path] ?? Future<void>.value();
    final job = previous.catchError((Object _) {}).then((_) async {
      if (file.dirty) {
        await workspace.preserveDraft(file.document, file.text);
      } else {
        await workspace.discardDraft(path);
      }
    });
    _draftWrites[path] = job;
    try {
      await job;
    } catch (error) {
      if (_current(workspace)) {
        state = LocalFilesState(
          files: state.files,
          activePath: state.activePath,
          error: '本地文件草稿保存失败：$error',
        );
      }
    } finally {
      // 只等待在途写入，较早完成的任务不能移除同一路径的新任务。
      if (identical(_draftWrites[path], job)) _draftWrites.remove(path);
    }
  }

  Future<bool> preserve(String path) async {
    final workspace = await ref.read(localFileWorkspaceProvider.future);
    if (workspace == null) return false;
    _draftTimers.remove(path)?.cancel();
    await _draftWrites[path]?.catchError((Object _) {});
    final file = state.files.where((item) => item.path == path).firstOrNull;
    if (file == null || !file.dirty) return true;
    await workspace.preserveDraft(file.document, file.text);
    return true;
  }

  Future<bool> save(String path, {bool overwrite = false}) async {
    final workspace = await ref.read(localFileWorkspaceProvider.future);
    if (workspace == null) return false;
    final file = state.files.where((item) => item.path == path).firstOrNull;
    if (file == null || !file.document.editable) return true;
    if (file.saving) return false;
    _draftTimers.remove(path)?.cancel();
    _replace(file.copyWith(saving: true));
    try {
      final saved = await workspace.saveFile(
        file.document,
        file.text,
        overwrite: overwrite,
      );
      if (!_current(workspace)) return false;
      final current = state.files
          .where((item) => item.path == path)
          .firstOrNull;
      if (current == null) return true;
      _replace(current.copyWith(document: saved, externalChanged: false));
      await _draftWrites[path]?.catchError((Object _) {});
      if (!_current(workspace)) return false;
      final latest = state.files.where((item) => item.path == path).firstOrNull;
      if (latest == null) return true;
      if (latest.dirty) {
        await workspace.preserveDraft(saved, latest.text);
      } else {
        await workspace.discardDraft(path);
      }
      if (!_current(workspace)) return false;
      final finished = state.files
          .where((item) => item.path == path)
          .firstOrNull;
      if (finished == null) return true;
      _replace(finished.copyWith(saving: false));
      return !finished.dirty;
    } catch (error) {
      if (_current(workspace)) {
        final current = state.files
            .where((item) => item.path == path)
            .firstOrNull;
        if (current != null) {
          _replace(
            current.copyWith(
              saving: false,
              externalChanged: error is LocalFileConflict
                  ? true
                  : current.externalChanged,
            ),
            error: error.toString(),
          );
        }
      }
      rethrow;
    }
  }

  void setMode(String path, LocalFileEditorMode mode) {
    final file = state.files.where((item) => item.path == path).firstOrNull;
    if (file != null) {
      _replace(
        file.copyWith(
          mode: file.document.kind == LocalFileKind.markdown
              ? mode
              : LocalFileEditorMode.source,
        ),
      );
    }
  }

  Future<void> reload(String path, {bool discardDraft = false}) async {
    final workspace = await ref.read(localFileWorkspaceProvider.future);
    if (workspace == null) return;
    _draftTimers.remove(path)?.cancel();
    await _draftWrites[path]?.catchError((Object _) {});
    if (discardDraft) await workspace.discardDraft(path);
    final document = await workspace.readFile(
      path,
      recoverDraft: !discardDraft,
    );
    if (!_current(workspace)) return;
    final old = state.files.where((item) => item.path == path).firstOrNull;
    if (old != null) {
      _replace(
        old.copyWith(
          document: document,
          text: document.text,
          saving: false,
          externalChanged: false,
        ),
      );
    }
  }

  Future<void> checkExternalChanges() async {
    final workspace = ref.read(localFileWorkspaceProvider).value;
    if (workspace == null) return;
    for (final file in state.files.toList()) {
      if (file.saving) continue;
      try {
        final disk = await workspace.readFile(file.path, recoverDraft: false);
        if (!_current(workspace)) return;
        final current = state.files
            .where((item) => item.path == file.path)
            .firstOrNull;
        if (current == null ||
            current.saving ||
            disk.fingerprint == current.document.fingerprint) {
          continue;
        }
        _replace(
          current.dirty
              ? current.copyWith(externalChanged: true)
              : current.copyWith(
                  document: disk,
                  text: disk.text,
                  externalChanged: false,
                ),
        );
      } catch (error) {
        if (!_current(workspace)) return;
        final current = state.files
            .where((item) => item.path == file.path)
            .firstOrNull;
        if (current != null) _replace(current.copyWith(externalChanged: true));
      }
    }
  }

  Future<void> close(String path) async {
    _draftTimers.remove(path)?.cancel();
    await _draftWrites[path]?.catchError((Object _) {});
    final index = state.files.indexWhere((file) => file.path == path);
    if (index < 0) return;
    final remaining = state.files.where((file) => file.path != path).toList();
    state = LocalFilesState(
      files: remaining,
      activePath: state.activePath == path
          ? (remaining.isEmpty
                ? null
                : remaining[index.clamp(0, remaining.length - 1)].path)
          : state.activePath,
    );
  }

  Future<void> rebasePath(String oldPath, String newPath) async {
    final workspace = ref.read(localFileWorkspaceProvider).value;
    final files = <LocalFileBuffer>[];
    for (final file in state.files) {
      if (file.path == oldPath || p.isWithin(oldPath, file.path)) {
        final target = file.path == oldPath
            ? newPath
            : p.join(newPath, p.relative(file.path, from: oldPath));
        _draftTimers.remove(file.path)?.cancel();
        await _draftWrites[file.path];
        if (workspace != null) {
          if (file.dirty) {
            await workspace.preserveDraft(
              file.document.atPath(target),
              file.text,
            );
          }
          await workspace.discardDraft(file.path);
        }
        files.add(file.copyWith(document: file.document.atPath(target)));
      } else {
        files.add(file);
      }
    }
    final active = state.activePath;
    state = LocalFilesState(
      files: files,
      activePath: active == null
          ? null
          : active == oldPath
          ? newPath
          : p.isWithin(oldPath, active)
          ? p.join(newPath, p.relative(active, from: oldPath))
          : active,
    );
  }
}
