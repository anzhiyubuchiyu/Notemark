import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_view.dart';

void main() {
  const AssistantMemoryModule first = AssistantMemoryModule(
    id: 'module-a',
    name: '项目甲',
    updatedMs: 1,
  );
  const AssistantMemoryModule second = AssistantMemoryModule(
    id: 'module-b',
    name: '项目乙',
    updatedMs: 2,
  );

  Widget wrap(Widget child) => MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: Scaffold(body: SizedBox(width: 420, height: 320, child: child)),
  );

  testWidgets('三维记忆视图展示模块数量与激活节点', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const AssistantMemoryGraph3D(
          modules: <AssistantMemoryModule>[first, second],
          activeModuleId: 'module-a',
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));

    expect(find.text('0 条记忆'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('三维记忆视图在空模块与拖拽旋转下不抛异常', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(const AssistantMemoryGraph3D(modules: <AssistantMemoryModule>[])),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('0 条记忆'), findsOneWidget);

    await tester.pumpWidget(
      wrap(
        const AssistantMemoryGraph3D(
          modules: <AssistantMemoryModule>[first, second],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await tester.drag(
      find.byType(AssistantMemoryGraph3D),
      const Offset(60, -30),
    );
    await tester.pump(const Duration(milliseconds: 16));

    expect(tester.takeException(), isNull);
  });

  testWidgets('放大旋转后越界节点由裁剪消失，不驻留边界', (WidgetTester tester) async {
    // 多个模块把节点铺满球面，更容易暴露越界。
    final List<AssistantMemoryModule> modules = <AssistantMemoryModule>[
      for (int i = 0; i < 24; i++)
        AssistantMemoryModule(id: 'm-$i', name: '节点 $i', updatedMs: i),
    ];
    final AssistantMemoryGraphSnapshot snapshot =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: modules,
          records: const <AssistantMemoryRecord>[],
        );
    const Size size = Size(420, 320);

    // 放大后投影允许越界：越界部分会被外层 ClipRect 裁掉，
    // 节点因此「飞出」界面而不是被夹在边界上。
    bool sawOutOfBounds = false;
    for (final double zoom in <double>[1, 2, 4]) {
      for (final double yaw in <double>[-3, .6, 2.5]) {
        final List<Offset> points = projectMemoryGraphNodes(
          snapshot.nodes,
          size,
          yaw: yaw,
          pitch: .3,
          zoom: zoom,
        );
        expect(points, hasLength(snapshot.nodes.length));
        for (final Offset point in points) {
          if (point.dx < 0 ||
              point.dx > size.width ||
              point.dy < 0 ||
              point.dy > size.height) {
            sawOutOfBounds = true;
          }
        }
      }
    }
    expect(sawOutOfBounds, isTrue, reason: '放大后应有节点投影越出视图，说明不再被夹在边界上');

    await tester.pumpWidget(
      wrap(AssistantMemoryGraph3D(modules: modules, activeModuleId: 'm-0')),
    );
    await tester.pump(const Duration(milliseconds: 16));
    // 渲染层用 ClipRect 裁掉越界节点，界面不出现溢出异常。
    expect(find.byType(ClipRect), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('三维图谱的悬停命中', () {
    test('指针离谁近就命中谁', () {
      final String? hit = memoryGraphHoveredNodeId(
        candidates: const <MemoryGraphHoverCandidate>[
          (id: 'near', center: Offset(100, 100), depth: .6),
          (id: 'far', center: Offset(108, 100), depth: .1),
        ],
        pointer: const Offset(102, 100),
      );
      expect(hit, 'near');
    });

    test('投影完全重叠时只命中更靠前（画在上层）的节点', () {
      final String? hit = memoryGraphHoveredNodeId(
        candidates: const <MemoryGraphHoverCandidate>[
          (id: 'back', center: Offset(100, 100), depth: .8),
          (id: 'front', center: Offset(100, 100), depth: .2),
        ],
        pointer: const Offset(100, 100),
      );
      expect(hit, 'front', reason: '重叠区域不能同时命中两个节点');
    });

    test('两个节点都在命中半径内且距离相同时取更靠前的那个', () {
      final String? hit = memoryGraphHoveredNodeId(
        candidates: const <MemoryGraphHoverCandidate>[
          (id: 'back', center: Offset(100, 100), depth: .9),
          (id: 'front', center: Offset(112, 100), depth: .3),
        ],
        pointer: const Offset(106, 100),
      );
      expect(hit, 'front');
    });

    test('指针为空、拖动旋转或超出命中半径时都不命中', () {
      const List<MemoryGraphHoverCandidate> candidates =
          <MemoryGraphHoverCandidate>[
            (id: 'only', center: Offset(100, 100), depth: .4),
          ];
      expect(
        memoryGraphHoveredNodeId(candidates: candidates, pointer: null),
        isNull,
        reason: '指针离开画布或拖动旋转中不画悬停',
      );
      expect(
        memoryGraphHoveredNodeId(
          candidates: candidates,
          pointer: const Offset(130, 100),
        ),
        isNull,
      );
      expect(
        memoryGraphHoveredNodeId(
          candidates: candidates,
          pointer: const Offset(104, 100),
        ),
        'only',
      );
    });
  });
}
