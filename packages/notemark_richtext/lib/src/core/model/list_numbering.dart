import 'block_node.dart';
import 'block_type.dart';
import 'rich_text_document.dart';

/// 列表编号计算：为每个列表块给出显示序号。
///
/// 编号只在同一段连续的有序列表内递增：遇到段落、标题、引用、代码等非列表块时
/// 清空计数；同层出现无序/待办列表说明有序列表在此断开，该层及更深层的编号
/// 重新从 1 开始；从更深层回到某一层时继续该层已有的计数。
///
/// 这套规则同时用于编辑器、只读渲染与 Markdown 序列化：三处看到的序号必须一致，
/// 否则模型照着正文里的“第 N 条”指认，与界面显示对不上。
abstract final class ListNumbering {
  static Map<String, int> numbersByBlockId(RichTextDocument document) {
    final Map<String, int> result = <String, int>{};
    final Map<int, int> counters = <int, int>{};
    for (final BlockNode block in document.blocks.items) {
      final int level = block.attributes.indent.clamp(0, 8);
      if (!block.type.isList) {
        counters.clear();
        continue;
      }
      if (block.type != BlockType.numberedList) {
        // 无序/待办项打断同层及更深层的有序列表。
        counters.removeWhere((int key, int _) => key >= level);
        result[block.id] = 0;
        continue;
      }
      // 回到浅层时，更深层的计数作废；本层存在计数则续号，否则从 1 开始。
      counters.removeWhere((int key, int _) => key > level);
      counters[level] = (counters[level] ?? 0) + 1;
      result[block.id] = counters[level]!;
    }
    return result;
  }

  static int? numberFor(RichTextDocument document, String blockId) =>
      numbersByBlockId(document)[blockId];
}
