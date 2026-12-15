import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { createWorkerTransport } from '../src/worker.mjs';
import { startFixtureProvider, makeWorkspace, createHostRecorder, usageFixture } from './fixtures/provider.mjs';

const configFor = baseUrl => ({
  providerId: 'custom',
  protocol: 'chat-completions',
  baseUrl,
  model: 'fixture',
  maxTokens: 256,
  contextBudget: 32000,
  reasoningEffort: '',
});

const requestFor = (overrides = {}) => ({
  model: 'fixture',
  systemPrompt: '你是 Notemark 助手。',
  maxTokens: 256,
  tools: [],
  messages: [],
  ...overrides,
});

const toolDefinition = {
  name: 'lookup',
  description: '查询笔记',
  parameters: { type: 'object', properties: { query: { type: 'string' } }, required: ['query'] },
};

/** 一帧一帧读输出的最小 harness。 */
function createHarness() {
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
  return { transport, frames, send, waitFor };
}

const textOfContent = content => (typeof content === 'string'
  ? content
  : (content || []).filter(block => block.type === 'text').map(block => block.text).join(''));

test('运行中 steer 进入下一次模型请求，并以「引导」回显给宿主', async () => {
  const workspace = await makeWorkspace();
  // 第一次请求返回工具调用，第二次才是最终回答：中间这一轮就是引导可插入的步骤边界。
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-1', name: 'lookup', arguments: { query: '笔记' } }, usage: usageFixture }
    : { text: '按补充要求回答。', usage: usageFixture }));
  try {
    const harness = createHarness();
    const recorder = createHostRecorder({
      credentials: () => ({ apiKey: 'fixture-key' }),
      // 工具执行期间投递引导：此时本轮还没走到下一次请求。
      tool: () => {
        harness.send({
          type: 'steer',
          id: 'steer-mid',
          payload: { conversationId: 'conv-steer', agentDir: workspace.dir, text: '补充：用中文回答' },
        });
        return { text: '结果正文' };
      },
    });
    harness.send({
      type: 'start',
      id: 'run-steer',
      payload: {
        conversationId: 'conv-steer',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: requestFor({ tools: [toolDefinition] }),
        input: { text: '帮我查', images: [] },
        maxTurns: 4,
      },
    });
    // 宿主回调帧按顺序应答，直到本轮结束。
    const started = Date.now();
    const answered = new Set();
    while (Date.now() - started < 8000) {
      const request = harness.frames.find(frame => frame.type === 'request' && !answered.has(frame.requestId));
      if (request) {
        answered.add(request.requestId);
        const result = await recorder.host(request.method, request.payload);
        harness.send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      if (harness.frames.some(frame => frame.type === 'end' && frame.id === 'run-steer')) break;
      await new Promise(resolve => setTimeout(resolve, 5));
    }
    const steerFrame = await harness.waitFor(frame => frame.type === 'end' && frame.id === 'steer-mid');
    assert.equal(steerFrame.type, 'end');
    const queued = harness.frames.find(frame => frame.type === 'event' && frame.id === 'steer-mid');
    assert.equal(queued?.payload?.disposition, 'queued', '运行中的会话应把引导收进当前轮');

    // 第二次请求看得到这条引导：它在工具轮之后仍然生效。
    assert.equal(provider.requests.length, 2);
    const secondUserTexts = provider.requests[1].body.messages
      .filter(item => item.role === 'user')
      .map(item => textOfContent(item.content));
    assert.ok(
      secondUserTexts.includes('补充：用中文回答'),
      `第二次请求应包含引导，实际为 ${JSON.stringify(secondUserTexts)}`,
    );

    // 引导作为真实用户消息落库，但带 isSteer 标记：界面与历史据此区分。
    const steerEntry = recorder.messages.find(entry => entry.message.content === '补充：用中文回答');
    assert.ok(steerEntry, '引导回显必须交给宿主落库');
    assert.equal(steerEntry.message.isSteer, true);
    assert.equal(steerEntry.isNewInput, false);
    // 回传投递原文：Pi 会展开 /skill: 与提示词模板、缩放或丢弃图片，
    // 宿主靠它才能精确结清待发送项。
    assert.equal(steerEntry.message.providerMetadata?.steerText, '补充：用中文回答');
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('运行中通过 /skill 发送引导时，展开后的回显仍结清原投递项', async () => {
  const workspace = await makeWorkspace();
  const skillDir = join(workspace.dir, 'skills', 'codebase-memory');
  const skillFile = join(skillDir, 'SKILL.md');
  await mkdir(skillDir, { recursive: true });
  await writeFile(skillFile, [
    '---',
    'name: codebase-memory',
    'description: 读取代码结构',
    '---',
    '',
    '# 代码结构',
    '先定位模块，再追踪调用。',
  ].join('\n'), 'utf8');
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-skill', name: 'lookup', arguments: { query: '结构' } }, usage: usageFixture }
    : { text: '已按技能处理。', usage: usageFixture }));
  try {
    const harness = createHarness();
    const recorder = createHostRecorder({
      credentials: () => ({ apiKey: 'fixture-key' }),
      tool: () => {
        harness.send({
          type: 'steer',
          id: 'steer-skill',
          payload: {
            conversationId: 'conv-steer-skill',
            agentDir: workspace.dir,
            text: '/skill:codebase-memory 补充：只看 agent 模块',
          },
        });
        return { text: '结果正文' };
      },
    });
    harness.send({
      type: 'start',
      id: 'run-steer-skill',
      payload: {
        conversationId: 'conv-steer-skill',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: requestFor({ tools: [toolDefinition] }),
        input: { text: '帮我查', images: [] },
        skillFiles: { [skillFile]: 'codebase-memory' },
        maxTurns: 4,
      },
    });
    const started = Date.now();
    const answered = new Set();
    while (Date.now() - started < 8000) {
      const request = harness.frames.find(frame => frame.type === 'request' && !answered.has(frame.requestId));
      if (request) {
        answered.add(request.requestId);
        const result = await recorder.host(request.method, request.payload);
        harness.send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      if (harness.frames.some(frame => frame.type === 'end' && frame.id === 'run-steer-skill')) break;
      await new Promise(resolve => setTimeout(resolve, 5));
    }
    const steerEntry = recorder.messages.find(entry => entry.message.isSteer);
    assert.ok(steerEntry, '技能展开后的引导必须作为 isSteer 消息回显');
    assert.equal(
      steerEntry.message.providerMetadata?.steerText,
      '/skill:codebase-memory 补充：只看 agent 模块',
    );
    const secondUserTexts = provider.requests[1].body.messages
      .filter(item => item.role === 'user')
      .map(item => textOfContent(item.content));
    assert.ok(secondUserTexts.some(text => text.includes('<skill name="codebase-memory"')));
    assert.ok(secondUserTexts.some(text => text.includes('补充：只看 agent 模块')));
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('会话不在跑时 steer 帧回报 parked，由宿主按排队处理', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '收到。', usage: usageFixture }));
  try {
    const harness = createHarness();
    const recorder = createHostRecorder();
    harness.send({
      type: 'start',
      id: 'run-idle',
      payload: {
        conversationId: 'conv-parked',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: requestFor(),
        input: { text: '第一轮', images: [] },
        maxTurns: 2,
      },
    });
    const started = Date.now();
    const answered = new Set();
    while (Date.now() - started < 8000) {
      const request = harness.frames.find(frame => frame.type === 'request' && !answered.has(frame.requestId));
      if (request) {
        answered.add(request.requestId);
        const result = await recorder.host(request.method, request.payload);
        harness.send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      if (harness.frames.some(frame => frame.type === 'end' && frame.id === 'run-idle')) break;
      await new Promise(resolve => setTimeout(resolve, 5));
    }
    // 本轮已结束：此后再投递没有步骤边界可用，直接回报 parked。
    harness.send({
      type: 'steer',
      id: 'steer-parked',
      payload: { conversationId: 'conv-parked', agentDir: workspace.dir, text: '迟到的话' },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'steer-parked');
    assert.equal(event.payload.disposition, 'parked');
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('clearSteering 取回未送达的引导正文', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '收到。', usage: usageFixture }));
  try {
    const harness = createHarness();
    const recorder = createHostRecorder();
    harness.send({
      type: 'start',
      id: 'run-clear',
      payload: {
        conversationId: 'conv-clear',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: requestFor(),
        input: { text: '第一轮', images: [] },
        maxTurns: 2,
      },
    });
    const started = Date.now();
    const answered = new Set();
    while (Date.now() - started < 8000) {
      const request = harness.frames.find(frame => frame.type === 'request' && !answered.has(frame.requestId));
      if (request) {
        answered.add(request.requestId);
        const result = await recorder.host(request.method, request.payload);
        harness.send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      if (harness.frames.some(frame => frame.type === 'end' && frame.id === 'run-clear')) break;
      await new Promise(resolve => setTimeout(resolve, 5));
    }
    // 没有正在跑的轮次时队列本就是空的：取回结果为空，不报错。
    harness.send({
      type: 'control',
      id: 'ctl-clear',
      payload: { conversationId: 'conv-clear', agentDir: workspace.dir, action: 'clearSteering' },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'ctl-clear');
    assert.deepEqual(event.payload.control, { steering: [], followUp: [] });
    await harness.transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
