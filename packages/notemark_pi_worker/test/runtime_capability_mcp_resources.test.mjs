/**
 * MCP resources 能力相关的工具与能力变更回归。
 *
 * Pi 的 MCP 扩展对带 resources 能力的服务会额外注册 list_mcp_resources、
 * list_mcp_resource_templates 与 read_mcp_resource；它们由扩展自己激活、不带
 * `mcp__` 前缀。宿主每轮 prompt 前会按自己的清单重置活动工具表，若这一层只保留
 * `mcp__` 前缀的 MCP 工具，这三个工具会被踢出工具表，下一次比较随即把它们报成
 * 「已移除」。这里用真实 stdio MCP 服务固定该行为。
 */

import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { createWorkerTransport } from '../src/worker.mjs';
import { startFixtureProvider, makeWorkspace, usageFixture } from './fixtures/provider.mjs';

const MCP_SERVER = fileURLToPath(new URL('./fixtures/mcp_server_resources.mjs', import.meta.url));
const RESOURCE_TOOLS = ['list_mcp_resources', 'list_mcp_resource_templates', 'read_mcp_resource'];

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

const mcpWithResources = {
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
function startRun(harness, workspace, provider, conversationId, text) {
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
      input: { text, images: [] },
      maxTurns: 2,
      mcp: mcpWithResources,
    },
  });
  return harness.waitFor(frame => frame.type === 'end' && frame.id === runId);
}

const capabilityEvents = (frames, runId) => frames.filter(
  frame => frame.type === 'event' && frame.id === runId && frame.payload?.capability,
);

test('带 resources 能力的 MCP 服务不会在下一轮被报成已移除', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const harness = createHostHarness();
    const answering = harness.answer();
    const conversationId = 'mcp-res-cap';

    await startRun(harness, workspace, provider, conversationId, '第一轮');
    const secondRunId = `run-${conversationId}-2`;
    harness.send({
      type: 'start',
      id: secondRunId,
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
        input: { text: '第二轮', images: [] },
        maxTurns: 2,
        mcp: mcpWithResources,
      },
    });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === secondRunId);

    const events = capabilityEvents(harness.frames, secondRunId);
    assert.deepEqual(
      events,
      [],
      `输入与配置都没有变化时不应提示能力更新，实际：${JSON.stringify(events.map(frame => frame.payload.capability))}`,
    );

    // 资源工具必须仍在请求里声明：被踢出活动工具表时它们会从工具声明中消失。
    const lastTools = (provider.requests.at(-1)?.body.tools ?? [])
      .map(tool => tool.function?.name ?? tool.name);
    for (const name of RESOURCE_TOOLS) {
      assert.ok(lastTools.includes(name), `请求应继续声明 ${name}，实际：${JSON.stringify(lastTools)}`);
    }

    answering.catch(() => undefined);
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup().catch(() => undefined);
  }
});
