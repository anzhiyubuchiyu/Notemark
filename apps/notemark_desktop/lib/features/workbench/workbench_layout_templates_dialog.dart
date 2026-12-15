import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import 'workbench_controller.dart';

/// 布局模板对话框：保存、重命名、应用与删除。
Future<void> showWorkbenchLayoutTemplatesDialog(
  BuildContext context, {
  bool saveFirst = false,
}) {
  return showNotemarkDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) =>
        _WorkbenchLayoutTemplatesDialog(saveFirst: saveFirst),
  );
}

class _WorkbenchLayoutTemplatesDialog extends ConsumerStatefulWidget {
  const _WorkbenchLayoutTemplatesDialog({required this.saveFirst});

  final bool saveFirst;

  @override
  ConsumerState<_WorkbenchLayoutTemplatesDialog> createState() =>
      _WorkbenchLayoutTemplatesDialogState();
}

class _WorkbenchLayoutTemplatesDialogState
    extends ConsumerState<_WorkbenchLayoutTemplatesDialog> {
  @override
  void initState() {
    super.initState();
    if (widget.saveFirst) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _saveCurrent();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AsyncValue<List<DesktopLayoutTemplate>> templatesValue = ref.watch(
      workbenchLayoutTemplatesProvider,
    );
    final List<DesktopLayoutTemplate> templates =
        templatesValue.value ?? const <DesktopLayoutTemplate>[];
    final bool limitReached =
        templates.length >= DesktopLayoutTemplate.maxTemplates;
    return AlertDialog(
      title: const Text('布局模板'),
      content: SizedBox(
        width: 560,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '保存当前窗口布局为模板。最多保存 30 个模板。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: <Widget>[
                FilledButton.icon(
                  onPressed: limitReached ? null : _saveCurrent,
                  icon: const LucideIcon('save'),
                  label: const Text('保存当前布局'),
                ),
                const SizedBox(width: AppSpacing.md),
                if (limitReached)
                  Text(
                    '最多保存 30 个模板。',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: templatesValue.isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : templates.isEmpty
                  ? Center(
                      child: Text(
                        '还没有保存的布局模板',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : NotemarkScrollbar(
                      child: ListView.separated(
                        // 列表是对话框主滚动区：右侧留出滚动条间距。
                        padding: const EdgeInsets.only(right: AppScrollbar.gap),
                        itemCount: templates.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.xs),
                        itemBuilder: (BuildContext context, int index) {
                          final DesktopLayoutTemplate template =
                              templates[index];
                          final int columnCount = _columnCount(template);
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.md,
                              vertical: AppSpacing.sm,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                            child: Row(
                              children: <Widget>[
                                LucideIcon(
                                  'layout-grid',
                                  size: 18,
                                  color: theme.colorScheme.primary,
                                ),
                                const SizedBox(width: AppSpacing.sm),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        template.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      Text(
                                        '$columnCount 个分栏 · 更新于 ${formatTimestamp(template.updatedMs)}',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                OutlinedButton(
                                  onPressed: () => _apply(template),
                                  child: const Text('重新布局'),
                                ),
                                IconButton(
                                  tooltip: '重命名',
                                  onPressed: () => _rename(template),
                                  icon: const LucideIcon('pencil'),
                                ),
                                IconButton(
                                  tooltip: '删除模板',
                                  onPressed: () => _delete(template),
                                  icon: const LucideIcon('trash-2', size: 17),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '重新布局仅恢复布局，不打开内容。删除只删除保存的模板，不改变当前窗口布局。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  int _columnCount(DesktopLayoutTemplate template) {
    try {
      return WorkbenchLayoutTemplatePayload.decode(
        template.payload,
      ).columnFlex.length;
    } on FormatException {
      return 0;
    }
  }

  Future<void> _saveCurrent() async {
    final String? name = await _promptName(
      context,
      title: '保存当前窗口布局为模板',
      initial: '布局 ${DateTime.now().month}-${DateTime.now().day}',
    );
    if (name == null || !mounted) {
      return;
    }
    final DesktopLayoutTemplate? saved = await ref
        .read(workbenchLayoutTemplatesProvider.notifier)
        .saveCurrentLayout(name: name);
    if (!mounted) {
      return;
    }
    if (saved == null) {
      _message('最多保存 30 个模板。');
    } else {
      _message('已保存布局模板「${saved.name}」。');
    }
  }

  void _apply(DesktopLayoutTemplate template) {
    final bool applied = ref
        .read(workbenchLayoutTemplatesProvider.notifier)
        .applyTemplate(template);
    if (!applied) {
      _message('模板内容无效，未应用。');
      return;
    }
    _message('已重新布局（仅恢复分栏结构，不打开内容）。');
  }

  Future<void> _rename(DesktopLayoutTemplate template) async {
    final String? name = await _promptName(
      context,
      title: '重命名布局模板',
      initial: template.name,
    );
    if (name == null || !mounted) {
      return;
    }
    await ref
        .read(workbenchLayoutTemplatesProvider.notifier)
        .renameTemplate(template.id, name);
  }

  Future<void> _delete(DesktopLayoutTemplate template) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除布局模板'),
        content: Text('确定删除「${template.name}」吗？只删除保存的模板，不改变当前窗口布局。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await ref
        .read(workbenchLayoutTemplatesProvider.notifier)
        .deleteTemplate(template.id);
  }

  void _message(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

Future<String?> _promptName(
  BuildContext context, {
  required String title,
  required String initial,
}) async {
  final TextEditingController controller = TextEditingController(text: initial);
  final String? value = await showNotemarkDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: '模板名称'),
        onSubmitted: (String text) => Navigator.of(dialogContext).pop(text),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(controller.text),
          child: const Text('保存'),
        ),
      ],
    ),
  );
  controller.dispose();
  final String trimmed = value?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}
