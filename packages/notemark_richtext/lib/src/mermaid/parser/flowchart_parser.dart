import '../render/render_budget.dart';
import 'package:material_ui/material_ui.dart' show Color;

import '../models/diagram.dart';
import '../painter/color_utils.dart';
import 'mermaid_parser.dart';

/// 流程图解析：节点形状、边类型、subgraph、style / classDef。
FlowchartDiagram parseFlowchart(String source) {
  final List<String> lines = mermaidLines(source);
  String? title;
  FlowchartDirection direction = FlowchartDirection.topBottom;
  String? firstLine;
  for (final String line in lines) {
    MermaidRenderBudget.check();
    if (line.isEmpty) {
      continue;
    }
    firstLine = line;
    break;
  }
  if (firstLine == null) {
    throw const MermaidParseException('流程图缺少 graph/flowchart 声明。', line: 1);
  }
  final RegExp declaration = RegExp(
    r'^(graph|flowchart)\s+([A-Za-z]{2})?',
    caseSensitive: false,
  );
  final RegExpMatch? declarationMatch = declaration.firstMatch(firstLine);
  if (declarationMatch == null) {
    throw MermaidParseException('无法识别流程图声明：$firstLine', line: 1);
  }
  direction = FlowchartDirection.fromWire(declarationMatch.group(2));

  final Map<String, FlowchartNode> nodes = <String, FlowchartNode>{};
  final List<FlowchartEdge> edges = <FlowchartEdge>[];
  final List<FlowchartGroup> groups = <FlowchartGroup>[];
  final Map<String, MermaidNodeStyle> classes = <String, MermaidNodeStyle>{};
  final List<(List<String>, String)> classAssignments =
      <(List<String>, String)>[];
  final List<String> groupStack = <String>[];
  final Map<String, String> groupLabels = <String, String>{};
  final Map<String, List<String>> groupNodes = <String, List<String>>{};

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    String line = lines[i];
    if (line.isEmpty) {
      continue;
    }
    if (line.toLowerCase().startsWith('title ')) {
      title = line.substring(6).trim();
      continue;
    }
    if (line.toLowerCase().startsWith('subgraph ')) {
      final String rest = line.substring(9).trim();
      final RegExpMatch? group = RegExp(
        r'^([A-Za-z0-9_\-]+)\s*(?:\[(.*)\])?$',
      ).firstMatch(rest);
      final String id = group?.group(1) ?? rest;
      groupLabels[id] = group?.group(2)?.trim() ?? (group == null ? rest : id);
      groupStack.add(id);
      groupNodes.putIfAbsent(id, () => <String>[]);
      continue;
    }
    if (line.toLowerCase() == 'end') {
      if (groupStack.isNotEmpty) {
        groupStack.removeLast();
      }
      continue;
    }
    if (line.toLowerCase().startsWith('style ')) {
      final RegExpMatch? style = RegExp(
        r'^style\s+([A-Za-z0-9_\-,]+)\s+(.+)$',
        caseSensitive: false,
      ).firstMatch(line);
      if (style != null) {
        final MermaidNodeStyle nodeStyle = _parseStyle(style.group(2)!);
        for (final String id in style.group(1)!.split(',')) {
          MermaidRenderBudget.check();
          final FlowchartNode? existing = nodes[id.trim()];
          if (existing != null) {
            nodes[id.trim()] = FlowchartNode(
              id: existing.id,
              label: existing.label,
              shape: existing.shape,
              style: existing.style.merge(nodeStyle),
              groupId: existing.groupId,
            );
          }
        }
      }
      continue;
    }
    if (line.toLowerCase().startsWith('classdef ')) {
      final RegExpMatch? classDef = RegExp(
        r'^classDef\s+([A-Za-z0-9_\-]+)\s+(.+)$',
        caseSensitive: false,
      ).firstMatch(line);
      if (classDef != null) {
        classes[classDef.group(1)!] = _parseStyle(classDef.group(2)!);
      }
      continue;
    }
    if (line.toLowerCase().startsWith('class ')) {
      final RegExpMatch? classLine = RegExp(
        r'^class\s+([A-Za-z0-9_\-,]+)\s+([A-Za-z0-9_\-]+)$',
        caseSensitive: false,
      ).firstMatch(line);
      if (classLine != null) {
        classAssignments.add((
          classLine.group(1)!.split(',').map((String e) => e.trim()).toList(),
          classLine.group(2)!,
        ));
      }
      continue;
    }
    if (line.toLowerCase().startsWith('linkstyle') ||
        line.toLowerCase().startsWith('click')) {
      continue;
    }

    final _EdgeLine? edgeLine = _parseEdgeLine(line);
    if (edgeLine == null) {
      // 独立的节点声明。
      final _NodeRef? node = _parseNodeRef(line);
      if (node != null) {
        _putNode(
          nodes,
          node,
          groupStack.isEmpty ? null : groupStack.last,
          groupNodes,
        );
      }
      continue;
    }
    final _NodeRef? sourceRef = _parseNodeRef(edgeLine.source);
    final _NodeRef? targetRef = _parseNodeRef(edgeLine.target);
    if (sourceRef == null || targetRef == null) {
      continue;
    }
    _putNode(
      nodes,
      sourceRef,
      groupStack.isEmpty ? null : groupStack.last,
      groupNodes,
    );
    _putNode(
      nodes,
      targetRef,
      groupStack.isEmpty ? null : groupStack.last,
      groupNodes,
    );
    edges.add(
      FlowchartEdge(
        from: sourceRef.id,
        to: targetRef.id,
        label: edgeLine.label,
        style: edgeLine.style,
        bidirectional: edgeLine.bidirectional,
        arrowStart: edgeLine.arrowStart,
        arrowEnd: edgeLine.arrowEnd,
      ),
    );
  }

  for (final (List<String> ids, String className) in classAssignments) {
    MermaidRenderBudget.check();
    final MermaidNodeStyle? style = classes[className];
    if (style == null) {
      continue;
    }
    for (final String id in ids) {
      MermaidRenderBudget.check();
      final FlowchartNode? node = nodes[id];
      if (node != null) {
        nodes[id] = FlowchartNode(
          id: node.id,
          label: node.label,
          shape: node.shape,
          style: node.style.merge(style),
          groupId: node.groupId,
        );
      }
    }
  }

  for (final MapEntry<String, List<String>> entry in groupNodes.entries) {
    MermaidRenderBudget.check();
    if (entry.value.isNotEmpty) {
      groups.add(
        FlowchartGroup(
          id: entry.key,
          label: groupLabels[entry.key] ?? entry.key,
          nodeIds: List<String>.unmodifiable(entry.value),
        ),
      );
    }
  }

  if (nodes.isEmpty) {
    throw const MermaidParseException('流程图未包含任何节点。');
  }
  return FlowchartDiagram(
    direction: direction,
    title: title,
    nodes: List<FlowchartNode>.unmodifiable(nodes.values),
    edges: List<FlowchartEdge>.unmodifiable(edges),
    groups: List<FlowchartGroup>.unmodifiable(groups),
  );
}

void _putNode(
  Map<String, FlowchartNode> nodes,
  _NodeRef ref,
  String? groupId,
  Map<String, List<String>> groupNodes,
) {
  final FlowchartNode? existing = nodes[ref.id];
  if (existing == null) {
    nodes[ref.id] = FlowchartNode(
      id: ref.id,
      label: ref.label,
      shape: ref.shape,
      groupId: groupId,
    );
  } else if (ref.explicit) {
    nodes[ref.id] = FlowchartNode(
      id: ref.id,
      label: ref.label,
      shape: ref.shape,
      style: existing.style,
      groupId: existing.groupId ?? groupId,
    );
  }
  if (groupId != null) {
    final List<String> ids = groupNodes.putIfAbsent(groupId, () => <String>[]);
    if (!ids.contains(ref.id)) {
      ids.add(ref.id);
    }
  }
}

MermaidNodeStyle _parseStyle(String raw) {
  Color? fill;
  Color? stroke;
  Color? textColor;
  double strokeWidth = 1.4;
  bool dashed = false;
  for (final String part in raw.split(',')) {
    MermaidRenderBudget.check();
    final int colon = part.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    final String key = part.substring(0, colon).trim().toLowerCase();
    final String value = part.substring(colon + 1).trim();
    switch (key) {
      case 'fill':
        fill = parseMermaidColor(value);
      case 'stroke':
        stroke = parseMermaidColor(value);
      case 'color':
        textColor = parseMermaidColor(value);
      case 'stroke-width':
        strokeWidth = double.tryParse(value) ?? strokeWidth;
      case 'stroke-dasharray':
        dashed = value != '0';
    }
  }
  return MermaidNodeStyle(
    fill: fill,
    stroke: stroke,
    textColor: textColor,
    strokeWidth: strokeWidth,
    dashed: dashed,
  );
}

_NodeRef? _parseNodeRef(String raw) {
  String text = raw.trim();
  if (text.isEmpty) {
    return null;
  }
  final RegExpMatch? idMatch = RegExp(r'^([A-Za-z0-9_\-.]+)').firstMatch(text);
  if (idMatch == null) {
    return null;
  }
  final String id = idMatch.group(1)!;
  text = text.substring(id.length).trim();
  if (text.isEmpty) {
    return _NodeRef(
      id: id,
      label: id,
      shape: FlowchartNodeShape.rectangle,
      explicit: false,
    );
  }
  final (String label, FlowchartNodeShape shape)? parsed = _parseShape(text);
  if (parsed == null) {
    return _NodeRef(
      id: id,
      label: id,
      shape: FlowchartNodeShape.rectangle,
      explicit: false,
    );
  }
  return _NodeRef(
    id: id,
    label: _cleanLabel(parsed.$1),
    shape: parsed.$2,
    explicit: true,
  );
}

(String, FlowchartNodeShape)? _parseShape(String raw) {
  final String text = raw.trim();
  for (final (String open, String close, FlowchartNodeShape shape)
      in <(String, String, FlowchartNodeShape)>[
        ('[[', ']]', FlowchartNodeShape.subroutine),
        ('([', '])', FlowchartNodeShape.stadium),
        ('[(', ')]', FlowchartNodeShape.cylinder),
        ('((', '))', FlowchartNodeShape.circle),
        ('{{', '}}', FlowchartNodeShape.hexagon),
        ('[', ']', FlowchartNodeShape.rectangle),
        ('(', ')', FlowchartNodeShape.rounded),
        ('{', '}', FlowchartNodeShape.diamond),
        ('>', ']', FlowchartNodeShape.flag),
      ]) {
    MermaidRenderBudget.check();
    if (text.startsWith(open) &&
        text.endsWith(close) &&
        text.length >= open.length + close.length) {
      final String label = text
          .substring(open.length, text.length - close.length)
          .trim();
      return (_unquote(label), shape);
    }
  }
  return null;
}

_EdgeLine? _parseEdgeLine(String line) {
  final RegExpMatch? textEdge = RegExp(
    r'^(.+?)\s+--\s+(.+?)\s+-->\s+(.+)$',
  ).firstMatch(line);
  if (textEdge != null) {
    return _EdgeLine(
      source: textEdge.group(1)!.trim(),
      target: textEdge.group(3)!.trim(),
      label: textEdge.group(2)!.trim(),
      style: FlowchartEdgeStyle.solid,
    );
  }
  final RegExpMatch? thickTextEdge = RegExp(
    r'^(.+?)\s+==\s+(.+?)\s+==>\s+(.+)$',
  ).firstMatch(line);
  if (thickTextEdge != null) {
    return _EdgeLine(
      source: thickTextEdge.group(1)!.trim(),
      target: thickTextEdge.group(3)!.trim(),
      label: thickTextEdge.group(2)!.trim(),
      style: FlowchartEdgeStyle.thick,
    );
  }
  final RegExpMatch? dottedTextEdge = RegExp(
    r'^(.+?)\s+-\.\s+(.+?)\s+\.->\s+(.+)$',
  ).firstMatch(line);
  if (dottedTextEdge != null) {
    return _EdgeLine(
      source: dottedTextEdge.group(1)!.trim(),
      target: dottedTextEdge.group(3)!.trim(),
      label: dottedTextEdge.group(2)!.trim(),
      style: FlowchartEdgeStyle.dashed,
    );
  }

  final RegExp link = RegExp(
    r'^(.+?)\s*(<-->|<==>|-->|---|-\.->|-\.-|==>|===)\s*(?:\|([^|]*)\|\s*)?(.+)$',
  );
  final RegExpMatch? match = link.firstMatch(line);
  if (match == null) {
    return null;
  }
  final String token = match.group(2)!;
  final String? label = match.group(3)?.trim();
  final String target = match.group(4)!.trim();
  if (target.isEmpty) {
    return null;
  }
  final bool bidirectional = token.startsWith('<');
  final bool dashed = token.contains('.');
  final bool thick = token.contains('=');
  final bool arrow = token.endsWith('>');
  return _EdgeLine(
    source: match.group(1)!.trim(),
    target: target,
    label: (label == null || label.isEmpty) ? null : label,
    style: dashed
        ? FlowchartEdgeStyle.dashed
        : thick
        ? FlowchartEdgeStyle.thick
        : FlowchartEdgeStyle.solid,
    bidirectional: bidirectional,
    arrowStart: bidirectional,
    arrowEnd: arrow,
  );
}

String _unquote(String value) {
  final String trimmed = value.trim();
  if (trimmed.length >= 2 &&
      ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
          (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed;
}

String _cleanLabel(String value) =>
    value.replaceAll('<br/>', '\n').replaceAll('<br>', '\n');

class _NodeRef {
  const _NodeRef({
    required this.id,
    required this.label,
    required this.shape,
    required this.explicit,
  });

  final String id;
  final String label;
  final FlowchartNodeShape shape;
  final bool explicit;
}

class _EdgeLine {
  const _EdgeLine({
    required this.source,
    required this.target,
    this.label,
    this.style = FlowchartEdgeStyle.solid,
    this.bidirectional = false,
    this.arrowStart = false,
    this.arrowEnd = true,
  });

  final String source;
  final String target;
  final String? label;
  final FlowchartEdgeStyle style;
  final bool bidirectional;
  final bool arrowStart;
  final bool arrowEnd;
}
