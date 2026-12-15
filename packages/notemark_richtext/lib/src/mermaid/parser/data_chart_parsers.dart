import '../render/render_budget.dart';
import '../models/diagram.dart';
import 'mermaid_parser.dart';

// ── 甘特图 ──────────────────────────────────────────────────────────────

GanttDiagram parseGantt(String source) {
  final List<String> lines = mermaidLines(source);
  final List<GanttTask> tasks = <GanttTask>[];
  final List<String?> endExpressions = <String?>[];
  final List<String> sections = <String>[];
  String? title;
  String currentSection = '';
  int index = 0;

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i];
    if (line.isEmpty) {
      continue;
    }
    final String lower = line.toLowerCase();
    if (lower.startsWith('title ')) {
      title = line.substring(6).trim();
      continue;
    }
    if (lower.startsWith('dateformat') ||
        lower.startsWith('axisformat') ||
        lower.startsWith('excludes') ||
        lower.startsWith('todaymarker') ||
        lower.startsWith('tickinterval') ||
        lower.startsWith('inclusiveenddates') ||
        lower.startsWith('topaxis') ||
        lower.startsWith('weekend')) {
      continue;
    }
    if (lower.startsWith('section ')) {
      currentSection = line.substring(8).trim();
      if (!sections.contains(currentSection)) {
        sections.add(currentSection);
      }
      continue;
    }
    final int colon = line.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    final String name = line.substring(0, colon).trim();
    final List<String> parts = line
        .substring(colon + 1)
        .split(',')
        .map((String e) => e.trim())
        .toList();
    if (parts.isEmpty) {
      continue;
    }
    final String tags = parts.first;
    String? id;
    String? start;
    String? end;
    if (parts.length >= 3) {
      if (_parseDate(parts[1]) != null ||
          parts[1].toLowerCase().startsWith('after ')) {
        start = parts[1];
        end = parts[2];
      } else {
        id = parts[1];
        start = parts.length > 2 ? parts[2] : null;
        end = parts.length > 3 ? parts[3] : null;
      }
    } else if (parts.length == 2) {
      start = parts[1];
    }
    if (start == null) {
      continue;
    }
    final bool done = tags.contains('done');
    final bool active = tags.contains('active');
    final bool crit = tags.contains('crit');
    final bool milestone = tags.contains('milestone');
    tasks.add(
      GanttTask(
        id: id?.isNotEmpty == true ? id! : 'task${index++}',
        name: name,
        section: currentSection,
        start: _parseDate(start) ?? DateTime.now(),
        end: DateTime.now(),
        status: done
            ? GanttStatus.done
            : active
            ? GanttStatus.active
            : crit
            ? GanttStatus.crit
            : GanttStatus.normal,
        milestone: milestone,
        after: start.toLowerCase().startsWith('after ')
            ? start.substring(6).trim()
            : null,
      ),
    );
    // 记录原始结束表达式，稍后统一解析。
    endExpressions.add(end);
  }

  _resolveGantt(tasks, endExpressions);
  if (tasks.isEmpty) {
    throw const MermaidParseException('甘特图未包含任务。');
  }
  return GanttDiagram(tasks: tasks, sections: sections, title: title);
}

void _resolveGantt(List<GanttTask> tasks, List<String?> endExpressions) {
  for (int round = 0; round < tasks.length + 2; round++) {
    MermaidRenderBudget.check();
    bool changed = false;
    for (int i = 0; i < tasks.length; i++) {
      MermaidRenderBudget.check();
      final GanttTask task = tasks[i];
      DateTime start = task.start;
      DateTime end = task.end;
      if (task.after != null) {
        GanttTask? dependency;
        for (final GanttTask candidate in tasks) {
          MermaidRenderBudget.check();
          if (candidate.id == task.after) {
            dependency = candidate;
            break;
          }
        }
        if (dependency != null) {
          start = dependency.end;
        }
      }
      final String? endExpr = endExpressions[i];
      if (endExpr != null) {
        final DateTime? parsed = _parseDate(endExpr);
        if (parsed != null) {
          end = parsed;
        } else {
          final Duration? duration = _parseDuration(endExpr);
          if (duration != null) {
            end = start.add(duration);
          }
        }
      }
      if (end.isBefore(start)) {
        end = start;
      }
      if (start != task.start || end != task.end) {
        tasks[i] = GanttTask(
          id: task.id,
          name: task.name,
          section: task.section,
          start: start,
          end: end,
          status: task.status,
          milestone: task.milestone || !end.isAfter(start),
          after: task.after,
        );
        endExpressions[i] = null;
        changed = true;
      }
    }
    if (!changed) {
      break;
    }
  }
}

DateTime? _parseDate(String? raw) {
  if (raw == null) {
    return null;
  }
  final String value = raw.trim();
  if (value.isEmpty || value.toLowerCase().startsWith('after ')) {
    return null;
  }
  final RegExpMatch? match = RegExp(
    r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$',
  ).firstMatch(value);
  if (match == null) {
    return null;
  }
  return DateTime(
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
  );
}

Duration? _parseDuration(String? raw) {
  if (raw == null) {
    return null;
  }
  final RegExpMatch? match = RegExp(
    r'^(\d+)\s*([dwmh])$',
    caseSensitive: false,
  ).firstMatch(raw.trim());
  if (match == null) {
    return null;
  }
  final int value = int.parse(match.group(1)!);
  return switch (match.group(2)!.toLowerCase()) {
    'w' => Duration(days: value * 7),
    'm' => Duration(days: value * 30),
    'h' => Duration(hours: value),
    _ => Duration(days: value),
  };
}

// ── 看板 ────────────────────────────────────────────────────────────────

KanbanDiagram parseKanban(String source) {
  final List<String> lines = mermaidLines(source);
  final List<KanbanColumn> columns = <KanbanColumn>[];
  String? title;
  String? currentTitle;
  final List<KanbanCard> currentCards = <KanbanCard>[];

  void flush() {
    if (currentTitle != null) {
      columns.add(
        KanbanColumn(
          title: currentTitle!,
          cards: List<KanbanCard>.unmodifiable(currentCards),
        ),
      );
    }
    currentCards.clear();
    currentTitle = null;
  }

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i];
    if (line.trim().isEmpty) {
      continue;
    }
    if (line.trim().toLowerCase().startsWith('title ')) {
      title = line.trim().substring(6).trim();
      continue;
    }
    final RegExpMatch? card = RegExp(r'^\s*\[(.+)\]$').firstMatch(line);
    if (card != null) {
      currentCards.add(KanbanCard(text: card.group(1)!.trim()));
      continue;
    }
    final RegExpMatch? inline = RegExp(
      r'^\s*(.+?)\s*\[(.*)\]$',
    ).firstMatch(line);
    if (inline != null && inline.group(1)!.trim().isNotEmpty) {
      currentCards.add(
        KanbanCard(
          text: inline.group(2)!.trim(),
          metadata: inline.group(1)!.trim(),
        ),
      );
      continue;
    }
    flush();
    currentTitle = line.trim();
  }
  flush();
  if (columns.isEmpty) {
    throw const MermaidParseException('看板未包含任何列。');
  }
  return KanbanDiagram(columns: columns, title: title);
}

// ── 饼图 ────────────────────────────────────────────────────────────────

PieChartDiagram parsePieChart(String source) {
  final List<String> lines = mermaidLines(source);
  final List<PieSlice> slices = <PieSlice>[];
  String? title;
  bool showData = false;
  final RegExp first = RegExp(
    r'^pie(?:\s+showData)?(?:\s+title\s+(.*))?$',
    caseSensitive: false,
  );
  final RegExpMatch? header = first.firstMatch(lines.first.trim());
  if (header != null) {
    if (lines.first.toLowerCase().contains('showdata')) {
      showData = true;
    }
    title = header.group(1)?.trim();
  }
  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i].trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.toLowerCase() == 'showdata') {
      showData = true;
      continue;
    }
    final RegExpMatch? slice = RegExp(
      r'^"?(.*?)"?\s*:\s*([\d.]+)$',
    ).firstMatch(line);
    if (slice != null) {
      slices.add(
        PieSlice(
          label: slice.group(1)!.trim(),
          value: double.parse(slice.group(2)!),
        ),
      );
    }
  }
  if (slices.isEmpty) {
    throw const MermaidParseException('饼图未包含数据。');
  }
  return PieChartDiagram(slices: slices, showData: showData, title: title);
}

// ── 雷达图 ──────────────────────────────────────────────────────────────

RadarDiagram parseRadar(String source) {
  final List<String> lines = mermaidLines(source);
  final List<RadarAxis> axes = <RadarAxis>[];
  final List<RadarCurve> curves = <RadarCurve>[];
  String? title;
  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i].trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.toLowerCase().startsWith('title ')) {
      title = line.substring(6).trim();
      continue;
    }
    if (line.toLowerCase().startsWith('axis ')) {
      final String body = line.substring(5).trim();
      for (final String token in body.split(',')) {
        MermaidRenderBudget.check();
        final RegExpMatch? match = RegExp(
          r'^([A-Za-z0-9_\-]+)(?:\["(.*?)"\])?$',
        ).firstMatch(token.trim());
        if (match != null) {
          axes.add(
            RadarAxis(label: match.group(2) ?? match.group(1)!, max: 100),
          );
        }
      }
      continue;
    }
    if (line.toLowerCase().startsWith('curve ')) {
      final RegExpMatch? match = RegExp(
        r'^curve\s+([A-Za-z0-9_\-]+)(?:\["(.*?)"\])?\s*\{(.*)\}$',
        caseSensitive: false,
      ).firstMatch(line);
      if (match != null) {
        final List<double> values = match
            .group(3)!
            .split(',')
            .map((String value) => double.tryParse(value.trim()) ?? 0)
            .toList();
        curves.add(
          RadarCurve(
            name: match.group(2) ?? match.group(1)!,
            values: values,
            colorIndex: curves.length,
          ),
        );
      }
      continue;
    }
    if (line.toLowerCase().startsWith('max ')) {
      final double? max = double.tryParse(line.substring(4).trim());
      if (max != null && axes.isNotEmpty) {
        for (int a = 0; a < axes.length; a++) {
          MermaidRenderBudget.check();
          axes[a] = RadarAxis(label: axes[a].label, max: max);
        }
      }
    }
  }
  if (curves.isEmpty) {
    throw const MermaidParseException('雷达图未包含数据曲线。');
  }
  if (axes.isEmpty) {
    final int count = curves
        .map((RadarCurve curve) => curve.values.length)
        .fold<int>(0, (int a, int b) => a > b ? a : b);
    for (int i = 0; i < count; i++) {
      MermaidRenderBudget.check();
      axes.add(RadarAxis(label: 'A${i + 1}', max: 100));
    }
  }
  return RadarDiagram(axes: axes, curves: curves, title: title);
}

// ── 时间线 ──────────────────────────────────────────────────────────────

TimelineDiagram parseTimeline(String source) {
  final List<String> lines = mermaidLines(source);
  final List<TimelineSection> sections = <TimelineSection>[];
  String? title;
  String? sectionTitle;
  final List<TimelineEvent> events = <TimelineEvent>[];

  void flush() {
    if (sectionTitle != null) {
      sections.add(
        TimelineSection(
          title: sectionTitle,
          events: List<TimelineEvent>.unmodifiable(events),
        ),
      );
    }
    events.clear();
  }

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i].trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.toLowerCase().startsWith('title ')) {
      title = line.substring(6).trim();
      continue;
    }
    if (line.toLowerCase().startsWith('section ')) {
      flush();
      sectionTitle = line.substring(8).trim();
      continue;
    }
    final List<String> parts = line
        .split(':')
        .map((String e) => e.trim())
        .toList();
    if (parts.length >= 2) {
      final String period = parts.first;
      for (final String text in parts.sublist(1)) {
        MermaidRenderBudget.check();
        if (text.isNotEmpty) {
          events.add(TimelineEvent(period: period, text: text));
        }
      }
    }
  }
  flush();
  if (sections.isEmpty) {
    throw const MermaidParseException('时间线未包含分区或事件。');
  }
  return TimelineDiagram(sections: sections, title: title);
}

// ── XY 图 ───────────────────────────────────────────────────────────────

XYChartDiagram parseXYChart(String source) {
  final List<String> lines = mermaidLines(source);
  final List<String> categories = <String>[];
  final List<XYSeries> series = <XYSeries>[];
  String? title;
  String? yLabel;
  double yMin = 0;
  double yMax = 0;

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i].trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.toLowerCase().startsWith('title ')) {
      title = line.substring(6).trim();
      continue;
    }
    if (line.toLowerCase().startsWith('x-axis ')) {
      final String body = line.substring(7).trim();
      if (body.startsWith('[')) {
        categories.addAll(_parseQuotedList(body));
      } else {
        final RegExpMatch? range = RegExp(
          r'(.+?)\s*-->\s*(.+)',
        ).firstMatch(body);
        if (range != null) {
          final double? from = double.tryParse(range.group(1)!.trim());
          final double? to = double.tryParse(range.group(2)!.trim());
          if (from != null && to != null) {
            for (int v = from.toInt(); v <= to.toInt(); v++) {
              MermaidRenderBudget.check();
              categories.add('$v');
            }
          }
        }
      }
      continue;
    }
    if (line.toLowerCase().startsWith('y-axis ')) {
      final String body = line.substring(7).trim();
      final RegExpMatch? quoted = RegExp(r'"(.*?)"\s*(.*)$').firstMatch(body);
      if (quoted != null) {
        yLabel = quoted.group(1);
      }
      final RegExpMatch? range = RegExp(
        r'(.+?)\s*-->\s*(.+)',
      ).firstMatch(quoted?.group(2) ?? body);
      if (range != null) {
        yMin = double.tryParse(range.group(1)!.trim()) ?? yMin;
        yMax = double.tryParse(range.group(2)!.trim()) ?? yMax;
      }
      continue;
    }
    final RegExpMatch? bar = RegExp(
      r'^bar\s*\[(.*)\]$',
      caseSensitive: false,
    ).firstMatch(line);
    if (bar != null) {
      series.add(
        XYSeries(
          name: 'bar',
          values: _parseNumberList(bar.group(1)!),
          isBar: true,
          colorIndex: series.length,
        ),
      );
      continue;
    }
    final RegExpMatch? lineSeries = RegExp(
      r'^line\s*\[(.*)\]$',
      caseSensitive: false,
    ).firstMatch(line);
    if (lineSeries != null) {
      series.add(
        XYSeries(
          name: 'line',
          values: _parseNumberList(lineSeries.group(1)!),
          isBar: false,
          colorIndex: series.length,
        ),
      );
    }
  }
  if (categories.isEmpty) {
    final int maxLength = series.fold<int>(
      0,
      (int a, XYSeries s) => a > s.values.length ? a : s.values.length,
    );
    for (int i = 0; i < maxLength; i++) {
      MermaidRenderBudget.check();
      categories.add('${i + 1}');
    }
  }
  if (yMax <= yMin) {
    final double maxValue = series
        .expand((XYSeries s) => s.values)
        .fold<double>(0, (double a, double b) => a > b ? a : b);
    yMax = maxValue <= 0 ? 10 : maxValue * 1.1;
  }
  if (series.isEmpty) {
    throw const MermaidParseException('XY 图未包含 bar/line 数据。');
  }
  return XYChartDiagram(
    categories: categories,
    series: series,
    yLabel: yLabel,
    yMin: yMin,
    yMax: yMax,
    title: title,
  );
}

List<double> _parseNumberList(String raw) => raw
    .split(',')
    .map((String value) => double.tryParse(value.trim()) ?? 0)
    .toList();

List<String> _parseQuotedList(String raw) {
  final List<String> result = <String>[];
  for (final RegExpMatch match in RegExp(r'"([^"]*)"').allMatches(raw)) {
    MermaidRenderBudget.check();
    result.add(match.group(1)!);
  }
  if (result.isEmpty) {
    result.addAll(
      raw
          .replaceAll('[', '')
          .replaceAll(']', '')
          .split(',')
          .map((String e) => e.trim())
          .where((String e) => e.isNotEmpty),
    );
  }
  return result;
}
