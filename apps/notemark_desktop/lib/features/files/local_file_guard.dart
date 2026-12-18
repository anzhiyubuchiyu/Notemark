import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/local_file_workspace.dart';
import 'local_file_providers.dart';

Future<bool> saveActiveLocalFile(BuildContext context, WidgetRef ref) async {
  final path = ref.read(localFilesControllerProvider).activePath;
  return path != null && await saveLocalFile(context, ref, path);
}

Future<bool> saveLocalFile(
  BuildContext context,
  WidgetRef ref,
  String path,
) async {
  try {
    return await ref.read(localFilesControllerProvider.notifier).save(path);
  } on LocalFileConflict catch (conflict) {
    if (!context.mounted) return false;
    final local = ref
        .read(localFilesControllerProvider)
        .files
        .where((file) => file.path == path)
        .firstOrNull;
    final result = await showNotemarkDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('文件已在外部修改：${p.basename(path)}'),
        content: SizedBox(
          width: 720,
          height: 340,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('本地修改尚未覆盖磁盘文件。重新载入会放弃当前编辑，覆盖保存会替换磁盘版本。'),
              const SizedBox(height: 12),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _Comparison(
                        title: '当前编辑',
                        text: local?.text ?? '',
                      ),
                    ),
                    const VerticalDivider(width: 16),
                    Expanded(
                      child: _Comparison(
                        title: '磁盘版本',
                        text: conflict.diskText ?? '文件已被删除。',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, 'reload'),
            child: const Text('重新载入'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, 'overwrite'),
            child: const Text('覆盖保存'),
          ),
        ],
      ),
    );
    if (!context.mounted) return false;
    try {
      if (result == 'overwrite') {
        return await ref
            .read(localFilesControllerProvider.notifier)
            .save(path, overwrite: true);
      }
      if (result == 'reload') {
        await ref
            .read(localFilesControllerProvider.notifier)
            .reload(path, discardDraft: true);
      }
    } catch (error) {
      if (context.mounted) _failure(context, error);
    }
    return false;
  } catch (error) {
    if (context.mounted) _failure(context, error);
    return false;
  }
}

/// 工作台关闭、退出和换空间入口与文件内部标签共用的未保存确认。
Future<bool> confirmClosingLocalFiles(
  BuildContext context,
  WidgetRef ref, {
  bool requireSaved = false,
  bool closeAfter = false,
  Iterable<String>? paths,
  bool autoSave = false,
}) async {
  final selected = paths?.toSet();
  final files = ref
      .read(localFilesControllerProvider)
      .files
      .where((file) => selected == null || selected.contains(file.path))
      .toList();
  for (final file in files) {
    if (!file.dirty && !file.saving) continue;
    if (autoSave) {
      try {
        final bool ok = await ref
            .read(localFilesControllerProvider.notifier)
            .save(file.path);
        if (!ok) return false;
      } catch (_) {
        return false;
      }
      continue;
    }
    if (!context.mounted) return false;
    final decision = await showNotemarkDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(p.basename(file.path)),
        content: Text(requireSaved ? '此文件有未保存的修改。保存后可继续。' : '此文件有未保存的修改。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          if (!requireSaved)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'draft'),
              child: const Text('保留草稿并关闭'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, 'save'),
            child: Text(requireSaved ? '保存并继续' : '保存并关闭'),
          ),
        ],
      ),
    );
    if (decision == null || !context.mounted) return false;
    if (decision == 'save') {
      if (!await saveLocalFile(context, ref, file.path)) return false;
    } else {
      try {
        if (!await ref
            .read(localFilesControllerProvider.notifier)
            .preserve(file.path)) {
          return false;
        }
      } catch (error) {
        if (context.mounted) _failure(context, error);
        return false;
      }
    }
  }
  if (closeAfter) {
    for (final file in files) {
      await ref.read(localFilesControllerProvider.notifier).close(file.path);
    }
  }
  return true;
}

/// 放弃当前编辑与草稿，从磁盘重新载入文件；有未保存修改时先确认。
Future<void> reloadLocalFile(
  BuildContext context,
  WidgetRef ref,
  String path, {
  required bool dirty,
}) async {
  if (dirty) {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃本地修改并重新载入？'),
        content: const Text('当前编辑和本地草稿会被磁盘文件替换。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('重新载入'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
  }
  try {
    await ref
        .read(localFilesControllerProvider.notifier)
        .reload(path, discardDraft: true);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('重新载入失败：$error')));
    }
  }
}

void _failure(BuildContext context, Object error) => ScaffoldMessenger.of(
  context,
).showSnackBar(SnackBar(content: Text('文件操作失败：$error')));

class _Comparison extends StatelessWidget {
  const _Comparison({required this.title, required this.text});
  final String title, text;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 8),
      Expanded(
        child: NotemarkScrollbar(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: AppScrollbar.gap),
            child: AppSelectableText(
              text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
      ),
    ],
  );
}
