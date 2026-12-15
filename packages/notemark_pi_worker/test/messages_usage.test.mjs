import test from 'node:test';
import assert from 'node:assert/strict';
import { fromPi } from '../src/messages.mjs';

/**
 * Pi 落库消息的用量映射：各供应商适配器把 usage.input 定义为“不含缓存”的输入。
 * 宿主据此用 input + cacheRead + cacheWrite 还原真实上下文总量，并用 cacheRead 算命中率。
 */
test('fromPi 保留非缓存 input，并带出缓存读/写', () => {
  const message = fromPi({
    role: 'assistant',
    content: [{ type: 'text', text: '回答' }],
    timestamp: 1,
    model: 'fixture',
    usage: {
      input: 100,
      output: 20,
      cacheRead: 40,
      cacheWrite: 10,
      totalTokens: 170,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
    },
  });
  assert.equal(message.promptTokens, 100, 'promptTokens 保持非缓存 input');
  assert.equal(message.completionTokens, 20);
  assert.equal(message.cachedTokens, 40, '缓存命中量 = cacheRead');
  assert.equal(message.cacheWriteTokens, 10, '缓存写入量 = cacheWrite');
});

test('整段命中缓存时 input 为 0，但缓存命中量仍完整带出', () => {
  const message = fromPi({
    role: 'assistant',
    content: [{ type: 'text', text: '回答' }],
    timestamp: 1,
    model: 'fixture',
    usage: { input: 0, output: 5, cacheRead: 80, cacheWrite: 0, totalTokens: 85 },
  });
  assert.equal(message.promptTokens, 0);
  assert.equal(message.cachedTokens, 80);
});

test('缺少 usage 时三个计数都归零，不抛错', () => {
  const message = fromPi({
    role: 'assistant',
    content: [{ type: 'text', text: '回答' }],
    timestamp: 1,
    model: 'fixture',
  });
  assert.equal(message.promptTokens, 0);
  assert.equal(message.cachedTokens, 0);
  assert.equal(message.cacheWriteTokens, 0);
});
