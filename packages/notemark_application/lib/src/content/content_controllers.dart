import 'package:riverpod/riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

import '../providers.dart';

// ── 文档列表 ────────────────────────────────────────────────────────────────

class DocumentsController extends AsyncNotifier<List<ContentEntity>> {
  @override
  Future<List<ContentEntity>> build() async {
    // 文档列表只是全量内容索引的一个子集：复用索引，避免每个页面再单独
    // 对 content_rows 做一次全量分页扫描。
    final List<ContentEntity> contents = await ref.watch(
      documentIndexProvider.future,
    );
    return <ContentEntity>[
      for (final ContentEntity item in contents)
        if (item.kind == ContentKind.document) item,
    ];
  }

  Future<ContentEntity> createDocument({
    String title = '未命名文档',
    String? parentId,
  }) async {
    return _create(ContentKind.document, title, parentId: parentId);
  }

  Future<ContentEntity> createNote({String title = '未命名笔记'}) async {
    return _create(ContentKind.note, title);
  }

  Future<ContentEntity> _create(
    ContentKind kind,
    String title, {
    String? parentId,
  }) async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      throw const SpaceFailure('no_active_space', '当前没有激活的数据空间');
    }
    if (parentId != null) {
      final ContentEntity? parent = await session.content.findById(parentId);
      if (parent == null ||
          parent.isDeleted ||
          parent.kind != ContentKind.folder) {
        throw ArgumentError('目标文件夹不存在。');
      }
    }
    final int now = dependencies.clock.nowMs();
    final ContentEntity entity = ContentEntity(
      id: dependencies.ids.newId(),
      kind: kind,
      title: title,
      parentId: parentId,
      createdMs: now,
      updatedMs: now,
    );
    final ContentEntity created = await session.content.insert(
      entity,
      body: ContentBody(
        contentId: entity.id,
        body: '',
        format: ContentFormats.markdown,
        updatedMs: now,
      ),
    );
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
    return created;
  }

  Future<void> rename(String id, String title) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    final ContentEntity? existing = await session?.content.findById(id);
    if (session == null || existing == null) {
      return;
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.content.update(
      existing.copyWith(title: title, updatedMs: now),
    );
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
  }

  Future<void> softDelete(String id) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return;
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.content.softDelete(id, deletedAtMs: now);
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
  }

  /// 在知识库中新建文件夹；文件夹只属于知识库，笔记不参与目录。
  Future<ContentEntity> createFolder({
    String title = '新建文件夹',
    String? parentId,
  }) async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      throw const SpaceFailure('no_active_space', '当前没有激活的数据空间');
    }
    final List<ContentEntity> contents = await session.content.list();
    if (parentId != null &&
        !contents.any(
          (ContentEntity item) =>
              item.id == parentId && item.kind == ContentKind.folder,
        )) {
      throw ArgumentError('目标文件夹不存在。');
    }
    final String trimmed = title.trim();
    if (trimmed.isEmpty) throw ArgumentError('文件夹名称不能为空。');
    final bool duplicated = contents.any(
      (ContentEntity item) =>
          item.kind == ContentKind.folder &&
          item.parentId == parentId &&
          item.title == trimmed,
    );
    if (duplicated) throw ArgumentError('同一位置已存在同名文件夹。');
    final int now = dependencies.clock.nowMs();
    final ContentEntity folder = ContentEntity(
      id: dependencies.ids.newId(),
      kind: ContentKind.folder,
      title: trimmed,
      parentId: parentId,
      createdMs: now,
      updatedMs: now,
    );
    final ContentEntity created = await session.content.insert(folder);
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
    return created;
  }

  /// 删除文件夹时把直接子项移动到其父级，避免内容随之丢失。
  Future<void> deleteFolder(String id) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return;
    }
    final List<ContentEntity> contents = await session.content.list();
    final ContentEntity? folder = contents
        .where(
          (ContentEntity item) =>
              item.id == id && item.kind == ContentKind.folder,
        )
        .firstOrNull;
    if (folder == null) {
      return;
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    for (final ContentEntity child in contents.where(
      (ContentEntity item) => item.parentId == id,
    )) {
      await session.content.update(
        child.copyWith(
          parentId: folder.parentId,
          clearParent: folder.parentId == null,
          updatedMs: now,
        ),
      );
    }
    await session.content.softDelete(id, deletedAtMs: now);
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
  }

  /// 把文档移动到知识库的指定目录；笔记不参与目录。
  Future<void> moveContent(String id, {String? parentId}) async {
    final SpaceSessionHandle? session = await ref.read(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return;
    }
    final ContentEntity? existing = await session.content.findById(id);
    if (existing == null || existing.isDeleted) {
      return;
    }
    if (existing.kind == ContentKind.folder) {
      throw ArgumentError('文件夹不支持移动。');
    }
    if (existing.kind == ContentKind.note && parentId != null) {
      throw ArgumentError('笔记不参与目录。');
    }
    if (parentId != null) {
      final ContentEntity? parent = await session.content.findById(parentId);
      if (parent == null ||
          parent.isDeleted ||
          parent.kind != ContentKind.folder) {
        throw ArgumentError('目标文件夹不存在。');
      }
    }
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    await session.content.update(
      existing.copyWith(
        parentId: parentId,
        clearParent: parentId == null,
        updatedMs: now,
      ),
    );
    ref.invalidateSelf();
    ref.invalidate(documentIndexProvider);
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
  }
}

final AsyncNotifierProvider<DocumentsController, List<ContentEntity>>
documentsProvider =
    AsyncNotifierProvider<DocumentsController, List<ContentEntity>>(
      DocumentsController.new,
    );

/// 全量内容索引（文档 + 笔记 + 白板 + 导图），供搜索与工作台统计使用。
final FutureProvider<List<ContentEntity>> documentIndexProvider =
    FutureProvider<List<ContentEntity>>((Ref ref) async {
      final SpaceSessionHandle? session = await ref.watch(
        activeSpaceSessionProvider.future,
      );
      if (session == null) {
        return const <ContentEntity>[];
      }
      // 待办附属笔记不在知识库内容索引中：它们只随所属待办维护。
      final List<ContentEntity> contents = await _listAllContent(
        session.content,
      );
      return <ContentEntity>[
        for (final ContentEntity item in contents)
          if (item.kind != ContentKind.todoNote) item,
      ];
    });

Future<List<ContentEntity>> _listAllContent(
  ContentRepository repository, {
  ContentKind? kind,
}) async {
  const int pageSize = 500;
  final List<ContentEntity> contents = <ContentEntity>[];
  while (true) {
    final List<ContentEntity> page = await repository.list(
      kind: kind,
      limit: pageSize,
      offset: contents.length,
    );
    contents.addAll(page);
    if (page.length < pageSize) {
      return contents;
    }
  }
}

// ── 编辑器 ──────────────────────────────────────────────────────────────────

/// 未保存正文的恢复快照，按数据空间和内容 ID 隔离。
class DocumentDraft {
  const DocumentDraft({
    required this.spaceId,
    required this.contentId,
    required this.text,
    required this.format,
    required this.baseSavedMs,
    required this.updatedMs,
  });

  final String spaceId;
  final String contentId;
  final String text;
  final String format;
  final int baseSavedMs;
  final int updatedMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'contentId': contentId,
    'text': text,
    'format': format,
    'baseSavedMs': baseSavedMs,
    'updatedMs': updatedMs,
  };

  factory DocumentDraft.fromJson(Map<String, dynamic> json) => DocumentDraft(
    spaceId: json['spaceId'] as String,
    contentId: json['contentId'] as String,
    text: json['text'] as String,
    format: json['format'] as String,
    baseSavedMs: json['baseSavedMs'] as int,
    updatedMs: json['updatedMs'] as int,
  );
}

abstract interface class DocumentDraftStore {
  Future<DocumentDraft?> read(String spaceId, String contentId);
  Future<void> write(DocumentDraft draft);
  Future<void> remove(String spaceId, String contentId);
}

class MemoryDocumentDraftStore implements DocumentDraftStore {
  final Map<(String, String), DocumentDraft> _drafts =
      <(String, String), DocumentDraft>{};

  @override
  Future<DocumentDraft?> read(String spaceId, String contentId) async =>
      _drafts[(spaceId, contentId)];

  @override
  Future<void> write(DocumentDraft draft) async {
    _drafts[(draft.spaceId, draft.contentId)] = draft;
  }

  @override
  Future<void> remove(String spaceId, String contentId) async {
    _drafts.remove((spaceId, contentId));
  }
}

final Provider<DocumentDraftStore> documentDraftStoreProvider =
    Provider<DocumentDraftStore>((Ref ref) => MemoryDocumentDraftStore());

class DocumentEditorState {
  const DocumentEditorState({
    this.content,
    this.text = '',
    this.loading = true,
    this.saving = false,
    this.dirty = false,
    this.lastSavedMs = 0,
    this.format = ContentFormats.markdown,
    this.error,
    this.recoveryDraft,
  });

  final ContentEntity? content;
  final String text;
  final bool loading;
  final bool saving;
  final bool dirty;
  final int lastSavedMs;
  final String format;
  final String? error;
  final DocumentDraft? recoveryDraft;

  bool get exists => content != null;

  DocumentEditorState copyWith({
    ContentEntity? content,
    String? text,
    bool? loading,
    bool? saving,
    bool? dirty,
    int? lastSavedMs,
    String? format,
    String? error,
    bool clearError = false,
    DocumentDraft? recoveryDraft,
    bool clearRecoveryDraft = false,
  }) {
    return DocumentEditorState(
      content: content ?? this.content,
      text: text ?? this.text,
      loading: loading ?? this.loading,
      saving: saving ?? this.saving,
      dirty: dirty ?? this.dirty,
      lastSavedMs: lastSavedMs ?? this.lastSavedMs,
      format: format ?? this.format,
      error: clearError ? null : (error ?? this.error),
      recoveryDraft: clearRecoveryDraft
          ? null
          : (recoveryDraft ?? this.recoveryDraft),
    );
  }
}

class DocumentEditorController extends AsyncNotifier<DocumentEditorState> {
  DocumentEditorController(this.documentId);

  final String documentId;
  SpaceSessionHandle? _session;
  late DocumentDraftStore _draftStore;
  Future<void> _draftWrites = Future<void>.value();
  Future<bool>? _saveFuture;
  bool _draftFailed = false;

  /// 保存完成后是否刷新内容索引与文档列表。
  ///
  /// 编辑器自动保存走静默路径，只落盘正文与更新时间；
  /// 手动保存与离开编辑器时才刷新列表，避免编辑过程中列表闪动。
  bool _refreshIndexesRequested = false;
  String _savedText = '';
  String _savedFormat = ContentFormats.markdown;
  int _generation = 0;

  @override
  Future<DocumentEditorState> build() async {
    final int generation = ++_generation;
    _session = null;
    _saveFuture = null;
    _draftFailed = false;
    _refreshIndexesRequested = false;
    final DocumentDraftStore store = ref.watch(documentDraftStoreProvider);
    _draftStore = store;
    final SpaceSessionHandle? session = await ref.watch(
      activeSpaceSessionProvider.future,
    );
    if (session == null) {
      return const DocumentEditorState(loading: false);
    }
    final ContentEntity? content = await session.content.findById(documentId);
    if (content == null) {
      return const DocumentEditorState(loading: false);
    }
    final ContentBody? body = await session.content.readBody(documentId);
    if (!ref.mounted || generation != _generation) {
      return const DocumentEditorState(loading: false);
    }
    _session = session;
    _savedText = body?.body ?? '';
    _savedFormat = body?.format ?? ContentFormats.markdown;
    DocumentDraft? draft;
    String? error;
    try {
      draft = await store.read(session.space.id, documentId);
      if (!ref.mounted || generation != _generation) {
        return const DocumentEditorState(loading: false);
      }
      if (draft?.text == _savedText && draft?.format == _savedFormat) {
        await store.remove(session.space.id, documentId);
        draft = null;
      }
    } catch (failure) {
      error = '读取草稿失败：$failure';
    }
    return DocumentEditorState(
      content: content,
      text: _savedText,
      loading: false,
      lastSavedMs: body?.updatedMs ?? 0,
      format: _savedFormat,
      recoveryDraft: draft,
      error: error,
    );
  }

  void updateText(String value) => updateContent(value);

  void updateContent(String value, {String? format}) {
    final DocumentEditorState? current = state.value;
    if (current == null || !current.exists) return;
    final String nextFormat = format ?? current.format;
    if (current.text == value && current.format == nextFormat) return;
    final DocumentEditorState next = current.copyWith(
      text: value,
      format: nextFormat,
      dirty: value != _savedText || nextFormat != _savedFormat,
      clearError: true,
    );
    state = AsyncData(next);
    // 输入期间不写草稿也不写正文：正文与恢复草稿都只在焦点离开编辑区时
    // 由 [preserveDraft] / [save] 统一落盘，连续输入不产生磁盘写入。
  }

  void restoreDraft() {
    final DocumentEditorState? current = state.value;
    final DocumentDraft? draft = current?.recoveryDraft;
    if (current == null || draft == null) return;
    final DocumentEditorState next = current.copyWith(
      text: draft.text,
      format: draft.format,
      dirty: draft.text != _savedText || draft.format != _savedFormat,
      clearRecoveryDraft: true,
      clearError: true,
    );
    state = AsyncData(next);
    // 恢复动作本身只改内存状态；写盘与其他修改一样等失焦或离开页面。
  }

  Future<void> discardDraft() async {
    final DocumentEditorState? current = state.value;
    final SpaceSessionHandle? session = _session;
    if (current == null || session == null) return;
    final int generation = _generation;
    final DocumentDraftStore store = _draftStore;
    await _draftWrites;
    await store.remove(session.space.id, documentId);
    if (!ref.mounted || generation != _generation) return;
    final DocumentEditorState? latest = state.value;
    if (latest != null) {
      state = AsyncData(
        latest.copyWith(clearRecoveryDraft: true, clearError: true),
      );
    }
  }

  /// 关闭页面或失焦时写一份恢复草稿。
  ///
  /// 这是草稿唯一的写入口：输入过程中不会逐键写草稿，草稿与正文都跟着
  /// 「离开编辑区」这一个时机走。
  Future<bool> preserveDraft() async {
    if (!ref.mounted) {
      await _draftWrites;
      return !_draftFailed;
    }
    final DocumentEditorState? current = state.value;
    if (current != null && current.dirty && current.recoveryDraft == null) {
      _queueDraft(current);
    }
    await _draftWrites;
    return !_draftFailed;
  }

  void _queueDraft(DocumentEditorState snapshot, {bool remove = false}) {
    final SpaceSessionHandle? session = _session;
    if (session == null) return;
    final DocumentDraftStore store = _draftStore;
    final int generation = _generation;
    final DocumentDraft draft = DocumentDraft(
      spaceId: session.space.id,
      contentId: documentId,
      text: snapshot.text,
      format: snapshot.format,
      baseSavedMs: snapshot.lastSavedMs,
      updatedMs: ref.read(appDependenciesProvider).clock.nowMs(),
    );
    _draftWrites = _draftWrites.then((_) async {
      try {
        if (remove) {
          await store.remove(draft.spaceId, draft.contentId);
        } else {
          await store.write(draft);
        }
        if (generation == _generation) _draftFailed = false;
      } catch (failure) {
        if (generation == _generation) _draftFailed = true;
        if (ref.mounted && generation == _generation) {
          final DocumentEditorState? latest = state.value;
          if (latest != null) {
            state = AsyncData(latest.copyWith(error: '保留草稿失败：$failure'));
          }
        }
      }
    });
  }

  /// 同一文档的保存请求串行执行；新输入随下一轮保存，不回写旧快照。
  ///
  /// [refreshIndexes] 为 false 时只写入正文与更新时间，不重建内容索引，
  /// 供编辑器自动保存使用；为 true 时保存完成后刷新文档列表与全量索引。
  /// [silent] 为 true 时是后台即时保存：不切换 `saving` 状态，避免编辑器
  /// 工具栏每输入一段就闪出「保存中…」。
  Future<bool> save({bool refreshIndexes = true, bool silent = false}) {
    if (refreshIndexes) _refreshIndexesRequested = true;
    final Future<bool>? pending = _saveFuture;
    if (pending != null) return pending;
    final Future<bool> future = _savePending(silent: silent);
    _saveFuture = future;
    return future.whenComplete(() {
      if (identical(_saveFuture, future)) _saveFuture = null;
    });
  }

  /// 保存明确要求刷新索引时，才让列表与全量索引重新查询。
  void _flushIndexRefresh() {
    if (!_refreshIndexesRequested || !ref.mounted) return;
    _refreshIndexesRequested = false;
    ref.invalidate(documentsProvider);
    ref.invalidate(documentIndexProvider);
  }

  Future<bool> _savePending({required bool silent}) async {
    final int generation = _generation;
    final SpaceSessionHandle? session = _session;
    if (session == null) return false;
    while (ref.mounted && generation == _generation) {
      final DocumentEditorState? snapshot = state.value;
      if (snapshot == null || snapshot.content == null) return false;
      if (snapshot.recoveryDraft != null) return false;
      if (!snapshot.dirty) {
        _flushIndexRefresh();
        return true;
      }
      if (!silent) {
        state = AsyncData(snapshot.copyWith(saving: true, clearError: true));
      }
      try {
        await preserveDraft();
        if (!ref.mounted || generation != _generation) return false;
        final int now = ref.read(appDependenciesProvider).clock.nowMs();
        await session.content.writeBody(
          ContentBody(
            contentId: documentId,
            body: snapshot.text,
            format: snapshot.format,
            updatedMs: now,
          ),
        );
        final ContentEntity? latestContent = await session.content.findById(
          documentId,
        );
        final ContentEntity updated = await session.content.update(
          (latestContent ?? snapshot.content!).copyWith(updatedMs: now),
        );
        if (!ref.mounted || generation != _generation) return false;
        _savedText = snapshot.text;
        _savedFormat = snapshot.format;
        final DocumentEditorState latest = state.requireValue;
        final bool dirty =
            latest.text != _savedText || latest.format != _savedFormat;
        final DocumentEditorState next = latest.copyWith(
          content: updated,
          saving: false,
          dirty: dirty,
          lastSavedMs: now,
          clearError: true,
        );
        state = AsyncData(next);
        _queueDraft(next, remove: !dirty);
        await _draftWrites;
        _flushIndexRefresh();
        if (state.value?.dirty == false) return true;
      } catch (failure) {
        if (ref.mounted && generation == _generation) {
          final DocumentEditorState? latest = state.value;
          if (latest != null) {
            final DocumentEditorState failed = latest.copyWith(
              saving: false,
              dirty: true,
              error: '$failure',
            );
            state = AsyncData(failed);
            _queueDraft(failed);
            await _draftWrites;
          }
        }
        return false;
      }
    }
    return false;
  }

  Future<void> rename(String title) async {
    final DocumentEditorState? current = state.value;
    final SpaceSessionHandle? session = _session;
    if (current?.content == null || session == null) return;
    final int generation = _generation;
    final int now = ref.read(appDependenciesProvider).clock.nowMs();
    final ContentEntity updated = await session.content.update(
      current!.content!.copyWith(title: title, updatedMs: now),
    );
    if (!ref.mounted || generation != _generation) return;
    final DocumentEditorState? latest = state.value;
    if (latest != null) state = AsyncData(latest.copyWith(content: updated));
    ref.invalidate(documentsProvider);
    ref.invalidate(documentIndexProvider);
  }
}

final documentEditorProvider =
    AsyncNotifierProvider.family<
      DocumentEditorController,
      DocumentEditorState,
      String
    >(DocumentEditorController.new);
