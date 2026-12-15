import 'package:flutter/foundation.dart';

import '../core/commands/batch_command.dart';
import '../core/commands/text_commands.dart';
import '../core/model/block_node.dart';
import '../core/model/inline_node.dart';
import 'notemark_rich_text_controller.dart';

/// 单个查找命中。
class FindMatch {
  const FindMatch({
    required this.blockIndex,
    required this.blockId,
    required this.start,
    required this.end,
    required this.text,
  });

  final int blockIndex;
  final String blockId;
  final int start;
  final int end;
  final String text;
}

/// 查找替换控制器。
class NotemarkFindReplaceController extends ChangeNotifier {
  NotemarkFindReplaceController(this._controller) {
    _controller.addListener(_recompute);
  }

  final NotemarkRichTextController _controller;
  String _query = '';
  bool _caseSensitive = true;
  List<FindMatch> _matches = const <FindMatch>[];

  String get query => _query;

  bool get caseSensitive => _caseSensitive;

  List<FindMatch> get matches => _matches;

  bool get hasMatches => _matches.isNotEmpty;

  void setCaseSensitive(bool value) {
    _caseSensitive = value;
    _recompute();
  }

  void search(String query) {
    _query = query;
    _recompute();
  }

  void _recompute() {
    _matches = List<FindMatch>.unmodifiable(_find(_query, _caseSensitive));
    notifyListeners();
  }

  List<FindMatch> _find(String query, bool caseSensitive) {
    final List<FindMatch> result = <FindMatch>[];
    if (query.isEmpty) {
      return result;
    }
    final List<BlockNode> blocks = _controller.document.blocks.items;
    for (int index = 0; index < blocks.length; index++) {
      final BlockNode block = blocks[index];
      final String text = block is CodeBlockNode
          ? block.code
          : InlineNodes.plainText(block.inlines);
      final String haystack = caseSensitive ? text : text.toLowerCase();
      final String needle = caseSensitive ? query : query.toLowerCase();
      int cursor = 0;
      while (true) {
        final int found = haystack.indexOf(needle, cursor);
        if (found < 0) {
          break;
        }
        result.add(
          FindMatch(
            blockIndex: index,
            blockId: block.id,
            start: found,
            end: found + needle.length,
            text: text.substring(found, found + needle.length),
          ),
        );
        cursor = found + needle.length;
      }
    }
    return result;
  }

  int replaceAll(String replacement) {
    if (_matches.isEmpty) {
      return 0;
    }
    final List<FindMatch> ordered = <FindMatch>[..._matches]
      ..sort((FindMatch a, FindMatch b) {
        final int byBlock = b.blockIndex.compareTo(a.blockIndex);
        return byBlock != 0 ? byBlock : b.start.compareTo(a.start);
      });
    final bool changed = _controller.executeCommand(
      BatchCommand(<ReplaceRangeCommand>[
        for (final FindMatch match in ordered)
          ReplaceRangeCommand(
            blockId: match.blockId,
            start: match.start,
            end: match.end,
            text: replacement,
          ),
      ], label: 'replaceAll'),
    );
    return changed ? ordered.length : 0;
  }

  bool replaceMatch(FindMatch match, String replacement) {
    final bool changed = _controller.replaceRangeInBlock(
      match.blockId,
      match.start,
      match.end,
      replacement,
    );
    if (changed) {
      _recompute();
    }
    return changed;
  }

  @override
  void dispose() {
    _controller.removeListener(_recompute);
    super.dispose();
  }
}
