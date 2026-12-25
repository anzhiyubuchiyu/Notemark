import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../../app/app_text_scale.dart';
import '../../infrastructure/attachment_service.dart';
import '../../infrastructure/custom_font_service.dart';
import '../../infrastructure/document_printer.dart';
import '../../infrastructure/docx_exporter.dart';
import '../../infrastructure/external_link_launcher.dart';
import '../../infrastructure/file_manager_locator.dart';
import '../../infrastructure/markdown_attachment_bridge.dart';
import '../../infrastructure/rich_clipboard_reader.dart';
import '../../infrastructure/rich_clipboard_writer.dart';
import '../assistant/active_editor_bridge.dart';
import '../attachments/attachments_page.dart';
import '../knowledge/knowledge_providers.dart';
import '../../shared/file_drop_target.dart';
import '../../shared/tag_selector_dialog.dart';
import 'document_import_export_dialog.dart';

class DocumentEditorPage extends ConsumerStatefulWidget {
  const DocumentEditorPage({super.key, required this.documentId});

  final String documentId;

  @override
  ConsumerState<DocumentEditorPage> createState() => _DocumentEditorPageState();
}

class _DocumentEditorPageState extends ConsumerState<DocumentEditorPage> {
  NotemarkRichTextController? _rich;
  String? _richDocumentId;
  String? _richSpaceId;
  Object? _lastRichDocument;
  String? _richSource;
  late DocumentEditorController _editor;
  void Function()? _unregisterEditor;

  /// 自上次落盘以来正文是否有改动；焦点离开时据此决定是否写盘。
  bool _dirtySinceSave = false;

  /// 页面级的只读预览开关：把当前正文切成只读形态阅读，切回后继续编辑。
  /// 与恢复草稿期间的强制只读走同一套渲染与禁用规则。
  bool _readOnlyPreview = false;

  bool _showComments = false;
  bool _pickingMedia = false;
  bool _dragOverEditor = false;

  /// 批注侧栏是否走右侧内联布局。带滞回：进入用较宽阈值、退回用较窄阈值，
  /// 拖动窗口经过临界宽度时不会在「右侧栏 / 底部栏」之间来回翻转。
  bool _inlineComments = true;

  static const double _inlineCommentsEnterWidth = 640;
  static const double _inlineCommentsExitWidth = 616;

  void _commitInlineComments(double width) {
    final bool target = _inlineComments
        ? width >= _inlineCommentsExitWidth
        : width >= _inlineCommentsEnterWidth;
    if (target == _inlineComments) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && target != _inlineComments) {
        setState(() => _inlineComments = target);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _editor = ref.read(documentEditorProvider(widget.documentId).notifier);
  }

  @override
  void didUpdateWidget(covariant DocumentEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.documentId == widget.documentId) return;
    _preserveOnExit();
    _disposeRich();
    _editor = ref.read(documentEditorProvider(widget.documentId).notifier);
  }

  @override
  void dispose() {
    unawaited(_editor.preserveDraft());
    _disposeRich();
    super.dispose();
  }

  /// 切换到另一篇内容时只保留旧编辑器的恢复草稿。
  ///
  /// 正文的唯一自动落盘时机是焦点离开编辑区；换文档本身不再触发一次写库，
  /// 否则同一段输入会因为「切换」与「失焦」各写一遍。草稿保证旧内容不会丢，
  /// 回到该文档时仍可恢复。
  void _preserveOnExit() {
    unawaited(_editor.preserveDraft());
  }

  void _disposeRich() {
    _unregisterEditor?.call();
    _unregisterEditor = null;
    _rich?.removeListener(_onRichChanged);
    _rich?.dispose();
    _rich = null;
    _richDocumentId = null;
    _richSpaceId = null;
    _lastRichDocument = null;
    _richSource = null;
  }

  /// 当前焦点是否仍在富文本编辑器内。
  ///
  /// 自动保存会把 `saving/dirty` 写回 provider，页面因此重建；此时若因为
  /// 状态快照与编辑器正文的序列化结果短暂不一致而调用 `loadDocument`，
  /// 会清掉当前焦点与光标，表现为「点提示框等块后没有输入光标」。
  bool get _editorHasFocus {
    final FocusNode? focus = FocusManager.instance.primaryFocus;
    final BuildContext? target = focus?.context;
    if (target == null || !target.mounted) return false;
    return target.findAncestorWidgetOfExactType<NotemarkRichTextEditor>() !=
        null;
  }

  /// 当前是否以只读形态呈现：存在待决定的恢复草稿时强制只读，
  /// 用户手动切到只读预览时同样只读。
  bool _readOnlyOf(DocumentEditorState state) =>
      state.recoveryDraft != null || _readOnlyPreview;

  void _ensureRich(DocumentEditorState state) {
    final ContentEntity? content = state.content;
    final String? spaceId = ref
        .read(activeSpaceSessionProvider)
        .value
        ?.space
        .id;
    final bool sameDocument =
        _richDocumentId == content?.id &&
        _richSpaceId == spaceId &&
        _rich != null;
    if (content == null || (sameDocument && _richSource == state.text)) {
      return;
    }
    if (sameDocument && (state.saving || _editorHasFocus)) {
      // 编辑期间的状态刷新（自动保存、草稿队列等）不能重新解析正文：
      // 重新 loadDocument 会重建块 id、清空焦点并打断输入法组字。
      // 等保存结束且焦点离开编辑器后再接受外部正文变化。
      return;
    }
    if (!sameDocument) _disposeRich();
    RichTextDocument document;
    final String source = state.text;
    final bool looksJson =
        state.format == ContentFormats.richTextJson ||
        (source.trimLeft().startsWith('{') && source.contains('"blocks"'));
    if (looksJson) {
      try {
        document = const RichTextJsonCodec().decode(source);
      } catch (_) {
        document = const MarkdownCodec().decode(source);
      }
    } else {
      document = const MarkdownCodec().decode(source);
    }
    if (document.blocks.isEmpty) {
      document = RichTextDocument.empty();
    }
    if (sameDocument) {
      _rich!.removeListener(_onRichChanged);
      _rich!.loadDocument(document);
    } else {
      _rich = NotemarkRichTextController(document: document);
      if (spaceId != null) {
        _unregisterEditor = activeEditorBridge.register(
          spaceId: spaceId,
          contentId: content.id,
          controller: _rich!,
        );
      }
    }
    _lastRichDocument = document;
    _richSource = state.text;
    _rich!.readOnly = _readOnlyOf(state);
    _rich!.addListener(_onRichChanged);
    _richDocumentId = content.id;
    _richSpaceId = spaceId;
    if (!sameDocument) unawaited(_recordOpened(content.id, spaceId));
  }

  Future<void> _recordOpened(String contentId, String? spaceId) async {
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    final store = await ref.read(knowledgeStoreProvider.future);
    if (!mounted || _richDocumentId != contentId || _richSpaceId != spaceId) {
      return;
    }
    store?.recordOpened(contentId, now);
    ref.invalidate(knowledgeSnapshotProvider);
  }

  void _onRichChanged() {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    final RichTextDocument document = rich.document;
    if (identical(document, _lastRichDocument)) {
      return;
    }
    _lastRichDocument = document;
    _richSource = const MarkdownCodec().encode(document);
    _editor.updateContent(_richSource!, format: ContentFormats.markdown);
    // 正文不再按输入停顿落盘：只标记为待保存，真正的落盘在焦点离开编辑区时
    // （[_onEditorFocusLost]）或用户手动保存时发生。
    _dirtySinceSave = true;
    // provider 的 updateContent 已经触发页面重建；这里不再额外 setState，
    // 避免每次输入都多重建一整棵编辑器树。
  }

  /// 正文编辑区失去焦点时只写一份恢复草稿，不落正文。
  ///
  /// 正文何时落盘由保存方式决定：切换页面保存由外壳在切换标签时统一写入，
  /// 手动保存等待 Ctrl+S。失焦时写草稿仅用于意外退出时恢复。
  void _onEditorFocusLost() {
    if (!_dirtySinceSave) return;
    // 焦点已回到编辑区（例如撤销/重做重建后我们把光标重新聚焦）就不算离开。
    if (_editorHasFocus) return;
    _dirtySinceSave = false;
    unawaited(_editor.preserveDraft());
  }

  /// 输入法组字尚未提交时不能落盘：否则候选阶段的半成品会被写进正文与草稿。
  bool get _canSaveNow => _rich?.isComposing != true;

  /// 保存正文。
  ///
  /// [silent] 为真时只把正文与更新时间落盘，不重建双链、不刷新知识快照与附件
  /// 清单，编辑过程中列表与侧栏不会出现刷新。手动保存（工具栏按钮 / Ctrl+S）
  /// 与离开编辑器时才重建双链并刷新这些数据。
  ///
  /// 输入法组字期间不落盘：候选阶段的半成品写进正文与草稿会在上屏后被覆盖。
  Future<void> _save({bool silent = false}) async {
    if (!_canSaveNow) return;
    _dirtySinceSave = false;
    final bool saved = await _editor.save(
      refreshIndexes: !silent,
      silent: silent,
    );
    if (!saved || silent || !mounted) {
      return;
    }
    final store = await ref.read(knowledgeStoreProvider.future);
    await store?.rebuildLinks();
    if (!mounted) {
      return;
    }
    ref.invalidate(knowledgeSnapshotProvider);
    ref.invalidate(attachmentInventoryProvider);
  }

  Future<void> _insertInternalLink() async {
    final snapshot = await ref.read(knowledgeSnapshotProvider.future);
    final NotemarkRichTextController? rich = _rich;
    if (!mounted || snapshot == null || rich == null) return;
    final List<ContentEntity> candidates = <ContentEntity>[
      for (final ContentEntity item in snapshot.contents)
        if (item.id != widget.documentId &&
            (item.kind == ContentKind.document ||
                item.kind == ContentKind.note))
          item,
    ];
    if (candidates.isEmpty) {
      _showMessage('还没有可引用的其他文档或笔记。');
      return;
    }
    final ContentEntity? target = await showNotemarkDialog<ContentEntity>(
      context: context,
      builder: (BuildContext dialogContext) =>
          _ContentLinkPickerDialog(contents: candidates),
    );
    if (!mounted || target == null) return;
    final String title = target.title.trim().isEmpty ? '未命名内容' : target.title;
    rich.setSelection(rich.selection);
    rich.executeCommand(
      InsertTextCommand(title, link: 'notemark://documents/${target.id}'),
    );
    _showMessage('已插入双链：$title');
  }

  Future<void> _editTags() async {
    final snapshot = await ref.read(knowledgeSnapshotProvider.future);
    if (!mounted || snapshot == null) return;
    await showTagSelectorDialog(
      context,
      tags: snapshot.tags,
      selected: <String>{...?snapshot.entityTags[widget.documentId]},
      onCreateTag: _createTag,
      onChanged: (Set<String> ids) async {
        final store = await ref.read(knowledgeStoreProvider.future);
        if (!mounted || store == null) return;
        store.setTags(
          widget.documentId,
          ids,
          ref.read(appDependenciesProvider).clock.nowMs(),
        );
        ref.invalidate(knowledgeSnapshotProvider);
      },
    );
  }

  /// 标签选择器里输入新名称时落成真实标签；同名标签直接复用。
  Future<Tag> _createTag(String name) async {
    final store = await ref.read(knowledgeStoreProvider.future);
    if (store == null) throw StateError('当前没有打开的数据空间。');
    final snapshot = await ref.read(knowledgeSnapshotProvider.future);
    final Tag? existing = snapshot?.tags
        .where((Tag tag) => tag.name == name)
        .firstOrNull;
    if (existing != null) return existing;
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final Tag tag = Tag(
      id: dependencies.ids.newId(),
      name: name,
      createdMs: dependencies.clock.nowMs(),
    );
    store.saveTag(tag);
    ref.invalidate(knowledgeSnapshotProvider);
    return tag;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AsyncValue<DocumentEditorState> value = ref.watch(
      documentEditorProvider(widget.documentId),
    );
    final DocumentEditorState? state = value.value;
    final AppSettings settings =
        ref.watch(appSettingsProvider).value ?? const AppSettings();

    if (value.isLoading || (state != null && state.loading)) {
      _disposeRich();
      return const _EditorSkeleton();
    }
    if (state == null || !state.exists) {
      _disposeRich();
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: NotemarkEmptyState(
          icon: const LucideIcon('search'),
          title: '文档不存在',
          message: '该文档可能已被删除，或不属于当前数据空间。',
          action: FilledButton.icon(
            onPressed: () => context.go(AppRoutes.documents),
            icon: const LucideIcon('arrow-left'),
            label: const Text('返回文档列表'),
          ),
        ),
      );
    }

    final bool readOnly = _readOnlyOf(state);
    _ensureRich(state);
    _rich?.readOnly = readOnly;
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return const Center(child: NotemarkLoading());
    }

    final ContentEntity? content = state.content;
    // 待办附属笔记只在所属待办内维护：不提供双链、标签与图谱入口。
    final bool todoNote = content?.kind == ContentKind.todoNote;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 滞回判定：当前为右侧栏时用较窄的退出阈值，为底部栏时用较宽的进入阈值。
        _commitInlineComments(constraints.maxWidth);
        final bool inlineComments = _inlineComments;
        final Widget actions = Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (state.error != null)
              Tooltip(
                message: state.error!,
                child: Padding(
                  padding: const EdgeInsets.only(right: AppSpacing.xs),
                  child: LucideIcon(
                    'circle-alert',
                    size: 15,
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            // 只读徽标按状态淡入淡出，当前只读时提示正文不可编辑。
            NotemarkFadeSwitcher(
              duration: AppDuration.fast,
              child: KeyedSubtree(
                key: ValueKey<bool>(readOnly),
                child: readOnly
                    ? const Padding(
                        padding: EdgeInsets.only(right: AppSpacing.xs),
                        child: NotemarkPill(label: '只读', toned: true),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            if (!todoNote) ...<Widget>[
              SizedBox(
                width: 28,
                height: 28,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  tooltip: '关系图谱',
                  // 从笔记进入时带上当前内容 id，图谱直接定位到这篇笔记。
                  onPressed: () => context.go(
                    content == null
                        ? AppRoutes.noteGraph
                        : '${AppRoutes.noteGraph}?contentId=${Uri.encodeQueryComponent(content.id)}',
                  ),
                  icon: const LucideIcon('network'),
                ),
              ),
              SizedBox(
                width: 28,
                height: 28,
                child: IconButton(
                  key: const ValueKey<String>('document-insert-link-button'),
                  padding: EdgeInsets.zero,
                  tooltip: '插入双链',
                  onPressed: readOnly ? null : _insertInternalLink,
                  icon: const LucideIcon('git-branch'),
                ),
              ),
              SizedBox(
                width: 28,
                height: 28,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  tooltip: '标签',
                  onPressed: _editTags,
                  icon: const LucideIcon('tag'),
                ),
              ),
            ],
            // 批注开关从「更多操作」菜单移到工具栏：按钮本身就是当前开关状态。
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                padding: EdgeInsets.zero,
                tooltip: rich.openComments.isEmpty
                    ? '批注'
                    : '批注（${rich.openComments.length}）',
                isSelected: _showComments,
                color: _showComments ? theme.colorScheme.primary : null,
                onPressed: () => setState(() => _showComments = !_showComments),
                icon: const LucideIcon('message-square'),
              ),
            ),
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                key: const ValueKey<String>('document-save-button'),
                padding: EdgeInsets.zero,
                tooltip: '保存',
                // 保存态只由这枚按钮表达：有未保存修改时点亮主色并铺一层浅底，
                // 保存中在原位显示转圈，保存完成后回落到普通的「已同步」外观。
                // 工具栏不再另排一行「已保存 / 未保存」文字。
                isSelected: state.dirty,
                color: state.dirty ? theme.colorScheme.primary : null,
                style: state.dirty
                    ? IconButton.styleFrom(
                        backgroundColor: theme.colorScheme.primary.withValues(
                          alpha: 0.12,
                        ),
                      )
                    : null,
                onPressed: state.dirty && !state.saving && !readOnly
                    ? () => unawaited(_save())
                    : null,
                icon: state.saving
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.primary,
                        ),
                      )
                    : LucideIcon(
                        'save',
                        size: 16,
                        color: state.dirty ? theme.colorScheme.primary : null,
                      ),
              ),
            ),
            // 只读与编辑共用同一个工具栏尾位切换：图标与 tooltip 随当前形态变化。
            // 恢复草稿未决时只读是强制的，不给切换入口：按钮保持「只读」外观且不可点，
            // 避免看起来能切回编辑却切不动。
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                key: const ValueKey<String>('document-readonly-toggle'),
                padding: EdgeInsets.zero,
                tooltip: state.recoveryDraft == null && readOnly ? '编辑' : '只读',
                onPressed: state.recoveryDraft == null
                    ? () => setState(() => _readOnlyPreview = !_readOnlyPreview)
                    : null,
                icon: LucideIcon(
                  state.recoveryDraft == null && readOnly
                      ? 'square-pen'
                      : 'eye',
                ),
              ),
            ),
          ],
        );
        return ColoredBox(
          color: theme.colorScheme.surface,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (todoNote)
                Container(
                  width: double.infinity,
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.35,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.xs + 2,
                  ),
                  child: Row(
                    children: <Widget>[
                      LucideIcon(
                        'info',
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '待办笔记只保存在所属待办内，不进入知识库、标签与双链图谱。',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              // 草稿恢复提示按高度展开，确认或放弃后收起。
              NotemarkAnimatedExpand(
                expanded: state.recoveryDraft != null,
                child: MaterialBanner(
                  content: const Text('发现此窗口未保存的草稿'),
                  actions: <Widget>[
                    TextButton(
                      onPressed: () async {
                        try {
                          await _editor.discardDraft();
                        } catch (error) {
                          _showMessage('放弃草稿失败：$error');
                        }
                      },
                      child: const Text('放弃草稿'),
                    ),
                    TextButton(
                      onPressed: () {
                        _editor.restoreDraft();
                        // 恢复草稿算一次未落盘的修改：等焦点离开时写盘，
                        // 与正常输入走同一条路径。
                        _dirtySinceSave = true;
                        _showMessage('已恢复此窗口的输入草稿');
                      },
                      child: const Text('确认恢复'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: NotemarkFileDropTarget(
                        // 只读时不接收拖入：此时导入附件会写入不可编辑的正文。
                        enabled: !readOnly,
                        onDragEntered: (_) =>
                            setState(() => _dragOverEditor = true),
                        onDragExited: () =>
                            setState(() => _dragOverEditor = false),
                        onDragDone: (details) {
                          setState(() => _dragOverEditor = false);
                          unawaited(
                            _handleDroppedFiles(<String>[
                              for (final file in details.files) file.path,
                            ]),
                          );
                        },
                        child: Stack(
                          children: <Widget>[
                            // 编辑器正文按「正文字体大小」渲染，树内复位文字缩放，
                            // 避免非正文字号把正文二次放大。
                            AppBodyTextScale(
                              child: NotemarkRichTextEditor(
                                controller: rich,
                                readOnly: readOnly,
                                toolbarTrailing: actions,
                                // 页面级动作：导入导出（导入与三种导出收在
                                // 同一个对话框里）、重命名、打印、复制整篇（Markdown）、
                                // 复制为 HTML；批注开关在工具栏右侧图标里，不进菜单。
                                // 只读时只留纯读取的打印与两种复制：导入会写入正文，
                                // 重命名会改标题，两项只在可编辑时提供。
                                toolbarMenuBuilder: (_) =>
                                    <PopupMenuEntry<String>>[
                                      if (!readOnly) ...const <
                                        PopupMenuEntry<String>
                                      >[
                                        PopupMenuItem<String>(
                                          value: 'io',
                                          child: Text('导入导出'),
                                        ),
                                        PopupMenuItem<String>(
                                          value: 'rename',
                                          child: Text('重命名'),
                                        ),
                                      ],
                                      const PopupMenuItem<String>(
                                        value: 'print',
                                        child: Text('打印'),
                                      ),
                                      const PopupMenuItem<String>(
                                        value: 'markdown',
                                        child: Text('复制整篇'),
                                      ),
                                      const PopupMenuItem<String>(
                                        value: 'html',
                                        child: Text('复制为 HTML'),
                                      ),
                                    ],
                                onToolbarMenuSelected: (String value) {
                                  switch (value) {
                                    case 'io':
                                      _openImportExport(content);
                                    case 'rename':
                                      _rename();
                                    case 'print':
                                      _printDocument(content);
                                    case 'markdown':
                                      _copyMarkdown();
                                    case 'html':
                                      _copyHtml();
                                  }
                                },
                                onSave: readOnly
                                    ? null
                                    : () => unawaited(_save()),
                                // 焦点离开编辑区时落盘：输入期间不再按停顿写库。
                                onFocusLost: _onEditorFocusLost,
                                onImportMediaPaths: _importPaths,
                                onOpenFile: (String path) async {
                                  if (path.startsWith('notemark://')) {
                                    final Uri uri = Uri.parse(path);
                                    final String id = uri.pathSegments.isEmpty
                                        ? ''
                                        : uri.pathSegments.last;
                                    if (id.isNotEmpty && mounted) {
                                      context.go(AppRoutes.document(id));
                                    }
                                    return;
                                  }
                                  try {
                                    if (path.startsWith('http://') ||
                                        path.startsWith('https://')) {
                                      await ExternalLinkLauncher().open(
                                        Uri.parse(path),
                                      );
                                    } else {
                                      // 本地文件默认在文件管理器中定位并选中，
                                      // 不直接运行文件本身。
                                      await revealInFileManager(path);
                                    }
                                  } catch (_) {}
                                },
                                onReadRichClipboard: _readRichClipboard,
                                onWriteRichClipboard:
                                    (String html, String text) =>
                                        const RichClipboardWriter().write(
                                          html: html,
                                          text: text,
                                        ),
                                onPickImage: _pickImage,
                                onPickFile: _pickFile,
                                placeholder: '开始记录…',
                                textStyle: TextStyle(
                                  fontFamily: CustomFontService.instance.family,
                                  fontSize: settings.bodyFontSize,
                                  height: 1.7,
                                ),
                              ),
                            ),
                            if (_dragOverEditor)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.primary
                                          .withValues(alpha: 0.06),
                                      border: Border.all(
                                        color: theme.colorScheme.primary,
                                        width: 1.2,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (_showComments && inlineComments)
                      _CommentSidebarReveal(
                        visible: _showComments && inlineComments,
                        child: NotemarkCommentSidebar(
                          controller: rich,
                          onAddComment: readOnly
                              ? null
                              : () => unawaited(
                                  showNotemarkCommentComposer(context, rich),
                                ),
                        ),
                      ),
                  ],
                ),
              ),
              if (!inlineComments)
                _CommentSidebarReveal(
                  visible: _showComments && !inlineComments,
                  vertical: true,
                  child: SizedBox(
                    height: 220,
                    child: NotemarkCommentSidebar(
                      controller: rich,
                      onAddComment: readOnly
                          ? null
                          : () => unawaited(
                              showNotemarkCommentComposer(context, rich),
                            ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  String? get _attachmentsRoot {
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    return space == null
        ? null
        : ref.read(appDependenciesProvider).paths.attachmentsDir(space.id);
  }

  Future<void> _printDocument(ContentEntity? content) async {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    try {
      await const DocumentPrinter().printDocument(
        title: content?.title ?? '未命名文档',
        body: rich.document.plainText,
        richDocument: rich.document,
        attachmentsRoot: _attachmentsRoot,
      );
    } catch (error) {
      _showMessage('打印失败：$error');
    }
  }

  Future<void> _exportPdf(ContentEntity? content) async {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    final String title = content?.title ?? '未命名文档';
    try {
      final FileSaveLocation? location = await getSaveLocation(
        suggestedName: '$title.pdf',
      );
      if (location == null) {
        return;
      }
      await const DocumentPrinter().exportPdf(
        title: title,
        body: rich.document.plainText,
        richDocument: rich.document,
        attachmentsRoot: _attachmentsRoot,
        targetPath: location.path,
      );
      _showMessage('已导出到 ${location.path}');
    } catch (error) {
      _showMessage('导出失败：$error');
    }
  }

  Future<void> _exportDocx(ContentEntity? content) async {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    final String title = content?.title ?? '未命名文档';
    try {
      final FileSaveLocation? location = await getSaveLocation(
        suggestedName: '${_safeFileName(title)}.docx',
      );
      if (location == null) {
        return;
      }
      await const DocumentDocxExporter().exportDocx(
        title: title,
        body: rich.document.plainText,
        richDocument: rich.document,
        attachmentsRoot: _attachmentsRoot,
        targetPath: location.path,
      );
      _showMessage('已导出到 ${location.path}');
    } catch (error) {
      _showMessage('导出失败：$error');
    }
  }

  bool _isImportTarget(
    NotemarkRichTextController? rich,
    SpaceSessionHandle? session,
  ) =>
      mounted &&
      rich != null &&
      session != null &&
      identical(_rich, rich) &&
      !rich.readOnly &&
      _richDocumentId == widget.documentId &&
      identical(ref.read(activeSpaceSessionProvider).value, session);

  /// 打开「导入导出」对话框：导入 Markdown，或导出为 Markdown / PDF / DOCX。
  Future<void> _openImportExport(ContentEntity? content) async {
    final DocumentImportExportAction? action =
        await showNotemarkDialog<DocumentImportExportAction>(
          context: context,
          builder: (BuildContext context) => const DocumentImportExportDialog(),
        );
    if (!mounted || action == null) return;
    switch (action) {
      case DocumentImportExportAction.importMarkdown:
        await _importMarkdown();
      case DocumentImportExportAction.exportMarkdown:
        await _exportMarkdown(content);
      case DocumentImportExportAction.exportPdf:
        await _exportPdf(content);
      case DocumentImportExportAction.exportDocx:
        await _exportDocx(content);
    }
  }

  Future<void> _importMarkdown() async {
    final rich = _rich;
    final session = ref.read(activeSpaceSessionProvider).value;
    if (!_isImportTarget(rich, session)) return;
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Markdown',
            extensions: ['md', 'markdown', 'mdown'],
          ),
        ],
      );
      if (file == null || !_isImportTarget(rich, session)) return;
      final source = await file.readAsString();
      if (!_isImportTarget(rich, session)) return;
      final directory = ref
          .read(appDependenciesProvider)
          .paths
          .attachmentsDir(session!.space.id);
      final document = await const MarkdownAttachmentBridge().importIntoSpace(
        const MarkdownCodec().decode(source),
        file.path,
        attachmentsDir: directory,
        files: session.files,
        entityId: widget.documentId,
      );
      if (!_isImportTarget(rich, session)) return;
      rich!.loadDocument(document);
      ref.invalidate(attachmentInventoryProvider);
      _showMessage('已导入 ${file.name}');
    } catch (error) {
      _showMessage('导入失败：$error');
    }
  }

  Future<void> _exportMarkdown(ContentEntity? content) async {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    final document = rich.document;
    final String title = content?.title ?? '未命名文档';
    try {
      const XTypeGroup markdownType = XTypeGroup(
        label: 'Markdown',
        extensions: <String>['md', 'markdown'],
      );
      final FileSaveLocation? location = await getSaveLocation(
        suggestedName: '${_safeFileName(title)}.md',
        acceptedTypeGroups: <XTypeGroup>[markdownType],
      );
      if (location == null) {
        return;
      }
      await File(location.path).writeAsString(
        const MarkdownCodec().encode(
          await const MarkdownAttachmentBridge().prepareForExport(
            document,
            location.path,
          ),
        ),
        flush: true,
      );
      _showMessage('已导出到 ${location.path}');
    } catch (error) {
      _showMessage('导出失败：$error');
    }
  }

  String _safeFileName(String name) {
    final String sanitized = name
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    return sanitized.isEmpty ? '未命名文档' : sanitized;
  }

  Future<MediaSelection?> _pickImage() => _pickAndImport(
    label: '图片',
    extensions: <String>['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg'],
  );

  Future<MediaSelection?> _pickFile() =>
      _pickAndImport(label: '文件', extensions: const <String>[]);

  Future<MediaSelection?> _pickAndImport({
    required String label,
    required List<String> extensions,
  }) async {
    final rich = _rich;
    final session = ref.read(activeSpaceSessionProvider).value;
    if (_pickingMedia || !_isImportTarget(rich, session)) return null;
    _pickingMedia = true;
    try {
      final file = await openFile(
        acceptedTypeGroups: extensions.isEmpty
            ? const []
            : [XTypeGroup(label: label, extensions: extensions)],
      );
      if (file == null || !_isImportTarget(rich, session)) return null;
      return await _importPath(file.path, rich: rich!, session: session!);
    } catch (error) {
      _showMessage('导入附件失败：$error');
      return null;
    } finally {
      _pickingMedia = false;
    }
  }

  Future<MediaSelection?> _importPath(
    String path, {
    required NotemarkRichTextController rich,
    required SpaceSessionHandle session,
  }) async {
    if (!_isImportTarget(rich, session)) return null;
    final directory = ref
        .read(appDependenciesProvider)
        .paths
        .attachmentsDir(session.space.id);
    final attachment = await const AttachmentService().importFile(
      sourcePath: path,
      attachmentsDir: directory,
      files: session.files,
      entityId: widget.documentId,
    );
    if (!_isImportTarget(rich, session) || attachment.localPath == null) {
      return null;
    }
    ref.invalidate(attachmentInventoryProvider);
    return MediaSelection(
      source: attachment.localPath!,
      name: attachment.name,
      mimeType: attachment.mimeType,
    );
  }

  /// 批量导入始终绑定开始时的空间与文档，切换后停止。
  Future<List<MediaSelection>> _importPaths(List<String> paths) async {
    final rich = _rich;
    final session = ref.read(activeSpaceSessionProvider).value;
    if (!_isImportTarget(rich, session)) return [];
    final imported = <MediaSelection>[];
    for (final path in paths) {
      if (!_isImportTarget(rich, session)) return [];
      try {
        final selection = await _importPath(
          path,
          rich: rich!,
          session: session!,
        );
        if (selection != null) imported.add(selection);
      } catch (error) {
        _showMessage('导入附件失败：$error');
      }
    }
    return _isImportTarget(rich, session) ? imported : [];
  }

  Future<void> _handleDroppedFiles(List<String> paths) async {
    final rich = _rich;
    final session = ref.read(activeSpaceSessionProvider).value;
    if (paths.isEmpty || !_isImportTarget(rich, session)) return;
    final imported = await _importPaths(paths);
    if (!_isImportTarget(rich, session) || imported.isEmpty) return;
    for (final selection in imported) {
      final source = selection.source.trim();
      if (source.isEmpty) continue;
      if (selection.mimeType?.startsWith('image/') == true ||
          _looksLikeImage(source)) {
        rich!.insertImage(source: source, alt: selection.name);
      } else {
        rich!.insertFile(
          name: selection.name ?? source,
          path: source,
          mimeType: selection.mimeType,
        );
      }
    }
    _showMessage('已插入 ${imported.length} 个附件');
  }

  bool _looksLikeImage(String path) {
    final String normalized = path.toLowerCase().split('?').first;
    return normalized.endsWith('.png') ||
        normalized.endsWith('.jpg') ||
        normalized.endsWith('.jpeg') ||
        normalized.endsWith('.gif') ||
        normalized.endsWith('.webp') ||
        normalized.endsWith('.bmp') ||
        normalized.endsWith('.svg');
  }

  Future<RichClipboardData?> _readRichClipboard() async {
    final rich = _rich;
    final session = ref.read(activeSpaceSessionProvider).value;
    if (!_isImportTarget(rich, session)) return null;
    final directory = ref
        .read(appDependenciesProvider)
        .paths
        .attachmentsDir(session!.space.id);
    try {
      final data = await RichClipboardReader(
        importImage: (bytes) async {
          if (!_isImportTarget(rich, session)) return null;
          final attachment = await const AttachmentService().importBytes(
            bytes: bytes,
            name: '截图.png',
            attachmentsDir: directory,
            files: session.files,
            entityId: widget.documentId,
          );
          if (!_isImportTarget(rich, session)) return null;
          ref.invalidate(attachmentInventoryProvider);
          return attachment.localPath;
        },
      ).read();
      return _isImportTarget(rich, session) ? data : null;
    } catch (error) {
      _showMessage('读取剪贴板失败：$error');
      return null;
    }
  }

  /// 复制整篇文档为 Markdown 源码：粘贴到其它 Markdown 编辑器可直接识别。
  Future<void> _copyMarkdown() async {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: rich.toMarkdown()));
    _showMessage('已复制整篇 Markdown');
  }

  Future<void> _copyHtml() async {
    final NotemarkRichTextController? rich = _rich;
    if (rich == null) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: rich.toHtml()));
    _showMessage('已复制为 HTML');
  }

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _rename() async {
    final DocumentEditorState? state = ref
        .read(documentEditorProvider(widget.documentId))
        .value;
    final ContentEntity? content = state?.content;
    if (content == null) {
      return;
    }
    final TextEditingController controller = TextEditingController(
      text: content.title,
    );
    final String? title = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名文档'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '文档标题'),
          onSubmitted: (String value) => Navigator.of(context).pop(value),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    final String trimmed = title?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      await _editor.rename(trimmed);
    }
  }
}

/// 插入双链时的内容选择器：按标题筛选文档与笔记。
class _ContentLinkPickerDialog extends StatefulWidget {
  const _ContentLinkPickerDialog({required this.contents});

  final List<ContentEntity> contents;

  @override
  State<_ContentLinkPickerDialog> createState() =>
      _ContentLinkPickerDialogState();
}

class _ContentLinkPickerDialogState extends State<_ContentLinkPickerDialog> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String query = _search.text.trim().toLowerCase();
    final List<ContentEntity> filtered = <ContentEntity>[
      for (final ContentEntity item in widget.contents)
        if (query.isEmpty || item.title.toLowerCase().contains(query)) item,
    ];
    return AlertDialog(
      title: const Text('插入双链'),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(
          children: <Widget>[
            TextField(
              controller: _search,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '搜索要引用的文档或笔记…',
                prefixIcon: LucideIcon('search', size: 16),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.sm),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('没有匹配内容'))
                  : NotemarkScrollbar(
                      child: ListView.builder(
                        // 内容右侧留出滚动条间距，拇指不压住行尾操作。
                        padding: const EdgeInsets.only(right: AppScrollbar.gap),
                        itemCount: filtered.length,
                        itemBuilder: (BuildContext context, int index) {
                          final ContentEntity item = filtered[index];
                          return ListTile(
                            leading: _kindIcon(item.kind),
                            title: Text(
                              item.title.trim().isEmpty ? '未命名内容' : item.title,
                            ),
                            subtitle: Text(
                              item.kind == ContentKind.note ? '笔记' : '知识库',
                            ),
                            onTap: () => Navigator.of(context).pop(item),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

Widget _kindIcon(ContentKind kind) {
  return switch (kind) {
    ContentKind.note => const LucideIcon('square-pen', size: 16),
    ContentKind.todoNote => const LucideIcon('square-pen', size: 16),
    ContentKind.folder => const LucideIcon('folder', size: 16),
    ContentKind.todoProject => const LucideIcon('list-tree', size: 16),
    ContentKind.document => const LucideIcon('file-text', size: 16),
    ContentKind.unknown => const LucideIcon('file-plus', size: 16),
  };
}

/// 加载骨架：与真实编辑器相同的版式，避免内容出现时跳动。
class _EditorSkeleton extends StatelessWidget {
  const _EditorSkeleton();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xxxl,
        AppSpacing.lg,
        AppSpacing.xxxl,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const NotemarkSkeleton(
                width: 76,
                height: 32,
                radius: AppRadius.pill,
              ),
              const SizedBox(width: AppSpacing.md),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    NotemarkSkeleton(width: 220, height: 16),
                    SizedBox(height: AppSpacing.sm),
                    NotemarkSkeleton(width: 300, height: 10),
                  ],
                ),
              ),
              const NotemarkSkeleton(
                width: 64,
                height: 32,
                radius: AppRadius.pill,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: context.surfaces.raised,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Theme.of(context).brightness == Brightness.light
                    ? Border.all(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.06),
                      )
                    : null,
              ),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.xl,
                AppSpacing.xxl,
                AppSpacing.md,
              ),
              child: NotemarkSkeletonGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const NotemarkSkeleton(width: 280, height: 22),
                    const SizedBox(height: AppSpacing.lg),
                    for (int index = 0; index < 7; index += 1) ...<Widget>[
                      NotemarkSkeleton(
                        width: index % 3 == 2 ? 420 : 620,
                        height: 11,
                      ),
                      const SizedBox(height: AppSpacing.md),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 批注侧栏显隐：尺寸过渡 + 淡入淡出，隐藏后子件从树上移除。
///
/// 宽度（内联）与高度（窄窗口底部）共用一套实现；
/// 减少动态效果时只做淡入淡出，不做尺寸过渡。
class _CommentSidebarReveal extends StatelessWidget {
  const _CommentSidebarReveal({
    required this.visible,
    required this.child,
    this.vertical = false,
  });

  final bool visible;
  final Widget child;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final Widget faded = NotemarkFadeSwitcher(
      duration: AppDuration.fast,
      alignment: Alignment.topLeft,
      child: visible ? child : const SizedBox.shrink(),
    );
    if (AppMotion.reduced(context)) {
      return faded;
    }
    return AnimatedSize(
      duration: AppMotion.of(context, AppDuration.normal),
      curve: AppDuration.easeStandard,
      alignment: vertical ? Alignment.topLeft : Alignment.centerLeft,
      child: faded,
    );
  }
}
