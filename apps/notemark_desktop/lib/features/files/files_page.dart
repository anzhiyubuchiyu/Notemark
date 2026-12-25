import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/external_link_launcher.dart';
import '../../infrastructure/local_file_workspace.dart';
import '../../shared/file_drop_target.dart';
import '../../shared/sidebar_chrome.dart';
import '../knowledge/knowledge_providers.dart';
import '../shell/desktop_navigation_controller.dart';
import '../workbench/workbench_controller.dart';
import 'file_drag_source.dart';
import 'local_file_editor.dart';
import 'local_file_guard.dart';
import 'local_file_providers.dart';

export 'local_file_guard.dart'
    show confirmClosingLocalFiles, saveActiveLocalFile, saveLocalFile;
export 'local_file_providers.dart';

/// 本机目录与文件编辑工作区；路由可传入项目关联或首次打开的路径。
class FilesPage extends ConsumerStatefulWidget {
  const FilesPage({
    super.key,
    this.projectId,
    this.initialPath,
    this.compact = false,
    this.editorOnly = false,
  });
  final String? projectId, initialPath;

  /// 左侧导航面板形态：只保留目录选择、文件树与搜索。
  final bool compact;

  /// 只渲染文件编辑区：目录树与项目筛选由左侧面板承担。
  final bool editorOnly;

  @override
  ConsumerState<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends ConsumerState<FilesPage>
    with WidgetsBindingObserver {
  String? _projectId;
  String? _error;
  bool _busy = false, _dragging = false, _treeVisible = true;
  int _revision = 0;
  Timer? _refreshTimer;
  final TextEditingController _filter = TextEditingController();
  final ScrollController _fileTabs = ScrollController();

  /// 右侧文件编辑承载标签的稳定地址：侧栏切换文件时复用同一个内容标签。
  ///
  /// 外部入口仍可用 `/files?path=<绝对路径>` 精确指定文件；侧栏只切活动文件。
  static const String _editorLocation = '/files?view=editor';

  /// 紧凑面板里的文件操作要把右侧编辑区切到该文件的编辑视图。
  ///
  /// 右侧只有一份稳定的内容标签，切换文件只更新全局活动文件，
  /// 不为每个文件新增外层标签，也不改动其它标签与关闭历史。
  void _activateFilesTab([String? path]) {
    if (!widget.compact) return;
    final String? target =
        path ?? ref.read(localFilesControllerProvider).activePath;
    if (target == null || target.isEmpty) return;
    ref.read(localFilesControllerProvider.notifier).activate(target);
    ref.read(desktopNavigationSectionProvider.notifier).select(AppRoutes.files);
    ref
        .read(workbenchTabsProvider.notifier)
        .openPath(_editorLocation, title: '本地文件');
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null && router.state.uri.toString() != _editorLocation) {
      router.go(_editorLocation);
    }
  }

  @override
  void initState() {
    super.initState();
    _projectId = widget.projectId;
    WidgetsBinding.instance.addObserver(this);
    if (widget.initialPath != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_openInitial()),
      );
    }
  }

  @override
  void didUpdateWidget(covariant FilesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectId != widget.projectId) _projectId = widget.projectId;
    if (oldWidget.initialPath != widget.initialPath &&
        widget.initialPath != null) {
      unawaited(_openInitial());
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _filter.dispose();
    _fileTabs.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref.read(localFilesControllerProvider.notifier).checkExternalChanges(),
      );
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _revision++;
        });
      }
    }
  }

  Future<LocalFileWorkspace> _workspace() async {
    final workspace = await ref.read(localFileWorkspaceProvider.future);
    if (workspace == null) throw StateError('请先打开数据空间。');
    return workspace;
  }

  Future<void> _openInitial() => _run(() async {
    final path = widget.initialPath;
    if (path != null) await _acceptPaths([path]);
  });
  Future<void> _acceptPaths(Iterable<String> paths) async {
    final workspace = await _workspace();
    for (final value in paths) {
      final path = workspace.normalize(value);
      final type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.directory) {
        await workspace.addRoot(path);
      } else if (type == FileSystemEntityType.file) {
        if (!workspace.contains(path)) await workspace.addRoot(p.dirname(path));
        await ref.read(localFilesControllerProvider.notifier).open(path);
      } else {
        throw StateError('文件或文件夹不存在：$path');
      }
    }
  }

  Future<void> _addFolder() async {
    final path = await getDirectoryPath(confirmButtonText: '添加工作目录');
    if (path != null && mounted) {
      await _run(() async {
        await (await _workspace()).addRoot(path);
      });
    }
  }

  Future<void> _openPicker() async {
    final file = await openFile(confirmButtonText: '打开文件');
    if (file != null && mounted) {
      await _run(() => _acceptPaths([file.path]));
      if (mounted) _activateFilesTab(file.path);
    }
  }

  Future<void> _openSystem(String path) async {
    try {
      await ExternalLinkLauncher().open(
        Uri.file(path, windows: Platform.isWindows),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法在本机打开该路径：$path\n$error')));
      }
    }
  }

  Future<void> _reveal(String path) async {
    try {
      final directory = await Directory(path).exists();
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [
          if (!directory) '/select,',
          path,
        ], mode: ProcessStartMode.detached);
      } else if (Platform.isMacOS) {
        await Process.start('open', [
          if (!directory) '-R',
          path,
        ], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [
          directory ? path : p.dirname(path),
        ], mode: ProcessStartMode.detached);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法在本机打开该路径：$path\n$error')));
      }
    }
  }

  Future<void> _copy(String path) async {
    try {
      await Clipboard.setData(ClipboardData(text: path));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('复制路径失败，请重试。')));
      }
    }
  }

  Future<void> _associate() async {
    final id = _projectId;
    if (id == null) return;
    final workspace = await _workspace();
    if (!mounted) return;
    final controller = TextEditingController(
      text: workspace.projectDirectories(id).join('\n'),
    );
    final result = await showNotemarkDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('关联文件夹（每行一个）'),
        content: SizedBox(
          width: 520,
          child: NotemarkTextArea(
            controller: controller,
            autofocus: true,
            minLines: 4,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: '输入多个文件夹路径，留空清除文件夹关联',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存关联'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null && mounted) {
      await _run(
        () => workspace.setProjectDirectories(
          id,
          result
              .split('\n')
              .map((item) => item.trim())
              .where((item) => item.isNotEmpty),
        ),
      );
    }
  }

  Future<String?> _nameDialog(String title, {String value = ''}) async {
    final controller = TextEditingController(text: value);
    String? error;
    final result = await showNotemarkDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 400,
            child: TextField(
              controller: controller,
              autofocus: true,
              decoration: InputDecoration(labelText: '名称', errorText: error),
              onSubmitted: (_) {
                try {
                  LocalFileWorkspace.validateName(controller.text);
                  Navigator.pop(context, controller.text);
                } catch (failure) {
                  setDialogState(() => error = failure.toString());
                }
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                try {
                  LocalFileWorkspace.validateName(controller.text);
                  Navigator.pop(context, controller.text);
                } catch (failure) {
                  setDialogState(() => error = failure.toString());
                }
              },
              child: Text(value.isEmpty ? '创建' : '重命名'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    return result;
  }

  List<String> _affected(String path) => ref
      .read(localFilesControllerProvider)
      .files
      .where((file) => file.path == path || p.isWithin(path, file.path))
      .map((file) => file.path)
      .toList();

  Future<void> _entryAction(
    LocalFileEntry entry,
    String action, {
    bool root = false,
  }) async {
    final path = entry.path;
    if (action == 'system') {
      await _openSystem(path);
      return;
    }
    if (action == 'reveal') {
      await _reveal(path);
      return;
    }
    if (action == 'copy') {
      await _copy(path);
      return;
    }
    if (action == 'newFile' || action == 'newDirectory') {
      final directory = action == 'newDirectory';
      final name = await _nameDialog(directory ? '新建文件夹' : '新建文件');
      if (name == null || !mounted) return;
      String? created;
      await _run(() async {
        final target = await (await _workspace()).createEntry(
          path,
          name,
          isDirectory: directory,
        );
        if (!directory) {
          created = target;
          await ref.read(localFilesControllerProvider.notifier).open(target);
        }
      });
      if (mounted && !directory) {
        _activateFilesTab(created);
      }
      return;
    }
    if (action == 'rename') {
      final name = await _nameDialog('重命名', value: p.basename(path));
      if (name == null || !mounted) return;
      if (!await confirmClosingLocalFiles(
            context,
            ref,
            paths: _affected(path),
          ) ||
          !mounted) {
        return;
      }
      await _run(() async {
        final target = await (await _workspace()).renameEntry(path, name);
        await ref
            .read(localFilesControllerProvider.notifier)
            .rebasePath(path, target);
      });
      return;
    }
    if (action == 'remove' || action == 'delete') {
      final remove = action == 'remove';
      final confirmed = await showNotemarkDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            remove ? '移除目录（不删除文件）' : '永久删除${entry.directory ? '文件夹' : '文件'}？',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppSelectableText(path),
              const SizedBox(height: 12),
              Text(
                remove
                    ? '目录会从工作区和项目关联中移除，磁盘上的文件会保留。'
                    : entry.directory
                    ? '此操作会永久删除此文件夹及其全部内容。'
                    : '此操作会永久删除磁盘上的文件。',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(remove ? '移除目录' : '永久删除'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final affected = _affected(path);
      if (!await confirmClosingLocalFiles(context, ref, paths: affected) ||
          !mounted) {
        return;
      }
      await _run(() async {
        final workspace = await _workspace();
        if (remove) {
          await workspace.removeRoot(path);
        } else {
          await workspace.deleteEntry(path);
        }
        for (final file in affected) {
          await ref.read(localFilesControllerProvider.notifier).close(file);
          if (!remove) await workspace.discardDraft(file);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final workspaceValue = ref.watch(localFileWorkspaceProvider);
    final workspace = workspaceValue.value;
    final files = ref.watch(localFilesControllerProvider);
    final projects =
        ref
            .watch(knowledgeSnapshotProvider)
            .value
            ?.contents
            .where((item) => item.kind == ContentKind.todoProject)
            .toList() ??
        [];
    final colors = Theme.of(context).colorScheme;
    ref.listen(localFileWorkspaceChangesProvider, (_, next) {
      if (next.hasValue) {
        _refreshTimer?.cancel();
        _refreshTimer = Timer(const Duration(milliseconds: 300), () {
          if (mounted) {
            setState(() => _revision++);
            unawaited(
              ref
                  .read(localFilesControllerProvider.notifier)
                  .checkExternalChanges(),
            );
          }
        });
      }
    });
    final roots = workspace == null
        ? <String>[]
        : _projectId == null
        ? workspace.roots
        : workspace.projectDirectories(_projectId!);

    // 只渲染具体文件的编辑区：目录树、项目筛选与添加目录都在左侧面板。
    if (widget.editorOnly) {
      return NotemarkFileDropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: () => setState(() => _dragging = false),
        onDragDone: (details) {
          setState(() => _dragging = false);
          unawaited(
            _run(() => _acceptPaths(details.files.map((file) => file.path))),
          );
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            border: _dragging
                ? Border.all(color: colors.primary, width: 2)
                : null,
          ),
          child: Column(
            children: <Widget>[
              if (_busy || workspaceValue.isLoading)
                const LinearProgressIndicator(minHeight: 2),
              if (_error != null ||
                  files.error != null ||
                  workspaceValue.hasError)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  color: colors.errorContainer.withValues(alpha: .3),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          _error ?? files.error ?? '${workspaceValue.error}',
                          style: TextStyle(color: colors.error, fontSize: 12),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭提示',
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          setState(() => _error = null);
                          ref
                              .read(localFilesControllerProvider.notifier)
                              .clearError();
                        },
                        icon: const LucideIcon('x', size: 16),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: workspace == null
                    ? Center(
                        child: workspaceValue.isLoading
                            ? const NotemarkLoading()
                            : Text(
                                workspaceValue.hasError
                                    ? '本地文件工作区无法加载'
                                    : '请先打开数据空间。',
                              ),
                      )
                    : _editor(files),
              ),
            ],
          ),
        ),
      );
    }

    // 左侧导航面板形态：目录选择与文件树占满，不渲染编辑器区。
    if (widget.compact) {
      return NotemarkFileDropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: () => setState(() => _dragging = false),
        onDragDone: (details) {
          setState(() => _dragging = false);
          unawaited(
            _run(() => _acceptPaths(details.files.map((file) => file.path))),
          );
        },
        child: DecoratedBox(
          decoration: _dragging
              ? BoxDecoration(
                  color: context.surfaces.chrome,
                  border: Border.all(color: colors.primary, width: 2),
                )
              : PaneChrome.surface(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SidebarHeader(
                title: '本地文件',
                meta: _projectId == null ? '${roots.length} 目录' : '项目文件',
                actions: <Widget>[
                  _compactAction(
                    icon: 'refresh-cw',
                    tooltip: '刷新目录与磁盘版本',
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() => _revision++);
                            unawaited(
                              ref
                                  .read(localFilesControllerProvider.notifier)
                                  .checkExternalChanges(),
                            );
                          },
                  ),
                  _compactAction(
                    icon: _treeVisible ? 'chevron-up' : 'chevron-down',
                    tooltip: _treeVisible ? '收起目录树' : '展开目录树',
                    onPressed: () =>
                        setState(() => _treeVisible = !_treeVisible),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.sm,
                  AppSpacing.xxs,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isDense: true,
                          isExpanded: true,
                          value: _projectId ?? '',
                          style: Theme.of(context).textTheme.bodySmall,
                          icon: const LucideIcon('chevron-down', size: 14),
                          items: <DropdownMenuItem<String>>[
                            const DropdownMenuItem<String>(
                              value: '',
                              child: Text(
                                '全部工作目录',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            for (final project in projects)
                              DropdownMenuItem<String>(
                                value: project.id,
                                child: Text(
                                  project.title,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _busy
                              ? null
                              : (String? value) => setState(
                                  () => _projectId = value == '' ? null : value,
                                ),
                        ),
                      ),
                    ),
                    if (_projectId != null)
                      _compactAction(
                        icon: 'link',
                        tooltip: '关联文件夹（每行一个）',
                        onPressed: _busy ? null : _associate,
                      ),
                    _compactAction(
                      icon: 'folder-plus',
                      tooltip: '添加工作目录',
                      onPressed: _busy || workspace == null ? null : _addFolder,
                    ),
                    _compactAction(
                      icon: 'file-plus',
                      tooltip: '打开文件',
                      onPressed: _busy || workspace == null
                          ? null
                          : _openPicker,
                    ),
                    if (workspace != null && roots.isNotEmpty)
                      PopupMenuButton<String>(
                        tooltip: '新建',
                        padding: EdgeInsets.zero,
                        iconSize: 15,
                        position: PopupMenuPosition.under,
                        onSelected: (String value) => unawaited(
                          _entryAction(
                            LocalFileEntry(path: roots.first, directory: true),
                            value,
                            root: true,
                          ),
                        ),
                        itemBuilder: (_) => const <PopupMenuEntry<String>>[
                          PopupMenuItem<String>(
                            value: 'newFile',
                            child: Text('新建文件'),
                          ),
                          PopupMenuItem<String>(
                            value: 'newDirectory',
                            child: Text('新建文件夹'),
                          ),
                        ],
                        icon: IconTheme(
                          data: IconThemeData(
                            size: 15,
                            color: colors.onSurfaceVariant,
                          ),
                          child: const LucideIcon('plus'),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: PaneChrome.controlPadding,
                child: SidebarSearchField(
                  controller: _filter,
                  hintText: '搜索所有文件…',
                  onChanged: (_) => setState(() {}),
                  onClear: () {
                    _filter.clear();
                    setState(() {});
                  },
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.xs,
                    AppSpacing.lg,
                    0,
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: colors.error,
                      fontSize: AppTextSize.footnote,
                    ),
                  ),
                ),
              Divider(
                height: 1,
                color: colors.onSurface.withValues(
                  alpha: Theme.of(context).brightness == Brightness.light
                      ? 0.07
                      : 0.06,
                ),
              ),
              Expanded(
                child: workspace == null
                    ? Center(
                        child: workspaceValue.isLoading
                            ? const NotemarkLoading()
                            : Text(
                                workspaceValue.hasError
                                    ? '本地文件工作区无法加载'
                                    : '请先打开数据空间。',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                      )
                    : _treeVisible
                    ? _tree(workspace, roots)
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      );
    }

    return NotemarkFileDropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: () => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        unawaited(
          _run(() => _acceptPaths(details.files.map((file) => file.path))),
        );
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: _dragging
              ? Border.all(color: colors.primary, width: 2)
              : null,
        ),
        child: Column(
          children: [
            Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: colors.onSurface.withValues(
                      alpha: Theme.of(context).brightness == Brightness.light
                          ? 0.07
                          : 0.06,
                    ),
                  ),
                ),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: constraints.maxWidth < 360
                        ? 360
                        : constraints.maxWidth,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: _treeVisible ? '收起目录树' : '展开目录树',
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              setState(() => _treeVisible = !_treeVisible),
                          icon: const LucideIcon('git-branch', size: 18),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '本地文件',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isDense: true,
                                isExpanded: true,
                                value: _projectId ?? '',
                                items: [
                                  const DropdownMenuItem(
                                    value: '',
                                    child: Text(
                                      '全部工作目录',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  for (final project in projects)
                                    DropdownMenuItem(
                                      value: project.id,
                                      child: Text(
                                        project.title,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  if (_projectId != null &&
                                      !projects.any(
                                        (project) => project.id == _projectId,
                                      ))
                                    DropdownMenuItem(
                                      value: _projectId,
                                      child: const Text(
                                        '项目文件',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                                onChanged: _busy
                                    ? null
                                    : (value) => setState(
                                        () => _projectId = value == ''
                                            ? null
                                            : value,
                                      ),
                              ),
                            ),
                          ),
                        ),
                        if (_projectId != null)
                          IconButton(
                            tooltip: '关联文件夹（每行一个）',
                            onPressed: _busy ? null : _associate,
                            icon: const LucideIcon('link', size: 18),
                          ),
                        IconButton(
                          tooltip: '添加工作目录',
                          onPressed: _busy || workspace == null
                              ? null
                              : _addFolder,
                          icon: const LucideIcon('folder-plus', size: 18),
                        ),
                        IconButton(
                          tooltip: '打开文件',
                          onPressed: _busy || workspace == null
                              ? null
                              : _openPicker,
                          icon: const LucideIcon('file-plus', size: 18),
                        ),
                        IconButton(
                          tooltip: '刷新目录与磁盘版本',
                          onPressed: _busy
                              ? null
                              : () {
                                  setState(() => _revision++);
                                  unawaited(
                                    ref
                                        .read(
                                          localFilesControllerProvider.notifier,
                                        )
                                        .checkExternalChanges(),
                                  );
                                },
                          icon: const LucideIcon('refresh-cw', size: 18),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (_busy || workspaceValue.isLoading)
              const LinearProgressIndicator(minHeight: 2),
            if (_error != null ||
                files.error != null ||
                workspaceValue.hasError)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                color: colors.errorContainer.withValues(alpha: .3),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _error ?? files.error ?? '${workspaceValue.error}',
                        style: TextStyle(color: colors.error, fontSize: 12),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭提示',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        setState(() => _error = null);
                        ref
                            .read(localFilesControllerProvider.notifier)
                            .clearError();
                      },
                      icon: const LucideIcon('x', size: 16),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: workspace == null
                  ? Center(
                      child: workspaceValue.isLoading
                          ? const NotemarkLoading()
                          : Text(
                              workspaceValue.hasError
                                  ? '本地文件工作区无法加载'
                                  : '请先打开数据空间。',
                            ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final treeWidth = constraints.maxWidth < 680
                            ? 190.0
                            : 232.0;
                        final tree = SizedBox(
                          width: treeWidth,
                          child: _tree(workspace, roots),
                        );
                        final editor = _editor(files);
                        if (constraints.maxWidth < 480 && _treeVisible) {
                          return Column(
                            children: [
                              Expanded(
                                child: SizedBox(
                                  width: double.infinity,
                                  child: _tree(workspace, roots),
                                ),
                              ),
                              if (files.files.isNotEmpty)
                                TextButton.icon(
                                  onPressed: () =>
                                      setState(() => _treeVisible = false),
                                  icon: const LucideIcon('pencil', size: 16),
                                  label: const Text('返回文件编辑'),
                                ),
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_treeVisible) ...[
                              tree,
                              const VerticalDivider(width: 1),
                            ],
                            Expanded(child: editor),
                          ],
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 紧凑头部动作按钮：30 见方、无外边距，与标签条同高。
  Widget _compactAction({
    required String icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      onPressed: onPressed,
      icon: LucideIcon(icon, size: 15),
    );
  }

  /// 文件区右侧动作按钮：保存、保存全部、重新载入、在系统中打开。
  ///
  /// 打开文件/打开文件夹入口在左侧目录面板，此处不重复；按钮单独返回，
  /// 便于与文件标签合并到同一行（标签靠左、操作靠右）。
  List<Widget> _fileActions(LocalFilesState files) {
    final int activeIndex = files.files.indexWhere(
      (file) => file.path == files.activePath,
    );
    final file = activeIndex >= 0 ? files.files[activeIndex] : null;
    final bool canSave =
        file?.document.editable == true && file?.saving != true;
    final bool canSaveAll = files.files.any(
      (item) => item.document.editable && item.dirty && !item.saving,
    );
    return <Widget>[
      _fileAction(
        icon: 'save',
        tooltip: '保存 (Ctrl+S)',
        onPressed: canSave
            ? () => unawaited(saveActiveLocalFile(context, ref))
            : null,
      ),
      _fileAction(
        icon: 'check',
        tooltip: '保存全部',
        onPressed: canSaveAll ? () => unawaited(_saveAll(files)) : null,
      ),
      _fileAction(
        icon: 'refresh-cw',
        tooltip: '重新载入',
        onPressed: file == null || file.saving
            ? null
            : () => unawaited(
                reloadLocalFile(context, ref, file.path, dirty: file.dirty),
              ),
      ),
      _fileAction(
        icon: 'external-link',
        tooltip: '在系统中打开',
        onPressed: file == null
            ? null
            : () => unawaited(_openSystem(file.path)),
      ),
    ];
  }

  /// 无打开文件时保留的一条动作栏，仅显示右侧按钮。
  Widget _editorActionBar(LocalFilesState files) {
    final ThemeData theme = Theme.of(context);
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: theme.colorScheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
            ),
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: _fileActions(files),
      ),
    );
  }

  Future<void> _saveAll(LocalFilesState files) async {
    for (final file in files.files) {
      if (!file.document.editable || !file.dirty || file.saving) continue;
      final bool saved = await saveLocalFile(context, ref, file.path);
      if (!saved || !mounted) return;
    }
  }

  Widget _fileAction({
    required String icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
      onPressed: onPressed,
      icon: LucideIcon(icon, size: 16),
    );
  }

  /// 纵向滚轮横向滚动文件标签，标签超出宽度时仍可访问。
  void _handleFileTabsScroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_fileTabs.hasClients) return;
    final ScrollPosition position = _fileTabs.position;
    if (position.maxScrollExtent <= 0) return;
    final double delta = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    final double target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target != position.pixels) _fileTabs.jumpTo(target);
  }

  Widget _tree(LocalFileWorkspace workspace, List<String> roots) {
    if (roots.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const LucideIcon('folder-open', size: 28),
              const SizedBox(height: AppSpacing.md),
              Text(
                _projectId == null ? '打开一个文件夹开始浏览' : '尚未关联文件夹',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                _projectId == null
                    ? '添加一个本地工作目录，开始第一个项目。'
                    : '关联本地目录后，可在此浏览项目文件。',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : _projectId == null
                    ? _addFolder
                    : _associate,
                child: Text(_projectId == null ? '添加工作目录' : '关联文件夹'),
              ),
            ],
          ),
        ),
      );
    }
    return NotemarkScrollbar(
      child: SingleChildScrollView(
        // 目录树是页面主滚动区：右侧留出滚动条间距，文件名不会被拇指压住。
        padding: const EdgeInsets.only(
          top: AppSpacing.sm,
          bottom: AppSpacing.sm,
          right: AppScrollbar.gap,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final root in roots)
              _DirectoryNode(
                key: ValueKey('$root|${_filter.text.trim()}'),
                workspace: workspace,
                path: root,
                depth: 0,
                root: true,
                revision: _revision,
                activePath: ref.watch(localFilesControllerProvider).activePath,
                filter: _filter.text,
                onOpen: (path) => _run(() async {
                  await ref
                      .read(localFilesControllerProvider.notifier)
                      .open(path);
                  if (mounted) {
                    _activateFilesTab();
                    if (MediaQuery.sizeOf(context).width < 480) {
                      setState(() => _treeVisible = false);
                    }
                  }
                }),
                onAction: (entry, action, root) =>
                    _entryAction(entry, action, root: root),
              ),
          ],
        ),
      ),
    );
  }

  Widget _editor(LocalFilesState files) {
    if (files.files.isEmpty) {
      return Column(
        children: <Widget>[
          _editorActionBar(files),
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LucideIcon('file-text', size: 36),
                  const SizedBox(height: 12),
                  const Text('选择文件开始编辑或预览'),
                  const SizedBox(height: 8),
                  Text(
                    '可将本地文件或文件夹拖入此处。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    final index = files.files.indexWhere(
      (file) => file.path == files.activePath,
    );
    return Column(
      children: [
        Container(
          // 标签条高度 = 标签高度 + 滚动条间距：横向拇指贴底绘制时，
          // 标签底边仍在拇指上方，不会被压住。
          height: AppControlHeight.tabPill + AppScrollbar.gap,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: Theme.of(context).colorScheme.onSurface.withValues(
                  alpha: Theme.of(context).brightness == Brightness.light
                      ? 0.07
                      : 0.06,
                ),
              ),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: NotemarkScrollbar(
                  controller: _fileTabs,
                  child: Listener(
                    onPointerSignal: _handleFileTabsScroll,
                    child: SingleChildScrollView(
                      controller: _fileTabs,
                      scrollDirection: Axis.horizontal,
                      // 内容底部留出滚动条间距，拇指不压住标签底边。
                      padding: const EdgeInsets.only(bottom: AppScrollbar.gap),
                      child: Row(
                        children: [
                          for (final file in files.files)
                            // 文件标签与工作台标签共用统一的扁平下划线高亮：
                            // 活动项文字/图标转主题色并加底部指示线，悬停只提亮文字。
                            NotemarkTabStripItem(
                              key: ValueKey<String>('file-tab-${file.path}'),
                              label: p.basename(file.path),
                              tooltip: file.path,
                              active: file.path == files.activePath,
                              dirty: file.dirty,
                              onTap: () => ref
                                  .read(localFilesControllerProvider.notifier)
                                  .activate(file.path),
                              closeTooltip: '关闭文件',
                              onClose: () => confirmClosingLocalFiles(
                                context,
                                ref,
                                paths: [file.path],
                                closeAfter: true,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: Row(children: _fileActions(files)),
              ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: index < 0 ? 0 : index,
            children: [
              for (final file in files.files)
                LocalFileEditor(
                  key: ValueKey(file.path),
                  file: file,
                  onOpenSystem: _openSystem,
                  active: file.path == files.activePath,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DirectoryNode extends StatefulWidget {
  const _DirectoryNode({
    super.key,
    required this.workspace,
    required this.path,
    required this.depth,
    required this.root,
    required this.revision,
    required this.activePath,
    required this.onOpen,
    required this.onAction,
    this.filter = '',
  });
  final LocalFileWorkspace workspace;
  final String path;
  final int depth, revision;
  final bool root;
  final String? activePath;

  /// 文件名过滤关键词：空串表示不过滤。
  final String filter;
  final Future<void> Function(String) onOpen;
  final Future<void> Function(LocalFileEntry, String, bool) onAction;
  @override
  State<_DirectoryNode> createState() => _DirectoryNodeState();
}

class _DirectoryNodeState extends State<_DirectoryNode> {
  late bool _expanded;
  Future<List<LocalFileEntry>>? _children;
  @override
  void initState() {
    super.initState();
    _expanded = widget.root;
    if (_expanded) _load();
  }

  void _load() {
    _children = widget.workspace.listDirectory(widget.path);
  }

  @override
  void didUpdateWidget(covariant _DirectoryNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_expanded &&
        (oldWidget.revision != widget.revision ||
            oldWidget.workspace != widget.workspace)) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _EntryRow(
        entry: LocalFileEntry(path: widget.path, directory: true),
        depth: widget.depth,
        root: widget.root,
        expanded: _expanded,
        selected: false,
        onTap: () {
          setState(() {
            _expanded = !_expanded;
            if (_expanded) _load();
          });
        },
        onAction: (action) => widget.onAction(
          LocalFileEntry(path: widget.path, directory: true),
          action,
          widget.root,
        ),
      ),
      if (_expanded)
        FutureBuilder<List<LocalFileEntry>>(
          future: _children,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: EdgeInsets.only(
                  left: AppSpacing.lg + widget.depth * AppSpacing.md,
                  right: AppSpacing.sm,
                  top: AppSpacing.xs,
                  bottom: AppSpacing.xs,
                ),
                child: Text(
                  '文件夹不存在或无法访问',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: AppTextSize.footnote,
                  ),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const LinearProgressIndicator(minHeight: 1);
            }
            final entries = snapshot.data!;
            // 有搜索词时按文件名过滤；文件夹保留以便继续展开命中项。
            final String keyword = widget.filter.trim().toLowerCase();
            final List<LocalFileEntry> shown = keyword.isEmpty
                ? entries
                : <LocalFileEntry>[
                    for (final entry in entries)
                      if (entry.directory ||
                          p
                              .basename(entry.path)
                              .toLowerCase()
                              .contains(keyword))
                        entry,
                  ];
            if (entries.isEmpty) {
              return Padding(
                padding: EdgeInsets.only(
                  left: 40 + widget.depth * AppSpacing.md,
                  bottom: AppSpacing.xs,
                ),
                child: Text(
                  '空文件夹',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final entry in shown)
                  if (entry.directory && !entry.link)
                    _DirectoryNode(
                      key: ValueKey('${entry.path}|$keyword'),
                      workspace: widget.workspace,
                      path: entry.path,
                      depth: widget.depth + 1,
                      root: false,
                      revision: widget.revision,
                      activePath: widget.activePath,
                      filter: widget.filter,
                      onOpen: widget.onOpen,
                      onAction: widget.onAction,
                    )
                  else
                    _EntryRow(
                      entry: entry,
                      depth: widget.depth + 1,
                      root: false,
                      expanded: false,
                      selected: entry.path == widget.activePath,
                      onTap: () => entry.directory
                          ? widget.onAction(entry, 'reveal', false)
                          : widget.onOpen(entry.path),
                      onAction: (action) =>
                          widget.onAction(entry, action, false),
                    ),
              ],
            );
          },
        ),
    ],
  );
}

class _EntryRow extends StatefulWidget {
  const _EntryRow({
    required this.entry,
    required this.depth,
    required this.root,
    required this.expanded,
    required this.selected,
    required this.onTap,
    required this.onAction,
  });
  final LocalFileEntry entry;
  final int depth;
  final bool root, expanded, selected;
  final VoidCallback onTap;
  final void Function(String) onAction;

  @override
  State<_EntryRow> createState() => _EntryRowState();
}

class _EntryRowState extends State<_EntryRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final LocalFileEntry entry = widget.entry;
    return FileDragSource(
      path: entry.path,
      child: NotemarkHoverRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            hoverColor: Colors.transparent,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              margin: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: 1,
              ),
              decoration: AppSelectionStyle.rowDecoration(
                context,
                selected: widget.selected,
                hovered: _hovering,
                radius: AppRadius.sm,
              ),
              child: Stack(
                children: <Widget>[
                  // 选中墨条：文件树行高紧凑，左侧竖条给出与悬停不同的形状信号。
                  if (widget.selected)
                    Positioned(
                      left: 0,
                      top: 4,
                      bottom: 4,
                      width: 3,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppSelectionStyle.indicator(context),
                            borderRadius: const BorderRadius.horizontal(
                              right: Radius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                  SizedBox(
                    height: 30,
                    child: Row(
                      children: [
                        SizedBox(width: 6 + widget.depth * 12.0),
                        SizedBox(
                          width: 16,
                          child: entry.directory && !entry.link
                              ? NotemarkChevron(
                                  expanded: widget.expanded,
                                  size: 16,
                                  color: colors.onSurfaceVariant,
                                )
                              : null,
                        ),
                        IconTheme(
                          data: IconThemeData(
                            size: 16,
                            color: colors.onSurfaceVariant,
                          ),
                          child: entry.link
                              ? const LucideIcon('folder')
                              : entry.directory
                              ? const LucideIcon('folder')
                              : LocalFileWorkspace.kindFor(entry.path) ==
                                    LocalFileKind.image
                              ? const LucideIcon('image')
                              : const LucideIcon('file-text'),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Tooltip(
                            message: entry.path,
                            child: Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ),
                        PopupMenuButton<String>(
                          tooltip: '更多操作',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 190),
                          iconSize: 14,
                          onSelected: widget.onAction,
                          itemBuilder: (context) => [
                            if (entry.directory && !entry.link) ...[
                              const PopupMenuItem(
                                value: 'newFile',
                                child: Text('新建文件'),
                              ),
                              const PopupMenuItem(
                                value: 'newDirectory',
                                child: Text('新建文件夹'),
                              ),
                              const PopupMenuDivider(),
                            ],
                            if (!entry.directory)
                              const PopupMenuItem(
                                value: 'system',
                                child: Text('在系统中打开'),
                              ),
                            const PopupMenuItem(
                              value: 'reveal',
                              child: Text('在系统文件管理器中打开'),
                            ),
                            const PopupMenuItem(
                              value: 'copy',
                              child: Text('复制路径'),
                            ),
                            const PopupMenuDivider(),
                            if (widget.root)
                              const PopupMenuItem(
                                value: 'remove',
                                child: Text('移除目录（不删除文件）'),
                              )
                            else ...[
                              const PopupMenuItem(
                                value: 'rename',
                                child: Text('重命名'),
                              ),
                              const PopupMenuItem(
                                value: 'delete',
                                child: Text('永久删除'),
                              ),
                            ],
                          ],
                          child: SizedBox(
                            width: 20,
                            height: 24,
                            child: Center(
                              child: LucideIcon(
                                'more-horizontal',
                                size: 13,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
