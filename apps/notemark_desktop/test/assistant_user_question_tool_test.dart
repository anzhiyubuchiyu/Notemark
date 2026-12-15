import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:notemark_desktop/features/assistant/assistant_user_question_dialog.dart';

void main() {
  const multiCall = AssistantToolCall(
    id: 'question-1',
    name: 'ask_user_question',
    argumentsJson:
        '{"questions":['
        '{"question":"选择报告格式","options":["简版","完整版"]},'
        '{"question":"需要页眉吗？","header":"版式","options":["需要","不需要"]}'
        ']}',
  );

  /// 旧参数形式的单问：question/options 仍然可用。
  const legacyCall = AssistantToolCall(
    id: 'question-2',
    name: 'ask_user_question',
    argumentsJson: '{"question":"选择报告格式","options":["简版","完整版"]}',
  );

  test('主代理提问一次提交多个问题的回答', () async {
    List<AssistantQuestionPrompt> prompts = <AssistantQuestionPrompt>[];
    List<AssistantQuestionAnswer> answers = <AssistantQuestionAnswer>[
      const AssistantQuestionAnswer(text: '完整版'),
      AssistantQuestionAnswer.empty,
    ];
    final executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused'),
      spaceId: 'unused',
      userQuestionPrompter: (List<AssistantQuestionPrompt> questions) async {
        prompts = questions;
        return answers;
      },
    );
    final result =
        jsonDecode(await executor.execute(multiCall)) as Map<String, dynamic>;
    expect(prompts.length, 2);
    expect(prompts[0].question, '选择报告格式');
    expect(prompts[0].usableOptions, <String>['简版', '完整版']);
    expect(prompts[0].cleanHeader, '');
    expect(prompts[1].cleanHeader, '版式');
    expect(result['answered'], isTrue);
    final List<dynamic> answerList = result['answers'] as List<dynamic>;
    expect((answerList[0] as Map<String, dynamic>)['answer'], '完整版');
    expect((answerList[0] as Map<String, dynamic>)['answered'], isTrue);
    expect((answerList[1] as Map<String, dynamic>)['answer'], '');
    expect((answerList[1] as Map<String, dynamic>)['answered'], isFalse);
    expect(result.containsKey('answer'), isFalse, reason: '多问时不给顶层单值');

    answers = <AssistantQuestionAnswer>[
      AssistantQuestionAnswer.empty,
      AssistantQuestionAnswer.empty,
    ];
    final cancelled =
        jsonDecode(await executor.execute(multiCall)) as Map<String, dynamic>;
    expect(cancelled['answered'], isFalse);
  });

  test('旧参数单问照常工作，并保留顶层 answer', () async {
    final executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused'),
      spaceId: 'unused',
      userQuestionPrompter: (List<AssistantQuestionPrompt> questions) async =>
          const <AssistantQuestionAnswer>[AssistantQuestionAnswer(text: '简版')],
    );
    final result =
        jsonDecode(await executor.execute(legacyCall)) as Map<String, dynamic>;
    expect(result['answered'], isTrue);
    expect(result['answer'], '简版');
  });

  test('DSH 形状的问题：id、{label,description} 选项与 multi_select', () async {
    const dshCall = AssistantToolCall(
      id: 'question-3',
      name: 'ask_user_question',
      argumentsJson:
          '{"questions":[{'
          '"id":"fmt","question":"选择报告格式","header":"格式",'
          '"multi_select":true,'
          '"options":['
          '{"label":"简版","description":"一页摘要"},'
          '{"label":"完整版","description":"含附录"}'
          ']}]}',
    );
    List<AssistantQuestionPrompt> prompts = <AssistantQuestionPrompt>[];
    final executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused'),
      spaceId: 'unused',
      userQuestionPrompter: (List<AssistantQuestionPrompt> questions) async {
        prompts = questions;
        // 面板提交多选结果时显式带出勾选项；selected 不再由文本反推。
        return <AssistantQuestionAnswer>[
          const AssistantQuestionAnswer(
            text: '简版\n完整版',
            selectedOptions: <String>['简版', '完整版'],
          ),
        ];
      },
    );
    final result =
        jsonDecode(await executor.execute(dshCall)) as Map<String, dynamic>;
    expect(prompts.single.id, 'fmt');
    expect(prompts.single.multiSelect, isTrue);
    expect(prompts.single.usableOptions, <String>['简版', '完整版']);
    expect(prompts.single.descriptionAt(0), '一页摘要');
    expect(prompts.single.descriptionAt(1), '含附录');

    // 回答里回带 id，并把命中的候选拆进 selected，剩余文本进 custom。
    final Map<String, dynamic> answer =
        (result['answers'] as List<dynamic>).single as Map<String, dynamic>;
    expect(answer['id'], 'fmt');
    expect(answer['selected'], <String>['简版', '完整版']);
    expect(answer['custom'], '');
    expect(answer['answered'], isTrue);
  });

  test('自填文本恰好等于候选标签时不误报为已选中', () async {
    const call = AssistantToolCall(
      id: 'question-typed',
      name: 'ask_user_question',
      argumentsJson:
          '{"questions":[{"id":"q","question":"选哪个？",'
          '"options":[{"label":"简版"},{"label":"完整版"}]}]}',
    );
    final executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused'),
      spaceId: 'unused',
      // 用户没点候选，而是自己敲了同样的字：应算 custom，不算 selected。
      userQuestionPrompter: (List<AssistantQuestionPrompt> questions) async =>
          const <AssistantQuestionAnswer>[AssistantQuestionAnswer(text: '简版')],
    );
    final result =
        jsonDecode(await executor.execute(call)) as Map<String, dynamic>;
    final Map<String, dynamic> answer =
        (result['answers'] as List<dynamic>).single as Map<String, dynamic>;
    expect(answer['selected'], isEmpty);
    expect(answer['custom'], '简版');
    expect(answer['answered'], isTrue);
  });

  test('缺少 id 时按序号补稳定标识，空 selected 表示跳过', () async {
    const noIdCall = AssistantToolCall(
      id: 'question-4',
      name: 'ask_user_question',
      argumentsJson: '{"questions":[{"question":"继续吗？"}]}',
    );
    final executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused'),
      spaceId: 'unused',
      userQuestionPrompter: (List<AssistantQuestionPrompt> questions) async =>
          const <AssistantQuestionAnswer>[AssistantQuestionAnswer.empty],
    );
    final result =
        jsonDecode(await executor.execute(noIdCall)) as Map<String, dynamic>;
    final Map<String, dynamic> answer =
        (result['answers'] as List<dynamic>).single as Map<String, dynamic>;
    expect(answer['id'], 'q1');
    expect(answer['selected'], isEmpty);
    expect(answer['custom'], '');
    expect(answer['answered'], isFalse);
    expect(result['answered'], isFalse);
  });

  test('无主代理提问通道时拒绝弹框，模型工具目录只有统一提问入口', () async {
    final executor = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused'),
      spaceId: 'unused',
    );
    final result =
        jsonDecode(await executor.execute(multiCall)) as Map<String, dynamic>;
    expect(result['ok'], isFalse);
    final names = desktopAssistantTools.map((tool) => tool.name).toSet();
    expect(names, contains('ask_user_question'));
    expect(
      names.where(
        (name) =>
            name.startsWith('propose_') ||
            name == 'apply_note_edit' ||
            name == 'apply_library_edit' ||
            name == 'apply_richtext_edit',
      ),
      isEmpty,
    );
  });
}
