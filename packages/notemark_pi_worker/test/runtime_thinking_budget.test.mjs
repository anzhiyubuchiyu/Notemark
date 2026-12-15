import test from 'node:test';
import assert from 'node:assert/strict';
import { SessionHost } from '../src/runtime.mjs';
import { startFixtureProvider, makeWorkspace, createHostRecorder, usageFixture } from './fixtures/provider.mjs';

const baseConfig = baseUrl => ({
  providerId: 'custom',
  protocol: 'chat-completions',
  baseUrl,
  model: 'fixture',
  maxTokens: 32000,
  contextBudget: 200000,
  reasoningEnabled: true,
});

const requestFor = (overrides = {}) => ({
  model: 'fixture',
  systemPrompt: '系统提示词',
  maxTokens: 32000,
  tools: [],
  messages: [],
  ...overrides,
});

async function runOnce(host, payload, recorder, signal = new AbortController().signal) {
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

function roles(body) {
  return (body.messages || []).map(message => message.role);
}

test('思考预算：声明推理后请求带 thinking_token_budget，且正文至少留出余量', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '回答', usage: usageFixture }));
  try {
    const host = new SessionHost({ retry: { maxRetries: 0, provider: { maxRetries: 0 } } });
    const recorder = createHostRecorder();
    const { error } = await runOnce(host, {
      conversationId: 'thinking-budget',
      agentDir: workspace.dir,
      config: { ...baseConfig(provider.baseUrl), reasoningEffort: 'high' },
      request: requestFor(),
      input: { text: '想一想再答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `不应失败：${error?.message}`);
    const body = provider.requests[0].body;
    assert.equal(body.max_tokens, 32000, '输出上限沿用宿主配置');
    assert.equal(typeof body.thinking_token_budget, 'number', '必须下发思考预算字段');
    assert.ok(body.thinking_token_budget > 0, '思考预算应为正数');
    assert.ok(
      body.thinking_token_budget <= body.max_tokens - 1024,
      `思考预算必须给正文留出至少 1024 token，实际 ${body.thinking_token_budget}/${body.max_tokens}`,
    );
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('声明推理不改变系统提示词的角色：网关仍收到 system', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '回答', usage: usageFixture }));
  try {
    const host = new SessionHost({ retry: { maxRetries: 0, provider: { maxRetries: 0 } } });
    const recorder = createHostRecorder();
    const { error } = await runOnce(host, {
      conversationId: 'instruction-role',
      agentDir: workspace.dir,
      config: { ...baseConfig(provider.baseUrl), reasoningEffort: 'high' },
      request: requestFor(),
      input: { text: '你好', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `不应失败：${error?.message}`);
    const body = provider.requests[0].body;
    assert.ok(roles(body).includes('system'), `应使用 system 角色，实际 ${roles(body).join(',')}`);
    assert.ok(!roles(body).includes('developer'), '不得改成 developer 角色');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('同一会话切换思考强度时请求保留宿主选择的扩展档位', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '回答', usage: usageFixture }));
  const host = new SessionHost({ retry: { maxRetries: 0, provider: { maxRetries: 0 } } });
  try {
    const recorder = createHostRecorder();
    const efforts = ['high', 'xhigh', 'max', 'low', ''];
    for (const reasoningEffort of efforts) {
      const { error } = await runOnce(host, {
        conversationId: 'thinking-effort',
        agentDir: workspace.dir,
        config: { ...baseConfig(provider.baseUrl), reasoningEffort },
        request: requestFor(),
        input: { text: '你好', images: [] },
        maxTurns: 2,
      }, recorder);
      assert.ifError(error);
    }
    assert.deepEqual(provider.requests.map(({ body }) => body.reasoning_effort),
      efforts.map(level => level || undefined));
  } finally {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  }
});

test('关闭推理档位表后不声明推理，也不下发思考预算', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '回答', usage: usageFixture }));
  try {
    const host = new SessionHost({ retry: { maxRetries: 0, provider: { maxRetries: 0 } } });
    const recorder = createHostRecorder();
    const { error } = await runOnce(host, {
      conversationId: 'reasoning-off',
      agentDir: workspace.dir,
      config: { ...baseConfig(provider.baseUrl), reasoningEnabled: false },
      request: requestFor(),
      input: { text: '你好', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `不应失败：${error?.message}`);
    const body = provider.requests[0].body;
    assert.equal(body.thinking_token_budget, undefined, '关闭推理时不应下发思考预算');
    assert.equal(body.reasoning_effort, undefined, '关闭推理时不应下发推理强度');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});