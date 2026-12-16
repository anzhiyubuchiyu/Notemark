import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, writeFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { SessionHost, sessionFileFor } from '../src/runtime.mjs';
import { sha256Of } from '../src/concurrency.mjs';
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

/** 跑一次 start 帧，返回事件与宿主记录。 */
async function runStart(host, payload, recorder, signal = new AbortController().signal) {
  const events = [];
  const emit = (kind, value) => events.push({ kind, value });
  await host.run(payload, recorder.host, emit, signal);
  return events;
}

test('首次运行以历史为种子并把本轮输入作为唯一新用户消息', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(body => ({
    text: '收到。', usage: usageFixture,
  }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const payload = {
      conversationId: 'conv-first',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      // 宿主主链已在 seed 中排除本轮输入，这里只剩更早的历史。
      request: requestFor({
        messages: [
          { role: 'user', content: '早先的问题', createdMs: 1 },
          { role: 'assistant', content: '早先的回答', createdMs: 2 },
        ],
      }),
      input: { text: '本轮输入', images: [] },
      maxTurns: 4,
    };
    const events = await runStart(host, payload, recorder);
    assert.equal(provider.requests.length, 1);
    const sent = provider.requests[0].body.messages;
    const userTexts = sent.filter(item => item.role === 'user').map(item => textOfContent(item.content));
    assert.deepEqual(userTexts, ['早先的问题', '本轮输入']);
    assert.equal(sent.some(item => item.role === 'assistant' && textOfContent(item.content) === '早先的回答'), true);
    assert.equal(events.filter(event => event.kind === 'event' && event.value.error).length, 0);
    const newInputs = recorder.messages.filter(entry => entry.isNewInput === true);
    assert.equal(newInputs.length, 1);
    assert.equal(newInputs[0].message.role, 'user');
    assert.equal(newInputs[0].message.content, '本轮输入');
    assert.equal(recorder.messages.filter(e => e.message.role === 'user').length, 1);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('后续运行不重放历史，只投递本轮输入', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '好的。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const config = configFor(provider.baseUrl);
    await runStart(host, {
      conversationId: 'conv-multi',
      agentDir: workspace.dir,
      config,
      request: requestFor(),
      input: { text: '第一句', images: [] },
      maxTurns: 4,
    }, recorder);
    // 第二次运行：即使宿主仍传旧历史，也只能出现新输入。
    await runStart(host, {
      conversationId: 'conv-multi',
      agentDir: workspace.dir,
      config,
      request: requestFor({
        messages: [
          { role: 'user', content: '第一句', createdMs: 1 },
          { role: 'assistant', content: '好的。', createdMs: 2 },
          { role: 'user', content: '第二句', createdMs: 3 },
        ],
      }),
      input: { text: '第二句', images: [] },
      maxTurns: 4,
    }, recorder);
    const second = provider.requests[1].body.messages;
    const userTexts = second.filter(item => item.role === 'user').map(item => textOfContent(item.content));
    assert.deepEqual(userTexts, ['第一句', '第二句']);
    const assistantTexts = second.filter(item => item.role === 'assistant').map(item => textOfContent(item.content));
    assert.deepEqual(assistantTexts, ['好的。']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('重启后同一会话从 Pi 会话文件恢复历史', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '应答。', usage: usageFixture }));
  try {
    const first = new SessionHost();
    await runStart(first, {
      conversationId: 'conv-restart',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '重启前', images: [] },
      maxTurns: 2,
    }, createHostRecorder());
    await first.dispose();

    const second = new SessionHost();
    const recorder = createHostRecorder();
    const events = await runStart(second, {
      conversationId: 'conv-restart',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '重启后', images: [] },
      maxTurns: 2,
    }, recorder);
    const secondRequest = provider.requests[1].body.messages;
    const userTexts = secondRequest.filter(item => item.role === 'user').map(item => textOfContent(item.content));
    assert.deepEqual(userTexts, ['重启前', '重启后']);
    const opening = events.find(event => event.kind === 'event' && event.value.resumed === true);
    assert.ok(opening, '恢复运行应标记 resumed');
    assert.equal(typeof opening.value.sessionPath, 'string');
    await second.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('宿主工具经 Pi 循环执行并回传结果', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-1', name: 'lookup', arguments: { query: '笔记' } }, usage: usageFixture }
    : { text: '查到了。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const toolCalls = [];
    const recorder = createHostRecorder({
      tool: payload => {
        toolCalls.push(payload);
        return { text: '结果正文' };
      },
    });
    const events = await runStart(host, {
      conversationId: 'conv-tool',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({ tools: [toolDefinition] }),
      input: { text: '帮我查', images: [] },
      maxTurns: 4,
    }, recorder);
    assert.equal(toolCalls.length, 1);
    assert.equal(toolCalls[0].name, 'lookup');
    assert.deepEqual(JSON.parse(toolCalls[0].arguments), { query: '笔记' });
    const toolEvents = events.filter(event => event.kind === 'event' && event.value.toolName === 'lookup');
    assert.ok(toolEvents.length >= 2, '应上报工具开始与结束');
    const toolResult = recorder.messages.find(entry => entry.message.role === 'tool');
    assert.equal(toolResult.message.content, '结果正文');
    assert.equal(provider.requests.length, 2);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('文件来源仅送入当前运行的模型请求，冲突不覆盖，也不污染历史或诊断报文', async () => {
  const workspace = await makeWorkspace();
  const path = join(workspace.dir, 'file.txt');
  const calls = [
    { id: 'create', name: 'write', arguments: { path, content: 'one' } },
    { id: 'read', name: 'read', arguments: { path } },
    { id: 'edit', name: 'edit', arguments: { path, edits: [{ oldText: 'one', newText: 'two' }] } },
    { id: 'conflict', name: 'write', arguments: { path, content: 'lost' } },
    null,
    { id: 'read', name: 'read', arguments: { path } },
  ];
  const provider = await startFixtureProvider((_body, index) => {
    if (index === 3) { writeFileSync(path, 'user', 'utf8'); }
    return calls[index] ? { toolCall: calls[index] } : { text: 'done' };
  });
  const host = new SessionHost();
  try {
    const payload = {
      conversationId: 'file-state', agentDir: workspace.dir, cwd: workspace.dir,
      builtinTools: ['read', 'write', 'edit'], config: configFor(provider.baseUrl),
      request: requestFor(), input: { text: 'file', images: [] }, maxTurns: 8,
    };
    const recorder = createHostRecorder({
      fileState: ({ sha256 }) => sha256 === sha256Of('one') ? { source: 'self' } : { source: 'human' },
    });
    const events = await runStart(host, payload, recorder);
    const toolsIn = index => provider.requests[index].body.messages
      .filter(item => item.role === 'tool').map(item => textOfContent(item.content));
    assert.deepEqual(recorder.calls.filter(c => c.method === 'fileWritten').map(c => c.payload), [
      { path, sha256: sha256Of('one') }, { path, sha256: sha256Of('two') },
    ]);
    assert.match(toolsIn(2).at(-1), /^\[FileState: last_modified_by=self\]\s*one$/);
    assert.match(toolsIn(4).at(-1), /^\[FileConflict: modified_by=human\]\s*The file has changed.*Re-read/);
    assert.equal(await readFile(path, 'utf8'), 'user');
    const sessionPath = events.find(e => e.value.sessionPath).value.sessionPath;
    const marker = /\[File(?:State|Conflict):/;
    assert.doesNotMatch(JSON.stringify([events, recorder.calls]), marker);
    assert.doesNotMatch(await readFile(sessionPath, 'utf8'), marker);

    const other = createHostRecorder({
      fileState: () => ({ source: 'agent', agentId: 'worker-2', runId: 'run-17' }),
    });
    await runStart(host, payload, other);
    assert.doesNotMatch(toolsIn(5).join(''), marker);
    const results = toolsIn(6);
    assert.doesNotMatch(results.slice(0, -1).join(''), marker);
    assert.match(results.at(-1), /^\[FileState: last_modified_by=agent, agent_id=worker-2, run_id=run-17\]\s*user$/);
    assert.doesNotMatch(JSON.stringify(other.calls), marker);
  } finally {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  }
});

test('usage 事件为单次请求用量且含 cacheRead 与嵌套 cost', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '用量。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const events = await runStart(host, {
      conversationId: 'conv-usage',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '统计', images: [] },
      maxTurns: 2,
    }, createHostRecorder());
    const usageEvents = events.filter(event => event.kind === 'event' && event.value.usage);
    assert.equal(usageEvents.length, 1);
    const usage = usageEvents[0].value.usage;
    // Pi 的 usage.input 不含缓存读取量；缓存读取单独计入 cacheRead。
    assert.equal(usage.input, 60);
    assert.equal(usage.output, 20);
    assert.equal(usage.cacheRead, 40);
    assert.equal(usage.totalTokens, 120);
    assert.equal(typeof usage.cost, 'object');
    assert.equal(typeof usage.cost.total, 'number');
    // 兼容别名
    assert.equal(usageEvents[0].value.promptTokens, 60);
    assert.equal(usageEvents[0].value.completionTokens, 20);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('动态 apiKey 每次请求都取最新值且不带前缀污染', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '密钥。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    let key = 'key-first';
    const recorder = createHostRecorder({
      credentials: () => ({ apiKey: key }),
    });
    const config = configFor(provider.baseUrl);
    await runStart(host, {
      conversationId: 'conv-key',
      agentDir: workspace.dir,
      config,
      request: requestFor(),
      input: { text: '一', images: [] },
      maxTurns: 2,
    }, recorder);
    key = 'key-second';
    await runStart(host, {
      conversationId: 'conv-key',
      agentDir: workspace.dir,
      config,
      request: requestFor(),
      input: { text: '二', images: [] },
      maxTurns: 2,
    }, recorder);
    const firstAuth = provider.requests[0].headers.authorization;
    const secondAuth = provider.requests[1].headers.authorization;
    assert.equal(firstAuth, 'Bearer key-first');
    assert.equal(secondAuth, 'Bearer key-second');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('prepare inject 只进入当次请求，不写入会话文件', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '注入。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    let injection = [{ role: 'user', content: '一次性提醒' }];
    const recorder = createHostRecorder({ prepare: () => ({ inject: injection }) });
    const config = configFor(provider.baseUrl);
    await runStart(host, {
      conversationId: 'conv-inject',
      agentDir: workspace.dir,
      config,
      request: requestFor(),
      input: { text: '第一轮', images: [] },
      maxTurns: 2,
    }, recorder);
    assert.equal(
      provider.requests[0].body.messages.some(item => textOfContent(item.content) === '一次性提醒'), true,
    );
    injection = [];
    await runStart(host, {
      conversationId: 'conv-inject',
      agentDir: workspace.dir,
      config,
      request: requestFor(),
      input: { text: '第二轮', images: [] },
      maxTurns: 2,
    }, recorder);
    const secondUserTexts = provider.requests[1].body.messages
      .filter(item => item.role === 'user').map(item => textOfContent(item.content));
    assert.equal(secondUserTexts.includes('一次性提醒'), false, '注入不应进入 canonical history');
    assert.deepEqual(secondUserTexts, ['第一轮', '第二轮']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('取消会中断等待宿主的运行', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '取消。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const controller = new AbortController();
    let rejectHost;
    const recorder = createHostRecorder({
      // 模拟宿主迟迟不回复凭据请求。
      credentials: () => new Promise((_resolve, reject) => { rejectHost = reject; }),
    });
    const running = host.run({
      conversationId: 'conv-cancel',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '取消我', images: [] },
      maxTurns: 2,
    }, recorder.host, () => {}, controller.signal).catch(error => error);
    await new Promise(resolve => setTimeout(resolve, 60));
    controller.abort();
    rejectHost?.(new Error('Run cancelled'));
    const outcome = await running;
    assert.ok(!(outcome instanceof Error) || /cancel|abort|结束|ended/i.test(outcome.message), String(outcome));
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('业务 finish 可要求续跑，轮次上限只阻止额外一轮', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '继续。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorders = createHostRecorder({ finish: () => ({ message: '再来一轮' }) });
    await runStart(host, {
      conversationId: 'conv-finish',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '开始', images: [] },
      maxTurns: 2,
    }, recorders);
    // 第一轮正常回答 + 一次续跑 = 两次请求。
    assert.equal(provider.requests.length, 2);
    await host.dispose();

    const limited = await makeWorkspace();
    const limitedProvider = await startFixtureProvider(() => ({ text: '单轮。', usage: usageFixture }));
    try {
      const single = new SessionHost();
      const singleRecorder = createHostRecorder();
      const events = await runStart(single, {
        conversationId: 'conv-single',
        agentDir: limited.dir,
        config: configFor(limitedProvider.baseUrl),
        request: requestFor(),
        input: { text: '只答一次', images: [] },
        maxTurns: 1,
      }, singleRecorder);
      // maxTurns=1：正常回答不算错误，也不会有额外的错误事件。
      const errors = events.filter(event => event.kind === 'event' && event.value.error);
      assert.equal(errors.length, 0);
      assert.equal(limitedProvider.requests.length, 1);
      await single.dispose();
    } finally {
      await limitedProvider.close();
    }
    await limited.cleanup();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('compact 从会话文件冷启动并写入压缩条目', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({
    text: '摘要：用户问了两句。', usage: usageFixture,
  }));
  try {
    const first = new SessionHost();
    const recorder = createHostRecorder();
    const config = configFor(provider.baseUrl);
    // 会话内容需超过压缩保留窗口，Pi 才能切出可摘要的历史。
    const filler = '会话内容'.repeat(600);
    for (const text of ['第一句', '第二句', '第三句']) {
      await runStart(first, {
        conversationId: 'conv-compact',
        agentDir: workspace.dir,
        config,
        request: requestFor(),
        input: { text: `${text}${filler}`, images: [] },
        maxTurns: 2,
      }, recorder);
    }
    await first.dispose();

    // 冷启动：全新 SessionHost，仅靠会话文件。
    const second = new SessionHost();
    const events = [];
    const compactRecorder = createHostRecorder();
    await second.compact({
      conversationId: 'conv-compact',
      agentDir: workspace.dir,
      config,
      model: 'fixture',
      instructions: '压缩',
    }, compactRecorder.host, (kind, value) => events.push({ kind, value }), new AbortController().signal);
    const compacted = events.find(event => event.kind === 'event' && event.value.compacted === true);
    assert.ok(compacted, '应发出压缩完成事件');
    assert.equal(typeof compacted.value.tokensBefore, 'number');
    assert.equal(typeof compacted.value.tokensAfter, 'number');
    assert.equal(compacted.value.compaction.reason, 'manual');

    const { SessionManager } = await import('@earendil-works/pi-coding-agent');
    const file = sessionFileFor(workspace.dir, 'conv-compact');
    assert.equal(compacted.value.sessionPath, file);
    assert.ok(SessionManager.open(file).getEntries().some(item => item.type === 'compaction'));
    await second.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('compact 在无会话文件时明确报错', async () => {
  const workspace = await makeWorkspace();
  try {
    const host = new SessionHost();
    await assert.rejects(() => host.compact({
      conversationId: 'conv-empty',
      agentDir: workspace.dir,
      config: configFor('http://127.0.0.1:1/v1'),
      model: 'fixture',
    }, createHostRecorder().host, () => {}, new AbortController().signal), /没有可压缩的上下文/);
    await host.dispose();
  } finally {
    await workspace.cleanup();
  }
});

test('reset 只影响目标会话', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '留存。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const config = configFor(provider.baseUrl);
    for (const conversationId of ['conv-a', 'conv-b']) {
      await runStart(host, {
        conversationId,
        agentDir: workspace.dir,
        config,
        request: requestFor(),
        input: { text: `你好 ${conversationId}`, images: [] },
        maxTurns: 2,
      }, createHostRecorder());
    }
    const a = sessionFileFor(workspace.dir, 'conv-a');
    const b = sessionFileFor(workspace.dir, 'conv-b');
    assert.ok(existsSync(a));
    assert.ok(existsSync(b));

    const result = await host.reset({ conversationId: 'conv-a', agentDir: workspace.dir, deleteFile: true });
    assert.equal(result.reset, true);
    assert.ok(!existsSync(a));
    assert.ok(existsSync(b), '其他会话不受影响');
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});


test('只声明宿主工具且自定义系统提示词生效', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '声明。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    await runStart(host, {
      conversationId: 'conv-tools-only',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({ systemPrompt: '仅使用宿主工具。', tools: [toolDefinition] }),
      input: { text: '工具清单', images: [] },
      maxTurns: 2,
    }, recorder);
    const body = provider.requests[0].body;
    const declared = (body.tools ?? []).map(tool => tool.function?.name ?? tool.name);
    assert.deepEqual(declared, ['lookup']);
    // 内置 bash/read/write 等不得出现在声明中，也不得可执行。
    for (const builtin of ['bash', 'read', 'write', 'edit', 'grep', 'find', 'ls', 'powershell']) {
      assert.equal(declared.includes(builtin), false);
    }
    assert.equal(body.messages[0].role, 'system');
    assert.match(body.messages[0].content, /仅使用宿主工具。/);
    const state = await host.state({ conversationId: 'conv-tools-only', agentDir: workspace.dir });
    assert.deepEqual(state.activeTools, ['lookup']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('宿主下发的内置工具集合被声明并可执行', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '内置。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    await runStart(host, {
      conversationId: 'conv-builtins',
      agentDir: workspace.dir,
      cwd: workspace.dir,
      builtinTools: ['read', 'write', 'grep', 'ls'],
      config: configFor(provider.baseUrl),
      request: requestFor({ tools: [toolDefinition] }),
      input: { text: '内置工具', images: [] },
      maxTurns: 2,
    }, recorder);
    const declared = (provider.requests[0].body.tools ?? []).map(tool => tool.function?.name ?? tool.name);
    for (const name of ['read', 'write', 'grep', 'ls', 'lookup']) {
      assert.ok(declared.includes(name), name);
    }
    assert.equal(declared.includes('bash'), false);
    const state = await host.state({ conversationId: 'conv-builtins', agentDir: workspace.dir });
    for (const name of ['read', 'write', 'grep', 'ls', 'lookup']) {
      assert.ok(state.activeTools.includes(name), name);
    }
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('请求不携带 temperature，maxTokens 经 max_tokens 下发', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '采样。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    await runStart(host, {
      conversationId: 'conv-sampling',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({ maxTokens: 300 }),
      input: { text: '采样参数', images: [] },
      maxTurns: 2,
    }, createHostRecorder());
    const body = provider.requests[0].body;
    assert.equal(body.temperature, undefined);
    // 网关/中间层只认 max_tokens；新字段透传会被上游判参数非法。
    assert.equal(body.max_tokens, 300);
    assert.equal(body.max_completion_tokens, undefined);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});


test('宿主落库失败会向上传播而不是当作成功', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '写入。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({
      message: () => { throw new Error('宿主落库失败'); },
    });
    await assert.rejects(() => host.run({
      conversationId: 'conv-persist-fail',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '写入失败', images: [] },
      maxTurns: 2,
    }, recorder.host, () => {}, new AbortController().signal), /宿主落库失败/);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('取消时的宿主回调失败不算运行错误', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '取消注入。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const controller = new AbortController();
    const recorder = createHostRecorder({
      prepare: () => {
        controller.abort();
        throw new Error('Run cancelled');
      },
    });
    await host.run({
      conversationId: 'conv-cancel-inject',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '取消', images: [] },
      maxTurns: 2,
    }, recorder.host, () => {}, controller.signal);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('业务 finish 续跑产生的用户消息不带 isNewInput', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '续跑回答。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({ finish: () => ({ message: '宿主续跑内容' }) });
    await runStart(host, {
      conversationId: 'conv-finish-flag',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor(),
      input: { text: '用户本轮输入', images: [] },
      maxTurns: 3,
    }, recorder);
    const userMessages = recorder.messages.filter(entry => entry.message.role === 'user');
    const flagged = userMessages.filter(entry => entry.isNewInput === true);
    // 只有 payload.input 那一条被标记；续跑注入的必须由宿主落库。
    assert.equal(flagged.length, 1);
    assert.equal(flagged[0].message.content, '用户本轮输入');
    const continuation = userMessages.find(entry => entry.message.content === '宿主续跑内容');
    assert.ok(continuation, '续跑消息应回调给宿主');
    assert.equal(continuation.isNewInput, false);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('系统提示词每轮变化都会生效且历史不重放', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '提示词。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const config = configFor(provider.baseUrl);
    for (const [index, systemPrompt] of ['第一版提示词', '第二版提示词'].entries()) {
      await runStart(host, {
        conversationId: 'conv-prompt',
        agentDir: workspace.dir,
        config,
        request: requestFor({ systemPrompt }),
        input: { text: `轮次${index}`, images: [] },
        maxTurns: 2,
      }, createHostRecorder());
    }
    const systemOf = body => body.messages
      .filter(item => item.role === 'system').map(item => item.content).join('|');
    // 宿主提示词是 Pi 的 customPrompt：Pi 会在其后追加 cwd 等固定段，
    // 因此断言本轮正文生效而不是整段精确相等。
    assert.ok(systemOf(provider.requests[0].body).includes('第一版提示词'));
    assert.ok(!systemOf(provider.requests[0].body).includes('第二版提示词'));
    assert.ok(systemOf(provider.requests[1].body).includes('第二版提示词'));
    assert.ok(!systemOf(provider.requests[1].body).includes('第一版提示词'));
    // 第二轮上下文是 Pi 的 canonical history，不是宿主重放。
    const users = provider.requests[1].body.messages
      .filter(item => item.role === 'user').map(item => textOfContent(item.content));
    assert.deepEqual(users, ['轮次0', '轮次1']);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('provider 请求会移除严格 schema 不支持的 not，同时保留工具可调用性', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => (index === 0
    ? { toolCall: { id: 'call-1', name: 'lookup', arguments: { query: '笔记' } }, usage: usageFixture }
    : { text: '查到了。', usage: usageFixture }));
  try {
    const host = new SessionHost();
    const toolCalls = [];
    const wireBodies = [];
    const recorder = createHostRecorder({
      tool: payload => {
        toolCalls.push(payload);
        return { text: '结果正文' };
      },
      wire: payload => {
        wireBodies.push(payload.requestBody);
        return { ok: true };
      },
    });
    await runStart(host, {
      conversationId: 'conv-provider-schema',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: requestFor({ tools: [{
        name: 'lookup',
        description: '查询',
        parameters: {
          type: 'object',
          additionalProperties: false,
          properties: { query: { type: 'string' } },
          required: ['query'],
          oneOf: [{ not: { required: ['other'] }, required: ['query'] }],
        },
      }] }),
      input: { text: '帮我查', images: [] },
      maxTurns: 4,
    }, recorder);
    assert.equal(toolCalls.length, 1);
    assert.deepEqual(JSON.parse(toolCalls[0].arguments), { query: '笔记' });
    assert.equal(provider.requests.length, 2);
    const sentTools = provider.requests[0].body.tools ?? [];
    const lookup = sentTools.find(tool => (tool.function?.name ?? tool.name) === 'lookup');
    assert.ok(lookup);
    const parameters = lookup.function?.parameters ?? lookup.parameters;
    assert.equal(JSON.stringify(parameters).includes('"not"'), false, JSON.stringify(parameters));
    const sentWire = wireBodies.map(body => JSON.parse(body));
    const wireTools = sentWire.flatMap(body => body.tools ?? []);
    const wireLookup = wireTools.find(tool => (tool.function?.name ?? tool.name) === 'lookup');
    assert.ok(wireLookup);
    assert.equal(JSON.stringify(wireLookup.function?.parameters ?? wireLookup.parameters).includes('"not"'), false);
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

function textOfContent(content) {
  if (typeof content === 'string') { return content; }
  if (!Array.isArray(content)) { return ''; }
  return content.filter(part => part.type === 'text').map(part => part.text).join('');
}
