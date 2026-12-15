import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 展示「关于 Notemark」：应用名称、版本与产品定位。
Future<void> showAboutNotemarkDialog(
  BuildContext context, {
  required String version,
}) {
  return showNotemarkDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: const Row(
        children: <Widget>[
          Icon(Icons.edit_note, size: 28),
          SizedBox(width: 10),
          Text('Notemark'),
        ],
      ),
      content: NotemarkScrollbar(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(right: AppScrollbar.gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '版本 $version',
                style: Theme.of(dialogContext).textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              Text(
                '本地优先的 Markdown 知识管理桌面应用。',
                style: Theme.of(dialogContext).textTheme.bodyMedium,
              ),
              const SizedBox(height: 8),
              Text(
                '数据保存在本机，知识库、笔记、待办与 AI 助手在同一工作台内协同。',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
