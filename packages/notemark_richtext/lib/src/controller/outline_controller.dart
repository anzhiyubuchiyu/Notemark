import 'package:flutter/foundation.dart';

import '../core/model/block_node.dart';
import 'notemark_rich_text_controller.dart';

/// 大纲条目。
class OutlineEntry {
  const OutlineEntry({
    required this.blockIndex,
    required this.blockId,
    required this.level,
    required this.text,
  });

  final int blockIndex;
  final String blockId;
  final int level;
  final String text;
}

/// 从文档标题块提取大纲。
class NotemarkOutlineController extends ChangeNotifier {
  NotemarkOutlineController(this._controller) {
    _controller.addListener(_rebuild);
    _rebuild();
  }

  final NotemarkRichTextController _controller;
  List<OutlineEntry> _entries = const <OutlineEntry>[];

  List<OutlineEntry> get entries => _entries;

  void _rebuild() {
    final List<OutlineEntry> next = <OutlineEntry>[];
    final List<BlockNode> blocks = _controller.document.blocks.items;
    for (int index = 0; index < blocks.length; index++) {
      final BlockNode block = blocks[index];
      if (block.type.isHeading) {
        next.add(
          OutlineEntry(
            blockIndex: index,
            blockId: block.id,
            level: block.type.headingLevel,
            text: block.plainText.trim(),
          ),
        );
      }
    }
    _entries = List<OutlineEntry>.unmodifiable(next);
    notifyListeners();
  }

  @override
  void dispose() {
    _controller.removeListener(_rebuild);
    super.dispose();
  }
}
