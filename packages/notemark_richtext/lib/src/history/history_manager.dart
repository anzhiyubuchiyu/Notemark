import '../core/model/document_position.dart';
import '../core/model/rich_text_document.dart';

/// 文档快照（文档 + 选区）。
class DocumentSnapshot {
  const DocumentSnapshot({required this.document, required this.selection});

  final RichTextDocument document;
  final DocumentSelection selection;
}

/// 一次可撤销的编辑。
class HistoryEntry {
  const HistoryEntry({
    required this.label,
    required this.before,
    required this.after,
  });

  final String label;
  final DocumentSnapshot before;
  final DocumentSnapshot after;
}

/// 命令级撤销/重做栈。保存完整快照，保证恢复后选区一致。
class HistoryManager {
  HistoryManager({this.limit = 200}) : assert(limit > 0);

  final int limit;
  final List<HistoryEntry> _undo = <HistoryEntry>[];
  final List<HistoryEntry> _redo = <HistoryEntry>[];

  bool get canUndo => _undo.isNotEmpty;

  bool get canRedo => _redo.isNotEmpty;

  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;

  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;

  void record(HistoryEntry entry) {
    _undo.add(entry);
    if (_undo.length > limit) {
      _undo.removeAt(0);
    }
    _redo.clear();
  }

  /// 把最近一条历史的结束快照替换为 [after]，保留其起始快照与标签。
  ///
  /// 用于把紧接在输入之后自动完成的格式转换并入同一次撤销。
  void amendLast(DocumentSnapshot after) {
    if (_undo.isEmpty) {
      return;
    }
    final HistoryEntry previous = _undo.removeLast();
    _undo.add(
      HistoryEntry(
        label: previous.label,
        before: previous.before,
        after: after,
      ),
    );
    _redo.clear();
  }

  DocumentSnapshot? undo() {
    if (_undo.isEmpty) {
      return null;
    }
    final HistoryEntry entry = _undo.removeLast();
    _redo.add(entry);
    return entry.before;
  }

  DocumentSnapshot? redo() {
    if (_redo.isEmpty) {
      return null;
    }
    final HistoryEntry entry = _redo.removeLast();
    _undo.add(entry);
    return entry.after;
  }

  void clear() {
    _undo.clear();
    _redo.clear();
  }
}
