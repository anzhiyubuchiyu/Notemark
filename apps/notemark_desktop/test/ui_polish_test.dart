import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_goal_panel.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_dialog.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/shared/about_notemark_dialog.dart';

/// 桌面平台主题：与 `NotemarkApp` 的装配一致。
ThemeData _desktopTheme() =>
    NotemarkTheme.light().copyWith(platform: TargetPlatform.windows);

Widget _app({required Widget home}) =>
    MaterialApp(theme: _desktopTheme(), home: home);

/// 用鼠标把滚动条拇指拖动一段距离：先悬停让拇指出现，再按下拖动。
///
/// 桌面端滚动条是 Material 自动加的（拇指默认按悬停/滚动显隐），因此必须
/// 用鼠标指针走完整交互；键盘或直接拖动内容区不能验证「按住滚动条拖动」。
Future<void> _dragThumb(
  WidgetTester tester,
  Offset thumbPoint,
  Offset delta,
) async {
  final TestGesture mouse = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await mouse.addPointer(location: Offset.zero);
  addTearDown(() => mouse.removePointer());
  // 悬停让拇指显形（桌面端拇指默认按悬停/滚动显隐），再按住拖动。
  await mouse.moveTo(thumbPoint);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump(const Duration(milliseconds: 200));
  await mouse.down(thumbPoint);
  await tester.pump(const Duration(milliseconds: 40));
  for (int step = 0; step < 4; step += 1) {
    await mouse.moveBy(delta / 4);
    await tester.pump(const Duration(milliseconds: 40));
  }
  await mouse.up();
  await tester.pumpAndSettle();
}

/// 滚动区右缘的拇指位置：贴外缘绘制，主轴从顶端留白处开始。
Offset _rightThumbPoint(WidgetTester tester) {
  final Rect bar = tester.getRect(find.byType(Scrollbar).first);
  return Offset(
    bar.right - AppScrollbar.thickness / 2,
    bar.top + AppScrollbar.endMargin + 8,
  );
}

/// 横向滚动区底部的拇指位置：贴底绘制，主轴从左侧留白处开始。
Offset _bottomThumbPoint(WidgetTester tester) {
  final Rect bar = tester.getRect(find.byType(Scrollbar).first);
  return Offset(
    bar.left + AppScrollbar.endMargin + 8,
    bar.bottom - AppScrollbar.thickness / 2,
  );
}

/// 密钥存储替身：这些面板只按需读取，测试里给空实现即可。
class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// 断言某个滚动区域的显式封装层里恰好一条滚动条。
///
/// 只统计该封装层自己的滚动条：内容里合法的内层滚动区（例如多行文本域）
/// 自带的那条不计入，也不算进外层。
void _expectSingleScrollbar(
  WidgetTester tester,
  Finder scrollView,
  Finder scrollbarHost,
) {
  Element? host;
  tester.element(scrollView.first).visitAncestorElements((Element element) {
    if (element.widget is NotemarkScrollbar) {
      host = element;
      return false;
    }
    return true;
  });
  expect(host, isNotNull, reason: '滚动视图应被显式封装在 $scrollbarHost 内');
  final List<Widget> bars = <Widget>[];
  void collect(Element element) {
    if (element.widget is Scrollbar) bars.add(element.widget);
    if (element.widget is NotemarkScrollbar) return;
    element.visitChildren(collect);
  }

  host!.visitChildren(collect);
  expect(bars, hasLength(1), reason: '每个纵向滚动区只应有一条贴边拇指');
}

void main() {
  test('全局滚动条主题贴滚动区外缘并保留内容留白', () {
    final ScrollbarThemeData scrollbar = NotemarkTheme.light().scrollbarTheme;
    // 拇指贴滚动区最外缘：交叉轴留白为 0，拇指外缘与外缘重合。
    expect(scrollbar.crossAxisMargin, AppScrollbar.edgeInset);
    expect(scrollbar.crossAxisMargin, 0);
    // 主轴两端保留留白，拇指不顶到圆角。
    expect(scrollbar.mainAxisMargin, AppScrollbar.endMargin);
    expect(
      scrollbar.thickness?.resolve(const <WidgetState>{}),
      AppScrollbar.thickness,
    );
    expect(scrollbar.radius, AppScrollbar.radius);
    // 内容与拇指之间的留白由滚动区自身的内边距给到（至少 AppScrollbar.gap）。
    expect(AppScrollbar.gap, greaterThanOrEqualTo(AppScrollbar.thickness));
  });

  testWidgets('纵向滚动视图由 Material 自动获得一条可拖动的滚动条', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: ListView.builder(
            controller: controller,
            itemCount: 60,
            itemBuilder: (BuildContext context, int index) =>
                SizedBox(height: 24, child: Text('第 $index 行')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 桌面端自动条绑定真实滚动位置：只有一条，且按住拇指可以拖动页面。
    expect(find.byType(Scrollbar), findsOneWidget);
    await _dragThumb(tester, _rightThumbPoint(tester), const Offset(0, 160));
    expect(controller.offset, greaterThan(0), reason: '按住滚动条拇指应能拖动列表');
    expect(tester.takeException(), isNull);
  });

  testWidgets('未传控制器的封装不再叠加第二条，拇指仍可拖动', (WidgetTester tester) async {
    // 助手消息流等区域的写法：封装层不传 controller，滚动视图自带 controller。
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: NotemarkScrollbar(
            child: ListView.builder(
              controller: controller,
              padding: const EdgeInsets.only(right: AppScrollbar.gap),
              itemCount: 60,
              itemBuilder: (BuildContext context, int index) =>
                  SizedBox(height: 24, child: Text('第 $index 行')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Scrollbar), findsOneWidget, reason: '不应出现第二条拇指');
    await _dragThumb(tester, _rightThumbPoint(tester), const Offset(0, 160));
    expect(controller.offset, greaterThan(0), reason: '拖动滚动条应能滚动页面');
    expect(tester.takeException(), isNull);
  });

  testWidgets('显式滚动条只有一条贴边拇指且可拖动，内容留出滚动条间距', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: NotemarkScrollbar(
            controller: controller,
            thumbVisibility: true,
            child: ListView.builder(
              controller: controller,
              padding: const EdgeInsets.only(right: AppScrollbar.gap),
              itemCount: 60,
              itemBuilder: (BuildContext context, int index) =>
                  SizedBox(height: 24, child: Text('第 $index 行')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder scrollbars = find.descendant(
      of: find.byType(NotemarkScrollbar),
      matching: find.byType(Scrollbar),
    );
    // 显式条区域在子树里关掉自动条：恰好一条，且由传入的控制器驱动。
    expect(scrollbars, findsOneWidget);
    expect(find.byType(Scrollbar), findsOneWidget);

    final ScrollbarTheme scrollbarTheme = tester.widget<ScrollbarTheme>(
      find.descendant(
        of: find.byType(NotemarkScrollbar),
        matching: find.byType(ScrollbarTheme),
      ),
    );
    expect(
      scrollbarTheme.data.crossAxisMargin,
      AppScrollbar.edgeInset,
      reason: '拇指外缘与滚动区外缘重合',
    );
    expect(scrollbarTheme.data.mainAxisMargin, AppScrollbar.endMargin);

    final ListView list = tester.widget<ListView>(find.byType(ListView));
    final EdgeInsets padding = list.padding! as EdgeInsets;
    expect(
      padding.right,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '内容与滚动区外缘之间至少留出滚动条间距',
    );

    await _dragThumb(tester, _rightThumbPoint(tester), const Offset(0, 160));
    expect(controller.offset, greaterThan(0), reason: '常驻拇指同样可以拖动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('横向滚动区保留一条贴边滚动条，内容底部留出滚动条间距', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: SizedBox(
            height: AppControlHeight.tabPill + AppScrollbar.gap,
            child: NotemarkScrollbar(
              controller: controller,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: controller,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(bottom: AppScrollbar.gap),
                child: Row(
                  children: <Widget>[
                    for (int index = 0; index < 12; index += 1)
                      SizedBox(
                        width: 120,
                        height: AppControlHeight.tabPill,
                        child: Text('标签 $index'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Material 不自动给横向滚动视图加滚动条，这里唯一的拇指来自显式封装。
    expect(find.byType(Scrollbar), findsOneWidget);
    final SingleChildScrollView scrollView = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView));
    final EdgeInsets padding = scrollView.padding! as EdgeInsets;
    expect(
      padding.bottom,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '横向拇指贴底绘制，标签底边要让出滚动条间距',
    );

    await _dragThumb(tester, _bottomThumbPoint(tester), const Offset(200, 0));
    expect(controller.offset, greaterThan(0), reason: '横向拇指同样可以拖动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('可滚动页面只有一条滚动条，内容按页面留白让出滚动条间距', (WidgetTester tester) async {
    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: NotemarkPage(
            scrollable: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int index = 0; index < 80; index += 1)
                  SizedBox(height: 40, child: Text('第 $index 行')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NotemarkScrollbar), findsOneWidget);
    expect(find.byType(Scrollbar), findsOneWidget);

    final Finder contentPadding = find
        .descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.byType(Padding),
        )
        .first;
    final EdgeInsets padding =
        tester.widget<Padding>(contentPadding).padding as EdgeInsets;
    expect(
      padding.right,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '页面左右留白已经大于滚动条间距',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('多行文本域只有一条滚动条，拇指贴输入框外缘', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController(
      text: List<String>.generate(
        40,
        (int index) => '第 $index 行系统提示词',
      ).join('\n'),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 420,
              height: 220,
              child: NotemarkTextArea(
                controller: controller,
                minLines: 8,
                maxLines: 18,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 文本域内部由 EditableText 自带的滚动条已关闭，只剩外层这一条。
    expect(find.byType(Scrollbar), findsOneWidget);
    final EdgeInsets padding =
        tester
                .widget<TextField>(find.byType(TextField))
                .decoration!
                .contentPadding!
            as EdgeInsets;
    expect(
      padding.right,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '文字与输入框右缘之间至少留出滚动条间距',
    );

    final ScrollController scroll = tester
        .widget<TextField>(find.byType(TextField))
        .scrollController!;
    await _dragThumb(tester, _rightThumbPoint(tester), const Offset(0, 120));
    expect(scroll.offset, greaterThan(0), reason: '文本域滚动条可以拖动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('文本域在内部与外部滚动控制器之间切换后仍只有一条滚动条', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController(text: '第一行');
    addTearDown(controller.dispose);
    final ScrollController external = ScrollController();
    addTearDown(external.dispose);

    Widget host({ScrollController? scrollController}) => _app(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 420,
            height: 220,
            child: NotemarkTextArea(
              controller: controller,
              scrollController: scrollController,
              minLines: 8,
              maxLines: 18,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.byType(Scrollbar), findsOneWidget);

    // 外部控制器接管：内部控制器释放，仍只有一条滚动条。
    await tester.pumpWidget(host(scrollController: external));
    await tester.pumpAndSettle();
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切回内部来源：重新创建内部控制器，仍只有一条滚动条。
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目标与计划面板只有一条贴边滚动条，内容右侧留出滚动条间距', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_scroll_goal_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上数据库句柄可能延迟释放，临时目录交由系统清理。
      }
    });
    final AssistantService service = AssistantService(
      paths: NotemarkV2PathsImpl(root.path),
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);

    await tester.pumpWidget(
      _app(
        home: AssistantGoalPanel(
          service: service,
          spaceId: 's1',
          conversationId: 'c1',
        ),
      ),
    );
    await tester.pumpAndSettle();

    _expectSingleScrollbar(
      tester,
      find.byType(SingleChildScrollView),
      find.byType(NotemarkScrollbar),
    );
    final SingleChildScrollView view = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final EdgeInsets padding = view.padding! as EdgeInsets;
    expect(
      padding.right,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '面板内容右缘和滚动区外缘之间至少留出滚动条间距',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('记忆图谱模块列表只有一条贴边滚动条，内容右侧留出滚动条间距', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_scroll_memory_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上数据库句柄可能延迟释放，临时目录交由系统清理。
      }
    });
    final AssistantService service = AssistantService(
      paths: NotemarkV2PathsImpl(root.path),
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);

    await tester.pumpWidget(
      _app(
        home: AssistantMemoryGraphDialog(service: service, spaceId: 's1'),
      ),
    );
    await tester.pumpAndSettle();

    _expectSingleScrollbar(
      tester,
      find.byType(ListView),
      find.byType(NotemarkScrollbar),
    );
    final ListView list = tester.widget<ListView>(find.byType(ListView));
    final EdgeInsets padding = list.padding! as EdgeInsets;
    expect(
      padding.right,
      greaterThanOrEqualTo(AppScrollbar.gap),
      reason: '模块行与滚动区外缘之间至少留出滚动条间距',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('关于对话框只有一条贴边滚动条，内容右侧留出滚动条间距', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showAboutNotemarkDialog(context, version: '1.0.0'),
            child: const Text('关于'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();

    _expectSingleScrollbar(
      tester,
      find.byType(SingleChildScrollView),
      find.byType(NotemarkScrollbar),
    );
    final SingleChildScrollView view = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final EdgeInsets padding = view.padding! as EdgeInsets;
    expect(padding.right, greaterThanOrEqualTo(AppScrollbar.gap));
    expect(tester.takeException(), isNull);
  });

  testWidgets('文件页目录树区域只有一条贴边滚动条，内容右侧留出滚动条间距', (WidgetTester tester) async {
    // 目录树依赖整页 provider，这里按 files_page 的组装方式复现该滚动区：
    // 外层 NotemarkScrollbar、内部 SingleChildScrollView 上下各 6、右侧留 gap。
    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 420,
            child: NotemarkScrollbar(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(
                  top: 6,
                  bottom: 6,
                  right: AppScrollbar.gap,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (int index = 0; index < 40; index += 1)
                      SizedBox(height: 26, child: Text('目录项 $index')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Scrollbar), findsOneWidget);
    final SingleChildScrollView view = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final EdgeInsets padding = view.padding! as EdgeInsets;
    expect(padding.right, greaterThanOrEqualTo(AppScrollbar.gap));
    expect(padding.top, 6);
    expect(padding.bottom, 6);
    expect(tester.takeException(), isNull);
  });
}
