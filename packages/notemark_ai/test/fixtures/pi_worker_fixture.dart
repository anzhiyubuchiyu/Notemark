import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';

/// 契约夹具：与 packages/notemark_pi_worker 的真实 IPC 形状一致。
const AiProviderConfig fixtureConfig = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'http://localhost',
  model: 'fixture',
  apiKey: 'fixture-key',
);

/// 测试用 Pi worker；只验证 Dart 侧契约，不代表与真实 runtime 联调。
final String fixtureWorkerScript =
    File('test/fixtures/pi_worker.mjs').absolute.path;

AssistantPiSessionRef fixtureSession(String conversationId) =>
    AssistantPiSessionRef(conversationId: conversationId, agentDir: 'agent');

AssistantMessage fixtureUserInput(String text) =>
    AssistantMessage(role: AssistantRole.user, content: text);

ChatRequest fixtureRequest({String model = 'fixture', String content = 'test'}) =>
    ChatRequest(
      model: model,
      messages: <AssistantMessage>[
        AssistantMessage(role: AssistantRole.user, content: content),
      ],
      tools: const <AssistantTool>[
        AssistantTool(
          name: 'lookup',
          description: 'Fixture lookup',
          parameters: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
        ),
      ],
    );

class FixtureExecutor implements AssistantToolExecutor {
  FixtureExecutor([this.result = 'tool-ok']);

  final String result;
  final List<AssistantToolCall> calls = <AssistantToolCall>[];

  @override
  Future<String> execute(AssistantToolCall call) async {
    calls.add(call);
    return result;
  }
}
