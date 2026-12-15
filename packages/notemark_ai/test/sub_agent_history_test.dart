import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('团队记录恢复完整工具历史，重复唤醒继续累积', () {
    final registry = AssistantSubAgentRegistry()
      ..registerStart(
        'member-a',
        conversationId: 'main',
        name: '阿策',
        kind: AssistantSubAgentKind.team,
        allowedTools: <String>{'read_note'},
      );
    registry.recordMessage(
      'member-a',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '检查正文',
        reasoning: '核对内容',
        toolCalls: <AssistantToolCall>[
          AssistantToolCall(
            id: 'call-1',
            name: 'read_note',
            argumentsJson: '{"id":"n1"}',
          ),
        ],
      ),
    );
    registry.recordMessage(
      'member-a',
      const AssistantMessage(
        role: AssistantRole.tool,
        toolCallId: 'call-1',
        toolName: 'read_note',
        content: '完整正文',
      ),
    );
    for (var i = 0; i < 600; i++) {
      registry.recordEvent('member-a', AssistantRunEvent(text: '$i'));
    }
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'member-a',
        text: '已核对',
        toolCalls: 1,
        cancelled: false,
      ),
    );
    final restored = AssistantSubAgentRegistry();
    restored.restore(
      'member-a',
      jsonDecode(jsonEncode(registry.snapshot('member-a')))
          as Map<String, dynamic>,
    );
    expect(restored.history('member-a').last.content, '完整正文');
    expect(
      restored.history('member-a').first.toolCalls.single.arguments['id'],
      'n1',
    );
    expect(
      restored.snapshot('member-a')['allowedTools'],
      contains('read_note'),
    );
    final sequence = restored.eventSequence('member-a');
    restored.registerStart(
      'member-a',
      conversationId: 'main',
      kind: AssistantSubAgentKind.team,
    );
    restored.recordMessage(
      'member-a',
      const AssistantMessage(role: AssistantRole.assistant, content: '后续答复'),
    );
    expect(restored.ids, <String>['member-a']);
    expect(restored.history('member-a'), hasLength(3));
    expect(restored.eventSequence('member-a'), greaterThan(sequence));
    expect(restored.idsFor(conversationId: 'main'), <String>['member-a']);
  });

  test('关闭未完成记录后恢复为中断，完成记录恢复原结果', () {
    final registry = AssistantSubAgentRegistry()..registerStart('active');
    final restored = AssistantSubAgentRegistry()
      ..restore('active', registry.snapshot('active'));
    expect(restored.result('active')!.error, '运行已中断。');
    expect(restored.activity('active')['finished'], isTrue);
  });

  test('取消一个成员不影响同组其他成员，暂停团队取消全部成员', () async {
    final epoch = AssistantRunCancellation();
    final a = epoch.child();
    final b = epoch.child();
    a.cancel();
    expect(a.isCancelled, isTrue);
    expect(b.isCancelled, isFalse);
    expect(epoch.isCancelled, isFalse);
    epoch.cancel();
    await b.whenCancelled;
    expect(b.isCancelled, isTrue);
  });

  test('Pi 历史恢复对话、推理、工具参数与结果，忽略系统提示词', () {
    final source = <Map<String, dynamic>>[
      <String, dynamic>{'type': 'session', 'id': 'session'},
      <String, dynamic>{
        'type': 'message',
        'message': <String, dynamic>{'role': 'system', 'content': '系统提示词'},
      },
      <String, dynamic>{
        'type': 'message',
        'message': <String, dynamic>{
          'role': 'user',
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': '工作任务'},
          ],
        },
      },
      <String, dynamic>{
        'type': 'message',
        'message': <String, dynamic>{
          'role': 'assistant',
          'model': 'fixture',
          'timestamp': 123,
          'content': <dynamic>[
            <String, dynamic>{'type': 'thinking', 'thinking': '读取前确认'},
            <String, dynamic>{'type': 'text', 'text': '开始检查'},
            <String, dynamic>{
              'type': 'toolCall',
              'id': 'c1',
              'name': 'read',
              'arguments': <String, dynamic>{'path': 'app.dart'},
            },
          ],
        },
      },
      <String, dynamic>{
        'type': 'message',
        'message': <String, dynamic>{
          'role': 'toolResult',
          'toolCallId': 'c1',
          'toolName': 'read',
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': '完整结果'},
          ],
        },
      },
    ].map(jsonEncode).join('\n');
    final history = AssistantPiTranscript.decode(source);
    expect(history, hasLength(3));
    expect(history[1].reasoning, '读取前确认');
    expect(history[1].createdMs, 123);
    expect(history[1].toolCalls.single.arguments['path'], 'app.dart');
    expect(history.last.role, AssistantRole.tool);
    expect(history.last.toolCallId, 'c1');
    expect(history.last.content, '完整结果');
  });
}
