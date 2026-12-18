/**
 * 能力变更通知不得把仍然可用的工具报成「已移除」。
 *
 * 宿主下发的领域工具（含 项目认知 的 `codebase_*`）与 MCP 工具在同一份工具表里；
 * 一旦比较基线在不完整的时刻记下，下一轮就会把仍然可用的工具报成 removed，
 * 模型随即收到「不要调用已移除的工具」，等同于把它们从输入里删掉。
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

/** 内置查询与 direct 暴露的外部 MCP 同时可用。 */
const hostTools = [
  {
    name: 'codebase_search_graph',
    description: '查询项目符号。',
    parameters: { type: 'object', properties: {}, required: [] },
  },
  {
    name: 'codebase_index_status',
    description: '查看代码索引状态。',
    parameters: { type: 'object', properties: {}, required: [] },
  },
  {
    name: 'lookup',
    description: '查询。',
    parameters: { type: 'object', properties: {}, required: [] },
  },
];

const mcpDirect = {
  servers: [{
    name: 'external_project',
    config: {
      command: process.execPath,
      args: [MCP_SERVER],
      exposure: 'direct',
      description: '外部回显服务',
    },
  }],
};

let runSeq = 0;
function startRun(harness, workspace, provider, conversationId, text) {
  const runId = `run-${conversationId}-${++runSeq}`;
  harness.send({
    type: 'start',
    id: runId,
    payload: {
      conversationId,
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: { model: 'fixture', systemPrompt: '提示', tools: hostTools, messages: [] },
      input: { text, images: [] },
      maxTurns: 2,
      mcp: mcpDirect,
    },
  });
  return harness.waitFor(frame => frame.type === 'end' && frame.id === runId);
}

const capabilityEvents = (frames, runId) => frames.filter(
  frame => frame.type === 'event' && frame.id === runId && frame.payload?.capability,
);

test('多轮同输入下 项目认知 工具不会被报成已移除，也不会从请求里消失', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    const cid = 'project-capability';

    await startRun(harness, workspace, provider, cid, '第一轮');
    const secondRunId = `run-${cid}-2`;
    harness.send({
      type: 'start',
      id: secondRunId,
      payload: {
        conversationId: cid,
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: hostTools, messages: [] },
        input: { text: '第二轮', images: [] },
        maxTurns: 2,
        mcp: mcpDirect,
      },
    });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === secondRunId);

    const events = capabilityEvents(harness.frames, secondRunId);
    for (const frame of events) {
      assert.deepEqual(
        frame.payload.capability.removed,
        [],
        `不应报出已移除的工具，实际：${JSON.stringify(frame.payload.capability)}`,
      );
    }

    // 模型请求里必须仍然声明 项目认知 工具与已知 MCP 工具。
    const lastTools = (provider.requests.at(-1)?.body.tools ?? [])
      .map(tool => tool.function?.name ?? tool.name);
    for (const name of ['codebase_search_graph', 'codebase_index_status', 'mcp__external_project__echo']) {
      assert.ok(lastTools.includes(name), `请求应声明 ${name}，实际：${JSON.stringify(lastTools)}`);
    }

    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup().catch(() => undefined);
  }
});
