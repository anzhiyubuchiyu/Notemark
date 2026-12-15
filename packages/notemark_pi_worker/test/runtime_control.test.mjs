import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import { createWorkerTransport } from '../src/worker.mjs';
import { startFixtureProvider, makeWorkspace, usageFixture } from './fixtures/provider.mjs';

/**
 * 帧驱动宿主替身：只做 worker ↔ 宿主的最小往返。
 *
 * 每个 request 帧按 responder 应答，这样验证的是 worker 侧的帧语义，
 * 不牵扯真实宿主实现。
 */
function createHostHarness() {
  const input = new PassThrough();
  const output = new PassThrough();
  const frames = [];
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
  const answered = new Set();
  const answer = async () => {
    const started = Date.now();
    while (Date.now() - started < 8000) {
      const request = frames.find(frame => frame.type === 'request' && !answered.has(frame.requestId));
      if (request) {
        answered.add(request.requestId);
        const result = request.method === 'credentials' ? { apiKey: 'harness-key' }
          : request.method === 'prepare' ? { inject: [] }
            : request.method === 'finish' ? {}
              : request.method === 'tool' ? { text: 'ok' }
                : {};
        send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      await new Promise(resolve => setTimeout(resolve, 5));
    }
  };
  return { transport, frames, send, waitFor, answer };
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

async function startRun(harness, workspace, provider, conversationId, extra = {}) {
  harness.send({
    type: 'start',
    id: `run-${conversationId}`,
    payload: {
      conversationId,
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
      input: { text: '在吗', images: [] },
      maxTurns: 2,
      ...extra,
    },
  });
  return harness.waitFor(frame => frame.type === 'end' && frame.id === `run-${conversationId}`);
}

test('control 帧可切换队列模式、压缩开关与缓存预热并回报结果', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    await startRun(harness, workspace, provider, 'control-conv');
    const control = async (payload, id) => {
      harness.send({
        type: 'control',
        id,
        payload: { conversationId: 'control-conv', agentDir: workspace.dir, ...payload },
      });
      return harness.waitFor(frame => frame.type === 'end' && frame.id === id);
    };
    await control({ action: 'steeringMode', mode: 'one-at-a-time' }, 'ctl-1');
    const steering = harness.frames.find(frame => frame.type === 'event' && frame.payload?.control?.steeringMode);
    assert.equal(steering.payload.control.steeringMode, 'one-at-a-time');

    await control({ action: 'autoCompaction', enabled: false }, 'ctl-2');
    const compaction = harness.frames.find(frame => frame.type === 'event' && frame.payload?.control?.autoCompaction === false);
    assert.ok(compaction, '应回报自动压缩已关闭');

    await control({ action: 'cacheWarming', mode: 'idle' }, 'ctl-3');
    const warming = harness.frames.find(frame => frame.type === 'event' && frame.payload?.control?.cacheWarming === 'idle');
    assert.ok(warming, '应回报缓存预热模式已切换');

    await control({ action: 'sessionName', name: '命名会话' }, 'ctl-4');
    const named = harness.frames.find(frame => frame.type === 'event' && frame.payload?.control?.sessionName === '命名会话');
    assert.ok(named, '应回报会话名已写入');

    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('control 帧对未知动作明确报错', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    await startRun(harness, workspace, provider, 'control-bad');
    harness.send({ type: 'control', id: 'bad-1', payload: { conversationId: 'control-bad', agentDir: workspace.dir, action: 'nope' } });
    const failed = await harness.waitFor(frame => frame.type === 'error' && frame.id === 'bad-1');
    assert.match(failed.error, /未知的会话控制动作/u);
    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('MCP 服务器配置下缺少连接目标的条目被忽略且不影响本轮', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    await startRun(harness, workspace, provider, 'mcp-conv', {
      mcp: {
        servers: [
          { name: 'broken', config: {} },
          { name: '', config: { command: 'node' } },
        ],
      },
      codemode: { enabled: true },
      toolSearch: true,
    });
    // 本轮正常完成；坏配置不抛错。
    const errors = harness.frames.filter(frame => frame.type === 'error');
    assert.deepEqual(errors, []);
    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

