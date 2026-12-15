import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import '../shell/desktop_destination_menu.dart';
import '../workbench/workbench_controller.dart';
import '../shell/desktop_navigation_controller.dart';
import '../trash/trash_providers.dart';

/// 内容工作区：知识库按文件夹分层，笔记只保留单一根目录。
///
/// 知识库使用 Markdown 文档并支持多级目录；笔记同样是 Markdown，
/// 但不参与目录结构，始终在根列表中展示。
class DocumentsPage extends ConsumerStatefulWidget {
  const DocumentsPage({
    super.key,
    this.compact = false,
    this.selectedDocumentId,
    this.initialKind,
  });

  final ContentKind? initialKind;
  final bool compact;
  final String? selectedDocumentId;

  @override
  ConsumerState<DocumentsPage> createState() => _DocumentsPageState();
}

class _DocumentsPageState extends ConsumerState<DocumentsPage> {
  final TextEditingController _filter = TextEditingController();
  String _sort = 'updated';
  String? _folderId;

  /// 侧栏列表的滚动控制器：接管活动标签内容时光标定位靠它完成。
  final ScrollController _compactScroll = ScrollController();

  /// 当前活动内容在侧栏列表里的定位键。
  final GlobalKey _selectedCompactKey = GlobalKey();

  /// 已在侧栏定位过的内容 id 与是否已滚到可见。
  String? _revealTarget;
  bool _revealDone = false;

  bool get _notesMode => widget.initialKind == ContentKind.note;

  @override
  void didUpdateWidget(covariant DocumentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialKind != widget.initialKind) {
      _folderId = null;
    }
    if (oldWidget.selectedDocumentId != widget.selectedDocumentId) {
      _revealTarget = widget.selectedDocumentId;
      _revealDone = false;
    }
  }

  @override
  void dispose() {
    _filter.dispose();
    _compactScroll.dispose();
    super.dispose();
  }

  /// 让侧栏列表定位到当前活动内容：必要时切到它所在的文件夹，再把该行滚到可见。
  ///
  /// 只在列表未被搜索过滤时执行，搜索态保持用户当前的筛选结果。
  void _scheduleReveal() {
    if (!widget.compact) return;
    final String? id = widget.selectedDocumentId;
    if (id == null) {
      _revealTarget = null;
      _revealDone = false;
      return;
    }
    if (_revealTarget != id) {
      _revealTarget = id;
      _revealDone = false;
    }
    if (_revealDone) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _revealSelected(id);
    });
  }

  void _revealSelected(String id) {
    final List<ContentEntity> all =
        ref.read(documentIndexProvider).value ?? const <ContentEntity>[];
    final ContentEntity? entity = all
        .where((ContentEntity item) => item.id == id)
        .firstOrNull;
    if (entity == null) return;
    final bool matchesMode = _notesMode
        ? entity.kind == ContentKind.note
        : entity.kind == ContentKind.document ||
              entity.kind == ContentKind.todoProject;
    if (!matchesMode || _filter.text.trim().isNotEmpty) {
      _revealDone = true;
      return;
    }
    if (!_notesMode) {
      final bool currentIsFolder =
          _folderId != null &&
          all.any(
            (ContentEntity item) =>
                item.id == _folderId &&
                item.kind == ContentKind.folder &&
                !item.isDeleted,
          );
      final String? effectiveFolder = currentIsFolder ? _folderId : null;
      String? targetFolder = entity.parentId;
      final bool targetExists =
          targetFolder == null ||
          all.any(
            (ContentEntity item) =>
                item.id == targetFolder &&
                item.kind == ContentKind.folder &&
                !item.isDeleted,
          );
      if (!targetExists) targetFolder = null;
      if (targetFolder != effectiveFolder) {
        setState(() => _folderId = targetFolder);
        return; // 目录切换后下一帧再定位
      }
    }
    final BuildContext? target = _selectedCompactKey.currentContext;
    if (target == null) return;
    _revealDone = true;
    Scrollable.ensureVisible(
      target,
      alignment: 0.4,
      duration: AppMotion.of(target, AppDuration.fast),
      curve: AppDuration.easeStandard,
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<ContentEntity>> indexValue = ref.watch(
      documentIndexProvider,
    );
    final List<ContentEntity> all = indexValue.value ?? const <ContentEntity>[];
    final List<ContentEntity> folders = <ContentEntity>[
      for (final ContentEntity item in all)
        if (item.kind == ContentKind.folder && !item.isDeleted) item,
    ];
    final String? currentFolderId =
        _folderId != null && folders.any((ContentEntity f) => f.id == _folderId)
        ? _folderId
        : null;
    final ContentEntity? currentFolder = folders
        .where((ContentEntity f) => f.id == currentFolderId)
        .firstOrNull;
    final List<ContentEntity> ancestors = _folderChain(
      folders,
      currentFolderId,
    );
    final String query = _filter.text.trim().toLowerCase();

    final List<ContentEntity> documents = <ContentEntity>[
      for (final ContentEntity item in all)
        if (_notesMode
            ? item.kind == ContentKind.note
            : item.kind == ContentKind.document ||
                  item.kind == ContentKind.todoProject)
          item,
    ];
    final bool searching = query.isNotEmpty;
    final List<ContentEntity> visibleDocuments = <ContentEntity>[
      for (final ContentEntity item in documents)
        if ((searching || _notesMode || item.parentId == currentFolderId) &&
            (query.isEmpty || item.title.toLowerCase().contains(query)))
          item,
    ];
    _sortDocuments(visibleDocuments);
    final List<ContentEntity> visibleFolders =
        <ContentEntity>[
          if (!_notesMode && !searching)
            for (final ContentEntity item in folders)
              if (item.parentId == currentFolderId) item,
        ]..sort(
          (ContentEntity a, ContentEntity b) =>
              a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
    final Map<String, int> childCounts = _childCounts(folders, documents);
    final int noteCount = documents
        .where((ContentEntity item) => item.kind == ContentKind.note)
        .length;

    if (widget.compact) {
      return _compactList(
        context,
        indexValue,
        visibleFolders,
        visibleDocuments,
        documents.length,
        folders.length,
        childCounts,
        currentFolderId,
        ancestors,
        currentFolder,
      );
    }

    final bool empty = visibleFolders.isEmpty && visibleDocuments.isEmpty;
    return NotemarkPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          NotemarkPageHeader(
            title: _notesMode ? '笔记' : '知识库',
            eyebrow: '资料 · 当前数据空间',
            description: _notesMode
                ? (documents.isEmpty
                      ? '随手记录，不需要整理目录'
                      : '共 $noteCount 篇笔记 · 全部位于根目录')
                : (documents.isEmpty
                      ? '用文件夹整理 Markdown 文档'
                      : '${documents.length} 篇文档 · ${folders.length} 个文件夹'),
            actions: _headerActions(),
          ),
          if (!_notesMode) _breadcrumbs(context, ancestors, currentFolderId),
          if (!_notesMode) const SizedBox(height: AppSpacing.xs),
          _DocumentsToolbar(
            controller: _filter,
            query: query,
            sort: _sort,
            onQueryChanged: () => setState(() {}),
            onClearQuery: () {
              _filter.clear();
              setState(() {});
            },
            onSortChanged: (value) => setState(() => _sort = value),
            total: documents.length,
            visible: visibleFolders.length + visibleDocuments.length,
          ),
          const SizedBox(height: AppSpacing.md),
          Expanded(
            // 加载骨架、错误与空态按状态交叉淡入；筛选结果替换走轻量淡入，
            // 不叠放旧列表（同标题行在过渡期不会出现两份）。
            child: NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              alignment: Alignment.topCenter,
              child: KeyedSubtree(
                key: ValueKey<String>(
                  'documents-body-${indexValue.isLoading && !indexValue.hasValue
                      ? 'loading'
                      : indexValue.hasError
                      ? 'error'
                      : empty
                      ? 'empty'
                      : 'list'}',
                ),
                child: indexValue.isLoading && !indexValue.hasValue
                    ? const _DocumentsSkeleton()
                    : indexValue.hasError
                    ? NotemarkEmptyState(
                        icon: const LucideIcon('circle-alert'),
                        title: '内容加载失败',
                        message: '${indexValue.error}',
                        action: FilledButton.tonal(
                          onPressed: () =>
                              ref.invalidate(documentIndexProvider),
                          child: const Text('重试'),
                        ),
                      )
                    : empty
                    ? _emptyState(context, query, currentFolder)
                    : _ResultFade(
                        signature:
                            '$query-$_sort-${visibleFolders.length}-${visibleDocuments.length}',
                        child: _LibraryList(
                          folders: visibleFolders,
                          documents: visibleDocuments,
                          folderItemCounts: childCounts,
                          selectedDocumentId: widget.selectedDocumentId,
                          showMoveAction: !_notesMode,
                          onOpenFolder: (ContentEntity folder) =>
                              setState(() => _folderId = folder.id),
                          onOpen: _openPreview,
                          onRename: _rename,
                          onDelete: _delete,
                          onMove: _moveDocument,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _headerActions() {
    if (_notesMode) {
      return <Widget>[
        FilledButton.icon(
          onPressed: () => _createDocument(kind: ContentKind.note),
          icon: const LucideIcon('square-pen', size: 16),
          label: const Text('新建笔记'),
        ),
      ];
    }
    return <Widget>[
      _toolsMenu(),
      OutlinedButton.icon(
        onPressed: _createFolder,
        icon: const LucideIcon('folder-plus', size: 15),
        label: const Text('新建文件夹'),
      ),
      FilledButton.icon(
        onPressed: () => _createDocument(kind: ContentKind.document),
        icon: const LucideIcon('plus', size: 16),
        label: const Text('新建文档'),
      ),
    ];
  }

  Widget _emptyState(
    BuildContext context,
    String query,
    ContentEntity? currentFolder,
  ) {
    if (query.isNotEmpty) {
      return NotemarkEmptyState(
        icon: const LucideIcon('search'),
        title: '没有匹配的内容',
        message: '换个关键词，或清除搜索条件。',
        action: OutlinedButton.icon(
          onPressed: () {
            _filter.clear();
            setState(() {});
          },
          icon: const LucideIcon('filter', size: 15),
          label: const Text('清除搜索'),
        ),
      );
    }
    if (_notesMode) {
      return NotemarkEmptyState(
        icon: const LucideIcon('square-pen'),
        title: '还没有笔记',
        message: '新建一篇 Markdown 笔记，随手记录想法。',
        action: FilledButton.icon(
          onPressed: () => _createDocument(kind: ContentKind.note),
          icon: const LucideIcon('plus', size: 15),
          label: const Text('新建笔记'),
        ),
      );
    }
    return NotemarkEmptyState(
      icon: const LucideIcon('library'),
      title: currentFolder == null ? '知识库还是空的' : '这个文件夹还是空的',
      message: '用文件夹组织文档，或直接在当前目录新建一篇 Markdown 文档。',
      action: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        alignment: WrapAlignment.center,
        children: <Widget>[
          OutlinedButton.icon(
            onPressed: _createFolder,
            icon: const LucideIcon('folder-plus', size: 15),
            label: const Text('新建文件夹'),
          ),
          FilledButton.icon(
            onPressed: () => _createDocument(kind: ContentKind.document),
            icon: const LucideIcon('plus', size: 15),
            label: const Text('新建文档'),
          ),
        ],
      ),
    );
  }

  Widget _breadcrumbs(
    BuildContext context,
    List<ContentEntity> ancestors,
    String? currentFolderId,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Wrap(
      spacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        TextButton(
          onPressed: currentFolderId == null
              ? null
              : () => setState(() => _folderId = null),
          child: const Text('知识库'),
        ),
        for (final ContentEntity folder in ancestors) ...<Widget>[
          LucideIcon('chevron-right', size: 15, color: scheme.onSurfaceVariant),
          TextButton(
            onPressed: folder.id == currentFolderId
                ? null
                : () => setState(() => _folderId = folder.id),
            child: Text(
              folder.title,
              style: folder.id == currentFolderId
                  ? TextStyle(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    )
                  : null,
            ),
          ),
        ],
      ],
    );
  }

  Widget _compactList(
    BuildContext context,
    AsyncValue<List<ContentEntity>> value,
    List<ContentEntity> folders,
    List<ContentEntity> documents,
    int totalDocuments,
    int totalFolders,
    Map<String, int> childCounts,
    String? currentFolderId,
    List<ContentEntity> ancestors,
    ContentEntity? currentFolder,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final String query = _filter.text.trim();
    _scheduleReveal();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.surfaces.raised,
        border: Border(right: BorderSide(color: context.surfaces.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: AppControlHeight.tabStrip,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: SizedBox(
                      height: AppControlHeight.listSearch,
                      child: TextField(
                        controller: _filter,
                        style: theme.textTheme.bodySmall,
                        decoration: InputDecoration(
                          hintText: _notesMode ? '搜索笔记…' : '搜索知识库…',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                          ),
                          prefixIcon: const LucideIcon('search', size: 16),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 30,
                          ),
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 28,
                          ),
                          suffixIcon: _filter.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: '清空搜索',
                                  padding: EdgeInsets.zero,
                                  icon: const LucideIcon('x', size: 14),
                                  onPressed: () {
                                    _filter.clear();
                                    setState(() {});
                                  },
                                ),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                  ),
                  if (!_notesMode) _toolsMenu(),
                  PopupMenuButton<String>(
                    tooltip: _notesMode ? '新建笔记' : '新建内容',
                    icon: const LucideIcon('plus', size: 18),
                    onSelected: (String value) {
                      if (value == 'folder') {
                        _createFolder();
                      } else if (value == 'note') {
                        _createDocument(kind: ContentKind.note);
                      } else {
                        _createDocument(kind: ContentKind.document);
                      }
                    },
                    itemBuilder: (_) => <PopupMenuEntry<String>>[
                      if (_notesMode)
                        const PopupMenuItem<String>(
                          value: 'note',
                          child: Text('新建笔记'),
                        )
                      else ...<PopupMenuEntry<String>>[
                        const PopupMenuItem<String>(
                          value: 'folder',
                          child: Text('新建文件夹'),
                        ),
                        const PopupMenuItem<String>(
                          value: 'document',
                          child: Text('新建文档'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (!_notesMode) ...<Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: _breadcrumbs(context, ancestors, currentFolderId),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],

          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    query.isEmpty
                        ? (_notesMode
                              ? '共 $totalDocuments 篇'
                              : '$totalDocuments 篇 · $totalFolders 个文件夹')
                        : '${folders.length + documents.length} 条结果',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                _SortMenu(
                  value: _sort,
                  onChanged: (String value) => setState(() => _sort = value),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.outlineVariant),
          Expanded(
            // 侧栏同样按状态交叉淡入，刷新沿用旧列表时不闪骨架。
            child: NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              alignment: Alignment.topCenter,
              child: KeyedSubtree(
                key: ValueKey<String>(
                  'documents-sidebar-${value.isLoading && !value.hasValue
                      ? 'loading'
                      : value.hasError
                      ? 'error'
                      : folders.isEmpty && documents.isEmpty
                      ? 'empty'
                      : 'list'}',
                ),
                child: value.isLoading && !value.hasValue
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : value.hasError
                    ? Center(
                        child: Text('内容加载失败', style: theme.textTheme.bodySmall),
                      )
                    : folders.isEmpty && documents.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            _notesMode
                                ? (query.isEmpty ? '还没有笔记' : '没有匹配的笔记')
                                : (currentFolder == null
                                      ? '知识库还是空的'
                                      : '这个文件夹还是空的'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    : _ResultFade(
                        signature:
                            '$query-${folders.length}-${documents.length}',
                        child: NotemarkScrollbar(
                          controller: _compactScroll,
                          // 整列常驻构建，定位键不受懒加载影响，活动内容总能滚到可见。
                          child: SingleChildScrollView(
                            controller: _compactScroll,
                            // 页面主滚动区：右侧留出滚动条间距，拇指不会压住行尾操作。
                            padding: const EdgeInsets.only(
                              bottom: 12,
                              right: AppScrollbar.gap,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                for (final ContentEntity folder in folders)
                                  _CompactEntryTile(
                                    key: ValueKey<String>(
                                      'library-folder-${folder.id}',
                                    ),
                                    entity: folder,
                                    icon: const LucideIcon('folder'),
                                    title: folder.title,
                                    subtitle:
                                        '${childCounts[folder.id] ?? 0} 项',
                                    selected: false,
                                    onTap: () =>
                                        setState(() => _folderId = folder.id),
                                    onMenu: (String action) =>
                                        _handleEntryAction(folder, action),
                                  ),
                                for (final ContentEntity document in documents)
                                  _CompactEntryTile(
                                    key:
                                        document.id == widget.selectedDocumentId
                                        ? _selectedCompactKey
                                        : ValueKey<String>(
                                            'document-${document.id}',
                                          ),
                                    entity: document,
                                    icon: _iconFor(document.kind),
                                    title: document.title.isEmpty
                                        ? (_notesMode ? '未命名笔记' : '未命名文档')
                                        : document.title,
                                    subtitle: formatTimestamp(
                                      document.updatedMs,
                                    ),
                                    selected:
                                        document.id ==
                                        widget.selectedDocumentId,
                                    onTap: () => _openDocument(document),
                                    onMenu: (String action) =>
                                        _handleEntryAction(document, action),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _handleEntryAction(ContentEntity entity, String action) {
    if (action == 'rename') {
      _rename(entity);
    } else if (action == 'delete') {
      _delete(entity);
    } else if (action == 'move') {
      _moveDocument(entity);
    }
  }

  Widget _toolsMenu() => const DesktopDestinationMenu(
    parentRoute: AppRoutes.documents,
    tooltip: '知识库视图',
  );

  Future<void> _createDocument({required ContentKind kind}) async {
    try {
      final ContentEntity document = kind == ContentKind.note
          ? await ref.read(documentsProvider.notifier).createNote()
          : await ref
                .read(documentsProvider.notifier)
                .createDocument(parentId: _folderId);
      if (mounted) {
        _openDocument(document);
      }
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '新建失败：$error');
      }
    }
  }

  Future<void> _createFolder() async {
    final String? title = await _promptTitle(
      title: '新建文件夹',
      initial: '新建文件夹',
      confirmLabel: '创建',
    );
    if (title == null) {
      return;
    }
    try {
      await ref
          .read(documentsProvider.notifier)
          .createFolder(title: title, parentId: _folderId);
      if (mounted) {
        NotemarkToast.show(
          context,
          '已创建文件夹「$title」',
          tone: NotemarkTone.success,
        );
      }
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '新建文件夹失败：$error');
      }
    }
  }

  Future<void> _openPreview(ContentEntity document) async {
    final String? action = await NotemarkSideSheet.show<String>(
      context,
      title: document.title.isEmpty
          ? (_notesMode ? '未命名笔记' : '未命名文档')
          : document.title,
      subtitle:
          '${_kindLabel(document.kind)} · 修改于 ${formatTimestamp(document.updatedMs)}',
      icon: _iconFor(document.kind),
      tone: _toneFor(document.kind),
      child: _DocumentPreview(document: document),
      footer: Row(
        children: <Widget>[
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).pop('rename'),
            icon: const LucideIcon('file-plus', size: 15),
            label: const Text('重命名'),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop('open'),
            icon: const LucideIcon('external-link', size: 15),
            label: const Text('打开内容'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    if (action == 'rename') {
      await _rename(document);
    } else if (action == 'open') {
      _openDocument(document);
    }
  }

  /// 知识库文档与笔记共用编辑器路由，但导航上下文保持各自的入口。
  void _openDocument(ContentEntity document) {
    ref
        .read(desktopNavigationSectionProvider.notifier)
        .select(
          document.kind == ContentKind.note
              ? AppRoutes.notes
              : AppRoutes.documents,
        );
    context.go(AppRoutes.document(document.id));
  }

  Future<void> _rename(ContentEntity document) async {
    final String? title = await _promptTitle(
      title: '重命名${_kindLabel(document.kind)}',
      initial: document.title,
      confirmLabel: '保存',
    );
    if (title == null || title == document.title) {
      return;
    }
    await ref.read(documentsProvider.notifier).rename(document.id, title);
    if (mounted) {
      NotemarkToast.show(context, '已重命名为「$title」', tone: NotemarkTone.success);
    }
  }

  Future<void> _delete(ContentEntity document) async {
    if (document.kind == ContentKind.folder) {
      final bool confirmed = await _confirmDeleteFolder(document);
      if (!confirmed) {
        return;
      }
      await ref.read(documentsProvider.notifier).deleteFolder(document.id);
      if (mounted) {
        if (_folderId == document.id) {
          setState(() => _folderId = null);
        }
        NotemarkToast.show(context, '已删除文件夹「${document.title}」');
      }
      return;
    }
    final bool confirmed = await _confirmDelete(document);
    if (!confirmed) {
      return;
    }
    await ref.read(documentsProvider.notifier).softDelete(document.id);
    // 内容已删，指向它的标签一并关掉；否则会留下一个点开即找不到的标签。
    // 先拿到控制器：删除会让列表重建，失效的 ref 不能再去关标签。
    final WorkbenchTabsController tabs = ref.read(
      workbenchTabsProvider.notifier,
    );
    tabs.closeContentTabs(document.id);
    if (mounted) {
      NotemarkToast.show(
        context,
        '已移入回收站「${document.title.isEmpty ? '未命名文档' : document.title}」',
        actionLabel: '撤销',
        onAction: () => ref
            .read(trashControllerProvider.notifier)
            .restoreContent(document.id),
      );
    }
  }

  Future<bool> _confirmDeleteFolder(ContentEntity folder) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('trash-2', size: 22),
        title: Text('删除文件夹「${folder.title}」'),
        content: const Text('文件夹内的文档和子文件夹会移动到上一级目录，内容不会丢失。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<bool> _confirmDelete(ContentEntity document) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('trash-2', size: 22),
        title: Text('删除${_kindLabel(document.kind)}'),
        content: Text(
          '确定删除「${document.title.isEmpty ? '未命名文档' : document.title}」吗？'
          '内容会移入回收站，可在那里恢复。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _moveDocument(ContentEntity document) async {
    final List<ContentEntity> all =
        ref.read(documentIndexProvider).value ?? const <ContentEntity>[];
    final List<ContentEntity> folders = <ContentEntity>[
      for (final ContentEntity item in all)
        if (item.kind == ContentKind.folder && !item.isDeleted) item,
    ];
    folders.sort(
      (ContentEntity a, ContentEntity b) => _folderPath(
        folders: folders,
        id: a.id,
      ).compareTo(_folderPath(folders: folders, id: b.id)),
    );
    final String? target = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text('移动「${document.title}」'),
        content: SizedBox(
          width: 380,
          height: 380,
          child: NotemarkScrollbar(
            child: ListView(
              children: <Widget>[
                ListTile(
                  leading: const LucideIcon('library'),
                  title: const Text('知识库根目录'),
                  trailing: document.parentId == null ? const Text('当前') : null,
                  enabled: document.parentId != null,
                  onTap: () => Navigator.of(dialogContext).pop(''),
                ),
                for (final ContentEntity folder in folders)
                  ListTile(
                    leading: const LucideIcon('folder'),
                    title: Text(
                      _folderPath(folders: folders, id: folder.id),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: document.parentId == folder.id
                        ? const Text('当前')
                        : null,
                    enabled: document.parentId != folder.id,
                    onTap: () => Navigator.of(dialogContext).pop(folder.id),
                  ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (target == null || !mounted) {
      return;
    }
    try {
      await ref
          .read(documentsProvider.notifier)
          .moveContent(document.id, parentId: target.isEmpty ? null : target);
      if (mounted) {
        NotemarkToast.show(
          context,
          '已移动到「${target.isEmpty ? '知识库根目录' : _folderPath(folders: folders, id: target)}」',
        );
      }
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '移动失败：$error');
      }
    }
  }

  Future<String?> _promptTitle({
    required String title,
    required String initial,
    required String confirmLabel,
  }) async {
    final TextEditingController controller = TextEditingController(
      text: initial,
    );
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
    final String? value = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
          onSubmitted: (String text) => Navigator.of(dialogContext).pop(text),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    controller.dispose();
    final String trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  void _sortDocuments(List<ContentEntity> documents) {
    switch (_sort) {
      case 'title':
        documents.sort(
          (ContentEntity a, ContentEntity b) => a.title.compareTo(b.title),
        );
      case 'created':
        documents.sort(
          (ContentEntity a, ContentEntity b) =>
              b.createdMs.compareTo(a.createdMs),
        );
      default:
        documents.sort(
          (ContentEntity a, ContentEntity b) =>
              b.updatedMs.compareTo(a.updatedMs),
        );
    }
  }

  static List<ContentEntity> _folderChain(
    List<ContentEntity> folders,
    String? folderId,
  ) {
    final Map<String, ContentEntity> byId = <String, ContentEntity>{
      for (final ContentEntity folder in folders) folder.id: folder,
    };
    final List<ContentEntity> chain = <ContentEntity>[];
    ContentEntity? current = byId[folderId];
    int guard = 0;
    while (current != null && guard < 64) {
      chain.insert(0, current);
      current = byId[current.parentId];
      guard += 1;
    }
    return chain;
  }

  static Map<String, int> _childCounts(
    List<ContentEntity> folders,
    List<ContentEntity> documents,
  ) {
    final Map<String, int> counts = <String, int>{};
    for (final ContentEntity folder in folders) {
      final String? parent = folder.parentId;
      if (parent != null) counts[parent] = (counts[parent] ?? 0) + 1;
    }
    for (final ContentEntity document in documents) {
      final String? parent = document.parentId;
      if (parent != null) counts[parent] = (counts[parent] ?? 0) + 1;
    }
    return counts;
  }

  static String _folderPath({
    required List<ContentEntity> folders,
    required String id,
  }) {
    final List<ContentEntity> chain = _folderChain(folders, id);
    if (chain.isEmpty) return '知识库根目录';
    return '知识库 / ${chain.map((ContentEntity item) => item.title).join(' / ')}';
  }

  static Widget _iconFor(ContentKind kind) {
    return switch (kind) {
      ContentKind.folder => const LucideIcon('folder'),
      ContentKind.document => const LucideIcon('file-text'),
      ContentKind.note => const LucideIcon('square-pen'),
      ContentKind.todoNote => const LucideIcon('square-pen'),
      ContentKind.todoProject => const LucideIcon('list-tree'),
      ContentKind.unknown => const LucideIcon('file-plus'),
    };
  }

  static AppTone _toneFor(ContentKind kind) {
    return switch (kind) {
      ContentKind.folder => AppTone.orange,
      ContentKind.document => AppTone.blue,
      ContentKind.note => AppTone.green,
      ContentKind.todoNote => AppTone.green,
      ContentKind.todoProject => AppTone.orange,
      ContentKind.unknown => AppTone.gray,
    };
  }

  static String _kindLabel(ContentKind kind) {
    return switch (kind) {
      ContentKind.folder => '文件夹',
      ContentKind.document => '知识库',
      ContentKind.note => '笔记',
      ContentKind.todoNote => '待办笔记',
      ContentKind.todoProject => '待办清单',
      ContentKind.unknown => '内容',
    };
  }
}

/// 知识库/笔记列表：文件夹在前，文档或笔记在后。
class _LibraryList extends StatelessWidget {
  const _LibraryList({
    required this.folders,
    required this.documents,
    required this.folderItemCounts,
    required this.selectedDocumentId,
    required this.showMoveAction,
    required this.onOpenFolder,
    required this.onOpen,
    required this.onRename,
    required this.onDelete,
    required this.onMove,
  });

  final List<ContentEntity> folders;
  final List<ContentEntity> documents;
  final Map<String, int> folderItemCounts;
  final String? selectedDocumentId;
  final bool showMoveAction;
  final ValueChanged<ContentEntity> onOpenFolder;
  final ValueChanged<ContentEntity> onOpen;
  final ValueChanged<ContentEntity> onRename;
  final ValueChanged<ContentEntity> onDelete;
  final ValueChanged<ContentEntity> onMove;

  @override
  Widget build(BuildContext context) {
    return NotemarkScrollbar(
      child: ListView(
        // 滚动条位置由主题统一决定，这里只保证内容与滚动条之间留出间距。
        padding: const EdgeInsets.only(
          bottom: AppSpacing.xl,
          right: AppScrollbar.gap,
        ),
        children: <Widget>[
          NotemarkCard(
            padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.sm,
              horizontal: AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int index = 0; index < folders.length; index += 1)
                  NotemarkListRow(
                    key: ValueKey<String>(
                      'library-folder-${folders[index].id}',
                    ),
                    icon: const LucideIcon('folder'),
                    tone: AppTone.orange,
                    title: folders[index].title,
                    subtitle: '${folderItemCounts[folders[index].id] ?? 0} 项',
                    meta: '文件夹',
                    order: index,
                    showChevron: true,
                    onTap: () => onOpenFolder(folders[index]),
                    actions: <Widget>[
                      IconButton(
                        tooltip: '重命名',
                        onPressed: () => onRename(folders[index]),
                        icon: const LucideIcon('pencil', size: 15),
                      ),
                      IconButton(
                        tooltip: '删除',
                        onPressed: () => onDelete(folders[index]),
                        icon: const LucideIcon('trash-2', size: 15),
                      ),
                    ],
                  ),
                for (int index = 0; index < documents.length; index += 1)
                  NotemarkListRow(
                    key: ValueKey<String>('document-${documents[index].id}'),
                    icon: _DocumentsPageState._iconFor(documents[index].kind),
                    tone: _DocumentsPageState._toneFor(documents[index].kind),
                    title: documents[index].title.isEmpty
                        ? '未命名文档'
                        : documents[index].title,
                    subtitle:
                        '修改于 ${formatTimestamp(documents[index].updatedMs)}',
                    meta: _DocumentsPageState._kindLabel(documents[index].kind),
                    order: folders.length + index,
                    showChevron: true,
                    selected: documents[index].id == selectedDocumentId,
                    onTap: () => onOpen(documents[index]),
                    actions: <Widget>[
                      IconButton(
                        tooltip: '重命名',
                        onPressed: () => onRename(documents[index]),
                        icon: const LucideIcon('file-plus', size: 15),
                      ),
                      if (showMoveAction)
                        IconButton(
                          tooltip: '移动到文件夹',
                          onPressed: () => onMove(documents[index]),
                          icon: const LucideIcon('folder-input', size: 15),
                        ),
                      IconButton(
                        tooltip: '删除',
                        onPressed: () => onDelete(documents[index]),
                        icon: const LucideIcon('trash-2', size: 15),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 侧栏紧凑列表中的单行：文件夹或文档。
class _CompactEntryTile extends StatefulWidget {
  const _CompactEntryTile({
    super.key,
    required this.entity,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    required this.onMenu,
  });

  final ContentEntity entity;
  final Widget icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<String> onMenu;

  @override
  State<_CompactEntryTile> createState() => _CompactEntryTileState();
}

class _CompactEntryTileState extends State<_CompactEntryTile> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool isFolder = widget.entity.kind == ContentKind.folder;
    return NotemarkHoverRegion(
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
            margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: AppSelectionStyle.rowDecoration(
              context,
              selected: widget.selected,
              hovered: _hovering,
              radius: AppRadius.sm,
            ),
            child: Stack(
              children: <Widget>[
                // 选中墨条：紧凑列表行高只有 30 出头，描边之外再加一条左侧
                // 品牌色竖条，才能与悬停一眼分开。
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                  child: Row(
                    children: <Widget>[
                      IconTheme(
                        data: IconThemeData(
                          size: 16,
                          color: widget.selected
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                        child: widget.icon,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: widget.selected
                                    ? colors.primary
                                    : colors.onSurface,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              widget.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: isFolder
                            ? '文件夹操作'
                            : widget.entity.kind == ContentKind.note
                            ? '笔记操作'
                            : '文档操作',
                        icon: const LucideIcon('more-horizontal', size: 16),
                        onSelected: widget.onMenu,
                        itemBuilder: (_) => <PopupMenuEntry<String>>[
                          const PopupMenuItem<String>(
                            value: 'rename',
                            child: Text('重命名'),
                          ),
                          if (!isFolder &&
                              widget.entity.kind !=
                                  ContentKind.note) ...<PopupMenuEntry<String>>[
                            const PopupMenuDivider(),
                            const PopupMenuItem<String>(
                              value: 'move',
                              child: Text('移动到文件夹'),
                            ),
                          ],
                          const PopupMenuItem<String>(
                            value: 'delete',
                            child: Text('删除'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 工具栏：搜索框与排序，压缩到一行。
class _DocumentsToolbar extends StatelessWidget {
  const _DocumentsToolbar({
    required this.controller,
    required this.query,
    required this.sort,
    required this.onQueryChanged,
    required this.onClearQuery,
    required this.onSortChanged,
    required this.total,
    required this.visible,
  });

  final TextEditingController controller;
  final String query;
  final String sort;
  final VoidCallback onQueryChanged;
  final VoidCallback onClearQuery;
  final ValueChanged<String> onSortChanged;
  final int total;
  final int visible;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool narrow = constraints.maxWidth < 720;
        final Widget search = SizedBox(
          width: narrow ? double.infinity : 280,
          child: TextField(
            controller: controller,
            decoration: InputDecoration(
              hintText: '搜索标题…',
              prefixIcon: const LucideIcon('search', size: 16),
              isDense: true,
              suffixIcon: controller.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空',
                      onPressed: onClearQuery,
                      icon: const LucideIcon('x', size: 14),
                    ),
            ),
            onChanged: (_) => onQueryChanged(),
          ),
        );
        final Widget filters = Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '共 $total 篇',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            _SortMenu(value: sort, onChanged: onSortChanged),
          ],
        );
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              search,
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: <Widget>[
                  filters,
                  const Spacer(),
                  if (query.isNotEmpty)
                    Text(
                      '$visible 条结果',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ],
          );
        }
        return Row(
          children: <Widget>[
            search,
            const SizedBox(width: AppSpacing.md),
            filters,
            const Spacer(),
            if (query.isNotEmpty)
              Text(
                '$visible 条结果',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _SortMenu extends StatelessWidget {
  const _SortMenu({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return PopupMenuButton<String>(
      tooltip: '排序方式',
      initialValue: value,
      onSelected: onChanged,
      position: PopupMenuPosition.under,
      itemBuilder: (BuildContext context) => const <PopupMenuEntry<String>>[
        PopupMenuItem<String>(value: 'updated', child: Text('最近修改')),
        PopupMenuItem<String>(value: 'created', child: Text('最近创建')),
        PopupMenuItem<String>(value: 'title', child: Text('按标题')),
      ],
      child: Container(
        height: AppControlHeight.chip + 2,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            LucideIcon(
              'arrow-up-down',
              size: 14,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              switch (value) {
                'title' => '按标题',
                'created' => '最近创建',
                _ => '最近修改',
              },
              style: theme.textTheme.labelMedium?.copyWith(
                fontSize: AppTextSize.callout,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 详情抽屉内容：元信息、正文摘要与操作提示。
class _DocumentPreview extends StatelessWidget {
  const _DocumentPreview({required this.document});

  final ContentEntity document;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool folder = document.kind == ContentKind.folder;
    final bool note = document.kind == ContentKind.note;
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        children: <Widget>[
          Row(
            children: <Widget>[
              NotemarkPill(
                label: _DocumentsPageState._kindLabel(document.kind),
                toned: true,
              ),
              const SizedBox(width: AppSpacing.xs),
              const NotemarkPill(label: '本地'),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _MetaLine(label: '创建时间', value: formatTimestamp(document.createdMs)),
          const SizedBox(height: AppSpacing.sm),
          _MetaLine(label: '最近修改', value: formatTimestamp(document.updatedMs)),
          const SizedBox(height: AppSpacing.sm),
          _MetaLine(label: '内容标识', value: document.id, mono: true),
          const SizedBox(height: AppSpacing.xl),
          Text(
            '说明',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            note
                ? '笔记始终位于根目录，不参与知识库的文件夹层级；正文为 Markdown 格式。'
                : folder
                ? '文件夹用于组织知识库内容；删除文件夹时，其中的内容会移动到上一级目录。'
                : '文档正文为 Markdown 格式，可移动到知识库的任意文件夹；与笔记的区别是支持目录层级。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.7,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: context.surfaces.subtle,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.surfaces.line),
            ),
            child: Row(
              children: <Widget>[
                const NotemarkIconTile(
                  icon: LucideIcon('terminal'),
                  tone: AppTone.gray,
                  size: 26,
                ),
                const SizedBox(width: AppSpacing.sm + 2),
                Expanded(
                  child: Text(
                    '在列表中悬停可直接重命名或删除，不需要先打开抽屉。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({
    required this.label,
    required this.value,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 80,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: AppSelectableText(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurface,
              fontFamily: mono ? NotemarkTheme.monoFont : null,
              fontFamilyFallback: mono ? NotemarkTheme.monoFallback : null,
            ),
          ),
        ),
      ],
    );
  }
}

class _DocumentsSkeleton extends StatelessWidget {
  const _DocumentsSkeleton();

  @override
  Widget build(BuildContext context) {
    return NotemarkCard(
      padding: const EdgeInsets.symmetric(
        vertical: AppSpacing.sm,
        horizontal: AppSpacing.sm,
      ),
      child: const NotemarkSkeletonList(rows: 6),
    );
  }
}

/// 结果集变化的轻量过渡：按签名只对新结果淡入。
///
/// 这里不做旧结果叠放的交叉淡化：长列表过渡期同时挂两棵树会让同一行
/// 标题短暂出现两次，输入筛选时还会明显拖慢刷新。
class _ResultFade extends StatelessWidget {
  const _ResultFade({required this.signature, required this.child});

  final String signature;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return child;
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey<String>(signature),
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeEnter,
      builder: (BuildContext context, double value, Widget? child) =>
          Opacity(opacity: 0.4 + 0.6 * value, child: child),
      child: child,
    );
  }
}
