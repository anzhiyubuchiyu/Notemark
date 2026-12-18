import test from 'node:test';
import assert from 'node:assert/strict';
import { SessionHost } from '../src/runtime.mjs';
import { startFixtureProvider, makeWorkspace, createHostRecorder, usageFixture } from './fixtures/provider.mjs';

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

function textOf(content) {
  if (typeof content === 'string') { return content; }
  if (!Array.isArray(content)) { return ''; }
  return content.filter(part => part.type === 'text').map(part => part.text).join('');
}

test('503 后自动重试并最终成功', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { status: 503, message: 'service unavailable' }
    : { text: '重试成功', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-503',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '请回答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `不应失败：${error?.message}`);
    assert.equal(provider.requests.length, 2, '应发生一次重试');
    // 5xx 由 provider 层透明重试，不会产生 agent 层的 auto_retry 事件。
    const text = events.filter(entry => entry.kind === 'event' && entry.value.text).map(entry => entry.value.text).join('');
    assert.equal(text, '重试成功');
    // 只落库最终回答一次。
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 1);
    assert.equal(assistants[0].message.content, '重试成功');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('429 后自动重试并最终成功', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { status: 429, message: 'rate limited' }
    : { text: '限流后成功', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-429',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '请回答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `不应失败：${error?.message}`);
    assert.equal(provider.requests.length, 2);
    const text = events.filter(entry => entry.kind === 'event' && entry.value.text).map(entry => entry.value.text).join('');
    assert.equal(text, '限流后成功');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('默认重试策略为 agent 层 5 次、provider 层 2 次且请求超时有界', () => {
  const host = new SessionHost();
  assert.equal(host.retrySettings.enabled, true);
  assert.equal(host.retrySettings.maxRetries, 5);
  assert.equal(host.retrySettings.baseDelayMs, 1500);
  assert.equal(host.retrySettings.provider.maxRetries, 2);
  assert.equal(host.retrySettings.provider.timeoutMs, 30_000);
});

test('持续流失败会走满 5 次渐进重试后把错误抛给宿主', async () => {
  const workspace = await makeWorkspace();
  // 每次都是 200 之后断流：provider 层不重试，只由 agent 层按退避继续。
  const provider = await startFixtureProvider(() => ({
    text: '半截内容', usage: usageFixture, failAfterText: true, failDelayMs: 5,
  }));
  try {
    // 退避压到 1ms，只验证次数与事件序列，不拖慢用例。
    const host = new SessionHost({
      retry: { maxRetries: 5, baseDelayMs: 1, maxAgentDelayMs: 1, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-exhaust-five',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '持续失败', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.ok(error, '重试耗尽必须抛错');
    const starts = events
      .filter(entry => entry.kind === 'event' && entry.value.retry && !entry.value.retry.finished)
      .map(entry => entry.value.retry);
    assert.deepEqual(starts.map(retry => retry.attempt), [1, 2, 3, 4, 5], '应发生 5 次 agent 层重试');
    assert.ok(starts.every(retry => retry.maxAttempts === 5), '事件必须带上限 5');
    // 半截失败尝试都不落库。
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 0);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('重试耗尽后必须把最终错误反馈给宿主', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ status: 503, message: 'persistent failure' }));
  try {
    // 缩短本用例的退避：持续 503 会先耗尽 provider 层再耗尽 agent 层。
    const host = new SessionHost({ retry: { maxRetries: 1, baseDelayMs: 1, provider: { maxRetries: 1 } } });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-exhausted',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '会失败', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.ok(error, '重试耗尽必须抛错，而不是静默成功');
    assert.match(String(error.message), /失败|error|503|persistent/i);
    // 不能有成功空回复的错觉：不应出现正常文本事件。
    const texts = events.filter(entry => entry.kind === 'event' && entry.value.text);
    assert.deepEqual(texts, []);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('部分文本后流错误重试，最终只保留成功回答', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { text: '半截回答', usage: usageFixture, failAfterText: true }
    : { text: '完整回答', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { error } = await run(host, {
      conversationId: 'retry-partial',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '流中断', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `流恢复后应成功：${error?.message}`);
    assert.equal(provider.requests.length, 2);
    // 落库只保留一次成功回答，不得重复保存半截内容。
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 1);
    assert.equal(assistants[0].message.content, '完整回答');
    const trace = recorder.calls.filter(c => c.method === 'wire').map(c => c.payload.diagnostics);
    assert.equal(trace.length, 2);
    assert.equal(trace[0].stopReason, 'error');
    assert.equal(trace[1].stopReason, 'stop');
    assert.notEqual(trace[0].requestId, trace[1].requestId);
    assert.equal(trace[0].runId, trace[1].runId);
    assert.equal(trace[1].sequence, 2);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('每次模型请求都重新上报 started 与 received', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-1', name: 'lookup', arguments: { q: 'x' } }, usage: usageFixture }
    : { text: '工具后回答', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({ tool: () => ({ text: '工具结果' }) });
    const { events } = await run(host, {
      conversationId: 'per-request-flags',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({
        tools: [{ name: 'lookup', description: 'd', parameters: { type: 'object', properties: {} } }],
      }),
      input: { text: '两次请求', images: [] },
      maxTurns: 4,
    }, recorder);
    assert.equal(provider.requests.length, 2);
    const started = events.filter(entry => entry.kind === 'model_started');
    const received = events.filter(entry => entry.kind === 'model_received');
    // 两次 provider 请求各一次 started/received；工具调用型响应也算已收到。
    assert.equal(started.length, 2, '每次请求都应有 model_started');
    const wires = recorder.calls.filter(c => c.method === 'wire').map(c => c.payload);
    assert.equal(wires.length, 2);
    assert.ok(wires[0].diagnostics.tools.includes('lookup'));
    assert.match(wires[0].diagnostics.toolsSha256, /^[0-9a-f]{64}$/);
    assert.equal(wires[0].diagnostics.calls[0].id, 'call-1');
    assert.equal(wires[0].diagnostics.calls[0].state, 'success');
    assert.doesNotMatch(JSON.stringify(wires.map(w => w.diagnostics)), /工具结果|工具后回答|fixture-key/);
    assert.equal(received.length, 2, '工具调用响应也必须标记 model_received');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('工具调用型首包也立即标记 received', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({
    toolCall: { id: 'call-1', name: 'lookup', arguments: {} }, usage: usageFixture,
  }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({ tool: () => ({ text: '结果' }) });
    const { events } = await run(host, {
      conversationId: 'tool-only-received',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({
        tools: [{ name: 'lookup', description: 'd', parameters: { type: 'object', properties: {} } }],
      }),
      input: { text: '只调工具', images: [] },
      maxTurns: 1,
    }, recorder);
    const received = events.filter(entry => entry.kind === 'model_received');
    assert.ok(received.length >= 1, '纯工具调用响应必须标记已收到');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('ephemeral 运行不需要 agentDir 且不落会话文件', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '临时回答', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { error } = await run(host, {
      conversationId: 'ephemeral-1',
      ephemeral: true,
      cwd: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '一次性', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `ephemeral 不应要求 agentDir：${error?.message}`);
    const text = recorder.messages
      .filter(entry => entry.message.role === 'assistant')
      .map(entry => entry.message.content);
    assert.deepEqual(text, ['临时回答']);
    // 不留会话文件，也不留内存会话。
    const { SessionManager } = await import('@earendil-works/pi-coding-agent');
    const { readdir } = await import('node:fs/promises');
    const sessionsRoot = `${workspace.dir}/sessions/notemark`;
    const files = await readdir(sessionsRoot).catch(() => []);
    assert.deepEqual(files, []);
    assert.equal(SessionManager.findById(workspace.dir, 'ephemeral-1', sessionsRoot), undefined);
    assert.equal(host.conversations.size, 0, '一次性会话必须被释放');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('ephemeral 运行仍能使用宿主工具与流式文本', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-1', name: 'lookup', arguments: {} }, usage: usageFixture }
    : { text: '临时工具完成', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({ tool: () => ({ text: '命中' }) });
    const { events, error } = await run(host, {
      conversationId: 'ephemeral-tool',
      ephemeral: true,
      cwd: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({
        tools: [{ name: 'lookup', description: 'd', parameters: { type: 'object', properties: {} } }],
      }),
      input: { text: '临时工具', images: [] },
      maxTurns: 4,
    }, recorder);
    assert.equal(error, undefined);
    const text = events.filter(entry => entry.kind === 'event' && entry.value.text)
      .map(entry => entry.value.text).join('');
    assert.equal(text, '临时工具完成');
    assert.equal(provider.requests.length, 2);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

/** 一个合法的 1x1 PNG，避免 Pi 因图片无法解析而插入尺寸提示。 */
const TINY_PNG_BASE64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

test('ephemeral 仅给 request.messages（文字+图片）时输入只投递一次', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '看图回答', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'ephemeral-messages-only',
      ephemeral: true,
      cwd: workspace.dir,
      config: configFor(provider.baseUrl),
      // 模拟 Dart stream()：ephemeral + input 为空 + 历史末条就是本轮 user。
      request: requestFor({
        messages: [
          { role: 'user', content: '早先问题', createdMs: 1 },
          { role: 'assistant', content: '早先回答', createdMs: 2 },
          {
            role: 'user',
            content: '这张图是什么',
            textForModel: '这张图是什么',
            createdMs: 3,
            images: [{ dataBase64: TINY_PNG_BASE64, mimeType: 'image/png' }],
          },
        ],
      }),
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `不应失败：${error?.message}`);
    const userTexts = provider.requests[0].body.messages
      .filter(item => item.role === 'user').map(item => textOf(item.content));
    // 本轮输入只出现一次，历史还在。
    assert.deepEqual(userTexts, ['早先问题', '这张图是什么']);
    // 图片随本轮输入一起送达。
    const lastUser = provider.requests[0].body.messages.filter(item => item.role === 'user').at(-1);
    assert.equal(Array.isArray(lastUser.content)
      && lastUser.content.some(part => part.type === 'image_url' || part.type === 'image'), true);
    // 宿主回调只收到本轮那一条 isNewInput。
    const flagged = recorder.messages.filter(entry => entry.isNewInput === true);
    assert.equal(flagged.length, 1);
    assert.equal(flagged[0].message.content, '这张图是什么');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('显式 input 时 request.messages 是纯历史种子，末条 user 不被丢弃', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '回答。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { error } = await run(host, {
      conversationId: 'explicit-input-keeps-seed',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({
        messages: [
          { role: 'user', content: 'OLD_UNANSWERED', createdMs: 1 },
        ],
      }),
      input: { text: 'NEW_INPUT', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined);
    const userTexts = provider.requests[0].body.messages
      .filter(item => item.role === 'user').map(item => textOf(item.content));
    // 显式 input 是纯本轮输入，历史里那条未回答的 user 必须保留。
    assert.deepEqual(userTexts, ['OLD_UNANSWERED', 'NEW_INPUT']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('重试只回退当前 attempt，保留此前已成功的轮次文本', async () => {
  const workspace = await makeWorkspace();
  // 第一轮成功 FIRST_，finish 要求续跑；第二轮吐 BROKEN_ 后断流触发重试；第三轮成功 FINAL。
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { text: 'FIRST_', usage: usageFixture }
    : index === 1
      ? { text: 'BROKEN_', usage: usageFixture, failAfterText: true, failDelayMs: 40 }
      : { text: 'FINAL', usage: usageFixture }));
  try {
    const host = new SessionHost();
    let finishes = 0;
    const recorder = createHostRecorder({
      finish: () => (++finishes === 1 ? { message: 'continue' } : {}),
    });
    let displayed = '';
    const events = [];
    const error = await host.run({
      conversationId: 'retry-preserves-prior-turn',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: 'start', images: [] },
      maxTurns: 8,
    }, recorder.host, (kind, value) => {
      events.push({ kind, value });
      if (kind !== 'event') { return; }
      // 复刻宿主累积规则：textReplacement 覆盖，text 追加。
      if (value.textReplacement !== undefined && value.textReplacement !== null) {
        displayed = value.textReplacement;
      }
      displayed += value.text || '';
    }, new AbortController().signal).catch(thrown => thrown);
    assert.equal(error, undefined, `运行不应失败：${error?.message}`);

    // 重试后已成功的第一轮文本不能被清掉。
    assert.equal(displayed, 'FIRST_FINAL');
    // 半截内容曾到达事件流，说明确实发生了当前 attempt 的回退。
    const allText = events.filter(entry => entry.kind === 'event' && entry.value.text)
      .map(entry => entry.value.text).join('');
    assert.match(allText, /BROKEN_/);
    // 落库只保留两次成功的回答，失败 attempt 不入库。
    const persisted = recorder.messages
      .filter(entry => entry.message.role === 'assistant')
      .map(entry => entry.message.content);
    assert.deepEqual(persisted, ['FIRST_', 'FINAL']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('agent 级 auto_retry：半截文本经 textReplacement 清空后只留完整回答', async () => {
  const workspace = await makeWorkspace();
  let attempt = 0;
  const provider = await startFixtureProvider(() => {
    attempt += 1;
    // 第一次先吐半句再断流（触发 agent 层 auto_retry），第二次正常。
    return attempt === 1
      ? { text: '半截内容', usage: usageFixture, failAfterText: true, failDelayMs: 40 }
      : { text: '完整内容', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const events = [];
    const emit = (kind, value) => events.push({ kind, value });
    const error = await host.run({
      conversationId: 'agent-retry-partial',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '流中断', images: [] },
      maxTurns: 3,
    }, recorder.host, emit, new AbortController().signal).catch(thrown => thrown);
    assert.equal(error, undefined, `重试应恢复：${error?.message}`);

    // 1) 半截内容确实到达过事件流（证明这是流中途失败，不是握手失败）。
    const allText = events.filter(entry => entry.kind === 'event' && entry.value.text)
      .map(entry => entry.value.text).join('');
    assert.match(allText, /半截内容/);
    // 2) 出现 textReplacement 清空，且发生在半截之后。
    const replacementIndex = events.findIndex(entry =>
      entry.kind === 'event' && entry.value.textReplacement === '');
    assert.ok(replacementIndex >= 0, '重试必须清空宿主已累积的半截文本');

    // 3) 按 Dart 的累积规则重放：replace 清空、delta 追加，最终只剩完整回答。
    let uiText = '';
    for (const entry of events) {
      if (entry.kind !== 'event') { continue; }
      if (entry.value.textReplacement !== undefined && entry.value.textReplacement !== null) {
        uiText = entry.value.textReplacement;
      }
      uiText += entry.value.text ?? '';
    }
    assert.equal(uiText, '完整内容');

    // 4) SQLite 回调不能把可重试失败的半句当最终消息。
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 1);
    assert.equal(assistants[0].message.content, '完整内容');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('agent 级 auto_retry 成功后不应残留旧错误', async () => {
  const workspace = await makeWorkspace();
  let attempt = 0;
  const provider = await startFixtureProvider(() => {
    attempt += 1;
    return attempt === 1
      ? { text: '第一段', usage: usageFixture, failAfterText: true, failDelayMs: 40 }
      : { text: '恢复成功', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const events = [];
    const error = await host.run({
      conversationId: 'agent-retry-clear-error',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '先失败后成功', images: [] },
      maxTurns: 3,
    }, recorder.host, (kind, value) => events.push({ kind, value }), new AbortController().signal)
      .catch(thrown => thrown);
    // 成功后不得因为早前那次失败仍抛错。
    assert.equal(error, undefined, `成功后不应抛旧错误：${error?.message}`);
    const retryStarts = events.filter(entry => entry.kind === 'event'
      && entry.value.retry && entry.value.retry.attempt);
    assert.ok(retryStarts.length >= 1, '应触发 Pi agent 层 auto_retry');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('非 ephemeral 缺少 agentDir 仍然明确报错', async () => {
  const host = new SessionHost();
  await assert.rejects(() => host.run({
    conversationId: 'no-agent-dir',
    config: configFor('http://127.0.0.1:1/v1'),
    request: requestFor(),
    input: { text: '无目录', images: [] },
    maxTurns: 2,
  }, createHostRecorder().host, () => {}, new AbortController().signal), /agentDir/);
  await host.dispose();
});

test('取消失败中的重试不算错误', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ status: 503, message: 'failure' }));
  try {
    const host = new SessionHost();
    const controller = new AbortController();
    const recorder = createHostRecorder();
    const running = run(host, {
      conversationId: 'retry-cancel',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '取消重试', images: [] },
      maxTurns: 2,
    }, recorder, controller.signal);
    await new Promise(resolve => setTimeout(resolve, 120));
    controller.abort();
    const { error } = await running;
    // 取消是正常结束，不应作为业务错误抛出。
    assert.equal(error, undefined, `取消不应报错：${error?.message}`);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('连接建立阶段的网络错误进入 agent 层重试并最终成功', async () => {
  const workspace = await makeWorkspace();
  // 第一次在响应头前断开连接，模拟连接建立/流建立阶段的网络波动。
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { destroyBeforeHeaders: true }
    : { text: '网络恢复', usage: usageFixture }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 2, baseDelayMs: 5, maxAgentDelayMs: 5, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-transport-reset',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '网络恢复', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `连接错误恢复后不应失败：${error?.message}`);
    assert.ok(provider.requests.length >= 2, '连接错误必须触发重试');
    const starts = events
      .filter(entry => entry.kind === 'event' && entry.value.retry && !entry.value.retry.finished)
      .map(entry => entry.value.retry);
    assert.equal(starts.length, 1, '应发生一次 agent 层重试');
    assert.equal(starts[0].attempt, 1);
    assert.match(starts[0].error, /connection|socket|other side/i);
    const text = events.filter(entry => entry.kind === 'event' && entry.value.text)
      .map(entry => entry.value.text).join('');
    assert.equal(text, '网络恢复');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('响应头前长时间无返回按 provider 超时重试并最终成功', async () => {
  const workspace = await makeWorkspace();
  // 第一次请求延迟超过 provider.timeoutMs：模拟网络黑洞而不是连接被拒绝。
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { delayMs: 400, text: '太晚的响应', usage: usageFixture }
    : { text: '超时后成功', usage: usageFixture }));
  try {
    const host = new SessionHost({
      retry: {
        maxRetries: 2, baseDelayMs: 5, maxAgentDelayMs: 5,
        provider: { maxRetries: 0, timeoutMs: 100 },
      },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-provider-timeout',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '超时重试', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `超时恢复后不应失败：${error?.message}`);
    assert.ok(provider.requests.length >= 2, '请求超时必须触发重试');
    const starts = events
      .filter(entry => entry.kind === 'event' && entry.value.retry && !entry.value.retry.finished)
      .map(entry => entry.value.retry);
    assert.equal(starts.length, 1);
    assert.match(starts[0].error, /timed? out|timeout/i);
    const text = events.filter(entry => entry.kind === 'event' && entry.value.text)
      .map(entry => entry.value.text).join('');
    assert.equal(text, '超时后成功');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('网络错误重试耗尽后把最终错误抛给宿主', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ destroyBeforeHeaders: true }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 1, baseDelayMs: 5, maxAgentDelayMs: 5, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'retry-transport-exhausted',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '一直断开', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.ok(error, '网络错误重试耗尽必须抛错');
    assert.match(String(error.message), /connection|socket|other side/i);
    const starts = events
      .filter(entry => entry.kind === 'event' && entry.value.retry && !entry.value.retry.finished)
      .map(entry => entry.value.retry);
    assert.equal(starts.length, 1, '应只按配置重试一次');
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 0, '失败尝试不能落库为回答');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('取消后不再发起网络重试', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ destroyBeforeHeaders: true }));
  try {
    // 退避拉长到 300ms：取消发生在首次失败之后、第二次请求之前。
    const host = new SessionHost({
      retry: { maxRetries: 3, baseDelayMs: 300, maxAgentDelayMs: 300, provider: { maxRetries: 0 } },
    });
    const controller = new AbortController();
    const recorder = createHostRecorder();
    const running = run(host, {
      conversationId: 'retry-transport-cancel',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '取消网络重试', images: [] },
      maxTurns: 2,
    }, recorder, controller.signal);
    // 等第一次请求到达服务端后再取消，保证取消发生在网络失败后的退避期。
    const deadline = Date.now() + 2000;
    while (provider.requests.length === 0 && Date.now() < deadline) {
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    assert.ok(provider.requests.length >= 1, '首次网络请求应已发出');
    await new Promise(resolve => setTimeout(resolve, 30));
    controller.abort();
    const { error } = await running;
    assert.equal(error, undefined, `取消不应报错：${error?.message}`);
    assert.equal(provider.requests.length, 1, '取消后不得再发起重试请求');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('完成态但没有任何内容块：先自动重试，仍然为空才按 EMPTY_RESPONSE 失败', async () => {
  const workspace = await makeWorkspace();
  // 空 delta + finish_reason stop：provider 每次都回一个「完成」的零内容回合。
  const provider = await startFixtureProvider(() => ({ usage: usageFixture }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 0, baseDelayMs: 1, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'empty-response',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '给个回答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.ok(error, '零内容完成态重试耗尽后必须报错');
    assert.match(String(error.message), /EMPTY_RESPONSE/);
    // 首次请求 + 2 次有界自动重试。
    assert.equal(provider.requests.length, 3, '空回复应按上限自动重试');
    const retries = events
      .filter(entry => entry.kind === 'event' && entry.value.retry && !entry.value.retry.finished)
      .map(entry => entry.value.retry);
    assert.deepEqual(retries.map(item => item.attempt), [1, 2], '应上报两次重试进度');
    assert.ok(retries.every(item => item.maxAttempts === 2), '重试上限要随事件下发');
    // 失败回合不能补一条提前收尾事件，否则界面会按「截断」而不是「失败」呈现。
    const stops = events.filter(entry => entry.kind === 'event' && entry.value.stop);
    assert.equal(stops.length, 0, '失败回合不发 stop 事件');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('零内容回合自动重试一次后拿到正文，本轮按成功结束', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { usage: usageFixture }
    : { text: '重试后的正文', usage: usageFixture }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 0, baseDelayMs: 1, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'empty-then-ok',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '给个回答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `重试成功后不应报错：${error?.message}`);
    assert.equal(provider.requests.length, 2, '只应重试一次');
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 1, '只落库成功的那次回答');
    assert.equal(assistants[0].message.content, '重试后的正文');
    // 重试收尾事件标记成功，界面据此清掉「第 N 次重试」提示。
    const finished = events.filter(
      entry => entry.kind === 'event' && entry.value.retry?.finished,
    );
    assert.equal(finished.length, 1);
    assert.equal(finished[0].value.retry.success, true);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('流式中途被网络切断只剩思考：自动重试拿到正文，本轮按成功结束', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { reasoning: '刚想完就被网络切断，正文还没开始。', usage: usageFixture }
    : { text: '重试后的正文', usage: usageFixture }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 0, baseDelayMs: 1, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'reasoning-then-ok',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '回答一下', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `重试成功后不应报错：${error?.message}`);
    assert.equal(provider.requests.length, 2, '中断后应只重试一次');
    const stops = events.filter(entry => entry.kind === 'event' && entry.value.stop);
    assert.equal(stops.length, 0, '重试拿到正文后不应再报截断');
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.at(-1).message.content, '重试后的正文', '最终内容应是重试后的正文');
    const finished = events.filter(
      entry => entry.kind === 'event' && entry.value.retry?.finished,
    );
    assert.equal(finished.length, 1);
    assert.equal(finished[0].value.retry.success, true);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('只有思考没有正文：先自动重试，重试用尽才以 no-answer 截断收尾', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({
    reasoning: '思考了很久，但一个字的正文都没有输出。',
    usage: usageFixture,
  }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 0, baseDelayMs: 1, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'reasoning-only',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '只思考不回答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `只有思考不是失败：${error?.message}`);
    assert.equal(provider.requests.length, 3, '应先自动重试满预算（首次 + 2 次）');
    const stops = events.filter(entry => entry.kind === 'event' && entry.value.stop);
    assert.equal(stops.length, 1, '重试用尽后必须以提前收尾事件说明没有正文');
    assert.equal(stops[0].value.stop, 'no-answer');
    assert.match(stops[0].value.stopReason, /只产出了思考|没有正文/);
    const finished = events.filter(
      entry => entry.kind === 'event' && entry.value.retry?.finished,
    );
    assert.equal(finished.length, 1);
    assert.equal(finished[0].value.retry.success, false);
    // 思考照常落库，用户可以回看。
    const assistants = recorder.messages.filter(entry => entry.message.role === 'assistant');
    assert.equal(assistants.length, 3, '每次只有思考的回合并未失败，照常落库');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('正常回答不受空回复判定影响', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { reasoning: '先想一下。', text: '这是正文。', usage: usageFixture }
    : { text: '再来一段。', usage: usageFixture }));
  try {
    const host = new SessionHost({
      retry: { maxRetries: 0, baseDelayMs: 1, provider: { maxRetries: 0 } },
    });
    const recorder = createHostRecorder();
    const { events, error } = await run(host, {
      conversationId: 'normal-answer',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '正常回答', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(error, undefined, `正常回答不应失败：${error?.message}`);
    const stops = events.filter(entry => entry.kind === 'event' && entry.value.stop);
    assert.equal(stops.length, 0, '有正文时不产生提前收尾事件');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
