import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SessionHost } from '../src/runtime.mjs';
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

const requestFor = (tools = []) => ({
  model: 'fixture',
  systemPrompt: '你是 Notemark 助手。',
  maxTokens: 256,
  tools,
  messages: [],
});

const tool = name => ({
  name,
  description: `${name} 工具`,
  parameters: { type: 'object', properties: {}, required: [] },
});

function textOfContent(content) {
  if (typeof content === 'string') { return content; }
  if (!Array.isArray(content)) { return ''; }
  return content.filter(part => part.type === 'text').map(part => part.text).join('');
}

/** 在临时目录里写一份技能文件，返回 SKILL.md 的绝对路径。 */
async function writeSkill(root, dir, name) {
  const target = join(root, dir);
  await mkdir(target, { recursive: true });
  const file = join(target, 'SKILL.md');
  await writeFile(file, [
    '---',
    `name: ${name}`,
    'description: 测试技能',
    '---',
    '',
    `# ${name}`,
    '技能正文。',
  ].join('\n'), 'utf8');
  return file;
}

async function runTurn(host, payload, recorder, sink = []) {
  await host.run(payload, recorder.host, (kind, value) => sink.push({ kind, value }), new AbortController().signal);
  return sink;
}

const capabilityEvents = events => events.filter(event => event.kind === 'event' && event.value?.capability);

test('技能以显式文件清单下发：冷启动按文件列出技能', async () => {
  const workspace = await makeWorkspace();
  try {
    const file = await writeSkill(workspace.dir, join('skills', 'writer'), 'writer');
    const host = new SessionHost();
    try {
      const listed = await host.listCommands({
        conversationId: 'conv-file',
        agentDir: workspace.dir,
        skillFiles: { [file]: 'writer' },
      });
      assert.equal(listed.skills.length, 1);
      assert.equal(listed.skills[0].name, 'writer');
      assert.equal(listed.skills[0].path, file);
    } finally {
      await host.dispose();
    }
  } finally {
    await workspace.cleanup();
  }
});

test('工具集合变化在下一次用户请求通知一次，并在首个模型请求注入一次说明', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const base = {
      conversationId: 'conv-capability',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      maxTurns: 2,
    };
    // 第一轮建立基线，不产生通知。
    const first = await runTurn(host, {
      ...base,
      request: requestFor([tool('lookup')]),
      input: { text: '第一轮', images: [] },
    }, recorder);
    assert.equal(capabilityEvents(first).length, 0);

    // 第二轮工具增加：通知一次，并随首个模型请求注入。
    const second = await runTurn(host, {
      ...base,
      request: requestFor([tool('lookup'), tool('outline')]),
      input: { text: '第二轮', images: [] },
    }, recorder);
    const changes = capabilityEvents(second);
    assert.equal(changes.length, 1);
    assert.deepEqual(changes[0].value.capability.added, ['outline']);
    assert.deepEqual(changes[0].value.capability.removed, []);
    const users = provider.requests.at(-1).body.messages
      .filter(item => item.role === 'user')
      .map(item => textOfContent(item.content));
    assert.equal(users.filter(text => text.includes('工具已更新')).length, 1);
    assert.ok(users.some(text => text.includes('新增：outline')));

    // 第三轮能力不变：不重复通知，也不重复注入。
    const third = await runTurn(host, {
      ...base,
      request: requestFor([tool('lookup'), tool('outline')]),
      input: { text: '第三轮', images: [] },
    }, recorder);
    assert.equal(capabilityEvents(third).length, 0);
    const thirdUsers = provider.requests.at(-1).body.messages
      .filter(item => item.role === 'user')
      .map(item => textOfContent(item.content));
    assert.equal(thirdUsers.filter(text => text.includes('工具已更新')).length, 0);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('首轮等待超时后才就绪的 MCP 工具在续轮可用且不误报更新', async () => {
  const workspace = await makeWorkspace();
  const host = new SessionHost();
  const recorder = createHostRecorder();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  const server = {
    name: 'slow',
    config: {
      command: process.execPath,
      args: [fileURLToPath(new URL('./fixtures/mcp_server_resources.mjs', import.meta.url))],
      exposure: 'direct',
    },
  };
  const payload = {
    conversationId: 'slow-mcp',
    agentDir: workspace.dir,
    config: configFor(provider.baseUrl),
    request: requestFor([tool('lookup')]),
    input: { text: '第一轮', images: [] },
    mcp: { servers: [server], startupWaitMs: 0 },
    maxTurns: 2,
  };
  try {
    await runTurn(host, payload, recorder);
    const names = index => provider.requests[index].body.tools.map(t => t.function.name);
    assert.ok(!names(0).includes('mcp__slow__echo'));
    const { session } = host.conversations.get(payload.conversationId);
    const deadline = Date.now() + 10000;
    while (!session.getActiveToolNames().includes('mcp__slow__echo')) {
      assert.ok(Date.now() < deadline, '测试服务未就绪');
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    const next = await runTurn(host, {
      ...payload, input: { text: '继续', images: [] },
    }, recorder);
    assert.ok(names(1).includes('mcp__slow__echo'));
    assert.ok(names(1).includes('read_mcp_resource'));
    assert.deepEqual(capabilityEvents(next), []);
    const removed = await runTurn(host, { ...payload, mcp: { servers: [] } }, recorder);
    assert.ok(capabilityEvents(removed)[0].value.capability.removed.includes('mcp__slow__echo'));
  } finally {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  }
});

test('能力变更说明在供应商重试成功前不会丢失', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 1
    ? { status: 503, message: 'service unavailable' }
    : { text: '好。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const base = {
      conversationId: 'conv-capability-retry',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      maxTurns: 2,
    };
    await runTurn(host, {
      ...base,
      request: requestFor([tool('lookup')]),
      input: { text: '第一轮', images: [] },
    }, recorder);

    await runTurn(host, {
      ...base,
      request: requestFor([tool('lookup'), tool('outline')]),
      input: { text: '第二轮', images: [] },
    }, recorder);

    assert.equal(provider.requests.length, 3, '第二轮应发生一次供应商重试');
    for (const request of provider.requests.slice(1)) {
      const users = request.body.messages
        .filter(item => item.role === 'user')
        .map(item => textOfContent(item.content));
      assert.equal(
        users.filter(text => text.includes('工具已更新')).length,
        1,
        '失败请求与重试请求都应携带同一条能力说明',
      );
    }

    await runTurn(host, {
      ...base,
      request: requestFor([tool('lookup'), tool('outline')]),
      input: { text: '第三轮', images: [] },
    }, recorder);
    const thirdUsers = provider.requests.at(-1).body.messages
      .filter(item => item.role === 'user')
      .map(item => textOfContent(item.content));
    assert.equal(
      thirdUsers.filter(text => text.includes('工具已更新')).length,
      0,
      '确认收到后能力说明不应重复注入',
    );
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('技能清单变化在下一次用户请求按新增/移除通知', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const first = await writeSkill(workspace.dir, join('skills', 'alpha'), 'alpha');
    const base = {
      conversationId: 'conv-skill-change',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      maxTurns: 2,
    };
    await runTurn(host, {
      ...base,
      skillFiles: { [first]: 'alpha' },
      request: requestFor([]),
      input: { text: '第一轮', images: [] },
    }, recorder);

    const second = await writeSkill(workspace.dir, join('skills', 'beta'), 'beta');
    const events = await runTurn(host, {
      ...base,
      skillFiles: { [first]: 'alpha', [second]: 'beta' },
      request: requestFor([]),
      input: { text: '第二轮', images: [] },
    }, recorder);
    const changes = capabilityEvents(events);
    assert.equal(changes.length, 1);
    assert.deepEqual(changes[0].value.capability.skillsAdded, ['beta']);
    assert.deepEqual(changes[0].value.capability.skillsRemoved, []);
    const users = provider.requests.at(-1).body.messages
      .filter(item => item.role === 'user')
      .map(item => textOfContent(item.content));
    assert.equal(users.filter(text => text.includes('技能已更新')).length, 1);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
