import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SessionHost } from '../src/runtime.mjs';
import { startFixtureProvider, makeWorkspace, createHostRecorder, usageFixture } from './fixtures/provider.mjs';
import { messages, scenario, tools } from './fixtures/session_scenario.mjs';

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
    assert.equal(users.filter(text => text.includes('Tools updated')).length, 1);
    assert.ok(users.some(text => text.includes('Added: outline')));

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
    assert.equal(thirdUsers.filter(text => text.includes('Tools updated')).length, 0);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

function mcpServer(name, exposure, fixture = 'mcp_server') {
  const file = fileURLToPath(new URL(`./fixtures/${fixture}.mjs`, import.meta.url));
  return { name, config: { command: process.execPath, args: [file], exposure } };
}

async function waitForMcp(host, payload, count) {
  const { session } = host.conversations.get(payload.conversationId);
  const deadline = Date.now() + 10000;
  for (;;) {
    const names = session.getAllTools()
      .filter(t => t.name.startsWith('mcp__') && t.exposure !== 'hidden').map(t => t.name);
    if (names.length === count) return names;
    assert.ok(Date.now() < deadline, '测试服务未就绪');
    await new Promise(resolve => setTimeout(resolve, 10));
  }
}

const resourceTools = ['list_mcp_resource_templates', 'list_mcp_resources', 'read_mcp_resource'];

test('慢连接的 MCP 工具在续轮和模型切换后不误报变更，停用时正常通知', async t => {
  const { payload, host, run, requests, changes } = await scenario(t);
  const server = mcpServer('slow', 'direct', 'mcp_server_resources');
  payload.mcp = { servers: [server], startupWaitMs: 0 };
  await run('第一轮');
  assert.ok(!tools(requests[0]).includes('mcp__slow__echo'));
  await waitForMcp(host, payload, 1);
  await run('继续');
  assert.ok(tools(requests[1]).includes('mcp__slow__echo'));
  assert.ok(tools(requests[1]).includes('read_mcp_resource'));
  assert.deepEqual(changes, []);

  payload.config.model = payload.request.model = 'other';
  await run('切换模型');
  assert.ok(!tools(requests[2]).includes('mcp__slow__echo'));
  assert.deepEqual(changes, []);
  assert.doesNotMatch(messages(requests[2]), /Tools updated/);
  await waitForMcp(host, payload, 1);
  await run('连接完成');
  assert.deepEqual(changes, []);
  assert.deepEqual(tools(requests[3]).sort(), tools(requests[1]).sort());
  payload.mcp.servers = [];
  await run('停用服务');
  assert.deepEqual(changes[0].removed.sort(), [...resourceTools, 'mcp__slow__echo'].sort());
});

test('多服务重连仅报告真实停用、隐藏与宿主撤权，保留长名称和共享资源', async t => {
  const { payload, host, run, requests, changes } = await scenario(t);
  const long = mcpServer('long-name-'.repeat(8), 'deferred', 'mcp_server_resources');
  const scripts = mcpServer('scripts', 'codemode');
  const off = mcpServer('off', 'direct', 'mcp_server_resources');
  const hidden = mcpServer('private', 'direct');
  payload.mcp = { servers: [long, scripts, off, hidden], startupWaitMs: 0 };
  await run('初始设置');
  const names = await waitForMcp(host, payload, 4);
  const hashed = names.find(name => name.startsWith('mcp__long_name_'));
  assert.equal(hashed?.length, 64);
  await run('全部就绪');
  assert.deepEqual(changes, []);
  assert.ok(tools(requests[1]).includes('read_mcp_resource'));
  await host.control({ action: 'toolPermissions', builtinTools: [], disabledHostTools: ['skill'] });
  payload.builtinTools = [];
  payload.request.tools = [];
  payload.mcp.servers = [long, scripts, { ...hidden, config: { ...hidden.config, exposure: 'hidden' } }];
  await run('停用、隐藏和撤权');
  assert.equal(changes.length, 1);
  assert.deepEqual(changes[0].added, []);
  assert.deepEqual(changes[0].removed.sort(), ['mcp__off__echo', 'mcp__private__echo', 'read', 'skill']);
  assert.deepEqual(tools(requests[2]).sort(), ['codemode', 'tool_search']);
  assert.match(messages(requests[2]), /Tools updated · \+0, -4/);
  assert.ok(!messages(requests[2]).includes(hashed));
  await waitForMcp(host, payload, 2);
  await run('剩余服务就绪');
  assert.equal(changes.length, 1);
  payload.mcp.servers = [];
  await run('停用所有服务');
  assert.deepEqual(changes[1].removed.sort(), [
    'codemode', 'tool_search', 'mcp__scripts__echo', hashed, ...resourceTools,
  ].sort());
});

for (const result of ['空清单', '连接失败', '后台连接失败']) {
  test(`MCP 重建后返回${result}，只在启动结束后通知一次移除`, async t => {
    const { payload, host, run, requests, changes } = await scenario(t);
    const path = join(payload.agentDir, 'service.mjs');
    const fixture = new URL('./fixtures/mcp_server_resources.mjs', import.meta.url);
    await writeFile(path, `import ${JSON.stringify(fixture.href)};`, 'utf8');
    payload.mcp = { servers: [{ name: 'docs', config: {
      command: process.execPath, args: [path], exposure: 'direct',
    } }] };
    await run('连接正常');
    assert.ok(tools(requests[0]).includes('mcp__docs__echo'));
    const release = join(payload.agentDir, 'fail');
    const background = result === '后台连接失败';
    const failure = background ? `
      import { existsSync, watch } from 'node:fs';
      const fail = () => { if (existsSync(${JSON.stringify(release)})) process.exit(1); };
      watch(import.meta.dirname, fail);
      fail();
    ` : 'process.exit(1);';
    await writeFile(path, result !== '空清单' ? failure : `
      import { createInterface } from 'node:readline';
      for await (const line of createInterface({ input: process.stdin })) {
        const { method, id } = JSON.parse(line);
        if (id === undefined) continue;
        const result = method === 'initialize' ? {
          protocolVersion: '2025-06-18', capabilities: { tools: {} }, serverInfo: { name: 'docs', version: '1' },
        } : { tools: [] };
        console.log(JSON.stringify({ jsonrpc: '2.0', id, result }));
      }
    `, 'utf8');
    payload.config.model = payload.request.model = 'other';
    if (background) payload.mcp.startupWaitMs = 0;
    await run('服务状态变化');
    assert.ok(!tools(requests[1]).includes('mcp__docs__echo'));
    if (background) {
      assert.deepEqual(changes, []);
      assert.doesNotMatch(messages(requests[1]), /Tools updated/);
      await writeFile(release, '', 'utf8');
      const runner = host.conversations.get(payload.conversationId).session.extensionRunner;
      await runner.getCommand('mcp').handler('', runner.createCommandContext());
      await run('连接结束');
    }
    assert.deepEqual(changes[0]?.removed.sort(), [...resourceTools, 'mcp__docs__echo'].sort());
    assert.match(messages(requests.at(-1)), /Tools updated · \+0, -4/);
    assert.doesNotMatch(messages(requests.at(-1)), /设置变更后/);
    await run('继续');
    assert.equal(changes.length, 1);
    assert.doesNotMatch(messages(requests.at(-1)), /Tools updated/);
  });
}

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
        users.filter(text => text.includes('Tools updated')).length,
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
      thirdUsers.filter(text => text.includes('Tools updated')).length,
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
    assert.equal(users.filter(text => text.includes('Skills updated')).length, 1);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
