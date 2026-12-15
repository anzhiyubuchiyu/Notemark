import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_activity_sidebar.dart';

/// 侧栏「上下文」面板的当场占用与缓存命中率文案。
void main() {
  test('有本次请求且上报缓存时给出命中百分比', () {
    expect(formatCacheHitRate(used: 12000, cached: 9000), '缓存命中 75%');
    expect(formatCacheHitRate(used: 4000, cached: 4000), '缓存命中 100%');
  });

  test('没有本次请求时不给数值', () {
    expect(formatCacheHitRate(used: 0, cached: 0), '缓存命中 —');
    expect(formatCacheHitRate(used: 0, cached: 100), '缓存命中 —');
  });

  test('供应商未上报缓存时显示占位而不是 0%', () {
    expect(
      formatCacheHitRate(used: 12000, cached: 0),
      '缓存命中 —',
      reason: '没有缓存计数 ≠ 一次都没命中，不能显示成 0%',
    );
  });

  test('命中量超过输入 token 时按 100% 封顶', () {
    expect(formatCacheHitRate(used: 100, cached: 180), '缓存命中 100%');
  });

  test('上下文总量 = 非缓存输入 + 缓存读 + 缓存写', () {
    final ({int used, int cached}) usage =
        assistantContextUsage(<AssistantMessage>[
          const AssistantMessage(role: AssistantRole.user, content: '问题'),
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: '回答',
            promptTokens: 100,
            completionTokens: 20,
            cachedTokens: 40,
            cacheWriteTokens: 10,
          ),
        ]);
    expect(usage.used, 150);
    expect(usage.cached, 40);
    expect(
      formatCacheHitRate(used: usage.used, cached: usage.cached),
      '缓存命中 27%',
    );
  });

  test('整段命中缓存时 input 为 0 仍取到上下文与命中量', () {
    final ({int used, int cached}) usage =
        assistantContextUsage(<AssistantMessage>[
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: '回答',
            promptTokens: 0,
            cachedTokens: 80,
            cacheWriteTokens: 0,
          ),
        ]);
    expect(usage.used, 80);
    expect(usage.cached, 80);
    expect(
      formatCacheHitRate(used: usage.used, cached: usage.cached),
      '缓存命中 100%',
    );
  });

  test('没有可用用量时返回 0', () {
    final ({int used, int cached}) usage = assistantContextUsage(
      <AssistantMessage>[
        const AssistantMessage(role: AssistantRole.user, content: '问题'),
      ],
    );
    expect(usage.used, 0);
    expect(usage.cached, 0);
    expect(
      formatCacheHitRate(used: usage.used, cached: usage.cached),
      '缓存命中 —',
    );
  });
}
