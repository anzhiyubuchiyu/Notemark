/**
 * MCP 工具暴露回归测试。
 *
 * 宿主每轮 prompt 前会按自己的工具清单重置 Pi 的活动工具集合；这里用真实的
 * stdio MCP 服务验证 direct 暴露的 MCP 工具在每一轮请求里都仍然被声明。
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
  const waitFor = async (predicate, timeoutMs = 15000) => {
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
    while (Date.now() - started < 15000) {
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

let runSeq = 0;
function startRun(harness, workspace, provider, conversationId, extra = {}) {
  const runId = `run-${conversationId}-${++runSeq}`;
  harness.send({
    type: 'start',
    id: runId,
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
  return harness.waitFor(frame => frame.type === 'end' && frame.id === runId);
}

const mcpWith = exposure => ({
  servers: [{
    name: 'fixture',
    config: {
      command: process.execPath,
      args: [MCP_SERVER],
      exposure,
      description: '测试 MCP 服务',
    },
  }],
});

const directMcp = () => mcpWith('direct');

test('direct 暴露的 MCP 工具在每一轮请求里都保留在工具声明中', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    await startRun(harness, workspace, provider, 'mcp-direct', { mcp: directMcp() });
    await startRun(harness, workspace, provider, 'mcp-direct', { mcp: directMcp() });

    const toolNames = provider.requests.map(request =>
      (request.body.tools ?? []).map(tool => tool.function?.name ?? tool.name));
    assert.ok(toolNames.length >= 2, `应有至少两轮请求，实际 ${toolNames.length}`);
    for (const names of toolNames) {
      assert.ok(
        names.includes('mcp__fixture__echo'),
        `每轮请求都应声明 MCP 工具，实际工具：${JSON.stringify(names)}`,
      );
    }

    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup().catch(() => undefined);
  }
});

test('deferred 暴露的 MCP 工具不直接声明，只由 tool_search 触达', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    await startRun(harness, workspace, provider, 'mcp-deferred', { mcp: mcpWith('deferred') });

    const names = provider.requests.map(request =>
      (request.body.tools ?? []).map(tool => tool.function?.name ?? tool.name))[0] ?? [];
    assert.ok(names.includes('tool_search'), `deferred 服务应激活 tool_search，实际：${JSON.stringify(names)}`);
    assert.ok(
      !names.includes('mcp__fixture__echo'),
      `deferred 工具不应直接声明，实际：${JSON.stringify(names)}`,
    );

    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup().catch(() => undefined);
  }
});
