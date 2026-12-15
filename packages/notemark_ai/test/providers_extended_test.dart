import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('仅保留自定义供应商与 ChatGPT 登录入口', () {
    expect(
      aiProviderPresets.map((AiProviderPreset preset) => preset.id).toList(),
      <String>['custom', 'chatgpt'],
    );
    expect(aiProviderPresets.first.protocol, AiProtocol.chatCompletions);
    expect(aiProviderPresets.last.protocol, AiProtocol.responses);
    expect(aiProviderPresets.last.isLogin, isTrue);
    expect(aiProviderPresets, hasLength(2));
  });

  test('协议枚举仅包含三种标准协议', () {
    expect(
      AiProtocol.values.map((AiProtocol protocol) => protocol.wireName),
      <String>['chat-completions', 'responses', 'messages'],
    );
    expect(AiProtocol.fromWire('gemini'), AiProtocol.chatCompletions);
    expect(AiProtocol.fromWire('cli'), AiProtocol.chatCompletions);
  });

  test('工厂对所有协议都创建 Pi worker 网关', () {
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'gpt-4.1',
    );
    for (final AiProtocol protocol in AiProtocol.values) {
      expect(
        AssistantGatewayFactory.create(base.copyWith(protocol: protocol)),
        isA<PiWorkerGateway>(),
      );
    }
  });

  test('旧供应商配置归一为自定义并保留推理档位', () {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'deepseek',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat',
      reasoningEffort: 'minimal',
    );
    final AiProviderConfig restored = AiProviderConfig.fromJson(
      <String, dynamic>{...config.toJson(), 'protocol': 'openai-compatible'},
    );
    expect(restored.providerId, 'custom');
    expect(restored.protocol, AiProtocol.chatCompletions);
    expect(restored.reasoningEffort, 'minimal');
    expect(restored.displayName, '自定义');
    expect(restored.workspaceDirectory, isEmpty);

    final AiProviderConfig withWorkspace = config.copyWith(
      workspaceDirectory: 'C:/agent-work',
    );
    expect(
      AiProviderConfig.fromJson(withWorkspace.toJson()).workspaceDirectory,
      'C:/agent-work',
    );

    final AiProviderConfig withSkills = config.copyWith(
      skillRoots: <String>['C:/skills', 'D:/more-skills'],
    );
    expect(AiProviderConfig.fromJson(withSkills.toJson()).skillRoots, <String>[
      'C:/skills',
      'D:/more-skills',
    ]);
  });

  test('对话进行中发送行为默认排队，可往返序列化且未知值回退', () {
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'gpt-4.1',
    );
    expect(base.sendWhileRunning, AssistantSendWhileRunning.queue);
    expect(base.toJson()['sendWhileRunning'], 'queue');

    final AiProviderConfig steer = base.copyWith(
      sendWhileRunning: AssistantSendWhileRunning.steer,
    );
    expect(steer.sendWhileRunning, AssistantSendWhileRunning.steer);
    expect(
      AiProviderConfig.fromJson(steer.toJson()).sendWhileRunning,
      AssistantSendWhileRunning.steer,
    );
    expect(
      AssistantSendWhileRunning.fromWire('unknown'),
      AssistantSendWhileRunning.queue,
    );
    expect(AssistantSendWhileRunning.queue.label, '排队发送');
    expect(AssistantSendWhileRunning.steer.label, '插话发送');
  });

  test('思考档位默认 high，缺字段与旧空串都按默认取值', () {
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'gpt-4.1',
    );
    expect(base.reasoningEffort, aiDefaultReasoningEffort);
    expect(aiDefaultReasoningEffort, 'high');
    expect(base.effectiveReasoningEffort, 'high');

    final AiProviderConfig legacy = AiProviderConfig.fromJson(<String, dynamic>{
      'providerId': 'custom',
      'protocol': 'chat-completions',
      'baseUrl': 'https://example.test/v1',
      'model': 'gpt-4.1',
    });
    expect(legacy.reasoningEffort, 'high', reason: '缺字段回退默认档位');

    final AiProviderConfig blank = AiProviderConfig.fromJson(<String, dynamic>{
      'providerId': 'custom',
      'protocol': 'chat-completions',
      'baseUrl': 'https://example.test/v1',
      'model': 'gpt-4.1',
      'reasoningEffort': '',
    });
    expect(blank.reasoningEffort, 'high', reason: '旧空串按从未选择处理，回落默认');

    expect(
      AiProviderConfig.fromJson(
        base.copyWith(reasoningEffort: 'off').toJson(),
      ).reasoningEffort,
      'off',
      reason: '显式选择 off 保留',
    );
  });

  test('推理等级关闭或 off 不下发强度，档位表决定 API 参数值', () {
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'gpt-4.1',
      reasoningEffort: 'high',
    );
    expect(base.reasoningEnabled, isTrue);
    expect(base.effectiveReasoningEffort, 'high', reason: '默认档位表 high→high');

    expect(
      base.copyWith(reasoningEnabled: false).effectiveReasoningEffort,
      isEmpty,
      reason: '关闭推理等级后不指定强度',
    );
    expect(
      base.copyWith(reasoningEffort: 'off').effectiveReasoningEffort,
      isEmpty,
    );
    expect(
      base
          .copyWith(
            reasoningLevels: const <AiReasoningLevel>[
              AiReasoningLevel(level: 'high', apiValue: 'max'),
            ],
          )
          .effectiveReasoningEffort,
      'max',
      reason: '档位对应的 API 参数值优先',
    );
    expect(
      base
          .copyWith(
            reasoningEffort: 'custom-level',
            reasoningLevels: const <AiReasoningLevel>[],
          )
          .effectiveReasoningEffort,
      'custom-level',
      reason: '档位不在表里时沿用档位名',
    );
  });

  test('输入类型默认文本与图片，可关闭图片输入', () {
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'gpt-4.1',
    );
    expect(base.supportsTextInput, isTrue);
    expect(base.supportsImageInput, isTrue);
    expect(base.maxTokens, 131072);
    expect(base.contextBudget, 1000000);
    expect(
      base
          .copyWith(inputTypes: const <String>{aiInputTypeText})
          .supportsImageInput,
      isFalse,
    );
    expect(
      AiProviderConfig.fromJson(<String, dynamic>{
        ...base.toJson(),
        'inputTypes': <String>['text'],
      }).supportsImageInput,
      isFalse,
    );
  });
}
