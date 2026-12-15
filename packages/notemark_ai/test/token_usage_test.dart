import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('从消息聚合 Token 用量', () {
    final AssistantTokenUsage usage =
        AssistantTokenUsage.fromMessages(<AssistantMessage>[
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: 'a',
            model: 'm1',
            promptTokens: 10,
            completionTokens: 5,
          ),
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: 'b',
            model: 'm1',
            promptTokens: 20,
            completionTokens: 8,
          ),
          const AssistantMessage(role: AssistantRole.user, content: 'c'),
        ]);
    expect(usage.promptTokens, 30);
    expect(usage.completionTokens, 13);
    expect(usage.totalTokens, 43);
    expect(usage.requests, 2);
  });

  test('相同模型汇总、空模型归入未知模型', () {
    final Map<String, AssistantTokenUsage> byModel =
        AssistantTokenUsage.byModel(<AssistantMessage>[
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: 'a',
            model: 'm1',
            promptTokens: 1,
            completionTokens: 2,
          ),
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: 'b',
            model: 'm1',
            promptTokens: 3,
            completionTokens: 4,
          ),
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: 'c',
            model: '',
            promptTokens: 5,
            completionTokens: 6,
          ),
        ]);
    expect(byModel['m1']!.totalTokens, 10);
    expect(byModel['未知模型']!.totalTokens, 11);
    expect(byModel, hasLength(2));
  });

  test('缓存用量并入汇总并给出上下文与命中率', () {
    final AssistantTokenUsage usage =
        AssistantTokenUsage.fromMessages(<AssistantMessage>[
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: 'a',
            model: 'm1',
            promptTokens: 100,
            completionTokens: 50,
            cachedTokens: 300,
            cacheWriteTokens: 100,
          ),
        ]);
    expect(usage.totalTokens, 150);
    expect(usage.contextTokens, 500);
    expect(usage.cacheHitRate, closeTo(0.6, 1e-9));
    expect(usage.averageTokensPerRequest, 150);
  });

  test('报告聚合总计、模型排行与会话覆盖数', () {
    final AssistantTokenUsageReport report =
        AssistantTokenUsageReport.fromConversations(<List<AssistantMessage>>[
          <AssistantMessage>[
            const AssistantMessage(
              role: AssistantRole.assistant,
              content: 'a',
              model: 'm1',
              promptTokens: 10,
              completionTokens: 5,
            ),
          ],
          <AssistantMessage>[
            const AssistantMessage(
              role: AssistantRole.assistant,
              content: 'b',
              model: 'm2',
              promptTokens: 100,
              completionTokens: 50,
            ),
          ],
          <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: 'c'),
          ],
        ]);
    expect(report.total.totalTokens, 165);
    expect(report.byModel.keys.toList(), <String>['m2', 'm1']);
    expect(report.conversations, 3);
    expect(report.usageConversations, 2);
  });

  test('用量样本聚合出与消息聚合相同的报告', () {
    final AssistantTokenUsageReport report =
        AssistantTokenUsageReport.fromUsageSamples(const <AssistantUsageSample>[
          AssistantUsageSample(
            conversationId: 'c1',
            model: 'm1',
            promptTokens: 10,
            completionTokens: 5,
          ),
          AssistantUsageSample(
            conversationId: 'c2',
            model: 'm2',
            promptTokens: 100,
            completionTokens: 50,
          ),
          AssistantUsageSample(conversationId: 'c3'),
        ], conversations: 3);
    expect(report.total.totalTokens, 165);
    expect(report.total.requests, 2);
    expect(report.byModel.keys.toList(), <String>['m2', 'm1']);
    expect(report.conversations, 3);
    expect(report.usageConversations, 2);
  });

  test('用量相加', () {
    const AssistantTokenUsage a = AssistantTokenUsage(
      promptTokens: 1,
      completionTokens: 2,
      requests: 1,
    );
    const AssistantTokenUsage b = AssistantTokenUsage(
      promptTokens: 3,
      completionTokens: 4,
      requests: 2,
    );
    final AssistantTokenUsage total = a + b;
    expect(total.promptTokens, 4);
    expect(total.completionTokens, 6);
    expect(total.requests, 3);
    expect(total.totalTokens, 10);
  });

  test('无用量消息不计入请求数', () {
    final AssistantTokenUsage usage = AssistantTokenUsage.fromMessages(
      <AssistantMessage>[
        const AssistantMessage(role: AssistantRole.assistant, content: 'a'),
      ],
    );
    expect(usage.requests, 0);
    expect(usage.totalTokens, 0);
  });
}
