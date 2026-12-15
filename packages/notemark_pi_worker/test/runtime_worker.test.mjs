import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { PassThrough } from 'node:stream';
import { createWorkerTransport } from '../src/worker.mjs';
import { sessionFileFor } from '../src/runtime.mjs';
import { startFixtureProvider, makeWorkspace, usageFixture } from './fixtures/provider.mjs';

/**
 * 一个最小的宿主替身：按帧驱动 worker，自动应答 request 帧。
 *
 * responder 返回 [SKIP] 表示该请求保持不答，用来模拟宿主卡住。
 */
const SKIP = Symbol('skip');

function createHostHarness() {
  const input = new PassThrough();
  const output = new PassThrough();
  const frames = [];
  const pending = [];
  let buffer = '';
  output.on('data', chunk => {
    buffer += chunk.toString('utf8');
    let index = buffer.indexOf('\n');
    while (index >= 0) {
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      if (line) { frames.push(JSON.parse(line)); }
      index = buffer.indexOf('\n');
    }
  });
  const transport = createWorkerTransport(input, output);
  const send = frame => input.write(`${JSON.stringify({ version: 1, ...frame })}\n`);
  const waitFor = async (predicate, timeoutMs = 8000) => {
    const started = Date.now();
    while (Date.now() - started < timeoutMs) {
      const found = frames.find(predicate);
      if (found) { return found; }
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    throw new Error(`frame not found; got ${JSON.stringify(frames.map(frame => frame.type))}`);
  };
  const hostRequests = [];
  const answer = async (responder) => {
    const started = Date.now();
    while (Date.now() - started < 8000) {
      const request = frames.find(frame => frame.type === 'request' && !hostRequests.includes(frame.requestId));
      if (request) {
        hostRequests.push(request.requestId);
        const result = responder(request);
        if (result === SKIP) { continue; }
        send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      await new Promise(resolve => setTimeout(resolve, 5));
    }
  };
  return { transport, frames, send, waitFor, answer, hostRequests, output };
}

const configFor = baseUrl => ({
  providerId: 'custom',
  protocol: 'chat-completions',
  baseUrl,
  model: 'fixture',
  maxTokens: 128,
  contextBudget: 32000,
  reasoningEffort: '',
});

test('worker 的 start 帧走完整宿主回调并回 end', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '你好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answerPromise = harness.answer(request => {
      switch (request.method) {
        case 'credentials': return { apiKey: 'harness-key' };
        case 'tool': return { text: 'ok' };
        case 'prepare': return { inject: [] };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        default: return {};
      }
    });
    harness.send({
      type: 'start',
      id: 'run-1',
      payload: {
        conversationId: 'worker-conv',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: { text: '在吗', images: [] },
        maxTurns: 2,
      },
    });
    const endFrame = await harness.waitFor(frame => frame.type === 'end' && frame.id === 'run-1');
    assert.equal(endFrame.id, 'run-1');
    const errors = harness.frames.filter(frame => frame.type === 'error');
    assert.deepEqual(errors, []);
    const textEvents = harness.frames.filter(frame => frame.type === 'event' && frame.payload?.text);
    assert.ok(textEvents.length > 0, '应收到流式文本事件');
    const messageEvents = harness.frames.filter(frame => frame.type === 'event' && frame.payload?.sessionPath);
    assert.equal(messageEvents[0].payload.resumed, false);
    assert.equal(provider.requests[0].headers.authorization, 'Bearer harness-key');
    answerPromise.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('worker 的 cancel 帧中断运行且随后可再次 start', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '继续。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    let blockCredentials = true;
    harness.answer(request => {
      if (request.method === 'credentials' && blockCredentials) { return new Promise(() => {}); }
      switch (request.method) {
        case 'credentials': return { apiKey: 'k' };
        case 'prepare': return { inject: [] };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        default: return {};
      }
    });
    harness.send({
      type: 'start',
      id: 'run-cancel',
      payload: {
        conversationId: 'worker-cancel',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: { text: '第一次', images: [] },
        maxTurns: 2,
      },
    });
    await harness.waitFor(frame => frame.type === 'request' && frame.id === 'run-cancel');
    harness.send({ type: 'cancel', id: 'run-cancel' });
    const end = await harness.waitFor(frame => frame.type === 'end' && frame.id === 'run-cancel');
    assert.equal(end.id, 'run-cancel');

    // cancel 之后同一进程内可以继续运行同一会话。
    blockCredentials = false;
    harness.send({
      type: 'start',
      id: 'run-after-cancel',
      payload: {
        conversationId: 'worker-cancel',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: { text: '第二次', images: [] },
        maxTurns: 2,
      },
    });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'run-after-cancel');
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('worker 的 reset 帧删除会话文件并回 done', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '留存。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    harness.answer(request => {
      switch (request.method) {
        case 'credentials': return { apiKey: 'k' };
        case 'prepare': return { inject: [] };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        default: return {};
      }
    });
    harness.send({
      type: 'start',
      id: 'run-seed',
      payload: {
        conversationId: 'worker-reset',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: { text: '建立会话', images: [] },
        maxTurns: 2,
      },
    });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'run-seed');
    const file = sessionFileFor(workspace.dir, 'worker-reset');
    assert.ok(existsSync(file));

    harness.send({ type: 'reset', id: 'reset-1', payload: { conversationId: 'worker-reset', agentDir: workspace.dir } });
    const done = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'reset-1');
    assert.equal(done.payload.done, true);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'reset-1');
    assert.equal(existsSync(file), false);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('worker 的 compact 帧在冷启动下压缩已有会话', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '摘要。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    harness.answer(request => {
      switch (request.method) {
        case 'credentials': return { apiKey: 'k' };
        case 'prepare': return { inject: [] };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        default: return {};
      }
    });
    const filler = '内容'.repeat(4500);
    for (const [index, text] of ['一', '二', '三'].entries()) {
      harness.send({
        type: 'start',
        id: `seed-${index}`,
        payload: {
          conversationId: 'worker-compact',
          agentDir: workspace.dir,
          config: configFor(provider.baseUrl),
          request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
          input: { text: `${text}${filler}`, images: [] },
          maxTurns: 2,
        },
      });
      await harness.waitFor(frame => frame.type === 'end' && frame.id === `seed-${index}`);
    }
    harness.send({
      type: 'compact',
      id: 'compact-1',
      payload: {
        conversationId: 'worker-compact',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        model: 'fixture',
      },
    });
    const compacted = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'compact-1'
      && frame.payload?.compacted === true);
    assert.equal(typeof compacted.payload.tokensBefore, 'number');
    assert.equal(compacted.payload.compaction.reason, 'manual');
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'compact-1');
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('worker 的 close 帧结束进程内所有会话', async () => {
  const workspace = await makeWorkspace();
  try {
    const harness = createHostHarness();
    harness.answer(() => ({}));
    harness.send({ type: 'close' });
    await new Promise(resolve => setTimeout(resolve, 40));
    // close 之后不再写帧；关闭传输不应抛错。
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('worker 的 ephemeral start 不需要 agentDir 且不留会话文件', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '临时。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    harness.answer(request => {
      switch (request.method) {
        case 'credentials': return { apiKey: 'k' };
        case 'prepare': return { inject: [] };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        default: return {};
      }
    });
    harness.send({
      type: 'start',
      id: 'ephemeral-run',
      payload: {
        conversationId: 'worker-ephemeral',
        ephemeral: true,
        cwd: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: { text: '一次性', images: [] },
        maxTurns: 2,
      },
    });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'ephemeral-run');
    assert.deepEqual(harness.frames.filter(frame => frame.type === 'error'), []);
    const { readdir } = await import('node:fs/promises');
    assert.deepEqual(await readdir(`${workspace.dir}/sessions/notemark`).catch(() => []), []);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('工具执行超过宿主期限时以工具失败结果收尾，不会挂住本轮', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-slow', name: 'slow', arguments: {} }, usage: usageFixture }
    : { text: '完成。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    harness.answer(request => {
      switch (request.method) {
        case 'credentials': return { apiKey: 'k' };
        case 'prepare': return { inject: [] };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        // 宿主工具执行器永不返回：由 worker 侧期限结束该工具。
        case 'tool': return SKIP;
        default: return {};
      }
    });
    harness.send({
      type: 'start',
      id: 'run-tool-timeout',
      payload: {
        conversationId: 'worker-tool-timeout',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: {
          model: 'fixture', systemPrompt: '提示', messages: [],
          tools: [{ name: 'slow', description: '慢工具', parameters: { type: 'object', properties: {} } }],
        },
        input: { text: '执行，请稍等', images: [] },
        maxTurns: 3,
        toolTimeoutMs: 1200,
        hostTimeoutMs: 2000,
      },
    });
    const toolEnd = await harness.waitFor(frame => frame.type === 'event'
      && frame.id === 'run-tool-timeout'
      && frame.payload?.toolCallId === 'call-slow'
      && typeof frame.payload?.toolResult === 'string'
      && frame.payload.toolResult.length > 0);
    assert.match(toolEnd.payload.toolResult, /超时/);
    assert.match(toolEnd.payload.toolStatus, /工具失败/);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'run-tool-timeout');
    assert.deepEqual(harness.frames.filter(frame => frame.type === 'error'), []);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('宿主回调超过请求期限时以运行错误收尾', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '不应到达。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    harness.answer(request => {
      switch (request.method) {
        case 'credentials': return { apiKey: 'k' };
        case 'message': return { ok: true };
        case 'finish': return {};
        case 'wire': return { ok: true };
        // 业务注入回调永不返回：由宿主回调期限终止本轮。
        case 'prepare': return SKIP;
        default: return {};
      }
    });
    harness.send({
      type: 'start',
      id: 'run-host-timeout',
      payload: {
        conversationId: 'worker-host-timeout',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: { text: '在吗', images: [] },
        maxTurns: 2,
        toolTimeoutMs: 2000,
        hostTimeoutMs: 1200,
      },
    });
    const errorFrame = await harness.waitFor(frame => frame.type === 'error' && frame.id === 'run-host-timeout');
    assert.match(errorFrame.error, /prepare/);
    assert.match(errorFrame.error, /超时/);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'run-host-timeout');
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
