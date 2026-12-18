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

const toolOf = name => ({
  name,
  description: `${name} 的说明`,
  parameters: { type: 'object', properties: {} },
});

async function runOnce(host, payload, recorder) {
  const events = [];
  const emit = (kind, value) => events.push({ kind, value });
  let error;
  try {
    await host.run(payload, recorder.host, emit, new AbortController().signal);
  } catch (thrown) {
    error = thrown;
  }
  return { events, error };
}

test('Pi 会话尚在启动时撤权，首个模型请求也使用收紧后的权限', async () => {
  const workspace = await makeWorkspace();
  const host = new SessionHost();
  const provider = await startFixtureProvider(() => ({ text: '完成', usage: usageFixture }));
  try {
    const running = runOnce(host, {
      conversationId: 'opening', agentDir: workspace.dir,
      config: configFor(provider.baseUrl), builtinTools: ['read', 'write'],
      request: { model: 'fixture', systemPrompt: '笔记可写', maxTokens: 128, messages: [],
        tools: ['read_note', 'write_note', 'codebase_search_graph'].map(toolOf) },
      input: { text: '检查权限', images: [] }, maxTurns: 4,
    }, createHostRecorder());
    await host.control({ action: 'toolPermissions', builtinTools: ['read'],
      disabledHostTools: ['write_note'], prompts: { opening: '仅可读笔记' } });
    assert.ifError((await running).error);
    const request = provider.requests[0].body;
    assert.deepEqual(request.tools.map(t => t.function.name).sort(), ['codebase_search_graph', 'read', 'read_note']);
    assert.match(JSON.stringify(request.messages), /仅可读笔记/u);
    assert.doesNotMatch(JSON.stringify(request.messages), /笔记可写/u);
  } finally {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  }
});

test('运行中撤权：下一次供应商请求立即换提示词和工具，保留外部工具及会话历史', async () => {
  const workspace = await makeWorkspace();
  const host = new SessionHost();
  let attempt = 0;
  const provider = await startFixtureProvider(() => ++attempt === 1
    ? { toolCall: { id: 'check', name: 'read_note', arguments: {} }, usage: usageFixture }
    : { text: '完成', usage: usageFixture });
  const recorder = createHostRecorder();
  const payload = {
    conversationId: 'permissions', agentDir: workspace.dir,
    config: configFor(provider.baseUrl), builtinTools: ['read', 'write'],
    request: { model: 'fixture', systemPrompt: '笔记可写', maxTokens: 128, messages: [],
      tools: ['read_note', 'write_note', 'team.create_task', 'codebase_search_graph', 'terminal_open'].map(toolOf) },
    input: { text: '检查权限', images: [] }, maxTurns: 4,
  };
  try {
    const { error } = await runOnce(host, payload, { host: async (method, ...args) => {
      if (method === 'tool') {
        await host.control({ action: 'toolPermissions', builtinTools: ['read'],
          disabledHostTools: ['write_note', 'team.create_task'], prompts: { permissions: '仅可读笔记' },
          restrictedTools: { terminal_open: { description: '仅限本机', parameters: {
            type: 'object', properties: { kind: { type: 'string', enum: ['cmd'] } },
          } } } });
      }
      return recorder.host(method, ...args);
    }});
    assert.ifError(error);
    const names = i => provider.requests[i].body.tools.map(t => t.function.name);
    assert.ok(names(0).includes('write_note'));
    assert.deepEqual(names(1).sort(), ['codebase_search_graph', 'read', 'read_note', 'terminal_open']);
    const terminal = provider.requests[1].body.tools.find(t => t.function.name === 'terminal_open');
    assert.deepEqual(terminal.function.parameters.properties.kind.enum, ['cmd']);
    const messages = JSON.stringify(provider.requests[1].body.messages);
    assert.match(messages, /仅可读笔记/u);
    assert.doesNotMatch(messages, /笔记可写/u);
    assert.match(messages, /检查权限/u);
    assert.ifError((await runOnce(host, payload, recorder)).error);
    assert.ok(names(2).includes('write_note'));
  } finally {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  }
});

test('点号工具名映射为合法 function name，宿主与事件仍用原名', async () => {
  const workspace = await makeWorkspace();
  let attempt = 0;
  const provider = await startFixtureProvider(() => {
    attempt += 1;
    return attempt === 1
      ? { toolCall: { id: 'call-1', name: 'team_send', arguments: { text: 'hi' } }, usage: usageFixture }
      : { text: '发送完成', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await runOnce(host, {
      conversationId: 'wire-tool-name',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '系统提示词里提到 team.send 的使用方式。',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('team.send')],
      },
      input: { text: '发消息', images: [] },
      maxTurns: 4,
    }, recorder);
    assert.equal(error, undefined, `运行不应失败：${error?.message}`);

    // 1) 发给供应商的 function name 全部满足约束，且原名映射为合法名。
    const firstBody = provider.requests[0].body;
    const names = (firstBody.tools || [])
      .map(tool => (tool.function?.name ?? tool.name));
    for (const name of names) {
      assert.match(name, /^[A-Za-z0-9_-]{1,64}$/u, `非法 function name：${name}`);
    }
    assert.ok(names.includes('team_send'), `缺少映射后的 team_send：${names.join(', ')}`);
    // 2) 系统提示词里的原名同样换成下发名。
    assert.ok(
      !JSON.stringify(firstBody.messages ?? []).includes('team.send'),
      '系统提示词里不应残留原名',
    );
    // 3) 宿主回调收到的是原名。
    const toolCalls = recorder.calls.filter(call => call.method === 'tool');
    assert.deepEqual(toolCalls.map(call => call.payload.name), ['team.send']);
    // 4) 工具结果之后的第二次请求，历史里的工具调用名也必须合法。
    const historyNames = [];
    for (const message of provider.requests[1].body.messages ?? []) {
      for (const call of message.tool_calls ?? []) {
        historyNames.push(call.function?.name);
      }
    }
    assert.ok(historyNames.length > 0, '第二次请求应带上工具调用历史');
    for (const name of historyNames) {
      assert.match(name, /^[A-Za-z0-9_-]{1,64}$/u, `历史里残留非法工具名：${name}`);
    }
    // 5) 落到宿主会话记录里的工具名保持原名。
    const assistant = recorder.messages.find(entry => entry.message.role === 'assistant');
    assert.equal(assistant?.message.toolCalls?.[0]?.name, 'team.send');
    // 6) 界面事件里的工具名保持原名。
    assert.ok(events.some(entry => entry.kind === 'event' && entry.value.toolName === 'team.send'));
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('多个原名映射到同一合法名时追加哈希，调用互不串位', async () => {
  const workspace = await makeWorkspace();
  let attempt = 0;
  const provider = await startFixtureProvider(body => {
    attempt += 1;
    if (attempt === 1) {
      // 两个工具名只差一个点号，清理后同名；第二个必须拿到独立的可调用名。
      const names = (body.tools || []).map(tool => tool.function?.name ?? tool.name);
      const conflicting = names.find(name => name.startsWith('a_b_'));
      return { toolCall: { id: 'call-1', name: conflicting, arguments: {} }, usage: usageFixture };
    }
    return { text: '完成', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { error } = await runOnce(host, {
      conversationId: 'wire-tool-conflict',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('a.b'), toolOf('a_b')],
      },
      input: { text: '调用', images: [] },
      maxTurns: 4,
    }, recorder);
    assert.equal(error, undefined, `运行不应失败：${error?.message}`);
    const names = (provider.requests[0].body.tools || []).map(tool => tool.function?.name ?? tool.name);
    assert.equal(new Set(names).size, names.length, `工具名必须唯一：${names.join(', ')}`);
    assert.ok(names.includes('a_b'));
    assert.ok(names.some(name => name.startsWith('a_b_')), `冲突时应追加哈希：${names.join(', ')}`);
    // 调用冲突名时，宿主仍收到原名，不会落到另一个工具上。
    const toolCalls = recorder.calls.filter(call => call.method === 'tool');
    assert.deepEqual(toolCalls.map(call => call.payload.name), ['a_b']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
