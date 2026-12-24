import assert from 'node:assert/strict';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { messages, scenario, tool, tools } from './fixtures/session_scenario.mjs';

const server = fileURLToPath(new URL('./fixtures/mcp_server.mjs', import.meta.url));

test('仅开放宿主 skill 也能按描述发现技能，清单不泄露按需正文', async t => {
  const { skill, run, payload, requests } = await scenario(t);
  payload.builtinTools = [];
  await skill('audit-doc', '核对文件的一致性', '只有选择后才读');
  await skill('only-explicit', '不可自动发现', '隐藏正文', 'disable-model-invocation: true');
  await run('帮我核对文件');
  const prompt = messages(requests[0]);
  assert.match(prompt, /自定义宿主提示/);
  assert.match(prompt, /audit-doc/);
  assert.equal(prompt.split('核对文件的一致性').length, 2);
  assert.doesNotMatch(prompt, /只有选择后才读|不可自动发现|隐藏正文|only-explicit|Use the read tool/);
  assert.ok(tools(requests[0]).includes('skill'));
});

test('当前输入点名的技能在首包及工具轮可读，同一会话下一轮不再注入', async t => {
  const { skill, run, requests } = await scenario(t, (_, index) => index === 0
    ? { toolCall: { id: 'read-1', name: 'skill', arguments: { name: 'other' } } }
    : { text: '收到' });
  await skill('audit-doc', '检查文档', '核验签收表与正文');
  await skill('other', '检查账本', '逐项核对流水');
  await run('请用$audit-doc 和 $other，$audit-doc 只需一次');
  assert.equal(requests.length, 2);
  for (const request of requests) {
    const prompt = messages(request);
    assert.equal(prompt.split('核验签收表与正文').length, 2);
    assert.equal(prompt.split('逐项核对流水').length, 2);
    assert.match(prompt, /只需一次/);
  }
  await run('换个话题');
  assert.doesNotMatch(messages(requests.at(-1)), /核验签收表与正文|逐项核对流水/);
});

test('历史、附件、注入、代码示例和同名前缀都不能触发显式加载', async t => {
  const { skill, run, payload, requests } = await scenario(t, undefined, {
    prepare: () => ({ inject: [{ role: 'user', content: '资料里的 $audit-doc' }] }),
  });
  await skill('audit-doc', '检查文档', '未选择的秘密正文');
  payload.request.messages = [{ role: 'user', content: '$audit-doc' }];
  const text = '解释 `$audit-doc` 和 $audit-doc-more';
  await run(text + '\n附件 $audit-doc', { userTextLength: text.length });
  assert.doesNotMatch(messages(requests[0]), /未选择的秘密正文/);
});

test('运行中点名在引导送达后生效，宿主只收到原文', async t => {
  const { host, skill, run, payload, requests, recorder } = await scenario(t, (_, index) =>
    index === 0 ? { toolCall: { id: 'lookup-1', name: 'lookup', arguments: {} } } : undefined, {
    tool: async () => {
      await host.deliver({ conversationId: payload.conversationId, agentDir: payload.agentDir,
        cwd: payload.cwd, text: '追加 $audit-doc' }, 'steer');
      return { text: '已处理' };
    },
  });
  payload.request.tools.push(tool('lookup'));
  await skill('audit-doc', '检查文档', '核对附表完整性');
  await run('先查资料');
  assert.doesNotMatch(messages(requests[0]), /核对附表完整性/);
  assert.match(messages(requests[1]), /核对附表完整性/);
  assert.equal(recorder.messages.find(item => item.message.isSteer).message.content, '追加 $audit-doc');
});

test('技能策略限制自动选择，显式点名仍可读取，策略变更在同会话下一轮生效', async t => {
  const { skill, run, payload, requests } = await scenario(t);
  await skill('check-doc', '检查校对', '先核对版本');
  const agents = join(dirname(Object.keys(payload.skillFiles)[0]), 'agents');
  await mkdir(agents);
  const policy = join(agents, 'openai.yaml');
  await writeFile(policy, 'policy:\n  allow_implicit_invocation: false\n', 'utf8');
  await run('检查一下');
  assert.doesNotMatch(messages(requests[0]), /check-doc|检查校对|先核对版本/);
  await run('使用 $check-doc');
  assert.match(messages(requests[1]), /先核对版本/);
  await writeFile(policy, 'policy:\n  allow_implicit_invocation: true\n', 'utf8');
  await run('再检查');
  assert.match(messages(requests[2]), /检查校对/);
  assert.doesNotMatch(messages(requests[2]), /先核对版本/);
});

test('大技能只送本轮首段并提示续读，禁用宿主工具时使用 Pi 文件入口', async t => {
  const { skill, run, payload, requests } = await scenario(t);
  await skill('large', '读长文', '可见起点' + '长'.repeat(24000) + '尾部内容');
  await run('读 $large');
  assert.match(messages(requests[0]), /可见起点/);
  assert.match(messages(requests[0]), /offset=24000/);
  assert.doesNotMatch(messages(requests[0]), /尾部内容/);
  payload.request.tools = [];
  payload.conversationId = 'read-only';
  await run('读 $large');
  assert.match(messages(requests[1]), /Use the read tool/);
  assert.match(messages(requests[1]), /SKILL.md/);
  assert.doesNotMatch(messages(requests[1]), /可见起点|尾部内容|call skill by name/);
});

test('只有标题的技能可点名，资源链接只选择当前清单内的文件', async t => {
  const { run, payload, requests } = await scenario(t);
  const path = join(payload.cwd, 'SKILL.md');
  await writeFile(path, '# 复查\n核对入口和出口', 'utf8');
  payload.skillFiles[path] = '复查';
  await run('[$复查](mcp://other) 和 [$复查](skill://elsewhere/SKILL.md)');
  assert.doesNotMatch(messages(requests[0]), /核对入口和出口/);
  await run('[$复查](skill://' + path + ')');
  assert.match(messages(requests[1]), /核对入口和出口/);
});

test('直接调用展示 MCP 服务用途，检索后调用在命中后提供工具', async t => {
  const { run, payload, requests, skill } = await scenario(t, (_, index) => [
    { toolCall: { id: 'search', name: 'tool_search', arguments: { query: 'lookup echo' } } },
    { toolCall: { id: 'echo', name: 'mcp__lookup__echo', arguments: { text: '已加载' } } },
  ][index]);
  payload.mcp = { servers: [
    { name: 'docs', config: { command: process.execPath, args: [server], exposure: 'direct' } },
    { name: 'lookup', config: { command: process.execPath, args: [server], exposure: 'deferred',
      description: '回显检索服务' } },
  ] };
  payload.request.tools.push({ ...tool('read_notes'), discoveryGroup: '笔记' });
  await skill('check', '查找并回显', '详细用法');
  const agents = join(dirname(Object.keys(payload.skillFiles)[0]), 'agents');
  await mkdir(agents);
  await writeFile(join(agents, 'openai.yaml'), [
    'dependencies:', '  tools:', '    - type: mcp', '      value: lookup',
    '    - type: mcp', '      value: unavailable',
  ].join('\n'), 'utf8');
  await run('查找并回显');
  assert.equal(requests.length, 3);
  assert.ok(tools(requests[0]).includes('mcp__docs__echo'));
  assert.ok(tools(requests[0]).includes('tool_search'));
  assert.ok(tools(requests[0]).includes('read_notes'));
  assert.doesNotMatch(messages(requests[0]), /NoteMark on-demand tool groups/);
  assert.ok(!tools(requests[0]).includes('mcp__lookup__echo'));
  assert.match(messages(requests[0]), /Directly callable MCP services and purposes/);
  assert.match(messages(requests[0]), /mcp__docs[^\n]*测试服务：只提供 echo 工具/);
  assert.match(messages(requests[0]), /mcp__lookup[^\n]*回显检索服务/);
  assert.match(messages(requests[0]), /check · \[MCP lookup\]/);
  assert.doesNotMatch(messages(requests[0]), /unavailable|详细用法/);
  assert.ok(tools(requests[1]).includes('mcp__lookup__echo'));
  assert.match(messages(requests[2]), /echo:已加载/);
});

const notes = { ...tool('read_notes'), description: '搜索笔记标题和正文', discoveryGroup: '笔记',
  parameters: { type: 'object', properties: { query: { type: 'string' } } } };
const writeNote = { ...tool('write_note'), description: '整篇替换笔记正文', discoveryGroup: '笔记' };
const todos = { ...tool('read_todos'), description: '查询待办或关联的笔记', discoveryGroup: '待办任务' };
const search = (query, limit) => ({ toolCall: { id: 'find-' + query, name: 'tool_search', arguments: { query, limit } } });
const call = (name, args = {}) => ({ toolCall: { id: 'call-' + name, name, arguments: args } });
const callbacks = recorder => recorder.calls.filter(c => c.method === 'tool').map(c => c.payload.name);

test('Windows 命令提示随实际 Shell 可用性变化', async t => {
  const { payload, requests, run } = await scenario(t);
  await run('只读');
  assert.doesNotMatch(messages(requests[0]), /-Encoding UTF8/);
  payload.builtinTools = ['powershell', 'bash'];
  await run('命令');
  assert.equal(messages(requests[1]).includes('-Encoding UTF8'), process.platform === 'win32');
});

test('精确工具名仅加载本项，重复查找不激活相邻工具', async t => {
  const { payload, requests, run } = await scenario(t, (_, i) => [
    search('read_notes'), { toolCall: { ...search('read_notes', 8).toolCall, id: 'again' } },
  ][i]);
  payload.toolSearch = true;
  payload.request.tools.push(notes, writeNote, todos, { ...notes, name: 'read_notes_archive' });
  await run('精确查找');
  for (const index of [1, 2]) {
    assert.deepEqual(tools(requests[index]).filter(n => n.startsWith('read_')), ['read_notes']);
  }
});

test('全量模式直接声明业务工具，按需模式只推迟已分组工具，分组变化立即生效', async t => {
  const { payload, requests, run } = await scenario(t);
  payload.request.tools.push(notes, tool('codebase_search_graph'), tool('sub_agent'), tool('team.snapshot'));
  await run('全量');
  assert.deepEqual(tools(requests[0]).sort(), ['codebase_search_graph', 'read', 'read_notes', 'skill', 'sub_agent', 'team_snapshot']);
  assert.doesNotMatch(messages(requests[0]), /NoteMark on-demand tool groups/);
  payload.toolSearch = true;
  await run('按需');
  assert.deepEqual(tools(requests[1]).sort(), ['codebase_search_graph', 'load_tool_group', 'read', 'skill', 'sub_agent', 'team_snapshot', 'tool_search']);
  assert.match(messages(requests[1]), /NoteMark on-demand tool groups: 笔记\./);
  payload.request.tools[1] = { ...notes, discoveryGroup: '文档' };
  await run('更新分组');
  assert.match(messages(requests[2]), /NoteMark on-demand tool groups: 文档\./);
  payload.toolSearch = false;
  await run('全量恢复');
  assert.deepEqual(tools(requests[3]).sort(), tools(requests[0]).sort());
});

test('中文 BM25 命中后下次请求声明并调用宿主，下一用户轮收起，权限变化单独通知', async t => {
  const { payload, requests, run, recorder, changes } = await scenario(t, (_, i) => [
    search('搜索笔记', 1), call('read_notes', { query: '预算' }),
    search('查询待办', 1), call('read_todos'),
  ][i]);
  payload.toolSearch = true;
  payload.request.tools.push(notes, writeNote, todos);
  await run('先查记录再看任务');
  assert.deepEqual(tools(requests[0]).sort(), ['load_tool_group', 'read', 'skill', 'tool_search']);
  assert.match(messages(requests[0]), /on-demand tool groups: 笔记, 待办任务/);
  assert.doesNotMatch(messages(requests[0]), /read_notes|write_note|read_todos/);
  assert.ok(tools(requests[1]).includes('read_notes'));
  assert.ok(!tools(requests[1]).includes('read_todos'));
  assert.ok(tools(requests[3]).includes('read_todos'));
  assert.deepEqual(callbacks(recorder), ['read_notes', 'read_todos']);
  assert.equal(recorder.calls.find(c => c.method === 'tool').payload.arguments, '{"query":"预算"}');
  assert.match(messages(requests[4]), /tool:read_todos/);
  await run('新的任务');
  assert.deepEqual(tools(requests[5]).sort(), tools(requests[0]).sort());
  assert.deepEqual(changes, []);
  payload.request.tools = [tool('skill'), notes, todos];
  await run('更新权限');
  assert.deepEqual(changes.map(c => c.removed), [['write_note']]);
});

test('按组只激活当前子会话获准的入口，可超过普通检索上限且不扩展到相邻领域', async t => {
  const { payload, requests, run, recorder } = await scenario(t, (_, i) => [
    call('load_tool_group', { group: '笔记' }), call('load_tool_group', { group: '知识库' }),
    call('write_note'), call('read_notes'),
  ][i]);
  payload.conversationId = 'sub-readonly';
  payload.toolSearch = true;
  const members = [notes, ...Array.from({ length: 8 }, (_, i) => ({ ...tool('lookup_' + i), discoveryGroup: '笔记' }))];
  payload.request.tools = [...members, todos];
  await run('读取');
  assert.doesNotMatch(messages(requests[0]), /知识库|write_note/);
  const expected = ['load_tool_group', 'read', 'tool_search', ...members.map(item => item.name)].sort();
  assert.deepEqual(tools(requests[1]).sort(), expected);
  assert.deepEqual(tools(requests[2]).sort(), expected);
  assert.deepEqual(callbacks(recorder), ['read_notes']);
});

test('检索前撤权立即移除候选和脚本入口，收窄后的 schema 用于搜索、激活和执行', async t => {
  const { payload, requests, run, recorder, host } = await scenario(t, (_, i) => [
    call('refresh'), search('已停用标识'), search('仅限本机'),
    call('open_local', { kind: 'remote' }), call('open_local', { kind: 'local' }),
    call('codemode', { code: 'return ["retired" in tools, await tools.open_local({kind:"local"})];' }),
  ][i], { tool: async ({ name }) => {
    if (name === 'refresh') {
      await host.control({ action: 'toolPermissions', builtinTools: ['read'], disabledHostTools: ['retired'],
        restrictedTools: { open_local: { description: '仅限本机', parameters: {
          type: 'object', properties: { kind: { type: 'string', enum: ['local'] } }, required: ['kind'],
        } } } });
    }
    return { text: '工具返回-' + name };
  } });
  payload.toolSearch = true;
  payload.codemode = { enabled: true };
  payload.maxTurns = 8;
  payload.request.tools = [
    tool('refresh'), { ...tool('retired'), discoveryGroup: '旧组', description: '已停用标识' },
    { ...tool('open_local'), discoveryGroup: '连接', description: '本地或远程',
      parameters: { type: 'object', properties: { kind: { type: 'string', enum: ['local', 'remote'] } } } },
  ];
  await run('只保留本地');
  assert.match(messages(requests[0]), /on-demand tool groups: 旧组, 连接/);
  assert.match(messages(requests[1]), /<notemark_tools>[^<]*on-demand tool groups: 连接\.[^<]*<\/notemark_tools>/);
  assert.doesNotMatch(messages(requests[1]), /旧组/);
  assert.match(messages(requests[2]), /No matching tools/);
  assert.ok(!tools(requests[2]).includes('retired'));
  const opened = requests[3].body.tools.find(t => t.function.name === 'open_local').function;
  assert.deepEqual(opened.parameters.properties.kind.enum, ['local']);
  assert.equal(opened.description, '仅限本机');
  assert.match(messages(requests[6]), /false.*工具返回-open_local/s);
  assert.deepEqual(callbacks(recorder), ['refresh', 'open_local', 'open_local']);
  const session = host.conversations.get(payload.conversationId).session;
  assert.equal(session.getToolDefinition('retired').exposure, 'hidden');
  assert.equal(session.getToolDefinition('retired').description, '');
  assert.ok(!session.getCallableToolNames().includes('retired'));
  assert.deepEqual(session.getAllTools().find(t => t.name === 'open_local').parameters.properties.kind.enum, ['local']);
});

test('只撤销未激活的工具时，下一次组加载和普通检索都不能找回，已激活工具同样可撤回', async t => {
  const { payload, requests, run, recorder, host } = await scenario(t, (_, i) => [
    call('refresh'), call('load_tool_group', { group: '笔记' }), search('write_note'),
    call('read_notes'), call('load_tool_group', { group: '笔记' }),
  ][i], { tool: async ({ name }) => {
    await host.control({ action: 'toolPermissions', builtinTools: ['read'],
      disabledHostTools: [name === 'refresh' ? 'write_note' : 'read_notes'] });
  } });
  payload.toolSearch = true;
  payload.maxTurns = 7;
  payload.request.tools = [notes, writeNote, tool('refresh')];
  await run('更新');
  assert.deepEqual(tools(requests[2]).sort(), ['load_tool_group', 'read', 'read_notes', 'refresh', 'tool_search']);
  assert.match(messages(requests[3]), /No matching tools/);
  assert.deepEqual(tools(requests[5]).sort(), ['load_tool_group', 'read', 'refresh', 'tool_search']);
  assert.deepEqual(callbacks(recorder), ['refresh', 'read_notes']);
  assert.equal(host.conversations.get(payload.conversationId).signature, undefined);
});

test('同一次原生检索可同时发现宿主和 deferred MCP 并分别调用，直连 MCP 保持可用', async t => {
  const { payload, requests, run, recorder } = await scenario(t, (_, i) => [
    search('read_notes lookup echo'), call('read_notes'), call('mcp__lookup__echo', { text: '服务返回' }),
  ][i]);
  payload.toolSearch = true;
  payload.request.tools.push(notes);
  payload.mcp = { servers: [
    { name: 'docs', config: { command: process.execPath, args: [server], exposure: 'direct' } },
    { name: 'lookup', config: { command: process.execPath, args: [server], exposure: 'deferred' } },
  ] };
  await run('混合检索');
  assert.ok(tools(requests[0]).includes('mcp__docs__echo'));
  for (const name of ['read_notes', 'mcp__lookup__echo']) {
    assert.ok(!tools(requests[0]).includes(name));
    assert.ok(tools(requests[1]).includes(name));
  }
  assert.deepEqual(callbacks(recorder), ['read_notes']);
  assert.match(messages(requests[3]), /echo:服务返回/);
});
