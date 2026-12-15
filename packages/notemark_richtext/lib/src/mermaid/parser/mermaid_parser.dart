import '../render/render_budget.dart';
import '../models/diagram.dart';
import 'flowchart_parser.dart';
import 'mindmap_parser.dart';
import 'sequence_parser.dart';
import 'data_chart_parsers.dart';

/// Mermaid 语法错误。
class MermaidParseException implements Exception {
  const MermaidParseException(this.message, {this.line});

  final String message;
  final int? line;

  @override
  String toString() => 'MermaidParseException(line $line): $message';
}

/// 取出去空行、去注释后的源码行。
List<String> mermaidLines(String source) {
  final List<String> result = <String>[];
  for (final String raw
      in source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
    MermaidRenderBudget.check();
    final String withoutComment = raw.split('%%').first.trimRight();
    result.add(withoutComment);
  }
  return result;
}

/// 总入口：识别图表类型并分派。
MermaidChartModel parseMermaid(String source) {
  final List<String> lines = mermaidLines(source);
  int index = -1;
  String first = '';
  for (int i = 0; i < lines.length; i++) {
    MermaidRenderBudget.check();
    if (lines[i].trim().isNotEmpty) {
      index = i;
      first = lines[i].trim();
      break;
    }
  }
  if (index < 0) {
    throw const MermaidParseException('Mermaid 源码为空。', line: 0);
  }
  final String lower = first.toLowerCase();
  if (lower.startsWith('graph') || lower.startsWith('flowchart')) {
    return parseFlowchart(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('sequencediagram')) {
    return parseSequence(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('gantt')) {
    return parseGantt(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('kanban')) {
    return parseKanban(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('mindmap')) {
    return parseMindmap(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('pie')) {
    return parsePieChart(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('radar')) {
    return parseRadar(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('timeline')) {
    return parseTimeline(lines.sublist(index).join('\n'));
  }
  if (lower.startsWith('xychart')) {
    return parseXYChart(lines.sublist(index).join('\n'));
  }
  throw MermaidParseException('无法识别的 Mermaid 图表类型：$first', line: index + 1);
}
