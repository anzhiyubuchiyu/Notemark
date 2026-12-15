import '../render/render_budget.dart';
import '../models/diagram.dart';
import 'mermaid_parser.dart';

/// 思维导图解析：按缩进构建树。
MindmapDiagram parseMindmap(String source) {
  final List<String> lines = mermaidLines(source);
  final List<_MutableMindNode> roots = <_MutableMindNode>[];
  final List<(int, _MutableMindNode)> stack = <(int, _MutableMindNode)>[];
  String? title;

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String raw = lines[i];
    if (raw.trim().isEmpty) {
      continue;
    }
    if (raw.trim().toLowerCase().startsWith('title ')) {
      title = raw.trim().substring(6).trim();
      continue;
    }
    final int indent = _indentOf(raw);
    final String text = _cleanNodeText(raw.trim());
    if (text.isEmpty) {
      continue;
    }
    final _MutableMindNode node = _MutableMindNode(
      text: text,
      depth: indent ~/ 2,
    );
    while (stack.isNotEmpty && stack.last.$1 >= indent) {
      MermaidRenderBudget.check();
      stack.removeLast();
    }
    if (stack.isEmpty) {
      roots.add(node);
    } else {
      stack.last.$2.children.add(node);
    }
    stack.add((indent, node));
  }

  if (roots.isEmpty) {
    throw const MermaidParseException('思维导图未包含根节点。');
  }
  int counter = 0;
  MindmapNode convert(_MutableMindNode node) {
    return MindmapNode(
      id: 'mm${counter++}',
      text: node.text,
      depth: node.depth,
      children: List<MindmapNode>.unmodifiable(node.children.map(convert)),
    );
  }

  return MindmapDiagram(root: convert(roots.first), title: title);
}

int _indentOf(String line) {
  int indent = 0;
  for (final int unit in line.codeUnits) {
    MermaidRenderBudget.check();
    if (unit == 32) {
      indent++;
    } else if (unit == 9) {
      indent += 2;
    } else {
      break;
    }
  }
  return indent;
}

String _cleanNodeText(String value) {
  String text = value.trim();
  for (final (String open, String close) in <(String, String)>[
    ('((', '))'),
    ('([', '])'),
    ('[[', ']]'),
    ('{{', '}}'),
    ('[', ']'),
    ('(', ')'),
    ('{', '}'),
  ]) {
    MermaidRenderBudget.check();
    if (text.startsWith(open) &&
        text.endsWith(close) &&
        text.length >= open.length + close.length) {
      text = text.substring(open.length, text.length - close.length).trim();
      break;
    }
  }
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    text = text.substring(1, text.length - 1);
  }
  return text.replaceAll('<br/>', '\n');
}

class _MutableMindNode {
  _MutableMindNode({required this.text, required this.depth});

  final String text;
  final int depth;
  final List<_MutableMindNode> children = <_MutableMindNode>[];
}
