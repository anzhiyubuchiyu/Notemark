import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_user_question_dialog.dart';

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

/// 一次提问：单问单候选，便于断言。
List<AssistantQuestionPrompt> _questions(String question) =>
    <AssistantQuestionPrompt>[
      AssistantQuestionPrompt(question: question, options: const <String>['A']),
    ];

void main() {
  ({AssistantService service, Directory root}) createService() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_question_hold_',
    );
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    return (
      service: AssistantService(
        paths: NotemarkV2PathsImpl(root.path),
        secureStorage: _MemorySecureStorage(),
      ),
      root: root,
    );
  }

  test('页面销毁期间的提问不会被交给正在销毁的 presenter，而是挂起', () async {
    final ({AssistantService service, Directory root}) env = createService();
    final List<List<AssistantQuestionPrompt>> presented =
        <List<AssistantQuestionPrompt>>[];
    env.service.registerQuestionPresenter(
      spaceId: 'space',
      conversationId: 'conversation',
      presenter: (List<AssistantQuestionPrompt> questions) async {
        presented.add(questions);
        return <AssistantQuestionAnswer>[
          for (int index = 0; index < questions.length; index++)
            AssistantQuestionAnswer.empty,
        ];
      },
    );

    List<AssistantQuestionAnswer>? answers;
    bool completed = false;
    unawaited(
      env.service
          .holdQuestions(
            spaceId: 'space',
            conversationId: 'conversation',
            questions: _questions('还要继续吗？'),
          )
          .then((List<AssistantQuestionAnswer> value) {
            answers = value;
            completed = true;
          }),
    );
    await Future<void>.delayed(Duration.zero);

    expect(presented, isEmpty, reason: 'holdQuestions 必须绕过正在注销的 presenter');
    expect(completed, isFalse, reason: '提问应保持挂起等待页面回来');
    expect(answers, isNull);

    // 页面重新挂载并注册：挂起的提问回到面板，回答后完成等待。
    env.service.unregisterQuestionPresenter();
    env.service.registerQuestionPresenter(
      spaceId: 'space',
      conversationId: 'conversation',
      presenter: (List<AssistantQuestionPrompt> questions) async {
        presented.add(questions);
        return <AssistantQuestionAnswer>[
          for (int index = 0; index < questions.length; index++)
            const AssistantQuestionAnswer(text: 'A'),
        ];
      },
    );
    await Future<void>.delayed(Duration.zero);

    expect(presented.length, 1, reason: '重开页面后挂起提问重新展示');
    expect(completed, isTrue);
    expect(answers!.single.text, 'A');
  });

  test('挂起提问按会话分发：不属于当前页面的提问继续挂起', () async {
    final ({AssistantService service, Directory root}) env = createService();
    final List<List<AssistantQuestionPrompt>> presented =
        <List<AssistantQuestionPrompt>>[];
    env.service.registerQuestionPresenter(
      spaceId: 'space',
      conversationId: 'conv-1',
      presenter: (List<AssistantQuestionPrompt> questions) async {
        presented.add(questions);
        return <AssistantQuestionAnswer>[
          for (int index = 0; index < questions.length; index++)
            const AssistantQuestionAnswer(text: 'A'),
        ];
      },
    );

    // 另一个会话在后台运行并提问：不应出现在 conv-1 的面板里。
    List<AssistantQuestionAnswer>? convTwo;
    unawaited(
      env.service
          .askUserForConversation(
            spaceId: 'space',
            conversationId: 'conv-2',
            questions: _questions('第二个会话的问题'),
          )
          .then((List<AssistantQuestionAnswer> value) => convTwo = value),
    );
    await Future<void>.delayed(Duration.zero);
    expect(presented, isEmpty, reason: '其他会话的提问不得串到当前页面');
    expect(convTwo, isNull);

    // conv-2 的页面回来：挂起提问交给它，回答后完成。
    env.service.registerQuestionPresenter(
      spaceId: 'space',
      conversationId: 'conv-2',
      presenter: (List<AssistantQuestionPrompt> questions) async {
        presented.add(questions);
        return <AssistantQuestionAnswer>[
          for (int index = 0; index < questions.length; index++)
            const AssistantQuestionAnswer(text: 'B'),
        ];
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(presented.single.single.question, '第二个会话的问题');
    expect(convTwo!.single.text, 'B');
  });

  test('按会话释放挂起提问：只收尾目标会话，其他会话保留', () async {
    final ({AssistantService service, Directory root}) env = createService();
    List<AssistantQuestionAnswer>? first;
    List<AssistantQuestionAnswer>? second;
    unawaited(
      env.service
          .holdQuestions(
            spaceId: 'space',
            conversationId: 'conv-1',
            questions: _questions('第一会话的问题'),
          )
          .then((List<AssistantQuestionAnswer> value) => first = value),
    );
    unawaited(
      env.service
          .holdQuestions(
            spaceId: 'space',
            conversationId: 'conv-2',
            questions: _questions('第二会话的问题'),
          )
          .then((List<AssistantQuestionAnswer> value) => second = value),
    );
    await Future<void>.delayed(Duration.zero);

    env.service.releaseHeldQuestions(
      spaceId: 'space',
      conversationId: 'conv-1',
    );
    await Future<void>.delayed(Duration.zero);
    expect(first, isNotNull, reason: '目标会话的提问按空回答收尾');
    expect(first!.single.isNotEmpty, isFalse);
    expect(second, isNull, reason: '其他会话的挂起提问不受影响');

    env.service.releaseHeldQuestions();
    await Future<void>.delayed(Duration.zero);
    expect(second, isNotNull);
  });

  test('没有进行中的运行时不误伤挂起提问（stopTurn 只收尾自己的会话）', () async {
    final ({AssistantService service, Directory root}) env = createService();
    List<AssistantQuestionAnswer>? answers;
    unawaited(
      env.service
          .holdQuestions(
            spaceId: 'space',
            conversationId: 'conv-1',
            questions: _questions('要继续吗？'),
          )
          .then((List<AssistantQuestionAnswer> value) => answers = value),
    );
    await Future<void>.delayed(Duration.zero);

    env.service.stopTurn('space', 'conv-1');
    await Future<void>.delayed(Duration.zero);
    expect(answers, isNotNull);
    expect(answers!.single.isNotEmpty, isFalse);
  });
}
