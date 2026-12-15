import test from 'node:test';
import assert from 'node:assert/strict';
import { decodeFrame, encodeFrame, PROTOCOL_VERSION } from '../src/protocol.mjs';
import { normalizeBaseUrl, providerFor, thinkingLevelOf } from '../src/protocols.mjs';
import { fromPi, toPi, usageFields } from '../src/messages.mjs';

test('版本化帧往返且不含凭据字段', () => {
  const line = encodeFrame({ type: 'event', id: 'run-1', payload: { text: 'ok' } });
  assert.equal(line.endsWith('\n'), true);
  assert.deepEqual(decodeFrame(line), { version: PROTOCOL_VERSION, type: 'event', id: 'run-1', payload: { text: 'ok' } });
  assert.throws(() => decodeFrame('{"version":2,"type":"event"}'), /Invalid/);
});

test('协议映射保留自定义端点与 ChatGPT 专有协议', () => {
  assert.equal(providerFor({ providerId: 'custom', protocol: 'chat-completions', baseUrl: 'https://example.test/v1' }).api, 'openai-completions');
  assert.equal(providerFor({ providerId: 'custom', protocol: 'responses', baseUrl: 'https://example.test/v1/responses' }).baseUrl, 'https://example.test/v1');
  assert.equal(providerFor({ providerId: 'custom', protocol: 'messages', baseUrl: 'https://example.test/v1' }).api, 'anthropic-messages');
  assert.equal(providerFor({ providerId: 'chatgpt', protocol: 'responses', baseUrl: '' }).api, 'openai-codex-responses');
  assert.equal(providerFor({ providerId: 'chatgpt', protocol: 'responses', baseUrl: '' }).baseUrl, 'https://chatgpt.com/backend-api');
  // 所有协议共用同一 provider 标识，避免每个自定义网关各注册一个 provider。
  assert.equal(providerFor({ providerId: 'custom', protocol: 'chat-completions', baseUrl: 'https://example.test' }).providerId, 'notemark');
  assert.throws(() => providerFor({ providerId: 'custom', protocol: 'unknown', baseUrl: '' }), /Unsupported/);
});

test('基址规范化去掉重复的协议后缀', () => {
  assert.equal(normalizeBaseUrl('https://a.test/v1/chat/completions', 'openai-completions'), 'https://a.test/v1');
  assert.equal(normalizeBaseUrl('https://a.test/v1/messages', 'anthropic-messages'), 'https://a.test');
  assert.equal(normalizeBaseUrl('https://a.test/v1', 'anthropic-messages'), 'https://a.test');
  assert.equal(normalizeBaseUrl('https://a.test/v1/', 'openai-completions'), 'https://a.test/v1');
});

test('thinking 档位只接受 Pi 支持的值', () => {
  for (const level of ['minimal', 'low', 'medium', 'high', 'xhigh', 'max']) {
    assert.equal(thinkingLevelOf(level), level);
  }
  assert.equal(thinkingLevelOf(''), 'off');
  assert.equal(thinkingLevelOf('bogus'), 'off');
});

test('消息转换保留图片、工具调用与 Pi 原始记录', () => {
  const model = { api: 'openai-completions', provider: 'notemark', id: 'fixture' };
  const user = toPi({ role: 'user', content: 'look', textForModel: 'look', images: [{ dataBase64: 'AQ==', mimeType: 'image/png' }] }, model);
  assert.equal(user.content[1].type, 'image');
  const assistant = toPi({ role: 'assistant', content: 'done', reasoning: 'why', toolCalls: [{ id: 'c1', name: 'lookup', arguments: '{}' }] }, model);
  const restored = fromPi(assistant);
  assert.equal(restored.content, 'done');
  assert.equal(restored.reasoning, 'why');
  assert.equal(restored.toolCalls[0].name, 'lookup');
  assert.equal(restored.providerMetadata.pi.role, 'assistant');
});

test('工具结果消息转换保留错误标记与图片', () => {
  const model = { api: 'openai-completions', provider: 'notemark', id: 'fixture' };
  const tool = toPi({
    role: 'tool', content: '失败', toolCallId: 'call-1', toolName: 'lookup',
    providerMetadata: { isError: true }, images: [{ dataBase64: 'AQ==', mimeType: 'image/png' }],
  }, model);
  assert.equal(tool.role, 'toolResult');
  assert.equal(tool.isError, true);
  assert.equal(tool.content[1].type, 'image');
  const back = fromPi(tool);
  assert.equal(back.role, 'tool');
  assert.equal(back.providerMetadata.isError, true);
});

test('用量字段为嵌套 cost 结构', () => {
  const usage = usageFields({
    input: 10, output: 5, cacheRead: 20, cacheWrite: 3, totalTokens: 38,
    cost: { input: 1, output: 2, cacheRead: 3, cacheWrite: 4, total: 10 },
  });
  assert.deepEqual(usage, {
    input: 10, output: 5, cacheRead: 20, cacheWrite: 3, totalTokens: 38,
    cost: { input: 1, output: 2, cacheRead: 3, cacheWrite: 4, total: 10 },
  });
  const empty = usageFields(undefined);
  assert.equal(empty.input, 0);
  assert.equal(empty.cost.total, 0);
});
