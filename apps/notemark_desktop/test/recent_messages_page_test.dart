import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/recent_messages_page.dart';

const SpaceDescriptor _space = SpaceDescriptor(
  id: 'test-space',
  name: '演示空间',
  rootPath: '',
);

/// 内存假服务：页面只用到会话列表、消息与失败运行三个只读入口。
class _FakeAssistantService extends Fake implements AssistantService {
  _FakeAssistantService({
    this.conversations = const <AssistantConversation>[],
    this.messagesByConversation = const <String, List<AssistantMessage>>{},
    this.failures = const <AssistantFailedRun>[],
  });

  final List<AssistantConversation> conversations;
  final Map<String, List<AssistantMessage>> messagesByConversation;
  final List<AssistantFailedRun> failures;

  @override
  Stream<String> get messageChanges => const Stream<String>.empty();

  @override
  Future<List<AssistantConversation>> listConversations(
    String spaceId, {
    int limit = 100,
  }) async => conversations;

  @override
  Future<Map<String, List<AssistantMessage>>> allConversationMessages(
    String spaceId, {
    bool includeTools = true,
  }) async => messagesByConversation;

  @override
  Future<List<AssistantFailedRun>> failedRuns(String spaceId) async => failures;
}

/// 三条会话：其中模型配置会话带一条失败运行记录。
///
/// 失败记录按时间挂到覆盖它的那次用户发送上，没有后续助手消息时落到该会话
/// 最后一次发送上。
_FakeAssistantService _populatedService() => _FakeAssistantService(
  conversations: const <AssistantConversation>[
    AssistantConversation(
      id: 'conversation-release',
      title: '发布清单',
      createdMs: 1,
      updatedMs: 60,
    ),
    AssistantConversation(
      id: 'conversation-search',
      title: '搜索实现',
      createdMs: 1,
      updatedMs: 50,
    ),
    AssistantConversation(
      id: 'conversation-model',
      title: '模型配置',
      createdMs: 1,
      updatedMs: 40,
    ),
  ],
  messagesByConversation: const <String, List<AssistantMessage>>{
    'conversation-release': <AssistantMessage>[
      AssistantMessage(
        role: AssistantRole.user,
        content: '帮我整理发布清单',
        createdMs: 10,
      ),
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '已生成发布清单，请确认。',
        createdMs: 12,
      ),
    ],
    'conversation-search': <AssistantMessage>[
      AssistantMessage(
        role: AssistantRole.user,
        content: '搜索功能怎么实现',
        createdMs: 20,
      ),
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '已实现搜索并补充了索引。',
        createdMs: 22,
      ),
    ],
    'conversation-model': <AssistantMessage>[
      AssistantMessage(
        role: AssistantRole.user,
        content: '检查模型配置',
        createdMs: 30,
      ),
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '运行失败，请在设置中检查模型配置。',
        createdMs: 32,
      ),
    ],
  },
  failures: const <AssistantFailedRun>[
    AssistantFailedRun(
      conversationId: 'conversation-model',
      finishedMs: 33,
      error: '模型连接失败。',
    ),
  ],
);

Future<void> _pumpPage(
  WidgetTester tester,
  AssistantService service, {
  ValueChanged<String>? onOpenConversation,
}) async {
  tester.view.physicalSize = const ui.Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeSpaceProvider.overrideWithValue(_space),
        assistantServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(
        theme: NotemarkTheme.light(),
        darkTheme: NotemarkTheme.dark(),
        themeMode: ThemeMode.dark,
        home: Scaffold(
          body: RecentMessagesPage(onOpenConversation: onOpenConversation),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('标题、两个筛选芯片与实时数量', (WidgetTester tester) async {
    await _pumpPage(tester, _populatedService());

    expect(find.text('最近消息'), findsOneWidget);
    expect(find.text('全部消息 3'), findsOneWidget);
    expect(find.text('失败 1'), findsOneWidget);
    expect(find.byType(NotemarkListRow), findsNWidgets(3));
    // 一条 = 一次用户发送：用户正文作标题，副标题带是否已回复。
    expect(find.text('发布清单 · 已回复'), findsOneWidget);
    expect(find.text('帮我整理发布清单'), findsOneWidget);
    expect(find.text('（本次回复没有正文）'), findsNothing);
  });

  testWidgets('没有消息时居中显示空态', (WidgetTester tester) async {
    await _pumpPage(tester, _FakeAssistantService());

    expect(find.text('暂无用户消息'), findsOneWidget);
    expect(find.text('全部消息 0'), findsOneWidget);
    expect(find.text('失败 0'), findsOneWidget);
    expect(find.byType(NotemarkListRow), findsNothing);
  });

  testWidgets('点击筛选芯片按状态过滤并高亮选中项', (WidgetTester tester) async {
    await _pumpPage(tester, _populatedService());

    await tester.tap(find.text('失败 1'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkListRow), findsOneWidget);
    expect(find.text('检查模型配置'), findsOneWidget);
    final NotemarkFilterBar<RecentMessageFilter> failedBar = tester.widget(
      find.byType(NotemarkFilterBar<RecentMessageFilter>),
    );
    expect(failedBar.selected, RecentMessageFilter.failed);

    await tester.tap(find.text('全部消息 3'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkListRow), findsNWidgets(3));
  });

  testWidgets('搜索按消息正文或会话标题过滤当前筛选', (WidgetTester tester) async {
    await _pumpPage(tester, _populatedService());

    await tester.tap(find.byTooltip('搜索消息'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('recent-messages-search')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('recent-messages-search')),
      '搜索',
    );
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkListRow), findsOneWidget);
    expect(find.text('搜索实现 · 已回复'), findsOneWidget);
    expect(find.text('搜索功能怎么实现'), findsOneWidget);

    // 会话标题同样参与匹配。
    await tester.enterText(
      find.byKey(const ValueKey<String>('recent-messages-search')),
      '搜索实现',
    );
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkListRow), findsOneWidget);

    // 搜索与筛选叠加：失败筛选下没有匹配的消息。
    await tester.tap(find.text('失败 1'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkListRow), findsNothing);
    expect(find.text('暂无用户消息'), findsOneWidget);
  });

  testWidgets('点击消息触发打开所属会话', (WidgetTester tester) async {
    final List<String> opened = <String>[];
    await _pumpPage(
      tester,
      _populatedService(),
      onOpenConversation: opened.add,
    );

    await tester.tap(find.text('帮我整理发布清单'));
    await tester.pumpAndSettle();
    expect(opened, <String>['conversation-release']);
  });

  testWidgets('一次用户发送后多条回复只算一条', (WidgetTester tester) async {
    final _FakeAssistantService service = _FakeAssistantService(
      conversations: const <AssistantConversation>[
        AssistantConversation(
          id: 'conversation-long',
          title: '长回复会话',
          createdMs: 1,
          updatedMs: 60,
        ),
      ],
      messagesByConversation: const <String, List<AssistantMessage>>{
        'conversation-long': <AssistantMessage>[
          AssistantMessage(
            role: AssistantRole.user,
            content: '一次发送',
            createdMs: 40,
          ),
          AssistantMessage(
            role: AssistantRole.assistant,
            content: '',
            createdMs: 41,
          ),
          AssistantMessage(
            role: AssistantRole.assistant,
            content: '第一段回复',
            createdMs: 42,
          ),
          AssistantMessage(
            role: AssistantRole.assistant,
            content: '',
            createdMs: 43,
          ),
          AssistantMessage(
            role: AssistantRole.assistant,
            content: '第二段回复',
            createdMs: 44,
          ),
        ],
      },
    );
    await _pumpPage(tester, service);

    expect(find.text('全部消息 1'), findsOneWidget, reason: '统计单位是用户发送次数');
    expect(find.text('失败 0'), findsOneWidget);
    expect(find.byType(NotemarkListRow), findsOneWidget);
    expect(find.text('一次发送'), findsOneWidget);
    expect(find.text('长回复会话 · 已回复'), findsOneWidget);
    expect(find.text('第一段回复'), findsNothing, reason: '回复不单独成行');
    expect(find.text('（本次回复没有正文）'), findsNothing);
  });
  testWidgets('「更多」菜单只提供刷新', (WidgetTester tester) async {
    await _pumpPage(tester, _populatedService());

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('刷新'), findsOneWidget);
    expect(find.byType(PopupMenuItem<String>), findsOneWidget);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(find.byType(NotemarkListRow), findsNWidgets(3));
  });
}
