import '../model/document_position.dart';
import '../model/rich_text_document.dart';

/// 命令执行上下文。
class CommandContext {
  const CommandContext({required this.document, required this.selection});

  final RichTextDocument document;
  final DocumentSelection selection;
}

/// 命令执行结果。
class CommandResult {
  const CommandResult({
    required this.document,
    required this.selection,
    this.changed = true,
    this.documentChanged = true,
  });

  factory CommandResult.unchanged(CommandContext context) => CommandResult(
    document: context.document,
    selection: context.selection,
    changed: false,
    documentChanged: false,
  );

  factory CommandResult.selectionOnly(
    CommandContext context,
    DocumentSelection selection,
  ) => CommandResult(
    document: context.document,
    selection: selection,
    changed: true,
    documentChanged: false,
  );

  final RichTextDocument document;
  final DocumentSelection selection;
  final bool changed;
  final bool documentChanged;
}

/// 所有编辑操作的统一抽象。
abstract class EditorCommand {
  const EditorCommand();

  String get label;

  CommandResult execute(CommandContext context);
}
