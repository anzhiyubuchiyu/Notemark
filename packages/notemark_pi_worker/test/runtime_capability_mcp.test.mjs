/**
 * MCP 工具与能力变更通知的回归测试。
 *
 * MCP 扩展在 session_start 之后异步连接服务器：宿主在 start 帧同步比较工具集合时，
 * MCP 工具可能还没注册完。若基线在这样的时刻记下，下一次用户请求就会把它们
 * 全部误报成「新增」。这里用真实的 stdio MCP 服务固定这一行为。
 */

import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { createWorkerTransport } from '../src/worker.mjs';
import { startFixtureProvider, makeWorkspace, usageFixture } from './fixtures/provider.mjs';

const MCP_SERVER = fileURLToPath(new URL('./fixtures/mcp_server.mjs', import.meta.url));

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
  const waitFor = async (predicate, timeoutMs = 20000) => {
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
    while (Date.now() - started < 20000) {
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

const mcpDirect = {
  servers: [{
    name: 'fixture',
    config: {
      command: process.execPath,
      args: [MCP_SERVER],
      exposure: 'direct',
      description: '测试 MCP 服务',
    },
  }],
};

let runSeq = 0;
function startRun(harness, workspace, provider, conversationId) {
  const runId = `run-${conversationId}-${++runSeq}`;
  harness.send({
    type: 'start',
    id: runId,
    payload: {
      conversationId,
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '提示',
        tools: [{
          name: 'lookup',
          description: '查询',
          parameters: { type: 'object', properties: {}, required: [] },
        }],
        messages: [],
      },
      input: { text: '在吗', images: [] },
      maxTurns: 2,
      mcp: mcpDirect,
    },
  });
  return harness.waitFor(frame => frame.type === 'end' && frame.id === runId);
}

const capabilityEvents = (frames, runId) => frames.filter(
  frame => frame.type === 'event' && frame.id === runId && frame.payload?.capability,
);

test('MCP 工具连接完成后不会在下一次用户请求被误报为新增', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    const firstRun = 'run-mcp-cap-1';
    const secondRun = 'run-mcp-cap-2';

    await startRun(harness, workspace, provider, 'mcp-cap');
    // 第二、三次是同一个会话的后续用户请求：输入、工具与配置都没变。
    harness.send({
      type: 'start',
      id: secondRun,
      payload: {
        conversationId: 'mcp-cap',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: {
          model: 'fixture',
          systemPrompt: '提示',
          tools: [{
            name: 'lookup',
            description: '查询',
            parameters: { type: 'object', properties: {}, required: [] },
          }],
          messages: [],
        },
        input: { text: '再来一次', images: [] },
        maxTurns: 2,
        mcp: mcpDirect,
      },
    });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === secondRun);

    const second = capabilityEvents(harness.frames, secondRun);
    assert.equal(
      second.length,
      0,
      `输入与配置都没有变化时不应提示能力更新，实际：${JSON.stringify(second.map(frame => frame.payload.capability))}`,
    );
    assert.ok(firstRun);

    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup().catch(() => undefined);
  }
});
