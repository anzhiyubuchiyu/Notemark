import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_user_question_dialog.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 把面板挂在页面底部，模拟聊天页 composer 位置的宿主。
Widget _host({
  required List<AssistantQuestionPrompt> questions,
  required ValueChanged<List<AssistantQuestionAnswer>> onSubmit,
  required VoidCallback onSkip,
  VoidCallback? onClose,
  double? width,
}) {
  Widget panel = AssistantQuestionPanel(
    questions: questions,
    onSubmit: onSubmit,
    onSkip: onSkip,
    onClose: onClose,
  );
  if (width != null) panel = SizedBox(width: width, child: panel);
  return MaterialApp(
    theme: NotemarkTheme.light(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(padding: const EdgeInsets.all(24), child: panel),
      ),
    ),
  );
}

/// 问题正文由 Markdown 视图承载：按原始 markdown 定位，而不是按渲染后的纯文本。
Finder _questionBody(String snippet) => find.byWidgetPredicate(
  (Widget widget) =>
      widget is NotemarkMarkdownView && widget.markdown.contains(snippet),
);

/// 候选项与多问标题的勾选图标。
Finder _checkIcons() => find.byWidgetPredicate(
  (Widget widget) => widget is LucideIcon && widget.name == 'check',
);

Finder _filledButton(String label) => find.widgetWithText(FilledButton, label);

FilledButton _buttonOf(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(_filledButton(label));

const String _singleHint = '输入你的答案，可粘贴图片（Ctrl+V）';

String _hintFor(int index) => '填写第 ${index + 1} 个问题的答案，可粘贴图片（Ctrl+V）';

const List<AssistantQuestionPrompt> _twoQuestions = <AssistantQuestionPrompt>[
  AssistantQuestionPrompt(
    question: '第一问：这个周末完全不用工作，你最想怎么安排？',
    header: '安排',
    options: <String>['去户外走走', '在家看电影'],
  ),
  AssistantQuestionPrompt(
    question: '第二问：需要我顺便订餐厅吗？',
    options: <String>['需要', '不需要'],
  ),
];

/// 追加问题后可复用的宿主：问题列表由外层 State 持有，模拟模型在等待期间
/// 把新问题合并到同一个面板。
class _AppendQuestionHost extends StatefulWidget {
  const _AppendQuestionHost({required this.onSubmit});

  final ValueChanged<List<AssistantQuestionAnswer>> onSubmit;

  @override
  State<_AppendQuestionHost> createState() => _AppendQuestionHostState();
}

class _AppendQuestionHostState extends State<_AppendQuestionHost> {
  static const List<AssistantQuestionPrompt> _pending =
      <AssistantQuestionPrompt>[
        AssistantQuestionPrompt(question: '第二问：还需要别的补充吗？'),
        AssistantQuestionPrompt(question: '第三问：还有别的资料要补吗？'),
      ];

  final List<AssistantQuestionPrompt> _questions = <AssistantQuestionPrompt>[
    const AssistantQuestionPrompt(
      question: '第一问：选一个方向',
      header: '方向',
      options: <String>['方向 A'],
    ),
  ];

  int _appended = 0;

  void _append() {
    if (_appended >= _pending.length) return;
    setState(() => _questions.add(_pending[_appended++]));
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextButton(onPressed: _append, child: const Text('追加问题')),
                AssistantQuestionPanel(
                  questions: List<AssistantQuestionPrompt>.of(_questions),
                  onSubmit: widget.onSubmit,
                  onSkip: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  testWidgets('单问：选中候选后才可提交，提交返回该问答案', (WidgetTester tester) async {
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      _host(
        questions: const <AssistantQuestionPrompt>[
          AssistantQuestionPrompt(
            question: '这个周末完全不用工作，你最想怎么安排？',
            options: <String>['去户外走走', '在家看电影', '和朋友聚餐'],
          ),
        ],
        onSubmit: (List<AssistantQuestionAnswer> value) => answers = value,
        onSkip: () {},
      ),
    );

    // 单问只有概括标题；单页没有翻页，也没有旧版计数。
    expect(find.text('模型提问'), findsOneWidget);
    expect(find.textContaining('随便问问'), findsNothing);
    expect(find.textContaining('1/1'), findsNothing);
    expect(find.byTooltip('上一题'), findsNothing);
    expect(find.byTooltip('下一题'), findsNothing);
    expect(_questionBody('这个周末完全不用工作'), findsOneWidget);

    // 候选行带方形序号。
    expect(find.text('去户外走走'), findsOneWidget);
    for (final String number in <String>['1', '2', '3']) {
      expect(find.text(number), findsOneWidget);
    }
    // 未选择也未输入时不能提交。
    expect(_buttonOf(tester, '提交').onPressed, isNull);

    await tester.tap(find.text('去户外走走'));
    await tester.pump();
    expect(_buttonOf(tester, '提交').onPressed, isNotNull);

    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(answers, isNotNull);
    expect(answers!.length, 1);
    expect(answers!.single.text, '去户外走走');
    expect(answers!.single.isNotEmpty, isTrue);
  });

  testWidgets('单问：自定义输入覆盖候选，输入后候选取消选中', (WidgetTester tester) async {
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      _host(
        questions: const <AssistantQuestionPrompt>[
          AssistantQuestionPrompt(
            question: '请补充你的选择依据。',
            options: <String>['方案 A', '方案 B'],
          ),
        ],
        onSubmit: (List<AssistantQuestionAnswer> value) => answers = value,
        onSkip: () {},
      ),
    );

    final Finder input = find.widgetWithText(TextField, _singleHint);
    await tester.enterText(input, '   ');
    await tester.pump();
    expect(_buttonOf(tester, '提交').onPressed, isNull, reason: '纯空白不算回答');

    await tester.tap(find.text('方案 A'));
    await tester.pump();
    expect(_checkIcons(), findsOneWidget, reason: '选中候选显示勾选');
    expect(_buttonOf(tester, '提交').onPressed, isNotNull);

    await tester.enterText(input, '我自己填写的答案');
    await tester.pump();
    expect(_checkIcons(), findsNothing, reason: '开始输入即取消候选选中');

    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(answers!.single.text, '我自己填写的答案');
  });

  testWidgets('多问：逐页展示，翻页后提交整批（未答为空）', (WidgetTester tester) async {
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      _host(
        questions: _twoQuestions,
        onSubmit: (List<AssistantQuestionAnswer> value) => answers = value,
        onSkip: () {},
      ),
    );

    // 一次只显示第一问；页头是它的短标题，底部出现翻页「1/2」与「下一题」。
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('安排'), findsOneWidget);
    expect(_questionBody('第一问：这个周末完全不用工作'), findsOneWidget);
    expect(_questionBody('第二问：需要我顺便订餐厅吗？'), findsNothing);
    expect(find.text('下一题'), findsOneWidget);
    expect(find.text('提交'), findsNothing);

    await tester.tap(find.text('去户外走走'));
    await tester.pump();

    // 翻到第二问：第一问隐藏，页头退回默认标题，主按钮变「提交」。
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    expect(_questionBody('第二问：需要我顺便订餐厅吗？'), findsOneWidget);
    expect(_questionBody('第一问：这个周末完全不用工作'), findsNothing);
    expect(find.text('下一题'), findsNothing);
    expect(_buttonOf(tester, '提交').onPressed, isNotNull);

    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(answers!.length, 2);
    expect(answers![0].text, '去户外走走');
    expect(answers![0].isNotEmpty, isTrue);
    expect(answers![1].text, isEmpty);
    expect(answers![1].isNotEmpty, isFalse, reason: '未答项按空回答提交');
  });

  testWidgets('多问：逐页作答后提交 2/2', (WidgetTester tester) async {
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      _host(
        questions: _twoQuestions,
        onSubmit: (List<AssistantQuestionAnswer> value) => answers = value,
        onSkip: () {},
      ),
    );

    await tester.tap(find.text('去户外走走'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pump();
    await tester.tap(find.text('需要'));
    await tester.pump();
    expect(_checkIcons(), findsOneWidget);

    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(answers!.length, 2);
    expect(
      answers!.map((AssistantQuestionAnswer answer) => answer.text).toList(),
      <String>['去户外走走', '需要'],
    );
  });

  testWidgets('多问：跳过逐题前进，末题跳过提交，关闭触发 onClose', (WidgetTester tester) async {
    int closed = 0;
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      _host(
        questions: _twoQuestions,
        onSubmit: (List<AssistantQuestionAnswer> value) => answers = value,
        onSkip: () {},
        onClose: () => closed++,
      ),
    );

    // 第一页「跳过」只前进，不结束；第一问仍为空。
    expect(find.text('1/2'), findsOneWidget);
    await tester.tap(find.text('跳过'));
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    expect(_questionBody('第二问：需要我顺便订餐厅吗？'), findsOneWidget);
    expect(answers, isNull, reason: '仅跳过第一问不结束');

    // 末页「跳过」直接结束，两问都按空回答提交。
    await tester.tap(find.text('跳过'));
    await tester.pump();
    expect(answers, isNotNull);
    expect(answers!.length, 2);
    expect(
      answers!.every((AssistantQuestionAnswer a) => !a.isNotEmpty),
      isTrue,
    );

    // X 关闭仍走 onClose。
    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    expect(closed, 1);
  });

  testWidgets('面板可折叠与展开，折叠后隐藏问题正文与底部按钮', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(questions: _twoQuestions, onSubmit: (_) {}, onSkip: () {}),
    );

    expect(_questionBody('第一问：这个周末完全不用工作'), findsOneWidget);
    expect(find.text('去户外走走'), findsOneWidget);
    expect(find.text('跳过'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget);

    await tester.tap(find.byTooltip('收起'));
    await tester.pump();
    expect(_questionBody('第一问：这个周末完全不用工作'), findsNothing);
    expect(find.text('去户外走走'), findsNothing);
    expect(find.text('跳过'), findsNothing);
    expect(find.text('下一题'), findsNothing);
    expect(find.text('安排'), findsOneWidget, reason: '折叠后只保留页头短标题');

    await tester.tap(find.byTooltip('展开'));
    await tester.pump();
    expect(_questionBody('第一问：这个周末完全不用工作'), findsOneWidget);
    expect(find.text('去户外走走'), findsOneWidget);
    expect(find.text('跳过'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget);
  });

  testWidgets('问题正文使用 Markdown 渲染，原始标记不展示', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        questions: const <AssistantQuestionPrompt>[
          AssistantQuestionPrompt(
            question: '**请确认**下一步\n\n- 第一步\n- 第二步',
            options: <String>['确认'],
          ),
        ],
        onSubmit: (_) {},
        onSkip: () {},
      ),
    );

    expect(_questionBody('**请确认**下一步'), findsOneWidget);
    expect(find.textContaining('**请确认**'), findsNothing);
    expect(find.textContaining('请确认'), findsWidgets, reason: '标记按正文渲染');
    // 候选行来自面板自身，不受 Markdown 列表影响。
    expect(find.text('确认'), findsOneWidget);
  });

  testWidgets('360 窄窗下多问翻页不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _host(
        questions: const <AssistantQuestionPrompt>[
          AssistantQuestionPrompt(
            question: '窄窗下这个较长的选择问题是否仍然完整可用？',
            header: '第一个很长的问题标题',
            options: <String>['一个非常长的候选答案，用于验证窄窗换行与时序布局不会溢出', '另一个候选'],
          ),
          AssistantQuestionPrompt(
            question: '第二个问题同样需要完整展示。',
            options: <String>['是', '否'],
          ),
          AssistantQuestionPrompt(question: '第三个问题也一并提交。'),
        ],
        onSubmit: (_) {},
        onSkip: () {},
        width: 360,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('跳过'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget);
    expect(find.text('1/3'), findsOneWidget);

    // 逐页翻到最后，每页都不溢出，末页主按钮是「提交」。
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(find.text('2/3'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(find.text('3/3'), findsOneWidget);
    expect(find.text('提交'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('兼容 helper：无页面宿主时以底部 sheet 返回整批答案', (WidgetTester tester) async {
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: TextButton(
                onPressed: () async {
                  answers = await askAssistantUserQuestion(
                    context,
                    const <AssistantQuestionPrompt>[
                      AssistantQuestionPrompt(
                        question: '兼容路径要如何继续？',
                        options: <String>['继续', '停止'],
                      ),
                    ],
                  );
                },
                child: const Text('提问'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('提问'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantQuestionPanel), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.text('停止'));
    await tester.pump();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(answers, isNotNull);
    expect(answers!.length, 1);
    expect(answers!.single.text, '停止');
  });

  testWidgets('追加问题后保留已选候选与已填输入，新问题排在其后', (WidgetTester tester) async {
    List<AssistantQuestionAnswer>? answers;
    await tester.pumpWidget(
      _AppendQuestionHost(
        onSubmit: (List<AssistantQuestionAnswer> value) => answers = value,
      ),
    );

    await tester.tap(find.text('方向 A'));
    await tester.pump();
    expect(_buttonOf(tester, '提交').onPressed, isNotNull);

    // 追加后仍是第一页：出现翻页「1/2」，第一问的选择保留，第二问暂不显示。
    await tester.tap(find.text('追加问题'));
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);
    expect(_questionBody('第一问：选一个方向'), findsOneWidget);
    expect(_questionBody('第二问：还需要别的补充吗？'), findsNothing);
    expect(_checkIcons(), findsOneWidget, reason: '追加问题不重置第一问的选择');
    expect(find.text('下一题'), findsOneWidget);

    // 翻到第二问再提交：整批答案里第一问保留、第二问为空。
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(_questionBody('第二问：还需要别的补充吗？'), findsOneWidget);
    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(answers!.length, 2);
    expect(answers![0].text, '方向 A', reason: '追加问题不重置第一问的选择');
    expect(answers![1].isNotEmpty, isFalse);

    // 回到第一问填自定义输入，再次追加时输入内容同样保留。
    await tester.tap(find.byTooltip('上一题'));
    await tester.pump();
    final Finder firstInput = find.widgetWithText(TextField, _hintFor(0));
    await tester.enterText(firstInput, '我自己补充的方向理由');
    await tester.pump();
    await tester.tap(find.text('追加问题'));
    await tester.pump();

    expect(find.text('1/3'), findsOneWidget);
    expect(_questionBody('第三问：还有别的资料要补吗？'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      '我自己补充的方向理由',
      reason: '追加问题不重置已填输入',
    );
  });
  testWidgets('面板级 Ctrl+V 能触发图片粘贴，不依赖输入框聚焦', (WidgetTester tester) async {
    int pasteCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: AssistantQuestionPanel(
              questions: _twoQuestions,
              // 导入回调被调用即说明图片粘贴路径已进入；剪贴板后端在测试环境
              // 不可用，真正的字节读取由集成测试覆盖。
              importImage: (Uint8List bytes) async {
                pasteCalls++;
                return null;
              },
              onSubmit: (_) {},
              onSkip: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 不点击任何输入框，直接按 Ctrl+V。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    // 读取剪贴板有 5 秒上限：原生回调不会在测试的 fake async 里到达，
    // 这里显式推过超时点，让等待结束而不是留下一个悬空定时器。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    // 读不到剪贴板时不会抛异常，也不会误报导入成功。
    expect(tester.takeException(), isNull);
    expect(pasteCalls, 0, reason: '测试环境没有剪贴板图片，不应调用导入');
  });
}
