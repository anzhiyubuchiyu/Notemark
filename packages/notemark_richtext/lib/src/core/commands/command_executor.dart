import '../../history/history_manager.dart';
import '../model/document_position.dart';
import '../model/document_schema.dart';
import '../model/rich_text_document.dart';
import 'command_utils.dart';
import 'editor_command.dart';

/// 命令执行器：执行 → schema 归一 → 记录历史。
class CommandExecutor {
  CommandExecutor({
    required this.history,
    this.schema = const DocumentSchema(),
  });

  final HistoryManager history;
  final DocumentSchema schema;

  /// 执行命令。[mergeHistory] 为 true 时把本次变更并入上一条历史，
  /// 用于将输入后的自动格式转换与输入本身合并为同一次撤销。
  CommandResult execute(
    EditorCommand command,
    CommandContext context, {
    bool mergeHistory = false,
  }) {
    final CommandResult result = command.execute(context);
    if (!result.changed) {
      return result;
    }
    final RichTextDocument normalized = schema.assertValid(result.document);
    final DocumentSelection selection = CommandUtils.clampSelection(
      normalized,
      result.selection,
    );
    if (result.documentChanged) {
      final DocumentSnapshot after = DocumentSnapshot(
        document: normalized,
        selection: selection,
      );
      if (mergeHistory) {
        history.amendLast(after);
      } else {
        history.record(
          HistoryEntry(
            label: command.label,
            before: DocumentSnapshot(
              document: context.document,
              selection: context.selection,
            ),
            after: after,
          ),
        );
      }
    }
    return CommandResult(
      document: normalized,
      selection: selection,
      changed: true,
      documentChanged: result.documentChanged,
    );
  }
}
