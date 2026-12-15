import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/aoci_graph_source.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_graph.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_runtime.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_2d.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_levels.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_mindmap.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_projection.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

const Key _previewKey = ValueKey<String>('memory-graph-preview');
const String _objectId = 'code:lib/persist/session_store.dart';

/// 页面里可用的模型配置桩：模块初始化入口需要它才可点。
const AiProviderConfig _testConfig = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: 'test',
);

/// 工作目录派生的项目标识：图谱与下拉都只显示它的显示名。
const String _workspaceProjectId = 'ws-0123456789abcdef';
const bool _capturePreview = bool.fromEnvironment('MEMORY_GRAPH_PREVIEW');

/// 真实应用库里的两条项目：鹈鹕测试没有模块，senbonix 有 37 个模块，两条都还没有记忆条目。
const String _pelicanProjectId = 'ws-1111111111111111';
const String _senbonixProjectId = 'ws-2222222222222222';

/// senbonix 项目的 37 个模块路径。
const List<String> _senbonixModulePaths = <String>[
  '交付物',
  '交付物/PPTX 成品',
  '交付物/渲染图与预览',
  '产品线',
  '产品线/CO2 激光系列',
  '产品线/HP 喷码系列',
  '产品线/MOPA 激光打标机',
  '产品线/产品图片库',
  '产品线/价格与参数表',
  '产品线/光纤激光系列',
  '产品线/小字符喷码系列',
  '产品线/气动刻字机',
  '产品线/流水线机型选配',
  '产品线/紫外激光系列',
  '产品线/输送机与分页机',
  '品牌与视觉规范',
  '品牌与视觉规范/主题色与设计令牌',
  '品牌与视觉规范/品牌标识与素材',
  '品牌与视觉规范/版式网格与排版样式',
  '商务信息',
  '商务信息/公司主体与联系方式',
  '图像处理',
  '图像处理/产品图裁切与提取',
  '图像处理/图片入库编排',
  '图像处理/水印去除',
  '图像处理/透明背景处理',
  '排版工具',
  '排版工具/文字层级统一',
  '排版工具/版面对齐与页脚',
  '排版工具/边界重算',
  '演示文稿',
  '演示文稿/HTML 演示稿主体',
  '演示文稿/动效与场景动效',
  '演示文稿/导航与总览视图',
  '演示文稿/演示资源与动效库',
  '演示文稿/演讲者模式与讲稿',
  '演示文稿/页面结构与文案',
];

/// 顶部单行标题栏与右侧「更多」菜单入口的定位键：切换项目时矩形保持不变。
final Finder _titleBar = find.byKey(
  const ValueKey<String>('memory-graph-title-bar'),
);
final Finder _moreActions = find.byKey(
  const ValueKey<String>('memory-graph-more-actions'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (_capturePreview) {
    setUpAll(() async {
      final FontLoader fonts = FontLoader(NotemarkTheme.bodyFont)
        ..addFont(
          rootBundle.load(
            'packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
          ),
        )
        ..addFont(
          rootBundle.load(
            'packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
          ),
        );
      await fonts.load();
      final File mono = File('C:/Windows/Fonts/CascadiaMono.ttf');
      if (mono.existsSync()) {
        await (FontLoader(
          NotemarkTheme.monoFont,
        )..addFont(mono.readAsBytes().then(ByteData.sublistView))).load();
      }
    });
  }

  testWidgets('项目目录里的 AOCI 索引自动接入，选中对象可追溯索引与方向', (WidgetTester tester) async {
    final (Directory scratch, Directory fixture) = _writeAociFixture();
    await _pumpGraph(
      tester,
      1220,
      projectRoot: fixture.path,
      aociGovernance: (_) => (baselineExists: true, aligned: false),
    );
    await _waitAttached(tester);
    await _waitAttached(tester);

    // 不再有手动接入入口：目录里存在 aoci.txt 就自动接入。
    expect(find.text('接入 AOCI 索引'), findsNothing);
    expect(find.text('更换 AOCI 索引'), findsNothing);
    expect(find.byTooltip('接入 AOCI 索引'), findsNothing);
    expect(find.byTooltip('更换 AOCI 索引'), findsNothing);
    expect(find.text('关系总览'), findsOneWidget);
    // 来源状态收进「更多」菜单：打开后能看到官方治理状态与 AOCI 索引事实。
    await _openMoreMenu(tester);
    expect(find.textContaining('待维护'), findsOneWidget);
    expect(find.textContaining('AOCI 索引：'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    // 来源轴只有记忆与项目认知两项，默认停在记忆。
    expect(find.text('记忆'), findsOneWidget);
    expect(find.text('项目认知'), findsOneWidget);
    expect(find.text('全部来源'), findsNothing);

    // 认知对象在「项目认知」这条来源轴上。
    await tester.tap(find.text('项目认知'));
    await tester.pumpAndSettle();

    final Finder directory = find.byType(ListView).first;
    final Finder target = find.descendant(
      of: directory,
      matching: find.text('session_store.dart'),
    );
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.text('三级'), findsOneWidget, reason: '认知对象挂在二级记忆下，标题显示三级');
    expect(find.text('查看总览'), findsOneWidget);
    expect(find.text('恢复时先验证事务日志，再替换工作台状态。'), findsOneWidget);
    expect(find.text('aoci.code.txt:4'), findsOneWidget);
    final AssistantMemoryGraph3D graph = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(graph.focusLayout, isTrue);
    expect(graph.selectedId, 'aoci:$_objectId');
    expect(
      graph.graph!.edges.map((edge) => (edge.from, edge.to, edge.relation)),
      containsAll(<(String, String, String)>[
        ('memory:session', 'aoci:$_objectId', '对象引用'),
        (
          'aoci:$_objectId',
          'aoci:code:lib/persist/recovery_log.dart',
          'AOCI 强关系',
        ),
      ]),
    );
    expect(
      graph.graph!.nodes.any((node) => node.id == 'memory:other-project'),
      isFalse,
    );
    if (_capturePreview) await _capture(tester, scratch);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未接入 AOCI 的项目用同一菜单打开项目设置，取消时不创建会话', (tester) async {
    final _GraphService service = _GraphService('repo-folder');
    await _pumpGraph(
      tester,
      1000,
      projectRoot: 'repo-folder',
      service: service,
    );
    // 没有 AOCI 索引也走同一个「更多」菜单里的索引操作。
    expect(
      find.byKey(const ValueKey<String>('memory-graph-more-actions')),
      findsOneWidget,
    );
    expect(find.text('初始化 AOCI 项目'), findsNothing);
    await _openMoreMenu(tester);
    expect(find.text('初始化索引'), findsOneWidget);
    expect(find.text('重建索引'), findsOneWidget);
    await tester.tap(find.text('初始化索引'));
    await tester.pumpAndSettle();
    expect(find.text('AOCI · 初始化索引'), findsOneWidget);
    expect(find.text('repo-folder'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '打开项目 Agent'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    // 菜单第二项走同一个项目设置流程，只换任务与提示词。
    await _openMoreMenu(tester);
    await tester.tap(find.text('重建索引'));
    await tester.pumpAndSettle();
    expect(find.text('AOCI · 重建索引'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.createConversationCalls, 0, reason: '取消不创建会话');
    expect(find.byType(AssistantPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已接入 AOCI 的项目操作菜单只有初始化与重建两项', (WidgetTester tester) async {
    final (Directory _, Directory fixture) = _writeAociFixture();
    await _pumpGraph(
      tester,
      1220,
      service: _GraphService(
        fixture.path,
        aociRuntime: AssistantAociRuntime(_BoundSettings(fixture.path)),
      ),
    );
    await _waitAttached(tester);
    await _openMoreMenu(tester);
    expect(find.text('初始化索引'), findsOneWidget);
    expect(find.text('重建索引'), findsOneWidget);
    expect(find.text('增量维护 / 恢复'), findsNothing);
    expect(find.text('检查治理状态'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('项目下拉只列共用项目，不出现未分类项目', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    final DropdownButton<String> dropdown = tester.widget(
      find.byType(DropdownButton<String>),
    );
    final List<String> values = <String>[
      for (final DropdownMenuItem<String> item in dropdown.items!)
        item.value ?? '',
    ];
    final List<String> labels = <String>[
      for (final DropdownMenuItem<String> item in dropdown.items!)
        (item.child as Text).data ?? '',
    ];

    expect(values, isNot(contains('')), reason: '不再有「全部项目」这一档');
    expect(labels, isNot(contains('全部项目')));
    expect(labels, contains('工作台'));
    expect(labels, contains('其他项目'));
    expect(
      labels,
      isNot(contains('未分类项目')),
      reason: '未分类项目只是无归属时的兜底标识，不作为可选项目出现',
    );
    expect(labels, contains('未关联项目'), reason: '没有项目归属的数据由「未关联项目」兜底');
    expect(labels.last, '未关联项目', reason: '兜底项固定排在最后');
    expect(dropdown.value, 'project', reason: '默认选中第一个登记项目');
  });

  testWidgets('选择项目后按项目筛选记忆', (WidgetTester tester) async {
    // 该桩里另一个项目只有一条记忆，切换后应只剩它。
    await _pumpGraph(tester, 1220);
    final DropdownButton<String> dropdown = tester.widget(
      find.byType(DropdownButton<String>),
    );
    dropdown.onChanged!('other');
    await tester.pumpAndSettle();

    final AssistantMemoryGraph3D graph = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(
      graph.graph!.nodes.any((node) => node.id == 'memory:session'),
      isFalse,
      reason: '另一个项目的记忆不应留在当前项目视图里',
    );
    expect(
      graph.graph!.nodes.any((node) => node.id == 'memory:other-project'),
      isTrue,
    );
  });

  testWidgets('窄窗口可搜索记忆全文并查看来源', (WidgetTester tester) async {
    for (final double width in <double>[320, 375, 414, 768]) {
      await _pumpGraph(tester, width);
      expect(find.byTooltip('搜索图谱'), findsOneWidget, reason: '窄窗口只有这一个搜索入口');
      await tester.tap(find.byTooltip('搜索图谱'));
      await tester.pumpAndSettle();
      final Finder dialog = find.byType(AlertDialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        '崩溃恢复用的工作台检查点',
      );
      await tester.pump();
      await tester.tap(
        find.descendant(of: dialog, matching: find.byType(ListTile)).first,
      );
      await tester.pumpAndSettle();
      if (width < 680) {
        await tester.tap(find.byTooltip('查看证据'));
        await tester.pumpAndSettle();
      }
      expect(find.textContaining('崩溃恢复用的工作台检查点'), findsOneWidget);
      expect(find.text('来源会话'), findsOneWidget);
      expect(find.text('工作台会话'), findsOneWidget, reason: '来源会话显示会话标题');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('记忆节点点击打开来源会话，子代理会话落到父会话', (WidgetTester tester) async {
    final _GraphService service = _GraphService('');
    final List<String> opened = <String>[];
    service.snapshot = AssistantMemoryGraphSnapshot.fromRecords(
      modules: const <AssistantMemoryModule>[],
      records: const <AssistantMemoryRecord>[
        AssistantMemoryRecord(
          id: 'bound',
          conversationId: 'workbench-conversation',
          kind: AssistantMemoryKind.decision,
          projectId: 'project',
          module: '',
          text: '主会话写入的记忆',
          createdMs: 1,
        ),
        AssistantMemoryRecord(
          id: 'sub',
          conversationId: 'workbench-conversation--sub--sub-1',
          kind: AssistantMemoryKind.fact,
          projectId: 'project',
          module: '',
          text: '子代理写入的记忆',
          createdMs: 2,
        ),
      ],
    );
    await _pumpGraph(
      tester,
      1220,
      service: service,
      onOpenConversation: opened.add,
    );
    final Finder directory = find.byType(ListView).first;
    await tester.tap(
      find.descendant(of: directory, matching: find.text('主会话写入的记忆')),
    );
    await tester.pumpAndSettle();
    expect(find.text('来源会话'), findsOneWidget);
    expect(find.text('工作台会话'), findsOneWidget);
    await tester.tap(find.text('打开来源会话'));
    await tester.pumpAndSettle();
    expect(opened, <String>['workbench-conversation']);

    // 子代理子会话在详情里按父会话显示标题，打开也落到父会话。
    await tester.tap(
      find.descendant(of: directory, matching: find.text('子代理写入的记忆')),
    );
    await tester.pumpAndSettle();
    expect(find.text('工作台会话'), findsOneWidget);
    await tester.tap(find.text('打开来源会话'));
    await tester.pumpAndSettle();
    expect(opened, <String>[
      'workbench-conversation',
      'workbench-conversation',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源会话已删除时只显示文案，不再提供打开入口', (WidgetTester tester) async {
    final _GraphService service = _GraphService('');
    final List<String> opened = <String>[];
    service.snapshot = AssistantMemoryGraphSnapshot.fromRecords(
      modules: const <AssistantMemoryModule>[],
      records: const <AssistantMemoryRecord>[
        AssistantMemoryRecord(
          id: 'deleted',
          conversationId: 'removed-conversation',
          kind: AssistantMemoryKind.fact,
          projectId: 'project',
          module: '',
          text: '已删除会话里的记忆',
          createdMs: 1,
        ),
      ],
    );
    await _pumpGraph(
      tester,
      1220,
      service: service,
      onOpenConversation: opened.add,
    );
    await tester.tap(
      find.descendant(
        of: find.byType(ListView).first,
        matching: find.text('已删除会话里的记忆'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('来源会话'), findsOneWidget);
    expect(find.text('已删除会话'), findsOneWidget);
    expect(find.text('打开来源会话'), findsNothing);
    expect(opened, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('历史记忆没有会话绑定时显示未绑定会话', (WidgetTester tester) async {
    final _GraphService service = _GraphService('');
    service.snapshot = AssistantMemoryGraphSnapshot.fromRecords(
      modules: const <AssistantMemoryModule>[],
      records: const <AssistantMemoryRecord>[
        AssistantMemoryRecord(
          id: 'unbound',
          conversationId: '',
          kind: AssistantMemoryKind.fact,
          projectId: 'project',
          module: '',
          text: '没有会话绑定的历史记忆',
          createdMs: 1,
        ),
      ],
    );
    await _pumpGraph(tester, 1220, service: service);
    await tester.tap(
      find.descendant(
        of: find.byType(ListView).first,
        matching: find.text('没有会话绑定的历史记忆'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('来源会话'), findsOneWidget);
    expect(find.text('未绑定会话'), findsOneWidget);
    expect(find.text('打开来源会话'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只剩项目轴与来源轴，不再有会话范围切换', (WidgetTester tester) async {
    final (Directory _, Directory fixture) = _writeAociFixture();
    await _pumpGraph(tester, 1220, projectRoot: fixture.path);
    await _waitAttached(tester);
    expect(find.text('全部会话'), findsNothing, reason: '会话范围轴已删除，记忆范围由项目决定');
    expect(find.text('当前会话'), findsNothing);
    expect(find.text('全局'), findsNothing);
    expect(find.text('仅执行中'), findsNothing, reason: '执行中开关已删除，轮次不再按模块归类');
    expect(find.text('对象目录'), findsOneWidget);
    // 来源轴只有记忆与项目认知两项，两者用词与项目轴互不混淆。
    expect(find.text('记忆'), findsOneWidget);
    expect(find.text('项目认知'), findsOneWidget);
    expect(find.text('全部来源'), findsNothing);
    expect(
      find.byType(TextField),
      findsOneWidget,
      reason: '宽窗口的搜索入口是左侧对象目录搜索框',
    );
    expect(find.byTooltip('搜索图谱'), findsNothing, reason: '宽窗口不重复提供同一个搜索能力');
    // 视图切换有 2D / 3D / 思维导图三档，默认 3D。
    expect(find.text('2D'), findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    expect(find.text('思维导图'), findsOneWidget);
    // 项目范围只有具体项目：没有「全部项目」，传空值也不会清空当前项目。
    expect(find.text('全部项目'), findsNothing);
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      'project',
      reason: '空值不是合法范围，当前项目保持不变',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('更多菜单只保留唯一的刷新入口', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    expect(find.byTooltip('刷新图谱'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('刷新记忆'), findsNothing, reason: '记忆刷新只由画布右下的「刷新图谱」提供');
    expect(find.text('管理记忆模块'), findsOneWidget);
    expect(find.text('刷新 AOCI 项目状态'), findsOneWidget);
    expect(find.text('刷新 AOCI 索引'), findsNothing);
    expect(find.text('断开 AOCI 索引'), findsNothing, reason: '索引按项目目录自动接入，没有断开入口');
    expect(find.textContaining('执行模式'), findsNothing);
    expect(find.text('应用权限'), findsNothing, reason: '更多操作菜单不提供应用权限入口');
    expect(tester.takeException(), isNull);
  });

  testWidgets('复位视角只在画布内提供一次', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    expect(find.byTooltip('聚焦图谱'), findsNothing, reason: '工具栏不再重复提供复位入口');
    expect(find.byTooltip('复位视图'), findsOneWidget, reason: '复位视角的入口只在画布右下');
    await tester.tap(find.byTooltip('复位视图'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('画布默认 3D，切到 2D 后选中态在两个视图间保持', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    expect(find.byType(AssistantMemoryGraph3D), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph2D), findsNothing);

    final Finder directory = find.byType(ListView).first;
    final Finder target = find.descendant(
      of: directory,
      matching: find.textContaining('会话提交完成后再更新当前标签页'),
    );
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
          .selectedId,
      'memory:session',
    );

    await tester.tap(find.text('2D'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraph3D), findsNothing);
    final AssistantMemoryGraph2D flat = tester.widget(
      find.byType(AssistantMemoryGraph2D),
    );
    expect(flat.selectedId, 'memory:session');
    expect(find.text('二级'), findsOneWidget, reason: '记忆节点是二级');

    await tester.tap(find.text('3D'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraph2D), findsNothing);
    expect(
      tester
          .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
          .selectedId,
      'memory:session',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('思维导图是第三种视图，默认 3D，切回 3D 选中态保持', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    // 三个挡位都在，默认仍停在 3D。
    expect(find.text('2D'), findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    expect(find.text('思维导图'), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph3D), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph2D), findsNothing);
    expect(find.byType(AssistantMemoryGraphMindMap), findsNothing);

    // 在对象目录里选中一条记忆，思维导图沿用同一个选中态。
    final Finder directory = find.byType(ListView).first;
    final Finder target = find.descendant(
      of: directory,
      matching: find.textContaining('会话提交完成后再更新当前标签页'),
    );
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();

    await tester.tap(find.text('思维导图'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraph3D), findsNothing);
    expect(find.byType(AssistantMemoryGraph2D), findsNothing);
    final AssistantMemoryGraphMindMap mindMap = tester.widget(
      find.byType(AssistantMemoryGraphMindMap),
    );
    expect(mindMap.selectedId, 'memory:session');
    expect(find.text('二级'), findsOneWidget, reason: '记忆节点是二级');
    expect(find.textContaining('%'), findsOneWidget, reason: '思维导图右下角显示缩放百分比');
    expect(find.byTooltip('适应窗口'), findsOneWidget);
    expect(find.text('拖拽移动 · 滚轮缩放 · 点选节点'), findsOneWidget);

    // 「显示关系连线」开关收在「更多」菜单里，思维导图下只影响非树关系。
    await _openMoreMenu(tester);
    await tester.tap(find.text('隐藏关系连线'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AssistantMemoryGraphMindMap>(
            find.byType(AssistantMemoryGraphMindMap),
          )
          .showRelations,
      isFalse,
    );
    await _openMoreMenu(tester);
    await tester.tap(find.text('显示关系连线'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AssistantMemoryGraphMindMap>(
            find.byType(AssistantMemoryGraphMindMap),
          )
          .showRelations,
      isTrue,
    );

    await tester.tap(find.text('3D'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraphMindMap), findsNothing);
    expect(find.byType(AssistantMemoryGraph3D), findsOneWidget);
    expect(
      tester
          .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
          .selectedId,
      'memory:session',
      reason: '切回 3D 时选中态保持',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('项目认知来源只有 3D 图谱，切回记忆恢复原视图选择', (WidgetTester tester) async {
    final (Directory _, Directory fixture) = _writeAociFixture();
    await _pumpGraph(
      tester,
      1220,
      projectRoot: fixture.path,
      aociGovernance: (_) => (baselineExists: true, aligned: true),
    );
    await _waitAttached(tester);
    await _waitForText(tester, '治理对齐');

    // 记忆来源默认 3D，先切到 2D 作为用户当前的视图选择。
    expect(find.byType(AssistantMemoryGraph3D), findsOneWidget);
    expect(find.text('2D'), findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    expect(find.text('思维导图'), findsOneWidget);
    await tester.tap(find.text('2D'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraph2D), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph3D), findsNothing);

    // 项目认知只有 3D：2D 与思维导图两项既不显示，也不渲染对应画布。
    await tester.tap(find.text('项目认知'));
    await tester.pumpAndSettle();
    expect(find.text('2D'), findsNothing);
    expect(find.text('思维导图'), findsNothing);
    expect(find.text('3D'), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph3D), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph2D), findsNothing);
    expect(find.byType(AssistantMemoryGraphMindMap), findsNothing);

    // 项目认知里点 3D 不改写记忆来源下的选择。
    await tester.tap(find.text('3D'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraph3D), findsOneWidget);

    // 切回记忆恢复用户原先的 2D 选择。
    tester
        .widget<SegmentedButton<AssistantGraphLens>>(
          find.byType(SegmentedButton<AssistantGraphLens>),
        )
        .onSelectionChanged!(<AssistantGraphLens>{AssistantGraphLens.memory});
    await tester.pumpAndSettle();
    expect(find.text('2D'), findsOneWidget);
    expect(find.text('思维导图'), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph2D), findsOneWidget);
    expect(find.byType(AssistantMemoryGraph3D), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('二维视图按四类计数统计，点选圆点显示节点层级', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    await tester.tap(find.text('2D'));
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    expect(canvas, findsOneWidget);
    expect(
      find.text('1 个项目 · 1 个模块 · 1 条记忆 · 1 个对象'),
      findsOneWidget,
      reason: '统计按项目、模块、记忆与对象四类计数',
    );
    expect(find.byTooltip('复位视图'), findsOneWidget);
    expect(find.byTooltip('刷新图谱'), findsOneWidget);

    final AssistantMemoryGraph2D view = tester.widget(canvas);
    final Size size = tester.getSize(canvas);
    final layout = layoutMemoryGraph2D(
      nodes: view.graph.nodes,
      edges: view.graph.edges,
      size: size,
    );
    expect(layout.positions.containsKey('memory:session'), isTrue);
    await tester.tapAt(
      tester.getTopLeft(canvas) + layout.positions['memory:session']!,
    );
    await tester.pumpAndSettle();

    expect(find.text('二级'), findsOneWidget, reason: '记忆节点是二级');
    expect(
      tester
          .widget<AssistantMemoryGraph2D>(find.byType(AssistantMemoryGraph2D))
          .selectedId,
      'memory:session',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('项目目录没有索引时来源条常驻并置灰项目认知', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    await _waitAttached(tester);
    // 标题栏在同一行里呈现项目下拉、视图与来源，页面不出现空白。
    expect(find.byType(DropdownButton<String>), findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    // 没有 aoci.txt 时来源仍在（来源轴常驻），未接入状态收在「更多」菜单。
    await _openMoreMenu(tester);
    expect(find.textContaining('AOCI 索引：'), findsOneWidget);
    expect(find.textContaining('未接入'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('记忆'), findsOneWidget);
    expect(find.text('项目认知'), findsOneWidget);
    expect(find.text('全部来源'), findsNothing);
    final SegmentedButton<AssistantGraphLens> strip = tester.widget(
      find.byType(SegmentedButton<AssistantGraphLens>),
    );
    expect(strip.segments.last.enabled, isFalse, reason: '没有索引时项目认知不可选');
    expect(strip.selected, <AssistantGraphLens>{AssistantGraphLens.memory});
    // 置灰项不改变来源；「记忆」仍可选。
    strip.onSelectionChanged!(<AssistantGraphLens>{
      AssistantGraphLens.cognition,
    });
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SegmentedButton<AssistantGraphLens>>(
            find.byType(SegmentedButton<AssistantGraphLens>),
          )
          .selected,
      <AssistantGraphLens>{AssistantGraphLens.memory},
      reason: '置灰项不改变来源轴',
    );
    await tester.tap(find.text('记忆'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SegmentedButton<AssistantGraphLens>>(
            find.byType(SegmentedButton<AssistantGraphLens>),
          )
          .selected,
      <AssistantGraphLens>{AssistantGraphLens.memory},
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换项目时来源轴常驻，行位置保持稳定', (WidgetTester tester) async {
    final (Directory _, Directory fixture) = _writeAociFixture();
    await _pumpGraph(
      tester,
      1220,
      projectRoot: fixture.path,
      aociGovernance: (_) => (baselineExists: true, aligned: false),
    );
    await _waitAttached(tester);
    final Finder lensSelector = find.byType(
      SegmentedButton<AssistantGraphLens>,
    );
    final double lensTop = tester.getRect(lensSelector).top;
    // 有索引时来源状态取自官方治理结果（收在「更多」菜单）。
    await _openMoreMenu(tester);
    expect(find.textContaining('待维护'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // 切到没有目录索引的项目：来源轴仍在，只把项目认知置灰。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('other');
    await _waitAttached(tester);
    expect(
      tester
          .widget<SegmentedButton<AssistantGraphLens>>(lensSelector)
          .segments
          .last
          .enabled,
      isFalse,
    );
    await _openMoreMenu(tester);
    expect(find.textContaining('未接入'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(lensSelector).top,
      lensTop,
      reason: '切换项目不改变来源轴位置，页面不跳动',
    );

    // 切回有索引的项目：来源状态恢复，位置不变。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('project');
    await _waitAttached(tester);
    await _openMoreMenu(tester);
    expect(find.textContaining('待维护'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.getRect(lensSelector).top, lensTop);
    expect(tester.takeException(), isNull);
  });

  testWidgets('项目下拉与 2D/3D 分段同一行等高，窄窗口内横向滚动不重叠', (WidgetTester tester) async {
    // 分段控件的类型参数是页面私有的视图枚举，按标签向上找它的分段按钮。
    final Finder modeSegment = find.ancestor(
      of: find.text('3D'),
      matching: find.byWidgetPredicate(
        (Widget widget) => widget is SegmentedButton<Object?>,
      ),
    );
    // 项目下拉带描边外框，量外框才能和不带描边的分段控件比高。
    final Finder projectSelector = find
        .ancestor(
          of: find.byType(DropdownButton<String>),
          matching: find.byType(Container),
        )
        .first;
    for (final double width in <double>[1220, 768]) {
      await _pumpGraph(tester, width);
      expect(projectSelector, findsOneWidget);
      expect(modeSegment, findsOneWidget);
      final Rect selector = tester.getRect(projectSelector);
      final Rect mode = tester.getRect(modeSegment);
      expect(selector.height, AppControlHeight.regular);
      expect(selector.height, mode.height, reason: '项目下拉与 2D/3D 分段等高');
      expect(
        (selector.center.dy - mode.center.dy).abs(),
        lessThan(0.5),
        reason: '同一行垂直居中对齐',
      );
      // 两者都可操作：下拉展开项目菜单，分段切到 2D。
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      expect(find.text('未关联项目'), findsOneWidget, reason: '点项目下拉展开菜单');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.text('2D'));
      await tester.pumpAndSettle();
      expect(find.byType(AssistantMemoryGraph2D), findsOneWidget);
      await _resetGraph(tester);
    }

    // 极窄窗口里中段控件只在自身横向滚动，保持同一行、不换行、不重叠。
    await _pumpGraph(tester, 320);
    expect(projectSelector, findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    final Rect selector = tester.getRect(projectSelector);
    final Rect mode = tester.getRect(modeSegment);
    expect(selector.overlaps(mode), isFalse, reason: '同一行内不重叠');
    expect(
      (selector.center.dy - mode.center.dy).abs(),
      lessThan(0.5),
      reason: '单行布局保持同一垂直中心',
    );
    await tester.ensureVisible(find.text('2D'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2D'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryGraph2D), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认停在未关联项目，不跟随 AGENT 当前会话', (WidgetTester tester) async {
    await _pumpGraph(
      tester,
      1220,
      projectId: null,
      currentConversation: 'workbench-conversation',
    );
    await _waitAttached(tester);

    expect(
      find.byType(SegmentedButton<bool>),
      findsNothing,
      reason: '会话范围轴已删除，不再提供全部会话/当前会话切换',
    );
    // 即使存在当前会话，普通打开也不猜项目：默认「未关联项目」。
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      ProjectDescriptor.defaultId,
    );
    final AssistantMemoryGraph3D graph = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(
      <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in graph.graph!.nodes)
          if (node.kind == 'project') node,
      ].single.title,
      '未关联项目',
    );
    expect(
      graph.graph!.nodes.map((AssistantMemoryGraphNode node) => node.id),
      contains('memory:unattributed'),
      reason: '未关联项目只承接没有项目归属的记忆',
    );
    expect(
      graph.graph!.nodes.map((AssistantMemoryGraphNode node) => node.id),
      isNot(contains('memory:session')),
      reason: '有项目归属的记忆不混进来',
    );
  });

  testWidgets('从会话显式跳转（路由带 projectId）时定位到该会话的项目', (WidgetTester tester) async {
    await _pumpGraph(
      tester,
      1220,
      projectId: 'project',
      currentConversation: 'workbench-conversation',
    );
    await _waitAttached(tester);
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      'project',
      reason: '显式跳转带入的项目被选中',
    );
    expect(
      tester
          .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
          .graph!
          .nodes
          .map((AssistantMemoryGraphNode node) => node.id),
      contains('memory:session'),
    );

    // 手动改选后仍停留在用户选择上，AGENT 切换会话不会覆盖。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('other');
    await tester.pumpAndSettle();
    ProviderScope.containerOf(
          tester.element(find.byType(AssistantMemoryGraphPage)),
        )
        .read(assistantCurrentConversationProvider.notifier)
        .setCurrent('third-conversation');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      'other',
      reason: '用户手选的项目不被会话切换覆盖',
    );
  });

  testWidgets('项目范围只有具体项目，切换后只留该项目根，未关联项目作兜底', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220, projectId: null);

    List<AssistantMemoryGraphNode> projects(AssistantMemoryGraph3D graph) =>
        <AssistantMemoryGraphNode>[
          for (final AssistantMemoryGraphNode node in graph.graph!.nodes)
            if (node.kind == 'project') node,
        ];

    // 默认停在未关联项目：只有一个兜底根，不是「全部项目」聚合视图。
    final AssistantMemoryGraph3D first = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(
      projects(first).map((AssistantMemoryGraphNode node) => node.id),
      <String>['project:default'],
      reason: '默认未关联项目',
    );
    expect(projects(first).single.title, '未关联项目');
    expect(
      first.graph!.nodes.any(
        (AssistantMemoryGraphNode node) => node.id == 'module:default/未分类',
      ),
      isTrue,
      reason: '未分类模块挂在项目根下一层',
    );
    expect(
      find.descendant(
        of: find.byType(ListView).first,
        matching: find.text('项目'),
      ),
      findsWidgets,
      reason: '对象目录把项目根标成「项目」',
    );

    // 显式选一个具体项目：只留它的根与项目的「未分类」。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('project');
    await tester.pumpAndSettle();
    final AssistantMemoryGraph3D concrete = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(
      projects(concrete).map((AssistantMemoryGraphNode node) => node.id),
      <String>['project:project'],
    );
    expect(projects(concrete).single.title, '工作台');
    expect(
      concrete.graph!.nodes.map((AssistantMemoryGraphNode node) => node.id),
      contains('memory:session'),
    );

    // 切到另一个项目：只留它的根与合成「未分类」。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('third');
    await tester.pumpAndSettle();
    final AssistantMemoryGraph3D blank = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(
      projects(blank).map((AssistantMemoryGraphNode node) => node.title),
      <String>['第三项目'],
      reason: '项目没有记忆时仍显示项目根',
    );
    expect(
      blank.graph!.nodes.map((AssistantMemoryGraphNode node) => node.id),
      contains('module:third/未分类'),
    );
    expect(find.text('当前范围没有记忆对象。'), findsNothing);

    // 未关联项目兜底：根标题是「未关联项目」，没有项目归属的记忆挂在它的
    // 「未分类」下，并且只出现这一根，不夹带其他项目的节点。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!(ProjectDescriptor.defaultId);
    await tester.pumpAndSettle();
    final AssistantMemoryGraph3D fallback = tester.widget(
      find.byType(AssistantMemoryGraph3D),
    );
    expect(
      projects(fallback).map((AssistantMemoryGraphNode node) => node.title),
      <String>['未关联项目'],
    );
    expect(
      fallback.graph!.nodes.any(
        (AssistantMemoryGraphNode node) => node.id == 'memory:unattributed',
      ),
      isTrue,
      reason: '没有项目归属的记忆归未关联项目',
    );
    expect(
      fallback.graph!.nodes.any(
        (AssistantMemoryGraphNode node) => node.id == 'memory:session',
      ),
      isFalse,
      reason: '其他项目的记忆不夹带进来',
    );
    expect(
      fallback.graph!.edges.map(
        (AssistantMemoryGraphEdge edge) => (edge.from, edge.to, edge.relation),
      ),
      containsAll(<(String, String, String)>[
        ('project:default', 'module:default/未分类', '项目归属'),
        ('module:default/未分类', 'memory:unattributed', '记忆归属'),
      ]),
      reason: '未分类挂在未关联项目根下，无归属记忆挂到未分类',
    );
  });

  testWidgets('顶部「更多」菜单里带模型节点操作，旧的初始化按钮文案不再出现', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220, config: _testConfig);
    await _waitAttached(tester);
    expect(find.text('初始化模块节点'), findsNothing);
    expect(find.text('重新初始化模块节点'), findsNothing);
    await _openMoreMenu(tester);
    // 两项默认都可用：「重建」直接覆盖现有模块清单，不先要求项目没有模块。
    expect(_moreMenuItem(tester, '初始化模块清单').enabled, isTrue);
    expect(_moreMenuItem(tester, '重建模块清单').enabled, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('未关联项目时索引与模块操作在「更多」菜单里置灰', (WidgetTester tester) async {
    // 空间里没有任何登记项目：项目范围兜底到「未关联项目」，两个入口都不能操作。
    final _GraphService empty = _GraphService('');
    empty.projects = const <ProjectDescriptor>[];
    await _pumpGraph(
      tester,
      1220,
      projectId: null,
      config: _testConfig,
      service: empty,
    );
    await _waitAttached(tester);
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      ProjectDescriptor.defaultId,
      reason: '没有项目时兜底到未关联项目',
    );
    await _openMoreMenu(tester);
    expect(
      _moreMenuItem(tester, '初始化索引').enabled,
      isFalse,
      reason: '未关联项目没有 AOCI 索引操作',
    );
    expect(_moreMenuItem(tester, '重建索引').enabled, isFalse);
    expect(
      _moreMenuItem(tester, '初始化模块清单').enabled,
      isFalse,
      reason: '未关联项目没有模块节点',
    );
    expect(_moreMenuItem(tester, '重建模块清单').enabled, isFalse);
    expect(
      _moreMenuItem(tester, '管理记忆模块').enabled,
      isFalse,
      reason: '未关联项目不能管理模块',
    );
    expect(find.textContaining('未接入'), findsOneWidget, reason: '状态显示未接入');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // 有具体项目后索引与模块操作在菜单里可用。
    await _resetGraph(tester);
    await _pumpGraph(tester, 1220, config: null);
    await _waitAttached(tester);
    await _openMoreMenu(tester);
    expect(_moreMenuItem(tester, '初始化索引').enabled, isTrue);
    expect(_moreMenuItem(tester, '初始化模块清单').enabled, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型节点操作「初始化」：打开 Agent 会话并预填首次归纳提示词', (WidgetTester tester) async {
    final _GraphService service = _GraphService('C:/work/鹈鹕测试');
    String? opened;
    await _pumpGraph(
      tester,
      1220,
      projectRoot: 'C:/work/鹈鹕测试',
      config: _testConfig,
      service: service,
      onOpenConversation: (String id) => opened = id,
    );
    await _waitAttached(tester);

    await _openMoreMenu(tester);
    expect(_moreMenuItem(tester, '初始化模块清单').enabled, isTrue);
    await tester.tap(find.text('初始化模块清单'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing, reason: '页面不再弹页内确认框');
    expect(service.createConversationCalls, 1);
    expect(opened, isNotNull, reason: '打开新建的会话标签');
    expect(service.createdTitle, contains('工作台'), reason: '标题带项目显示名');
    expect(service.createdTitle, contains('初始化'));
    expect(service.createdTitle, isNot(contains('重建')));
    expect(service.createdProjectId, 'project');
    expect(service.createdWorkspace, isNotEmpty, reason: '会话沿用项目目录');
    expect(
      service.createdDraft,
      contains('initialize_memory_modules'),
      reason: '提示词要求模型用工具提交模块树',
    );
    expect(service.createdDraft, contains('模块树规则'));
    expect(service.createdDraft, contains('父级不必单独列出'));
    expect(
      service.createdDraft,
      contains('本项目还没有模块清单'),
      reason: '初始化沿用首次归纳提示词',
    );
    expect(
      find.textContaining('归纳结果'),
      findsNothing,
      reason: '归纳在 Agent 会话里进行，页面不显示归纳错误',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型节点操作「重建」：沿用重新归纳提示词并说明覆盖现有模块', (WidgetTester tester) async {
    final _GraphService service = _GraphService('');
    await _pumpGraph(
      tester,
      1220,
      config: _testConfig,
      service: service,
      onOpenConversation: (_) {},
    );
    await _waitAttached(tester);

    await _openMoreMenu(tester);
    await tester.tap(find.text('重建模块清单'));
    await tester.pumpAndSettle();

    expect(service.createConversationCalls, 1);
    expect(service.createdTitle, contains('重建'));
    expect(service.createdDraft, contains('重新初始化'));
    expect(service.createdDraft, contains('覆盖现有模块清单'));
    expect(
      service.createdDraft,
      isNot(contains('本项目还没有模块清单')),
      reason: '重建不沿用首次归纳的说明',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换项目后标题栏与「更多」入口矩形不变', (WidgetTester tester) async {
    final (Directory _, Directory fixture) = _writeAociFixture();
    final _GraphService service = _GraphService(fixture.path);
    AssistantAociGraphData? aociGraph(AssistantAociScope scope) =>
        scope.projectId == 'project'
        ? (
            index: AociGraphSnapshot(
              rootPath: fixture.path,
              project: 'NoteMark 示例项目',
              entries: const <AociGraphEntry>[],
            ),
            status: '待维护',
          )
        : null;

    for (final double width in <double>[1220, 500]) {
      await _pumpGraph(tester, width, service: service, aociGraph: aociGraph);
      await _waitAttached(tester);

      final Rect titleBar = tester.getRect(_titleBar);
      final Rect more = tester.getRect(_moreActions);
      expect(more.height, AppControlHeight.regular, reason: '「更多」入口统一高度');
      expect(
        (tester.getRect(find.byType(DropdownButton<String>)).center.dy -
                more.center.dy)
            .abs(),
        lessThan(0.5),
        reason: '项目下拉与「更多」入口同一垂直中心',
      );

      // 切到没有索引、没有绑定 AOCI 的项目：标题栏仍是同一行，矩形不变。
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged!('other');
      await _waitAttached(tester);
      expect(tester.getRect(_titleBar), titleBar, reason: '切换项目不改变标题栏矩形');
      expect(tester.getRect(_moreActions), more, reason: '切换项目不改变「更多」入口矩形');
      expect(tester.takeException(), isNull);
      await _resetGraph(tester);
    }
  });

  testWidgets('切项目只显示本项目的模块，另一项目的 37 个模块不串过来', (WidgetTester tester) async {
    final _GraphService service = _GraphService('');
    service.projects = <ProjectDescriptor>[
      const ProjectDescriptor(id: _pelicanProjectId, name: '鹈鹕测试'),
      const ProjectDescriptor(id: _senbonixProjectId, name: 'senbonix'),
    ];
    service.snapshot = _moduleOnlySnapshot();
    await _pumpGraph(tester, 1220, projectId: null, service: service);
    await _waitAttached(tester);

    AssistantMemoryGraphSnapshot canvas() => tester
        .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
        .graph!;
    List<AssistantMemoryGraphNode> modulesOf(AssistantMemoryGraphSnapshot g) =>
        <AssistantMemoryGraphNode>[
          for (final AssistantMemoryGraphNode node in g.nodes)
            if (node.kind == 'module') node,
        ];
    List<(String, String, String)> edgesOf(AssistantMemoryGraphSnapshot g) =>
        <(String, String, String)>[
          for (final AssistantMemoryGraphEdge edge in g.edges)
            (edge.from, edge.to, edge.relation),
        ];

    // 选 A（没有模块的项目）：画布只剩合成的「未分类」，根标题是项目名。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!(_pelicanProjectId);
    await _waitAttached(tester);
    final AssistantMemoryGraphSnapshot pelican = canvas();
    final List<AssistantMemoryGraphNode> pelicanModules = modulesOf(pelican);
    expect(pelicanModules, hasLength(1));
    expect(pelicanModules.single.id, 'module:$_pelicanProjectId/未分类');
    expect(pelicanModules.single.title, '未分类');
    expect(pelicanModules.single.projectId, _pelicanProjectId);
    expect(
      <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in pelican.nodes)
          if (node.kind == 'project') node,
      ].single.title,
      '鹈鹕测试',
    );
    expect(
      pelican.nodes.any(
        (AssistantMemoryGraphNode node) =>
            node.id.startsWith('module:$_senbonixProjectId/'),
      ),
      isFalse,
      reason: '另一项目的模块不进入本项目画布',
    );
    expect(
      pelicanModules.every(
        (AssistantMemoryGraphNode node) => node.projectId == _pelicanProjectId,
      ),
      isTrue,
      reason: '画布里的模块节点只属于当前项目',
    );
    expect(
      tester
          .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
          .modules,
      isEmpty,
      reason: '页面只经 graph 参数传图谱，模块不再另走一份会过期的列表',
    );
    expect(
      edgesOf(pelican),
      contains((
        'project:$_pelicanProjectId',
        'module:$_pelicanProjectId/未分类',
        '项目归属',
      )),
      reason: '「未分类」挂在项目根下，是二级节点',
    );
    expect(
      <(String, String, String)>[
        for (final (String, String, String) edge in edgesOf(pelican))
          if (edge.$2 == 'module:$_pelicanProjectId/未分类') edge,
      ],
      <(String, String, String)>[
        ('project:$_pelicanProjectId', 'module:$_pelicanProjectId/未分类', '项目归属'),
      ],
      reason: '「未分类」只有项目根这一个父节点，不是独立根',
    );

    // 选 B（37 个模块、没有记忆的项目）：37 个模块 + 未分类＝38 个模块节点。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!(_senbonixProjectId);
    await _waitAttached(tester);
    final AssistantMemoryGraphSnapshot senbonix = canvas();
    expect(modulesOf(senbonix), hasLength(38));
    expect(
      <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in senbonix.nodes)
          if (node.kind == 'project') node,
      ].single.title,
      'senbonix',
    );
    expect(
      modulesOf(senbonix).map((AssistantMemoryGraphNode node) => node.id),
      contains('module:$_senbonixProjectId/产品线'),
    );
    expect(
      modulesOf(senbonix).map((AssistantMemoryGraphNode node) => node.id),
      contains('module:$_senbonixProjectId/未分类'),
    );
    expect(
      senbonix.nodes.any(
        (AssistantMemoryGraphNode node) =>
            node.id.startsWith('module:$_pelicanProjectId/'),
      ),
      isFalse,
    );
    expect(
      edgesOf(senbonix),
      contains((
        'module:$_senbonixProjectId/产品线',
        'module:$_senbonixProjectId/产品线/CO2 激光系列',
        '模块层级',
      )),
    );
    expect(
      modulesOf(senbonix).every(
        (AssistantMemoryGraphNode node) => node.projectId == _senbonixProjectId,
      ),
      isTrue,
      reason: '切到 B 后画布里的模块节点只属于 B',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('托管索引也算已接入：模型节点操作按有索引说明并写进提示词', (WidgetTester tester) async {
    // 项目只有托管绑定给出的索引、目录里没有 aoci.txt：两条来源合一后仍算「有索引」。
    final _GraphService service = _GraphService('');
    await _pumpGraph(
      tester,
      1220,
      config: _testConfig,
      service: service,
      onOpenConversation: (_) {},
      aociGraph: (AssistantAociScope scope) => scope.projectId == 'project'
          ? (index: _emptyIndex(), status: '待维护')
          : null,
    );
    await _waitAttached(tester);
    await _openMoreMenu(tester);
    expect(
      _moreMenuItem(tester, '初始化模块清单').enabled,
      isTrue,
      reason: '已接入 AOCI',
    );
    expect(find.textContaining('待维护'), findsOneWidget, reason: '有索引时状态为待维护');
    await tester.tap(find.text('初始化模块清单'));
    await tester.pumpAndSettle();
    expect(service.createdDraft, contains('本项目已接入 AOCI 索引'));
    expect(service.createdDraft, contains('aoci.txt'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('切项目即重算来源轴：没有索引时回记忆，切回也不带回项目认知', (WidgetTester tester) async {
    final (Directory _, Directory fixture) = _writeAociFixture();
    await _pumpGraph(tester, 1220, projectRoot: fixture.path);
    await _waitAttached(tester);
    SegmentedButton<AssistantGraphLens> lensStrip() =>
        tester.widget(find.byType(SegmentedButton<AssistantGraphLens>));
    expect(lensStrip().segments.last.enabled, isTrue);
    expect(lensStrip().selected, <AssistantGraphLens>{
      AssistantGraphLens.memory,
    }, reason: '有索引的项目默认来源仍是记忆');

    // A 上选「项目认知」并选中一个认知对象。
    await tester.tap(find.text('项目认知'));
    await tester.pumpAndSettle();
    expect(lensStrip().selected, <AssistantGraphLens>{
      AssistantGraphLens.cognition,
    });
    final Finder directory = find.byType(ListView).first;
    final Finder target = find.descendant(
      of: directory,
      matching: find.text('session_store.dart'),
    );
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.text('三级'), findsOneWidget, reason: '认知对象挂在二级记忆下，标题显示三级');

    // 切到没有索引的项目 B：来源强制回记忆，认知对象与选中项都清空。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('other');
    await _waitAttached(tester);
    expect(lensStrip().selected, <AssistantGraphLens>{
      AssistantGraphLens.memory,
    });
    expect(lensStrip().segments.last.enabled, isFalse);
    expect(find.text('关系总览'), findsOneWidget);
    expect(find.text('三级'), findsNothing, reason: '选中项在切项目时清空');
    expect(
      tester
          .widget<AssistantMemoryGraph3D>(find.byType(AssistantMemoryGraph3D))
          .graph!
          .nodes
          .any((AssistantMemoryGraphNode node) => node.id.startsWith('aoci:')),
      isFalse,
      reason: '没有索引的项目不显示上一项目的认知对象',
    );

    // 切回有索引的项目 A：来源轴仍是记忆，没有把 B 的处境或上一选择带回来。
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!('project');
    await _waitAttached(tester);
    expect(lensStrip().segments.last.enabled, isTrue);
    expect(lensStrip().selected, <AssistantGraphLens>{
      AssistantGraphLens.memory,
    }, reason: '切项目把来源轴重置为记忆，不恢复上一项目的「项目认知」');
    expect(tester.takeException(), isNull);
  });
  testWidgets('思维导图在页面里也能滚轮缩放与拖拽平移', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    await tester.tap(find.text('思维导图'));
    await tester.pumpAndSettle();

    final Finder mindMap = find.byType(AssistantMemoryGraphMindMap);
    expect(mindMap, findsOneWidget);
    // 适应窗口后的缩放百分比。
    final Text zoomLabel = tester.widget<Text>(
      find.descendant(of: mindMap, matching: find.textContaining('%')),
    );
    final int fitPercent = int.parse(zoomLabel.data!.replaceAll('%', ''));

    // 滚轮在画布上应以指针为锚点放大。
    final Offset center = tester.getCenter(mindMap);
    final TestPointer wheel = TestPointer(1, ui.PointerDeviceKind.mouse);
    await tester.sendEventToBinding(wheel.hover(center));
    await tester.sendEventToBinding(wheel.scroll(const Offset(0, -120)));
    await tester.pumpAndSettle();
    final Text zoomedLabel = tester.widget<Text>(
      find.descendant(of: mindMap, matching: find.textContaining('%')),
    );
    expect(
      int.parse(zoomedLabel.data!.replaceAll('%', '')),
      greaterThan(fitPercent),
      reason: '滚轮应放大思维导图',
    );

    // 空白处拖拽应平移画布：取一条记忆卡片的屏幕矩形做参照。
    final Finder pill = find.descendant(
      of: mindMap,
      matching: find.byKey(
        const ValueKey<String>('mindmap-node-memory:session'),
      ),
    );
    expect(pill, findsOneWidget);
    final Rect before = tester.getRect(pill);
    final Rect stage = tester.getRect(mindMap);
    final Offset empty = Offset(stage.left + 12, stage.top + stage.height * .5);
    // 与组件测试一致：先小幅移动越过拖拽阈值，再移动完整位移。
    final TestGesture drag = await tester.startGesture(
      empty,
      kind: ui.PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(4, 0));
    await drag.moveBy(const Offset(48, 36));
    await drag.up();
    await tester.pumpAndSettle();
    final Rect after = tester.getRect(pill);
    expect(
      (after.topLeft - before.topLeft - const Offset(48, 36)).distance,
      lessThan(6),
      reason: '拖拽只搬动画布，卡片跟着一起移动（误差来自拖拽阈值）',
    );

    // 「适应窗口」回到适应后的缩放与居中位置（双击空白复位在组件测试里覆盖）。
    await tester.tap(find.byTooltip('适应窗口'));
    await tester.pumpAndSettle();
    final Text resetLabel = tester.widget<Text>(
      find.descendant(of: mindMap, matching: find.textContaining('%')),
    );
    expect(
      int.parse(resetLabel.data!.replaceAll('%', '')),
      fitPercent,
      reason: '适应窗口回到初始缩放',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中项目根显示零级，选中模块显示一级，标题行没有层级悬停解释', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    final Finder directory = find.byType(ListView).first;
    AssistantMemoryGraph3D canvas() =>
        tester.widget(find.byType(AssistantMemoryGraph3D));

    // 「关系总览」只是标题文字：没有层级悬停说明，悬停标题行也不会弹解释。
    expect(find.text('关系总览'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is Tooltip && (widget.message ?? '').contains('项目节点为零级'),
      ),
      findsNothing,
    );
    final TestPointer mouse = TestPointer(1, ui.PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      mouse.hover(tester.getCenter(find.text('关系总览'))),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.textContaining('项目节点为零级'), findsNothing);
    expect(find.textContaining('点选节点逐级下钻'), findsNothing);

    // 项目根在对象目录里按项目显示名列出；选中后标题是「零级」。
    final Finder project = find.descendant(
      of: directory,
      matching: find.text('工作台'),
    );
    expect(project, findsOneWidget);
    await tester.tap(project);
    await tester.pumpAndSettle();
    expect(find.text('零级'), findsOneWidget);
    expect(find.text('关系总览'), findsNothing);
    expect(canvas().selectedId, 'project:project');

    // 「未分类」是项目根下的一级模块。
    final Finder module = find.descendant(
      of: directory,
      matching: find.text('未分类'),
    );
    expect(module, findsOneWidget);
    await tester.tap(module);
    await tester.pumpAndSettle();
    expect(find.text('一级'), findsOneWidget);
    expect(find.text('零级'), findsNothing);
    expect(canvas().selectedId, 'module:project/未分类');
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is Tooltip && (widget.message ?? '').contains('项目节点为零级'),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('聚焦后点查看总览：清空选中，证据侧栏与选中态一起消失', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    final Finder directory = find.byType(ListView).first;
    final Finder target = find.descendant(
      of: directory,
      matching: find.textContaining('会话提交完成后再更新当前标签页'),
    );
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    AssistantMemoryGraph3D canvas() =>
        tester.widget(find.byType(AssistantMemoryGraph3D));

    expect(find.text('二级'), findsOneWidget);
    expect(find.text('查看总览'), findsOneWidget);
    expect(find.text('证据详情'), findsOneWidget, reason: '宽窗口选中后右侧常驻证据侧栏');
    expect(canvas().selectedId, 'memory:session');
    expect(canvas().focusLayout, isTrue);

    await tester.tap(find.text('查看总览'));
    await tester.pumpAndSettle();

    expect(find.text('关系总览'), findsOneWidget);
    expect(find.text('二级'), findsNothing);
    expect(find.text('查看总览'), findsNothing, reason: '回到总览后不再有返回总览的按钮');
    expect(find.text('证据详情'), findsNothing, reason: '证据侧栏随选中项一起消失');
    expect(canvas().selectedId, isNull);
    expect(canvas().focusLayout, isFalse);
    expect(
      canvas().graph!.nodes.any(
        (AssistantMemoryGraphNode node) => node.id == 'project:project',
      ),
      isTrue,
      reason: '回到全图后项目根重新进入画布',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('全页任何状态都不出现「查看一跳」与「一跳关系」', (WidgetTester tester) async {
    void expectNoLegacyCopy() {
      expect(find.text('查看一跳'), findsNothing);
      expect(find.text('一跳关系'), findsNothing);
    }

    await _pumpGraph(tester, 1220);
    final Finder directory = find.byType(ListView).first;
    expectNoLegacyCopy();
    expect(find.text('关系总览'), findsOneWidget);

    await tester.tap(
      find.descendant(of: directory, matching: find.text('未分类')),
    );
    await tester.pumpAndSettle();
    expectNoLegacyCopy();
    expect(find.text('一级'), findsOneWidget);
    expect(find.text('查看总览'), findsOneWidget);

    // 窄窗口用「搜索图谱」对话框选中节点，标题行同样只有层级文案与一个入口。
    await _resetGraph(tester);
    await _pumpGraph(tester, 320);
    await tester.tap(find.byTooltip('搜索图谱'));
    await tester.pumpAndSettle();
    final Finder dialog = find.byType(AlertDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      '崩溃恢复用的工作台检查点',
    );
    await tester.pump();
    await tester.tap(
      find.descendant(of: dialog, matching: find.byType(ListTile)).first,
    );
    await tester.pumpAndSettle();
    expectNoLegacyCopy();
    expect(find.text('二级'), findsOneWidget);
    expect(find.text('查看总览'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('对象目录的滚动内容右侧留白不小于滚动条间距', (WidgetTester tester) async {
    await _pumpGraph(tester, 1220);
    final Finder directory = find.byType(ListView).first;
    expect(
      tester.widget<ListView>(directory).controller,
      isNull,
      reason: '目录列表不引入 ScrollController',
    );
    final Finder title = find.descendant(
      of: directory,
      matching: find.textContaining('会话提交完成后再更新当前标签页'),
    );
    expect(title, findsOneWidget);
    final Finder tile = find
        .ancestor(of: title, matching: find.byType(ListTile))
        .first;
    final double inset =
        tester.getRect(tile).right - tester.getRect(title).right;
    expect(
      inset,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '行内右内边距不小于滚动条间距，拇指不压住文字',
    );
    expect(tester.takeException(), isNull);
  });

  group('层级纯函数', () {
    const AssistantMemoryGraphNode projectNode = AssistantMemoryGraphNode(
      id: 'project:p1',
      title: '项目',
      kind: 'project',
      projectId: 'p1',
    );
    const AssistantMemoryGraphNode moduleNode = AssistantMemoryGraphNode(
      id: 'module:p1/研发',
      title: '研发',
      kind: 'module',
      module: '研发',
      projectId: 'p1',
    );
    const AssistantMemoryGraphNode childModuleNode = AssistantMemoryGraphNode(
      id: 'module:p1/研发/编辑器',
      title: '编辑器',
      kind: 'module',
      module: '研发/编辑器',
      projectId: 'p1',
    );
    const AssistantMemoryGraphNode memoryNode = AssistantMemoryGraphNode(
      id: 'memory:m1',
      title: '记忆',
      kind: 'decision',
      module: '研发/编辑器',
      projectId: 'p1',
    );
    const AssistantMemoryGraphNode entityNode = AssistantMemoryGraphNode(
      id: 'entity:session_store.dart',
      title: 'session_store.dart',
      kind: 'entity',
    );
    const AssistantMemoryGraphNode objectNode = AssistantMemoryGraphNode(
      id: 'aoci:code:lib/a.dart',
      title: 'a.dart',
      kind: 'aoci-code',
    );

    AssistantMemoryGraphSnapshot graphOf(
      List<AssistantMemoryGraphNode> nodes,
      List<(String, String, String)> edges,
    ) => AssistantMemoryGraphSnapshot(
      nodes: nodes,
      edges: <AssistantMemoryGraphEdge>[
        for (final (String, String, String) edge in edges)
          AssistantMemoryGraphEdge(edge.$1, edge.$2, edge.$3),
      ],
    );

    test('归属链走到项目根时按走过的步数算层级', () {
      final AssistantMemoryGraphSnapshot graph = graphOf(
        <AssistantMemoryGraphNode>[
          projectNode,
          moduleNode,
          childModuleNode,
          memoryNode,
        ],
        <(String, String, String)>[
          ('project:p1', 'module:p1/研发', '项目归属'),
          ('module:p1/研发', 'module:p1/研发/编辑器', '模块层级'),
          ('module:p1/研发/编辑器', 'memory:m1', '手动归属'),
        ],
      );
      expect(memoryGraphNodeLevel(graph, 'project:p1'), 0);
      expect(memoryGraphNodeLevel(graph, 'module:p1/研发'), 1);
      expect(memoryGraphNodeLevel(graph, 'module:p1/研发/编辑器'), 2);
      expect(memoryGraphNodeLevel(graph, 'memory:m1'), 3);
      expect(memoryGraphLevelText(graph, 'memory:m1'), '三级');
    });

    test('实体与认知对象挂在记忆和模块下面', () {
      final AssistantMemoryGraphSnapshot graph = graphOf(
        <AssistantMemoryGraphNode>[
          projectNode,
          moduleNode,
          memoryNode,
          entityNode,
          objectNode,
          const AssistantMemoryGraphNode(
            id: 'aoci:code:lib/b.dart',
            title: 'b.dart',
            kind: 'aoci-code',
          ),
        ],
        <(String, String, String)>[
          ('project:p1', 'module:p1/研发', '项目归属'),
          ('module:p1/研发', 'memory:m1', '记忆归属'),
          // 「提及」边的实际方向是实体 → 记忆：父节点在 to 侧。
          ('entity:session_store.dart', 'memory:m1', '提及'),
          ('memory:m1', 'aoci:code:lib/a.dart', '对象引用'),
          ('module:p1/研发', 'aoci:code:lib/b.dart', '模块归类'),
        ],
      );
      expect(memoryGraphNodeLevel(graph, 'memory:m1'), 2);
      expect(memoryGraphNodeLevel(graph, 'entity:session_store.dart'), 3);
      expect(memoryGraphNodeLevel(graph, 'aoci:code:lib/a.dart'), 3);
      expect(memoryGraphNodeLevel(graph, 'aoci:code:lib/b.dart'), 2);
    });

    test('链走不通时按节点类型兜底', () {
      final AssistantMemoryGraphSnapshot graph =
          graphOf(<AssistantMemoryGraphNode>[
            moduleNode,
            memoryNode,
            entityNode,
            objectNode,
            const AssistantMemoryGraphNode(
              id: 'aoci:orphan',
              title: '孤立对象',
              kind: 'aoci-database',
            ),
          ], const <(String, String, String)>[]);
      expect(memoryGraphNodeLevel(graph, 'module:p1/研发'), 1);
      expect(memoryGraphNodeLevel(graph, 'memory:m1'), 2);
      expect(memoryGraphNodeLevel(graph, 'entity:session_store.dart'), 3);
      expect(memoryGraphNodeLevel(graph, 'aoci:orphan'), 2);
    });

    test('自环、成环与不在快照里的节点不会让层级计算打转', () {
      final AssistantMemoryGraphSnapshot graph = graphOf(
        <AssistantMemoryGraphNode>[moduleNode, memoryNode],
        <(String, String, String)>[
          ('memory:m1', 'memory:m1', '记忆归属'),
          ('module:p1/研发', 'memory:m1', '记忆归属'),
          ('memory:m1', 'module:p1/研发', '记忆归属'),
          ('module:p1/研发', 'memory:missing', '记忆归属'),
        ],
      );
      // 成环时走到已访问的节点就停，按被查节点自己的类型兜底。
      expect(memoryGraphNodeLevel(graph, 'memory:m1'), 2);
      expect(memoryGraphNodeLevel(graph, 'module:p1/研发'), 1);
      expect(memoryGraphNodeLevel(graph, 'memory:missing'), 0);
    });

    test('层级文案：零级到九级用中文，十级及以上用数字', () {
      expect(memoryGraphLevelLabel(0), '零级');
      expect(memoryGraphLevelLabel(1), '一级');
      expect(memoryGraphLevelLabel(9), '九级');
      expect(memoryGraphLevelLabel(10), '10级');
      expect(memoryGraphLevelLabel(12), '12级');
    });
  });
}

/// 拆掉当前页面，让同一 testWidgets 里的下一个场景从干净状态开始。
Future<void> _resetGraph(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// 打开顶部右侧「更多」菜单（标题、项目、视图、来源之外的操作都收在这里）。
Future<void> _openMoreMenu(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey<String>('memory-graph-more-actions')),
  );
  await tester.pumpAndSettle();
}

/// 取「更多」菜单里文字为 [label] 的菜单项，便于断言启用/禁用状态。
PopupMenuItem<String> _moreMenuItem(WidgetTester tester, String label) =>
    tester.widget<PopupMenuItem<String>>(
      find.ancestor(
        of: find.text(label),
        matching: find.byType(PopupMenuItem<String>),
      ),
    );

Future<void> _pumpGraph(
  WidgetTester tester,
  double width, {
  String projectRoot = '',
  String? projectId = 'project',
  String? currentConversation,
  AiProviderConfig? config,
  _GraphService? service,
  ValueChanged<String>? onOpenConversation,
  AssistantAociGraphData? Function(AssistantAociScope scope)? aociGraph,
  AssistantAociGovernance? Function(String root)? aociGovernance,
}) async {
  tester.view.physicalSize = ui.Size(width, width >= 920 ? 750 : 590);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDependenciesProvider.overrideWithValue(_dependencies()),
        activeSpaceProvider.overrideWithValue(
          const SpaceDescriptor(id: 'test', name: '演示数据空间', rootPath: ''),
        ),
        assistantServiceProvider.overrideWithValue(
          service ?? _GraphService(projectRoot),
        ),
        if (aociGraph != null)
          assistantAociGraphProvider.overrideWith(
            (Ref ref, AssistantAociScope scope) async => aociGraph(scope),
          ),
        if (aociGovernance != null)
          assistantAociGovernanceProvider.overrideWith(
            (Ref ref, String root) async => aociGovernance(root),
          ),
        assistantSettingsProvider.overrideWith(
          (_) => config == null
              ? const Stream<AssistantSettingsSnapshot>.empty()
              : Stream<AssistantSettingsSnapshot>.value((
                  config: config,
                  instructions: '',
                )),
        ),
        if (currentConversation != null)
          assistantCurrentConversationProvider.overrideWith(
            _CurrentConversation.new,
          ),
      ],
      child: MaterialApp(
        theme: NotemarkTheme.light(),
        darkTheme: NotemarkTheme.dark(),
        themeMode: _capturePreview ? ThemeMode.dark : ThemeMode.light,
        home: Scaffold(
          body: RepaintBoundary(
            key: _previewKey,
            child: AssistantMemoryGraphPage(
              projectId: projectId,
              onOpenConversation: onOpenConversation ?? (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// AGENT 当前会话的桩：页面据此决定跟随哪个项目与索引接入。
class _CurrentConversation extends AssistantCurrentConversation {
  @override
  String? build() => 'workbench-conversation';
}

/// 等到某段文案出现：真实文件接入在整库并发运行时可能慢于固定轮数。
Future<void> _waitForText(WidgetTester tester, String fragment) async {
  for (int round = 0; round < 60; round++) {
    if (find.textContaining(fragment).evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

/// 自动接入与跟随会话都在真实的异步读取里完成。
///
/// 文件读取需要真实事件循环，状态更新需要 pump，两者交替推进直到读取完成。
Future<void> _waitAttached(WidgetTester tester) async {
  for (int round = 0; round < 20; round++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

class _GraphService extends Fake implements AssistantService {
  _GraphService(this.projectRoot, {AssistantAociRuntime? aociRuntime})
    : aoci = aociRuntime ?? AssistantAociRuntime(_Settings());

  final String projectRoot;

  /// 本项目已有的模块行；决定入口文案是初始化还是重新初始化。
  List<AssistantMemoryModule> projectModules = const <AssistantMemoryModule>[];

  /// 按项目给出的模块行；未列出的项目用 [projectModules]。
  Map<String, List<AssistantMemoryModule>> modulesByProject =
      const <String, List<AssistantMemoryModule>>{};

  /// 非空时替换默认的项目清单，用于构造「两个项目并列」的场景。
  List<ProjectDescriptor>? projects;

  /// 非空时按其返回图谱快照，用于复现真实应用库里的数据形态。
  AssistantMemoryGraphSnapshot? snapshot;

  /// 空间里存活的会话；记忆节点据此显示「来源会话」标题。
  List<AssistantConversation> conversations = const <AssistantConversation>[
    AssistantConversation(
      id: 'workbench-conversation',
      title: '工作台会话',
      createdMs: 1,
      updatedMs: 1,
      projectId: 'project',
    ),
    AssistantConversation(
      id: 'other-conversation',
      title: '其他项目会话',
      createdMs: 1,
      updatedMs: 1,
      projectId: 'other',
    ),
    AssistantConversation(
      id: 'workspace-conversation',
      title: '工作目录会话',
      createdMs: 1,
      updatedMs: 1,
      projectId: _workspaceProjectId,
    ),
  ];

  int createConversationCalls = 0;
  String? createdTitle;
  String? createdDraft;
  String? createdProjectId;
  String? createdWorkspace;
  int snapshotCalls = 0;

  @override
  Future<List<AssistantMemoryModule>> loadProjectModules(
    String spaceId,
    String projectId,
  ) async => modulesByProject[projectId] ?? projectModules;

  @override
  Future<AssistantConversation> createConversation(
    String spaceId, {
    required String id,
    required int nowMs,
    String workspaceDirectory = '',
    String title = '新会话',
    String projectId = '',
    String initialDraft = '',
  }) async {
    createConversationCalls += 1;
    createdTitle = title;
    createdDraft = initialDraft;
    createdProjectId = projectId;
    createdWorkspace = workspaceDirectory;
    return AssistantConversation(
      id: id,
      title: title,
      createdMs: nowMs,
      updatedMs: nowMs,
      projectId: projectId,
      workspaceDirectory: workspaceDirectory,
      initialDraft: initialDraft,
    );
  }

  @override
  final AssistantAociRuntime aoci;

  @override
  Stream<String> get memoryChanges => const Stream<String>.empty();

  @override
  Stream<String> get conversationChanges => const Stream<String>.empty();

  @override
  Future<List<AssistantConversation>> listConversations(
    String spaceId, {
    int limit = 100,
  }) async => conversations;

  @override
  Future<AssistantConversation?> findConversation(
    String spaceId,
    String id,
  ) async => AssistantConversation(
    id: id,
    title: 'AGENT 会话',
    createdMs: 1,
    updatedMs: 1,
    projectId: id == 'third-conversation' ? 'third' : 'project',
  );

  @override
  Future<List<ProjectDescriptor>> listProjects(String spaceId) async =>
      projects ??
      <ProjectDescriptor>[
        // 兜底项目不参与下拉，列出它可验证页面确实排除了它。
        const ProjectDescriptor(id: ProjectDescriptor.defaultId, name: '未分类项目'),
        ProjectDescriptor(id: 'project', name: '工作台', rootPath: projectRoot),
        const ProjectDescriptor(id: 'other', name: '其他项目'),
        const ProjectDescriptor(id: 'third', name: '第三项目'),
        // 工作目录派生的项目标识是哈希，图谱只能显示它的显示名。
        const ProjectDescriptor(
          id: _workspaceProjectId,
          name: '工作目录',
          rootPath: 'C:/work/工作目录',
        ),
      ];

  @override
  Future<AssistantMemoryGraphSnapshot> memoryGraphSnapshot(
    String spaceId, {
    String? conversationId,
    String? projectId,
  }) async {
    snapshotCalls += 1;
    final AssistantMemoryGraphSnapshot? fixed = snapshot;
    if (fixed != null) return fixed;
    return AssistantMemoryGraphSnapshot.fromRecords(
      modules: const <AssistantMemoryModule>[],
      records: const <AssistantMemoryRecord>[
        AssistantMemoryRecord(
          id: 'session',
          kind: AssistantMemoryKind.decision,
          projectId: 'project',
          conversationId: 'workbench-conversation',
          module: '工作台/会话恢复',
          createdMs: 1767700000000,
          text: '会话提交完成后再更新当前标签页；窗口重新打开时读取已落盘的状态。恢复失败时保留原有视图及崩溃恢复用的工作台检查点。',
          objectRefs: <String>[_objectId],
        ),
        AssistantMemoryRecord(
          id: 'other-project',
          kind: AssistantMemoryKind.fact,
          projectId: 'other',
          conversationId: 'other-conversation',
          module: '其他模块',
          createdMs: 1,
          text: '另一个项目可以包含同名路径。',
          objectRefs: <String>[_objectId],
        ),
        AssistantMemoryRecord(
          id: 'workspace',
          kind: AssistantMemoryKind.fact,
          projectId: _workspaceProjectId,
          conversationId: 'workspace-conversation',
          module: '',
          createdMs: 2,
          text: '工作目录项目的记忆。',
        ),
        AssistantMemoryRecord(
          id: 'unattributed',
          kind: AssistantMemoryKind.fact,
          projectId: '',
          conversationId: '',
          module: '',
          createdMs: 3,
          text: '没有项目归属的记忆。',
        ),
      ],
    );
  }
}

/// 托管绑定给出的空索引：已接入、还没有对象。
AociGraphSnapshot _emptyIndex() => const AociGraphSnapshot(
  rootPath: 'C:/work/repo',
  project: 'repo',
  entries: <AociGraphEntry>[],
);

/// 真实应用库的图谱形态：只有 senbonix 的 37 个模块行，没有任何记忆条目。
AssistantMemoryGraphSnapshot _moduleOnlySnapshot() =>
    AssistantMemoryGraphSnapshot.fromRecords(
      modules: <AssistantMemoryModule>[
        for (int index = 0; index < _senbonixModulePaths.length; index++)
          AssistantMemoryModule(
            id: 'senbonix-module-$index',
            name: _senbonixModulePaths[index],
            updatedMs: index,
            projectId: _senbonixProjectId,
          ),
      ],
      records: const <AssistantMemoryRecord>[],
    );

class _Settings extends Fake implements SecureStoragePort {
  @override
  Future<String?> read(String key) async => null;
}

/// 已绑定 AOCI 的存储：页面据此进入「已接入」状态，进程不可用由状态读取报错体现。
class _BoundSettings extends Fake implements SecureStoragePort {
  _BoundSettings(this.root);

  final String root;

  @override
  Future<String?> read(String key) async => jsonEncode(<String, String>{
    'root': p.normalize(p.absolute(root)),
    'executable': p.join(root, 'missing-aoci.exe'),
  });

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

/// 在 dshtmp 下写出一套最小的 AOCI Volumes v1 索引：根清单 + meta 卷 + code 卷。
(Directory, Directory) _writeAociFixture() {
  final Directory scratch = Directory(p.normalize(p.absolute('../../dshtmp')))
    ..createSync(recursive: true);
  final Directory fixture = scratch.createTempSync('memory_graph_');
  addTearDown(() => fixture.deleteSync(recursive: true));
  File(p.join(fixture.path, 'aoci.txt')).writeAsStringSync(
    '''#AOCI-ROOT-MANIFEST: 1
#Format-Version: cognition-volumes/v1
#Locale: zh-CN
#Project: NoteMark 示例项目
#Volume: id=meta kind=meta path=aoci.meta.txt format=meta-v1 depends=- state=enabled
#Volume: id=code kind=code path=aoci.code.txt format=object-fras-v2 depends=meta state=enabled
''',
  );
  File(
    p.join(fixture.path, 'aoci.meta.txt'),
  ).writeAsStringSync('#AOCI-META-VOLUME: 1\n');
  File(p.join(fixture.path, 'aoci.code.txt')).writeAsStringSync(
    '''#AOCI-CODE-VOLUME: 1

===/<repository>/lib/persist/===
session_store.dart[PG8M]: F:在本地保存和恢复工作台会话。 | R:code:lib/persist/recovery_log.dart | A:openSession,commitSession | S:恢复时先验证事务日志，再替换工作台状态。
recovery_log.dart[RG7T]: F:记录恢复工作台所需的事务。 | R:- | A:replay | S:-
''',
  );
  return (scratch, fixture);
}

Future<void> _capture(WidgetTester tester, Directory scratch) async {
  final RenderRepaintBoundary boundary = tester.renderObject(
    find.byKey(_previewKey),
  );
  await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage();
    try {
      final ByteData? bytes = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      expect(bytes, isNotNull);
      await File(p.join(scratch.path, 'memory-graph-preview.png')).writeAsBytes(
        bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

/// 页面只用到依赖里的时钟与 ID 生成；其余入口给空实现。
AppDependencies _dependencies() => AppDependencies(
  environment: const AppEnvironment(
    dataRoot: '',
    appVersion: 'test',
    platformLabel: 'test',
  ),
  paths: NotemarkV2PathsImpl(Directory.systemTemp.path),
  registry: _Registry(),
  settings: _DepsSettings(),
  sessions: _Sessions(),
  clock: const _Clock(),
  ids: _Ids(),
);

class _Registry extends Fake implements SpaceRegistry {}

class _DepsSettings extends Fake implements AppSettingsRepository {}

class _Sessions extends Fake implements SpaceSessionFactory {}

class _Clock implements ClockPort {
  const _Clock();

  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(1);

  @override
  int nowMs() => 1;
}

class _Ids implements IdGeneratorPort {
  @override
  String newId() => 'module-conversation';
}
