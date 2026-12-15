import 'dart:io';

import 'package:test/test.dart';
import 'package:notemark_ai/notemark_ai.dart';

void main() {
  test('Pi 主链把工具结果续接给模型', () async {
    final PiWorkerGateway gateway = PiWorkerGateway(
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'http://localhost',
        model: 'fixture',
      ),
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
    );
    addTearDown(gateway.close);
    final _RecordingExecutor executor = _RecordingExecutor();
    final List<AssistantMessage> saved = <AssistantMessage>[];
    final List<AssistantRunEvent> events = await gateway
        .runAgent(
          const ChatRequest(
            model: 'fixture',
            messages: <AssistantMessage>[
              AssistantMessage(role: AssistantRole.user, content: '看看文档'),
            ],
            tools: <AssistantTool>[
              AssistantTool(
                name: 'lookup',
                description: 'list',
                parameters: <String, dynamic>{'type': 'object'},
              ),
            ],
          ),
          executor: executor,
          maxTurns: 4,
          maxRepeatedCalls: 2,
          session: const AssistantPiSessionRef(
            conversationId: 'gateway-loop',
            agentDir: 'agent',
          ),
          input: const AssistantMessage(
            role: AssistantRole.user,
            content: '看看文档',
          ),
          onMessage: (AssistantMessage message) async => saved.add(message),
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    // 工具由 Pi 循环经宿主执行器调用，结果回到模型后产生最终答案。
    expect(executor.calls.single.name, 'lookup');
    expect(events.map((AssistantRunEvent event) => event.text).join(),
        contains('answer'));
    expect(saved.last.role, AssistantRole.assistant);
    expect(events.last.done, isTrue);
  });

  test('Pi 内置工具按权限模式选择启用', () {
    AiProviderConfig config(bool allowWrites, AssistantPermissionMode mode) =>
        AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.test',
          model: 'm',
          allowWrites: allowWrites,
          mode: mode,
        );

    expect(
      PiWorkerGateway.builtinToolsFor(
        config(false, AssistantPermissionMode.readonly),
      ),
      PiWorkerGateway.readOnlyBuiltinTools,
    );
    expect(
      PiWorkerGateway.builtinToolsFor(
        config(true, AssistantPermissionMode.acceptEdits),
      ),
      PiWorkerGateway.editableBuiltinTools,
    );
    expect(
      PiWorkerGateway.builtinToolsFor(
        config(true, AssistantPermissionMode.fullAccess),
      ),
      containsAll(<String>['bash', 'powershell']),
    );
    expect(
      PiWorkerGateway.builtinToolsFor(
        config(false, AssistantPermissionMode.fullAccess),
      ),
      isNot(contains('bash')),
    );
    expect(
      PiWorkerGateway.builtinToolsFor(
        config(true, AssistantPermissionMode.defaultMode),
      ),
      isNot(contains('write')),
    );
  });

  test('工厂对所有协议都返回 Pi 网关', () {
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test',
      model: 'm',
    );
    for (final AiProtocol protocol in AiProtocol.values) {
      expect(
        AssistantGatewayFactory.create(base.copyWith(protocol: protocol)),
        isA<PiWorkerGateway>(),
      );
    }
  });
}

class _RecordingExecutor implements AssistantToolExecutor {
  final List<AssistantToolCall> calls = <AssistantToolCall>[];

  @override
  Future<String> execute(AssistantToolCall call) async {
    calls.add(call);
    return 'tool-ok';
  }
}
