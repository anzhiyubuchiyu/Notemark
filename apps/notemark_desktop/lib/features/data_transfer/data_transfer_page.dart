import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/document_printer.dart';
import '../../infrastructure/docx_exporter.dart';
import '../../infrastructure/markdown_attachment_bridge.dart';
import '../attachments/attachments_page.dart';
import '../knowledge/knowledge_providers.dart';

class DataTransferPage extends ConsumerStatefulWidget {
  const DataTransferPage({super.key});
  @override
  ConsumerState<DataTransferPage> createState() => _DataTransferPageState();
}

class _DataTransferPageState extends ConsumerState<DataTransferPage> {
  bool _busy = false;
  String? _message;
  bool _failed = false;
  String? _contentId;
  String _format = 'md';
  Future<void> _run(Future<String> Function() action) async {
    setState(() {
      _busy = true;
      _message = null;
      _failed = false;
    });
    try {
      final String result = await action();
      ref.invalidate(documentsProvider);
      ref.invalidate(documentIndexProvider);
      ref.invalidate(knowledgeSnapshotProvider);
      ref.invalidate(todosProvider);
      ref.invalidate(attachmentInventoryProvider);
      if (mounted) setState(() => _message = result);
    } catch (error) {
      if (mounted) {
        setState(() {
          _message = '$error';
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<LocalDataTransfer> _transfer() async {
    final store = await ref.read(knowledgeStoreProvider.future);
    final session = await ref.read(activeSpaceSessionProvider.future);
    if (store == null || session == null) throw StateError('请先打开数据空间。');
    final dependencies = ref.read(appDependenciesProvider);
    return LocalDataTransfer(
      store.database,
      attachmentsDir: dependencies.paths.attachmentsDir(session.space.id),
      newId: dependencies.ids.newId,
      now: dependencies.clock.nowMs,
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(knowledgeSnapshotProvider);
    final contents =
        snapshot.value?.contents
            .where(
              (item) => <ContentKind>{
                ContentKind.document,
                ContentKind.note,
              }.contains(item.kind),
            )
            .toList() ??
        <ContentEntity>[];
    final String? selected = contents.any((item) => item.id == _contentId)
        ? _contentId
        : null;
    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const NotemarkPageHeader(
            title: '导入、导出与备份',
            description: '当前空间的本地内容与附件',
          ),
          // 进行中与结果提示按状态纵向展开，出现与消失都有高度过渡。
          NotemarkAnimatedExpand(
            expanded: _busy,
            duration: AppDuration.fast,
            fade: false,
            child: const LinearProgressIndicator(),
          ),
          NotemarkAnimatedExpand(
            expanded: _message != null,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: AppSelectableText(
                _message ?? '',
                style: TextStyle(
                  color: _failed ? Theme.of(context).colorScheme.error : null,
                ),
              ),
            ),
          ),
          _section(
            context,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('导入内容', style: Theme.of(context).textTheme.titleMedium),
                const Text(
                  '支持 MD、TXT、ZIP 和 Notemark JSONL。ZIP 可包含正文与本地附件，JSONL 传输内容、待办、标签和关联，不传输应用连接配置。',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _import,
                  icon: const LucideIcon('folder-open'),
                  label: const Text('选择文件并导入'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _section(
            context,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('导出选中内容', style: Theme.of(context).textTheme.titleMedium),
                DropdownButtonFormField<String>(
                  key: ValueKey('export-$selected'),
                  initialValue: selected,
                  icon: const LucideIcon('chevron-down', size: 15),
                  decoration: const InputDecoration(labelText: '知识库或笔记'),
                  items: <DropdownMenuItem<String>>[
                    for (final content in contents)
                      DropdownMenuItem(
                        value: content.id,
                        child: Text(
                          content.title,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (id) => setState(() => _contentId = id),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    for (final entry in <String, String>{
                      'md': 'Markdown',
                      'docx': 'Word DOCX',
                      'pdf': 'PDF',
                      'html': 'HTML',
                    }.entries)
                      ChoiceChip(
                        label: Text(entry.value),
                        selected: _format == entry.key,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() => _format = entry.key),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy || selected == null
                      ? null
                      : () => _export(
                          contents.firstWhere((item) => item.id == selected),
                        ),
                  icon: const LucideIcon('download'),
                  label: const Text('导出内容'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _section(
            context,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('便携数据', style: Theme.of(context).textTheme.titleMedium),
                const Text(
                  'JSONL 只包含结构化记录，二进制附件请使用便携 ZIP 一并带走。相同主键的记录可在导入时选择跳过或替换。',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    OutlinedButton(
                      onPressed: _busy ? null : () => _portable(false),
                      child: const Text('导出 JSONL'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _portable(true),
                      child: const Text('导出便携 ZIP（含附件）'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _section(
            context,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('本地空间备份', style: Theme.of(context).textTheme.titleMedium),
                const Text(
                  '备份当前空间数据库及存在的本地附件。恢复前校验格式、数据库与附件哈希，恢复结果作为新空间加入列表，当前空间保留。',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _backup,
                      icon: const LucideIcon('archive'),
                      label: const Text('创建空间备份'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _restore,
                      icon: const LucideIcon('history'),
                      label: const Text('恢复到新空间'),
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

  /// 可交互分区：悬停时描边颜色由 [NotemarkInteractive] 的 0→1 进度插值。
  Widget _section(BuildContext context, {required Widget child}) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    final Color restBorder = theme.brightness == Brightness.light
        ? scheme.onSurface.withValues(alpha: 0.06)
        : scheme.onSurface.withValues(alpha: 0.0);
    return NotemarkInteractive(
      cursor: MouseCursor.defer,
      builder: (BuildContext context, NotemarkInteractionState state) {
        return Container(
          padding: const EdgeInsets.all(AppSpacing.lg),
          decoration: BoxDecoration(
            color: surfaces.raised,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: Color.lerp(
                restBorder,
                scheme.onSurface.withValues(alpha: 0.14),
                state.hover,
              )!,
            ),
          ),
          child: child,
        );
      },
    );
  }

  Future<void> _import() async {
    final files = await openFiles(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(
          label: '本地文本与便携数据',
          extensions: <String>['md', 'markdown', 'txt', 'zip', 'jsonl'],
        ),
      ],
    );
    if (files.isEmpty || !mounted) return;
    bool replace = false;
    final confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('导入 ${files.length} 个文件？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final file in files.take(8)) Text(p.basename(file.path)),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('替换相同主键的现有记录'),
                subtitle: const Text('未勾选时跳过同主键记录；MD/TXT 始终创建新内容。'),
                value: replace,
                onChanged: (value) =>
                    setDialogState(() => replace = value ?? false),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认导入'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      final transfer = await _transfer();
      int imported = 0;
      int skipped = 0;
      final errors = <String>[];
      for (final file in files) {
        try {
          final String extension = p.extension(file.path).toLowerCase();
          if (extension == '.zip') {
            final result = await transfer.importZip(
              await file.readAsBytes(),
              replaceExisting: replace,
            );
            imported += result.imported;
            skipped += result.skipped;
          } else if (extension == '.jsonl') {
            final result = transfer.importJsonl(
              utf8.decode(await file.readAsBytes()),
              replaceExisting: replace,
            );
            imported += result.imported;
            skipped += result.skipped;
          } else if (extension == '.txt') {
            imported += transfer.importText(
              p.basenameWithoutExtension(file.path),
              utf8.decode(await file.readAsBytes()),
              plainText: true,
            );
          } else {
            final session = await ref.read(activeSpaceSessionProvider.future);
            if (session == null) throw StateError('当前没有打开数据空间。');
            final dependencies = ref.read(appDependenciesProvider);
            final id = dependencies.ids.newId();
            final now = dependencies.clock.nowMs();
            final document = await const MarkdownAttachmentBridge()
                .importIntoSpace(
                  const MarkdownCodec().decode(
                    utf8.decode(await file.readAsBytes()),
                  ),
                  file.path,
                  attachmentsDir: dependencies.paths.attachmentsDir(
                    session.space.id,
                  ),
                  files: session.files,
                  entityId: id,
                );
            await session.content.insert(
              ContentEntity(
                id: id,
                kind: ContentKind.document,
                title: p.basenameWithoutExtension(file.path),
                createdMs: now,
                updatedMs: now,
              ),
            );
            await session.content.writeBody(
              ContentBody(
                contentId: id,
                body: const RichTextJsonCodec().encode(document),
                format: ContentFormats.richTextJson,
                updatedMs: now,
              ),
            );
            imported++;
          }
        } catch (error) {
          errors.add('${p.basename(file.path)}：$error');
        }
      }
      _failed = errors.isNotEmpty;
      if (imported > 0) {
        await (await ref.read(knowledgeStoreProvider.future))?.rebuildLinks();
      }
      return '导入 $imported 项，跳过 $skipped 项。${errors.isEmpty ? '' : '\n${errors.join('\n')}'}';
    });
  }

  Future<void> _portable(bool zip) async {
    final location = await getSaveLocation(
      suggestedName: 'notemark-portable.${zip ? 'zip' : 'jsonl'}',
    );
    if (location == null) return;
    await _run(() async {
      final transfer = await _transfer();
      if (zip) {
        await transfer.exportPortableZip(location.path);
      } else {
        await File(
          location.path,
        ).writeAsString(transfer.exportJsonl(), encoding: utf8, flush: true);
      }
      return '已导出便携数据：${location.path}';
    });
  }

  Future<void> _export(ContentEntity content) async {
    final String safe = content.title.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final location = await getSaveLocation(
      suggestedName: '${safe.isEmpty ? '未命名' : safe}.$_format',
    );
    if (location == null) return;
    await _run(() async {
      final session = await ref.read(activeSpaceSessionProvider.future);
      final body = await session?.content.readBody(content.id);
      final RichTextDocument document =
          body?.format == ContentFormats.richTextJson
          ? const RichTextJsonCodec().decode(body!.body)
          : body?.format == ContentFormats.plainText
          ? RichTextDocument.of(<BlockNode>[
              for (final line in (body?.body ?? '').split('\n'))
                TextBlockNode(
                  id: BlockIds.next(),
                  inlines: <InlineNode>[InlineNode(text: line)],
                ),
            ])
          : const MarkdownCodec().decode(body?.body ?? '');
      if (_format == 'docx') {
        await const DocumentDocxExporter().exportDocx(
          title: content.title,
          body: document.plainText,
          richDocument: document,
          attachmentsRoot: session == null
              ? null
              : ref
                    .read(appDependenciesProvider)
                    .paths
                    .attachmentsDir(session.space.id),
          targetPath: location.path,
        );
      } else if (_format == 'pdf') {
        await const DocumentPrinter().exportPdf(
          title: content.title,
          body: document.plainText,
          richDocument: document,
          attachmentsRoot: session == null
              ? null
              : ref
                    .read(appDependenciesProvider)
                    .paths
                    .attachmentsDir(session.space.id),
          targetPath: location.path,
        );
      } else {
        final exported = await const MarkdownAttachmentBridge()
            .prepareForExport(document, location.path);
        final String output;
        if (_format == 'html') {
          final html = const HtmlCodec().encode(exported);
          const escape = HtmlEscape();
          output =
              '<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escape.convert(content.title)}</title><style>body{max-width:820px;margin:40px auto;padding:0 24px;font:16px/1.8 system-ui,sans-serif}img{max-width:100%}pre{overflow:auto;padding:16px;background:#f6f6f6}table{border-collapse:collapse}td,th{padding:8px;border:1px solid #ddd}</style><body><h1>${escape.convert(content.title)}</h1>$html</body></html>';
        } else {
          output = const MarkdownCodec().encode(exported);
        }
        await File(
          location.path,
        ).writeAsString(output, encoding: utf8, flush: true);
      }
      return '已导出：${location.path}';
    });
  }

  Future<void> _backup() async {
    final location = await getSaveLocation(
      suggestedName:
          'notemark-backup-${DateTime.now().toIso8601String().substring(0, 10)}.zip',
    );
    if (location == null) return;
    await _run(() async {
      await (await _transfer()).createBackup(location.path);
      return '备份已保存：${location.path}';
    });
  }

  Future<void> _restore() async {
    final file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: 'Notemark 空间备份', extensions: <String>['zip']),
      ],
    );
    if (file == null || !mounted) return;
    final controller = TextEditingController(text: '恢复的空间');
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认恢复到新空间'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(p.basename(file.path)),
            const Text('当前空间的数据会保留。'),
            TextField(
              controller: controller,
              decoration: const InputDecoration(labelText: '新空间名称'),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (controller.text.trim().isNotEmpty) {
                Navigator.pop(context, controller.text.trim());
              }
            },
            child: const Text('确认恢复'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    await _run(() async {
      final dependencies = ref.read(appDependenciesProvider);
      final String id = dependencies.ids.newId();
      final int now = dependencies.clock.nowMs();
      await LocalDataTransfer.restoreBackup(
        await file.readAsBytes(),
        databaseFile: dependencies.paths.databaseFile(id),
        attachmentsDir: dependencies.paths.attachmentsDir(id),
        spaceId: id,
        spaceName: name,
      );
      await dependencies.registry.register(
        SpaceDescriptor(
          id: id,
          name: name,
          rootPath: dependencies.paths.spaceRoot(id),
          createdMs: now,
          lastOpenedMs: now,
        ),
      );
      await ref.read(spaceManagerProvider.notifier).refresh();
      return '已恢复为新空间「$name」。可在数据空间列表中打开；当前空间保留。';
    });
  }
}
