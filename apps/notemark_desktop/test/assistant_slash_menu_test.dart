import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_input.dart';
import 'package:notemark_desktop/features/assistant/assistant_slash_menu.dart';

/// 会话命令替身：与页面里的 `assistantSessionSlashCommands` 同构。
const List<AssistantSlashCommand> sessionCommands = <AssistantSlashCommand>[
  AssistantSlashCommand(
    name: 'compact',
    description: '压缩上下文',
    kind: AssistantSlashCommandKind.session,
  ),
];

List<AssistantSlashCommand> remoteCommands() => <AssistantSlashCommand>[
  const AssistantSlashCommand(
    name: 'summarize',
    description: '总结内容',
    argumentHint: '<内容>',
  ),
  AssistantSlashCommand.fromSkillJson(<String, dynamic>{
    'name': 'pdf-extract',
    'description': '从 PDF 取正文',
    'path': '/skills/pdf-extract/SKILL.md',
  }),
];

void main() {
  test('输入斜杠才展开，出现空格或正文即收起', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    )..updateRemote(remoteCommands());

    slash.syncWithText('/');
    expect(slash.isOpen, isTrue);
    expect(slash.filtered.length, 3, reason: '会话命令与远端命令一起列出');

    slash.syncWithText('/sum');
    expect(slash.isOpen, isTrue);
    expect(slash.filtered.single.name, 'summarize');

    // 出现空格说明在写参数：菜单收起，避免挡住正文。
    slash.syncWithText('/summarize 甲');
    expect(slash.isOpen, isFalse);

    // 普通正文同理。
    slash.syncWithText('说说怎么总结');
    expect(slash.isOpen, isFalse);
  });

  test('解析斜杠命令名与参数', () {
    expect(AssistantSlashInvocation.parse('/compact')?.name, 'compact');
    expect(AssistantSlashInvocation.parse('/compact')?.arguments, '');
    final AssistantSlashInvocation? invocation = AssistantSlashInvocation.parse(
      '/compact 关注数据库迁移',
    );
    expect(invocation?.name, 'compact');
    expect(invocation?.arguments, '关注数据库迁移');
    expect(AssistantSlashInvocation.parse('/compactx')?.name, 'compactx');
    expect(AssistantSlashInvocation.parse('正文'), isNull);
    expect(AssistantSlashInvocation.parse('/'), isNull);
  });

  test('技能命令带 skill 前缀，参数提示与描述一并展示', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: const <AssistantSlashCommand>[],
    )..updateRemote(remoteCommands());
    slash.syncWithText('/skill');
    expect(slash.filtered.single.invocation, '/skill:pdf-extract');
    expect(slash.filtered.single.displayInvocation, '/pdf-extract');
    expect(slash.filtered.single.isSkill, isTrue);
    expect(slash.filtered.single.description, '从 PDF 取正文');
    expect(slash.filtered.single.argumentHint, '[补充要求]');
  });

  test('远端清单晚到时按当前输入立即重算，技能无需再敲键就能出现', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    );
    addTearDown(slash.dispose);

    // 刚敲斜杠时远端还没返回，只列出会话命令。
    slash.syncWithText('/');
    expect(slash.filtered.length, 1);
    expect(slash.filtered.any((AssistantSlashCommand c) => c.isSkill), isFalse);

    // 技能晚到：菜单保持在斜杠输入，必须立刻把技能补进候选。
    slash.updateRemote(remoteCommands());
    expect(slash.isOpen, isTrue);
    expect(slash.filtered.length, 3);
    expect(slash.filtered.any((AssistantSlashCommand c) => c.isSkill), isTrue);

    // 按技能名即可搜到。
    slash.syncWithText('/pdf');
    expect(slash.isOpen, isTrue);
    expect(slash.filtered.single.invocation, '/skill:pdf-extract');
  });

  test('方向键与 Tab 在候选间移动，到两端停住，Esc 收起', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    )..updateRemote(remoteCommands());
    slash.syncWithText('/');
    expect(slash.active?.name, 'compact');

    expect(slash.handleKey(LogicalKeyboardKey.arrowDown), isTrue);
    expect(slash.active?.name, 'summarize');
    expect(slash.handleKey(LogicalKeyboardKey.tab), isTrue);
    expect(slash.active?.name, 'skill:pdf-extract');
    expect(slash.handleKey(LogicalKeyboardKey.arrowUp), isTrue);
    expect(slash.active?.name, 'summarize');

    // Shift+Tab 后退。
    expect(slash.handleKey(LogicalKeyboardKey.tab, backwards: true), isTrue);
    expect(slash.active?.name, 'compact');

    // 到头停住而不回绕：连续上移停在首项，连续下移停在末项。
    slash.handleKey(LogicalKeyboardKey.arrowUp);
    expect(slash.active?.name, 'compact', reason: '首项继续上移不回绕到末项');
    for (int i = 0; i < 8; i++) {
      slash.handleKey(LogicalKeyboardKey.arrowDown);
    }
    expect(slash.active?.name, 'skill:pdf-extract', reason: '末项继续下移不回绕到首项');

    // Home / End 直达两端。
    slash.handleKey(LogicalKeyboardKey.home);
    expect(slash.active?.name, 'compact');
    slash.handleKey(LogicalKeyboardKey.end);
    expect(slash.active?.name, 'skill:pdf-extract');

    expect(slash.handleKey(LogicalKeyboardKey.escape), isTrue);
    expect(slash.isOpen, isFalse);
  });

  test('Esc 收起后同一组候选不再自动弹开，改了查询词才重新展开', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    )..updateRemote(remoteCommands());
    addTearDown(slash.dispose);

    slash.syncWithText('/');
    expect(slash.isOpen, isTrue);
    slash.dismiss();
    expect(slash.isOpen, isFalse);

    // 同样的输入再次同步：保持收起，Esc 不会白按。
    slash.syncWithText('/');
    expect(slash.isOpen, isFalse, reason: 'Esc 收起后同一组候选不再自动弹开');

    // 查询词变化：按新结果重新展开。
    slash.syncWithText('/sum');
    expect(slash.isOpen, isTrue);
    expect(slash.filtered.single.name, 'summarize');

    // 离开斜杠输入再回来：重新展开。
    slash.syncWithText('普通正文');
    slash.syncWithText('/');
    expect(slash.isOpen, isTrue);
  });

  test('方向键跳过不可用项，不会停在按回车没反应的命令上', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
      availabilityOf: (AssistantSlashCommand command) =>
          command.name == 'summarize' ? '生成中，结束后再执行' : null,
    )..updateRemote(remoteCommands());
    addTearDown(slash.dispose);

    slash.syncWithText('/');
    expect(slash.active?.name, 'compact');
    // summarize 不可用：一次下移直接落到再下一个可用项。
    slash.handleKey(LogicalKeyboardKey.arrowDown);
    expect(slash.active?.name, 'skill:pdf-extract');
    // 上移同样跳过它。
    slash.handleKey(LogicalKeyboardKey.arrowUp);
    expect(slash.active?.name, 'compact');
  });

  test('全部候选不可用时高亮原地不动', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
      availabilityOf: (AssistantSlashCommand command) => '一律不可用',
    )..updateRemote(remoteCommands());
    addTearDown(slash.dispose);

    slash.syncWithText('/');
    slash.handleKey(LogicalKeyboardKey.arrowDown);
    expect(slash.activeIndex, 0);
    slash.handleKey(LogicalKeyboardKey.end);
    expect(slash.activeIndex, 0);
  });

  test('组字期间不接管按键，避免吃掉输入法的选词方向键', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    )..updateRemote(remoteCommands());
    addTearDown(slash.dispose);

    slash.syncWithText('/');
    expect(
      slash.handleKey(LogicalKeyboardKey.arrowDown, composing: true),
      isFalse,
      reason: '组字中方向键属于输入法',
    );
    expect(slash.activeIndex, 0);
    expect(
      slash.handleKey(LogicalKeyboardKey.escape, composing: true),
      isFalse,
      reason: '组字中 Esc 先交给输入法取消组字',
    );
    expect(slash.isOpen, isTrue);
  });

  test('菜单收起时不消费按键，输入框照常编辑', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    )..updateRemote(remoteCommands());
    slash.syncWithText('普通文本');
    expect(slash.handleKey(LogicalKeyboardKey.arrowDown), isFalse);
    expect(slash.handleKey(LogicalKeyboardKey.enter), isFalse);
  });

  test('可用性回调为不可用命令给出原因', () {
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
      availabilityOf: (AssistantSlashCommand command) =>
          command.name == 'compact' ? '生成中，结束后再压缩' : null,
    )..updateRemote(remoteCommands());
    addTearDown(slash.dispose);
    slash.syncWithText('/');
    expect(slash.reasonOf(slash.filtered.first), '生成中，结束后再压缩');
    expect(slash.isDisabled(slash.filtered.first), isTrue);
    expect(slash.isDisabled(slash.filtered[1]), isFalse);
  });

  testWidgets('补全菜单渲染命令、参数提示与描述', (WidgetTester tester) async {
    final List<AssistantSlashCommand> commands = remoteCommands();
    AssistantSlashCommand? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantSlashMenu(
            commands: commands,
            activeIndex: 1,
            onSelected: (AssistantSlashCommand command) => picked = command,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('/summarize'), findsOneWidget);
    expect(find.text('<内容>'), findsOneWidget);
    expect(find.text('总结内容'), findsOneWidget);
    expect(find.text('/pdf-extract'), findsOneWidget);
    expect(find.text('[补充要求]'), findsOneWidget);
    expect(find.text('会话命令'), findsNothing, reason: '本用例只渲染远端命令');
    expect(find.text('提示词模板'), findsOneWidget);
    expect(find.text('技能'), findsOneWidget);

    await tester.tap(find.text('/summarize'));
    await tester.pump();
    expect(picked?.name, 'summarize');
  });

  testWidgets('不可用命令置灰并显示原因，点击不选中', (WidgetTester tester) async {
    AssistantSlashCommand? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantSlashMenu(
            commands: const <AssistantSlashCommand>[
              AssistantSlashCommand(name: 'compact', description: '压缩当前上下文'),
            ],
            activeIndex: 0,
            disabledReason: (AssistantSlashCommand command) => '生成中，结束后再压缩',
            onSelected: (AssistantSlashCommand command) => picked = command,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('生成中，结束后再压缩'), findsOneWidget);
    await tester.tap(find.text('/compact'));
    await tester.pump();
    expect(picked, isNull);
  });

  test('技能命令的 json 往返保留来源与路径', () {
    final AssistantSlashCommand command = AssistantSlashCommand.fromSkillJson(
      <String, dynamic>{
        'name': 'demo',
        'description': '演示',
        'path': '/skills/demo/SKILL.md',
      },
    );
    final AssistantSlashCommand restored = AssistantSlashCommand.fromJson(
      command.toJson(),
    );
    expect(restored.name, 'skill:demo');
    expect(restored.isSkill, isTrue);
    expect(restored.path, '/skills/demo/SKILL.md');
  });

  testWidgets('选中技能写入输入框并留出补充要求的空格', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: const <AssistantSlashCommand>[],
    );
    addTearDown(slash.dispose);
    slash.updateRemote(remoteCommands());
    int submits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantComposerInput(
            controller: text,
            enabled: true,
            hintText: '输入',
            onSubmit: () => submits += 1,
            slashController: slash,
          ),
        ),
      ),
    );
    await tester.pump();
    text.text = '/skill';
    await tester.pump();
    expect(find.text('/pdf-extract'), findsOneWidget);
    await tester.tap(find.text('/pdf-extract'));
    await tester.pump();
    expect(text.text, '/skill:pdf-extract ');
    expect(submits, 0, reason: '技能只写入输入框，等用户补充要求再发送');
  });

  testWidgets('选中无参数命令也补空格并收起菜单，不再重开', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    );
    addTearDown(slash.dispose);
    int submits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantComposerInput(
            controller: text,
            enabled: true,
            hintText: '输入',
            onSubmit: () => submits += 1,
            slashController: slash,
          ),
        ),
      ),
    );
    await tester.pump();
    text.text = '/';
    await tester.pump();
    expect(find.text('/compact'), findsOneWidget);
    await tester.tap(find.text('/compact'));
    await tester.pump();
    // 末尾补空格：文本不再是「只敲命令名」，菜单收起且不会被文本同步重开。
    expect(text.text, '/compact ');
    expect(slash.isOpen, isFalse);
    expect(slash.filtered, isEmpty);
    expect(submits, 0);
  });

  testWidgets('每次进入斜杠输入都重新拉一次远端清单', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: sessionCommands,
    );
    addTearDown(slash.dispose);
    int queries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantComposerInput(
            controller: text,
            enabled: true,
            hintText: '输入',
            onSubmit: () {},
            slashController: slash,
            onSlashQuery: () => queries += 1,
          ),
        ),
      ),
    );
    await tester.pump();
    text.text = '/';
    await tester.pump();
    expect(queries, 1);
    text.text = '/c';
    await tester.pump();
    expect(queries, 1, reason: '同一次斜杠输入里不重复请求');
    text.text = '普通正文';
    await tester.pump();
    text.text = '/';
    await tester.pump();
    expect(queries, 2, reason: '重新进入斜杠输入要再拉一次：worker 可能刚启动');
  });

  testWidgets('按住方向键的重复事件能连续移动高亮', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: const <AssistantSlashCommand>[],
    );
    addTearDown(slash.dispose);
    slash.updateRemote(<AssistantSlashCommand>[
      for (int i = 0; i < 8; i++)
        AssistantSlashCommand(name: 'cmd$i', description: '第 $i 条'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantComposerInput(
            controller: text,
            enabled: true,
            hintText: '输入',
            onSubmit: () {},
            slashController: slash,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    text.text = '/';
    await tester.pump();
    expect(slash.isOpen, isTrue);
    expect(slash.activeIndex, 0);

    // 按下后紧接多次重复事件：模拟按住方向键。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    for (int i = 0; i < 4; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    expect(slash.activeIndex, greaterThan(1), reason: '重复事件应被菜单消费，高亮连续前进');
  });

  testWidgets('高亮滚出可视区时菜单自动跟随', (WidgetTester tester) async {
    final List<AssistantSlashCommand> many = <AssistantSlashCommand>[
      for (int i = 0; i < 20; i++)
        AssistantSlashCommand(name: 'cmd$i', description: '第 $i 条'),
    ];
    Widget build(int activeIndex) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 420,
            child: AssistantSlashMenu(
              commands: many,
              activeIndex: activeIndex,
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(build(0));
    await tester.pumpAndSettle();
    final ScrollableState scrollable = tester.state(
      find.descendant(
        of: find.byType(AssistantSlashMenu),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scrollable.position.pixels, 0);

    await tester.pumpWidget(build(18));
    await tester.pumpAndSettle();
    expect(
      scrollable.position.pixels,
      greaterThan(0),
      reason: '键盘把高亮移到可视区之外时，菜单要跟着滚过去',
    );
  });

  testWidgets('真实按键：方向键、Shift+Tab、Home/End 与 Esc 都由菜单消费', (
    WidgetTester tester,
  ) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: const <AssistantSlashCommand>[],
    );
    addTearDown(slash.dispose);
    slash.updateRemote(<AssistantSlashCommand>[
      for (int i = 0; i < 6; i++)
        AssistantSlashCommand(name: 'cmd$i', description: '第 $i 条'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(40),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AssistantComposerInput(
                controller: text,
                enabled: true,
                hintText: '输入',
                onSubmit: () {},
                slashController: slash,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    text.text = '/cmd';
    await tester.pump();

    // 方向键移动高亮，且不移动输入框里的光标。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(slash.activeIndex, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(slash.activeIndex, 0);
    expect(
      text.selection.baseOffset,
      text.text.length,
      reason: '方向键被菜单消费，不应移动输入框光标',
    );

    // End / Home 直达两端。
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(slash.activeIndex, 5);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(slash.activeIndex, 0);

    // Shift+Tab 后退：从首项后退仍停在首项（不回绕）。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(slash.activeIndex, 0, reason: 'Shift+Tab 后退且首项不回绕');

    // Esc 收起菜单，随后同一输入不再自动弹开。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(slash.isOpen, isFalse);
    text.text = '/cmd';
    await tester.pump();
    expect(slash.isOpen, isFalse, reason: 'Esc 之后同一组候选保持收起');
  });

  testWidgets('Ctrl/Alt 组合键不抢，交给宿主快捷键', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: const <AssistantSlashCommand>[],
    );
    addTearDown(slash.dispose);
    slash.updateRemote(<AssistantSlashCommand>[
      for (int i = 0; i < 4; i++)
        AssistantSlashCommand(name: 'cmd$i', description: '第 $i 条'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(40),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AssistantComposerInput(
                controller: text,
                enabled: true,
                hintText: '输入',
                onSubmit: () {},
                slashController: slash,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    text.text = '/cmd';
    await tester.pump();
    expect(slash.activeIndex, 0);

    // Ctrl+方向键属于宿主的跳词/跳段快捷键，菜单不接管。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(slash.activeIndex, 0, reason: 'Ctrl+↓ 不移动高亮');

    // Ctrl+End 同理。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(slash.activeIndex, 0, reason: 'Ctrl+End 不移动高亮');
  });

  testWidgets('输入法组字时方向键交给输入法，不移动高亮', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    final AssistantSlashController slash = AssistantSlashController(
      sessionCommands: const <AssistantSlashCommand>[],
    );
    addTearDown(slash.dispose);
    slash.updateRemote(<AssistantSlashCommand>[
      for (int i = 0; i < 4; i++)
        AssistantSlashCommand(name: 'cmd$i', description: '第 $i 条'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(40),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AssistantComposerInput(
                controller: text,
                enabled: true,
                hintText: '输入',
                onSubmit: () {},
                slashController: slash,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    // 模拟输入法组字：composing 区间覆盖正在拼写的内容。
    text.value = const TextEditingValue(
      text: '/cmd',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 1, end: 4),
    );
    await tester.pump();
    expect(slash.isOpen, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(slash.activeIndex, 0, reason: '组字中方向键属于输入法');
    expect(
      text.value.composing,
      const TextRange(start: 1, end: 4),
      reason: '组字状态不被菜单打断',
    );
  });
}
