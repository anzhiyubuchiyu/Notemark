import test from 'node:test';
import assert from 'node:assert/strict';
import { SessionHost } from '../src/runtime.mjs';
import { startFixtureProvider, makeWorkspace, createHostRecorder, usageFixture } from './fixtures/provider.mjs';

/**
 * 时间读数这类一次性注入必须以系统上下文进入 provider，而不是伪装成用户消息。
 *
 * 断言落在抓包到的 HTTP body：注入文本绝不能出现在任何 role=user 的 content 里，
 * 否则模型有概率把它当成用户发出的指令。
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

const requestFor = () => ({
  model: 'fixture',
  systemPrompt: '提示',
  maxTokens: 128,
  tools: [],
  messages: [],
});

async function run(host, payload, recorder) {
  const emit = () => {};
  let error;
  try {
    await host.run(payload, recorder.host, emit, new AbortController().signal);
  } catch (thrown) {
    error = thrown;
  }
  return { error };
}

const TIME_MARK = 'INJECTED_TIME_READING_MARK';

function bodyText(body) {
  return JSON.stringify(body?.messages ?? []);
}

function userTexts(body) {
  return (body?.messages ?? [])
    .filter(item => item.role === 'user')
    .map(item => typeof item.content === 'string' ? item.content : JSON.stringify(item.content));
}

test('时间读数注入不出现在 provider 的任何 user 消息里', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '收到', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({
      prepare: () => ({
        // 时间读数经修复后以 system 通道注入（service 侧 AssistantRole.system）。
        inject: [{ role: 'system', content: TIME_MARK, textForModel: TIME_MARK }],
      }),
    });
    const { error } = await run(host, {
      conversationId: 'time-injection-channel',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '本轮输入', images: [] },
      maxTurns: 1,
    }, recorder);

    assert.equal(error, undefined, `不应失败：${error?.message}`);
    assert.ok(provider.requests.length >= 1, 'provider 必须收到请求');
    const body = provider.requests[0].body;

    // 本轮真实输入仍是 user，不能因为改通道把用户输入也弄丢。
    assert.ok(userTexts(body).some(text => text.includes('本轮输入')), '本轮输入应仍是 user 消息');
    // 关键：注入的时间读数不得出现在任何 user 消息里。
    assert.ok(
      userTexts(body).every(text => !text.includes(TIME_MARK)),
      `时间读数不得作为 user 消息发给模型，实际 user 消息：${JSON.stringify(userTexts(body))}`,
    );
    // 且它确实进入了请求体（只是换了通道），不能是干脆丢失。
    assert.ok(bodyText(body).includes(TIME_MARK), '时间读数应以系统上下文进入请求体');

    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
