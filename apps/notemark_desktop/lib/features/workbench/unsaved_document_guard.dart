import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'workbench_controller.dart';
import '../files/local_file_guard.dart';

String? documentIdForTab(WorkbenchTab tab) {
  if (tab.kind != WorkbenchTabKind.document) return null;
  final List<String> segments = Uri.parse(tab.path).pathSegments;
  return segments.length > 1 ? segments[1] : null;
}

/// 关闭标签/退出应用时确认所有未保存文档；多个文档合并为一个确认框。
Future<bool> confirmClosingDocuments(
  BuildContext context,
  WidgetRef ref,
  Iterable<WorkbenchTab> tabs, {
  bool requireSaved = false,
  bool closeLocalFiles = true,
}) async {
  final List<WorkbenchTab> closing = tabs.toList();
  SaveMode saveMode = SaveMode.manual;
  try {
    saveMode =
        ref.read(appSettingsProvider).value?.saveMode ?? SaveMode.manual;
  } catch (_) {
    saveMode = SaveMode.manual;
  }
  // 切换页面保存：关闭时直接落盘，不弹框；手动保存：保留确认框。
  final bool autoSave = saveMode == SaveMode.onPageSwitch && !requireSaved;
  final Set<String> checked = <String>{};
  final List<({String id, String title, DocumentEditorController editor})>
  dirty = <({String id, String title, DocumentEditorController editor})>[];
  for (final WorkbenchTab tab in closing) {
    final String? id = documentIdForTab(tab);
    if (id == null || !checked.add(id)) continue;
    final DocumentEditorState? state = ref
        .read(documentEditorProvider(id))
        .value;
    if (requireSaved && state?.recoveryDraft != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先确认恢复或放弃此窗口的草稿，再在新窗口打开。')));
      return false;
    }
    if (state == null || (!state.dirty && !state.saving)) continue;
    dirty.add((
      id: id,
      title: state.content?.title.isNotEmpty == true
          ? state.content!.title
          : '未命名文档',
      editor: ref.read(documentEditorProvider(id).notifier),
    ));
  }

  if (dirty.isNotEmpty && autoSave) {
    String? failure;
    for (final item in dirty) {
      try {
        final bool ok = await item.editor.save();
        if (!ok) {
          failure ??= ref.read(documentEditorProvider(item.id)).value?.error;
        }
      } catch (error) {
        failure ??= error.toString();
      }
    }
    if (failure != null) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(failure)));
      }
      return false;
    }
    dirty.clear();
  }

  if (dirty.isNotEmpty) {
    if (!context.mounted) return false;
    bool working = false;
    bool failed = false;
    String? failure;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> persist(bool save) async {
            if (working) return;
            setDialogState(() => working = true);
            bool succeeded = true;
            for (final item in dirty) {
              try {
                final bool ok = save
                    ? await item.editor.save()
                    : await item.editor.preserveDraft();
                if (!ok) {
                  succeeded = false;
                  failure ??= ref
                      .read(documentEditorProvider(item.id))
                      .value
                      ?.error;
                }
              } catch (error) {
                succeeded = false;
                failure ??= error.toString();
              }
            }
            failed = !succeeded;
            if (dialogContext.mounted) {
              Navigator.of(dialogContext).pop(succeeded);
            }
          }

          final bool single = dirty.length == 1;
          return PopScope(
            canPop: !working,
            child: AlertDialog(
              title: Text(single ? dirty.first.title : '关闭未保存的文档'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    working
                        ? '正在保存…'
                        : single
                        ? (requireSaved
                              ? '此窗口有未保存的修改。保存后可在新窗口打开。'
                              : '此窗口有未保存的修改。')
                        : '以下文档有未保存的修改：',
                  ),
                  if (!single) ...<Widget>[
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 180),
                      child: NotemarkScrollbar(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.only(
                            right: AppScrollbar.gap,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              for (final item in dirty) Text('• ${item.title}'),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: working
                      ? null
                      : () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                if (!requireSaved)
                  TextButton(
                    onPressed: working ? null : () => persist(false),
                    child: const Text('保留草稿并关闭'),
                  ),
                FilledButton(
                  onPressed: working ? null : () => persist(true),
                  child: Text(requireSaved ? '保存并打开' : '保存并关闭'),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!context.mounted) return false;
    if (failed) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(failure ?? '未能保存，请重试。')));
    }
    if (confirmed != true) return false;
  }

  if (closing.any((tab) => tab.kind == WorkbenchTabKind.files)) {
    final Set<String> closingIds = closing.map((tab) => tab.id).toSet();
    final bool otherFilesOpen = ref
        .read(workbenchTabsProvider)
        .columns
        .any(
          (column) => column.tabs.any(
            (tab) =>
                tab.kind == WorkbenchTabKind.files &&
                !closingIds.contains(tab.id),
          ),
        );
    if (requireSaved || !otherFilesOpen) {
      if (!context.mounted) return false;
      return confirmClosingLocalFiles(
        context,
        ref,
        requireSaved: requireSaved,
        closeAfter: closeLocalFiles && !requireSaved,
        autoSave: autoSave,
      );
    }
  }
  return true;
}

/// 最后一个标签移除后释放编辑器，下次打开时重新读取正文与恢复草稿。
void releaseClosedDocumentEditors(
  WidgetRef ref,
  Iterable<WorkbenchTab> removed,
) {
  final WorkbenchSession session = ref.read(workbenchTabsProvider);
  final Set<String> open = <String>{
    for (final WorkbenchColumn column in session.columns)
      for (final WorkbenchTab tab in column.tabs)
        if (documentIdForTab(tab) case final String id) id,
  };
  for (final WorkbenchTab tab in removed) {
    final String? id = documentIdForTab(tab);
    if (id != null && !open.contains(id)) {
      ref.invalidate(documentEditorProvider(id));
    }
  }
}
