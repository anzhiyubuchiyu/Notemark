import test from 'node:test';
import assert from 'node:assert/strict';
import { SessionHost } from '../src/runtime.mjs';
import { startFixtureProvider, makeWorkspace, createHostRecorder, usageFixture } from './fixtures/provider.mjs';

/**
 * 运行中注入（宿主 prepare → inject）的图片是否真的进入 provider 请求体。
 *
 * 断言落在抓包到的 HTTP body 上：chat-completions 形态下图片是
 * `body.messages[<注入的 user>].content[<n>]` 里的
 * `{ type: 'image_url', image_url: { url: 'data:<mime>;base64,<data>' } }`。
 */

const configFor = baseUrl => ({
  providerId: 'custom',
  protocol: 'chat-completions',
  baseUrl,
  model: 'fixture',
  maxTokens: 128,
  contextBudget: 32000,
  reasoningEffort: '',
});

const requestFor = (overrides = {}) => ({
  model: 'fixture',
  systemPrompt: '提示',
  maxTokens: 128,
  tools: [],
  messages: [],
  ...overrides,
});

/** 跑一次 run，收集宿主事件；失败时把错误一并返回而不抛出。 */
async function run(host, payload, recorder, signal = new AbortController().signal) {
  const events = [];
  const emit = (kind, value) => events.push({ kind, value });
  let error;
  try {
    await host.run(payload, recorder.host, emit, signal);
  } catch (thrown) {
    error = thrown;
  }
  return { events, error };
}

/** 一个合法的 1x1 PNG，Pi 的图片归一化不会改写它，因此请求体里的 base64 与输入逐字节相同。 */
const INJECTED_PNG_BASE64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const INJECTED_MIME_TYPE = 'image/png';

/** 抓到的请求体里所有 user 消息的 content 块，供按位置断言。 */
function userParts(body) {
  return (body?.messages ?? [])
    .filter(item => item.role === 'user')
    .map(item => ({ role: item.role, parts: Array.isArray(item.content) ? item.content : [] }));
}

test('运行中注入的引导消息图片字节进入 provider 请求体，并收到 model_received', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '收到图片', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({
      // 宿主在每次模型请求前注入一条带图片的引导消息。
      prepare: () => ({
        inject: [{
          role: 'user',
          content: 'INJECTED_WITH_IMAGE',
          textForModel: 'INJECTED_WITH_IMAGE',
          images: [{ dataBase64: INJECTED_PNG_BASE64, mimeType: INJECTED_MIME_TYPE }],
        }],
      }),
    });
    const { events, error } = await run(host, {
      conversationId: 'inject-images',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '本轮输入', images: [] },
      maxTurns: 2,
    }, recorder);

    assert.equal(error, undefined, `不应失败：${error?.message}`);
    assert.ok(provider.requests.length >= 1, 'provider 必须至少收到一次请求');

    // —— 关键断言：图片字节出现在被抓到的请求体里 ——
    const body = provider.requests[0].body;
    const users = userParts(body);
    // 注入消息是本次请求最后一条 user，且紧随本轮输入之后。
    assert.equal(users.at(-1).parts[0].type, 'text');
    assert.equal(users.at(-1).parts[0].text, 'INJECTED_WITH_IMAGE');
    const imagePart = users.at(-1).parts.find(part => part.type === 'image_url');
    assert.deepEqual(imagePart, {
      type: 'image_url',
      image_url: { url: `data:${INJECTED_MIME_TYPE};base64,${INJECTED_PNG_BASE64}` },
    }, '图片必须落在注入 user 消息的 content 里，以 data URL 携带 base64 与 mimeType');

    // 本轮输入本身不带图，排除"图片来自 input 而非注入"的可能。
    const inputParts = users.at(-2).parts;
    assert.deepEqual(inputParts, [{ type: 'text', text: '本轮输入' }]);

    // 兜底：整包线体里确实含该 base64 与 inline 前缀，不依赖某一条 messages 的路径。
    const wire = JSON.stringify(body);
    assert.ok(wire.includes(INJECTED_PNG_BASE64), '请求体线体应包含注入图片的 base64');
    assert.ok(wire.includes(`data:${INJECTED_MIME_TYPE};base64,`), '请求体线体应包含 data URL 前缀');

    // 宿主侧必须感知到模型已有响应。
    const received = events.filter(entry => entry.kind === 'model_received');
    assert.equal(received.length, 1, '应恰好收到一次 model_received');
    assert.equal(received[0].value.conversationId, 'inject-images');

    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
