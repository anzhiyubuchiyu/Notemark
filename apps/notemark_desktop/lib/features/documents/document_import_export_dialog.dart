import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 文档的导入导出动作：导入 Markdown，或把当前文档导出为一种格式。
enum DocumentImportExportAction {
  importMarkdown,
  exportMarkdown,
  exportPdf,
  exportDocx,
}

/// 文档「导入导出」对话框：导入与三种导出收在同一个入口里。
///
/// 选中一项后关闭对话框并返回对应动作；文件选择与写盘由打开对话框的页面执行。
class DocumentImportExportDialog extends StatelessWidget {
  const DocumentImportExportDialog({super.key});

  static const List<
    ({
      DocumentImportExportAction action,
      String icon,
      String title,
      String hint,
    })
  >
  _items =
      <
        ({
          DocumentImportExportAction action,
          String icon,
          String title,
          String hint,
        })
      >[
        (
          action: DocumentImportExportAction.importMarkdown,
          icon: 'file-input',
          title: '导入 Markdown',
          hint: '选 .md 文件，正文替换当前内容，引用的本地附件复制进当前空间',
        ),
        (
          action: DocumentImportExportAction.exportMarkdown,
          icon: 'file-text',
          title: '导出 Markdown',
          hint: '附件复制到同级 assets 目录，并以相对路径引用',
        ),
        (
          action: DocumentImportExportAction.exportPdf,
          icon: 'download',
          title: '导出 PDF',
          hint: '选择保存位置，生成 PDF 文件',
        ),
        (
          action: DocumentImportExportAction.exportDocx,
          icon: 'file',
          title: '导出 DOCX',
          hint: '选择保存位置，生成 Word 文档',
        ),
      ];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('导入导出'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final ({
                  DocumentImportExportAction action,
                  String icon,
                  String title,
                  String hint,
                })
                item
                in _items)
              ListTile(
                key: ValueKey<String>('document-io-${item.action.name}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: LucideIcon(item.icon, size: 18),
                title: Text(item.title),
                subtitle: Text(
                  item.hint,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.of(context).pop(item.action),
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
