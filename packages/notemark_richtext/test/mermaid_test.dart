import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

const Map<String, String> samples = <String, String>{
  'flowchart': '''
flowchart TD
  A[开始] --> B{判断}
  B -->|是| C((完成))
  B -->|否| D[重试]
  D -.-> B
''',
  'sequence': '''
sequenceDiagram
  participant A as Alice
  participant B as Bob
  A->>B: 你好
  B-->>A: 收到
  Note right of A: 备注
  loop 每天
    A->>B: 同步
  end
''',
  'gantt': '''
gantt
  title 计划
  dateFormat YYYY-MM-DD
  section 阶段一
  设计 :done, d1, 2026-01-01, 2026-01-05
  开发 :active, d2, after d1, 5d
  section 阶段二
  发布 :crit, milestone, 2026-02-01, 0d
''',
  'kanban': '''
kanban
  Todo
    [任务1]
    [任务2]
  Done
    [任务3]
''',
  'mindmap': '''
mindmap
  root((中心))
    分支1
      子节点
    分支2
''',
  'pie': '''
pie title 比例
  "A" : 40
  "B" : 60
''',
  'radar': '''
radar-beta
  axis A["速度"], B["力量"], C["技巧"]
  curve c1["选手"]{80, 60, 90}
''',
  'timeline': '''
timeline
  title 历程
  section 阶段一
    2026-01 : 事件A : 事件B
  section 阶段二
    2026-06 : 事件C
''',
  'xy': '''
xychart-beta
  title 销售
  x-axis ["一月","二月","三月"]
  y-axis "数量" 0 --> 100
  bar [10, 20, 30]
  line [15, 25, 35]
''',
};

void main() {
  test('九类图表均可解析', () {
    final Map<String, MermaidChartType> expected = <String, MermaidChartType>{
      'flowchart': MermaidChartType.flowchart,
      'sequence': MermaidChartType.sequence,
      'gantt': MermaidChartType.gantt,
      'kanban': MermaidChartType.kanban,
      'mindmap': MermaidChartType.mindmap,
      'pie': MermaidChartType.pie,
      'radar': MermaidChartType.radar,
      'timeline': MermaidChartType.timeline,
      'xy': MermaidChartType.xyChart,
    };
    for (final MapEntry<String, String> sample in samples.entries) {
      final MermaidChartModel diagram = parseMermaid(sample.value);
      expect(diagram.type, expected[sample.key], reason: sample.key);
    }
  });

  test('九类图表均可布局为场景', () {
    final MermaidStyleConfig style = MermaidStyleConfig.fromTheme(
      ThemeData.light(),
      maxWidth: 800,
    );
    const NativeMermaidRenderService service = NativeMermaidRenderService();
    for (final MapEntry<String, String> sample in samples.entries) {
      final MermaidRenderResult result = service.renderSync(
        sample.value,
        style: style,
        maxWidth: 800,
        timeout: const Duration(seconds: 5),
      );
      expect(result.scene.elements, isNotEmpty, reason: sample.key);
      expect(result.scene.size.width, greaterThan(80), reason: sample.key);
      expect(result.scene.size.height, greaterThan(40), reason: sample.key);
      expect(
        result.elapsed,
        lessThanOrEqualTo(const Duration(seconds: 5)),
        reason: sample.key,
      );
    }
  });

  test('九类图表场景均可实际绘制', () {
    final MermaidStyleConfig style = MermaidStyleConfig.fromTheme(
      ThemeData.light(),
      maxWidth: 800,
    );
    const NativeMermaidRenderService service = NativeMermaidRenderService();
    for (final MapEntry<String, String> sample in samples.entries) {
      final MermaidRenderResult result = service.renderSync(
        sample.value,
        style: style,
        maxWidth: 800,
      );
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder);
      MermaidScenePainter(scene: result.scene).paint(canvas, result.scene.size);
      final ui.Picture picture = recorder.endRecording();
      expect(picture, isNotNull, reason: sample.key);
      picture.dispose();
    }
  });

  test('流程图方向与形状解析', () {
    final MermaidChartModel diagram = parseMermaid(samples['flowchart']!);
    expect(diagram, isA<FlowchartDiagram>());
    final FlowchartDiagram flowchart = diagram as FlowchartDiagram;
    expect(flowchart.direction, FlowchartDirection.topBottom);
    expect(
      flowchart.nodes.map((FlowchartNode n) => n.shape),
      contains(FlowchartNodeShape.diamond),
    );
    expect(
      flowchart.nodes.map((FlowchartNode n) => n.shape),
      contains(FlowchartNodeShape.circle),
    );
    expect(
      flowchart.edges.any(
        (FlowchartEdge e) => e.style == FlowchartEdgeStyle.dashed,
      ),
      isTrue,
    );
  });

  test('饼图数据与渲染百分比', () {
    final MermaidChartModel diagram = parseMermaid(samples['pie']!);
    final PieChartDiagram pie = diagram as PieChartDiagram;
    expect(pie.slices.length, 2);
    expect(
      pie.slices
          .map((PieSlice s) => s.value)
          .reduce((double a, double b) => a + b),
      100,
    );

    final MermaidStyleConfig style = MermaidStyleConfig.fromTheme(
      ThemeData.light(),
      maxWidth: 800,
    );
    final MermaidRenderResult result = const NativeMermaidRenderService()
        .renderSync(samples['pie']!, style: style, maxWidth: 800);
    expect(result.scene.elements.whereType<SceneArc>().length, 2);
  });

  test('时序图消息与注释', () {
    final SequenceDiagram sequence =
        parseMermaid(samples['sequence']!) as SequenceDiagram;
    expect(sequence.participants.length, 2);
    expect(sequence.messages.length, 3);
    expect(sequence.notes.length, 1);
    expect(sequence.blocks.single.kind, 'loop');
  });

  test('甘特 after 依赖与里程碑', () {
    final GanttDiagram gantt = parseMermaid(samples['gantt']!) as GanttDiagram;
    expect(gantt.tasks.length, 3);
    final GanttTask second = gantt.tasks
        .where((GanttTask t) => t.name == '开发')
        .single;
    final GanttTask first = gantt.tasks
        .where((GanttTask t) => t.name == '设计')
        .single;
    expect(second.start, first.end);
    expect(gantt.tasks.where((GanttTask t) => t.milestone), isNotEmpty);
  });

  test('错误语法返回渲染失败', () {
    final MermaidStyleConfig style = MermaidStyleConfig.fromTheme(
      ThemeData.light(),
    );
    expect(
      () => const NativeMermaidRenderService().renderSync(
        'flowchart TD',
        style: style,
      ),
      throwsA(isA<MermaidRenderFailure>()),
    );
  });

  testWidgets('Mermaid 组件异步渲染', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MermaidDiagram(source: samples['pie']!),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 800));
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('渲染失败降级为源码', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: const Scaffold(body: MermaidDiagram(source: 'flowchart TD')),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 800));
    expect(find.textContaining('Mermaid 渲染失败'), findsOneWidget);
    expect(find.textContaining('flowchart TD'), findsOneWidget);
  });
}
