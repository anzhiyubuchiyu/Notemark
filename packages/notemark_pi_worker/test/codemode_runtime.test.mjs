import test from 'node:test';
import assert from 'node:assert/strict';
import { SessionHost } from '../src/runtime.mjs';
import { extensionFactoriesOf, extensionNeedsOf, extensionToolNamesOf, mcpServersOf } from '../src/extensions.mjs';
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

test('服务标为 codemode 时自动加载脚本扩展，即使全局开关关闭', () => {
  const options = {
    codemode: { enabled: false },
    toolSearch: false,
    mcp: {
      servers: [
        { name: 'notes', config: { command: 'node', exposure: 'codemode' } },
      ],
    },
  };
  assert.deepEqual(extensionNeedsOf(options), { codemode: true, toolSearch: false });
  assert.deepEqual(extensionToolNamesOf(options), ['codemode']);
  assert.deepEqual(
    extensionFactoriesOf(options).map(factory => factory.name),
    ['mcp', 'codemode'],
  );
});

test('服务标为 deferred 时自动加载按需检索扩展', () => {
  const options = {
    toolSearch: false,
    mcp: {
      servers: [
        { name: 'notes', config: { command: 'node', exposure: 'deferred' } },
      ],
    },
  };
  assert.deepEqual(extensionNeedsOf(options), { codemode: false, toolSearch: true });
  assert.deepEqual(extensionToolNamesOf(options), ['tool_search']);
  assert.deepEqual(
    extensionFactoriesOf(options).map(factory => factory.name),
    ['mcp', 'tool_search'],
  );
});

test('全部服务直接声明且开关关闭时不加载发现型扩展', () => {
  const options = {
    mcp: {
      servers: [
        { name: 'notes', config: { command: 'node', exposure: 'direct' } },
      ],
    },
  };
  assert.deepEqual(extensionNeedsOf(options), { codemode: false, toolSearch: false });
  assert.deepEqual(extensionToolNamesOf(options), []);
  assert.deepEqual(
    extensionFactoriesOf(options).map(factory => factory.name),
    ['mcp'],
  );
});

test('服务暴露方式会原样下发给 MCP 扩展，未知取值被丢弃', () => {
  const servers = mcpServersOf([
    { name: 'a', config: { command: 'node', exposure: 'deferred' } },
    { name: 'b', config: { command: 'node', exposure: 'nope' } },
  ]);
  assert.equal(servers.a.exposure, 'deferred');
  assert.equal('exposure' in servers.b, false);
});

test('codemode 脚本在沙箱里批量调用宿主工具，只有脚本输出进入上下文', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => {
    if (index === 0) {
      // 模型写脚本：两次宿主工具调用折叠成一条结果。
      return {
        toolCall: {
          id: 'call-codemode',
          name: 'codemode',
          arguments: {
            code: [
              'const [a, b] = await Promise.all([',
              '  tools.lookup({ q: "甲" }),',
              '  tools.lookup({ q: "乙" }),',
              ']);',
              'return a + "|" + b;',
            ].join('\n'),
          },
        },
        usage: usageFixture,
      };
    }
    return { text: '脚本已执行', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await runOnce(host, {
      conversationId: 'codemode-sandbox',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('lookup')],
      },
      input: { text: '跑脚本', images: [] },
      maxTurns: 4,
      codemode: { enabled: true },
    }, recorder);

    assert.equal(error, undefined);
    // 两次嵌套调用都真的走了宿主工具回调（并发执行，顺序不固定）。
    const toolCalls = recorder.calls.filter(call => call.method === 'tool');
    assert.equal(toolCalls.length, 2);
    assert.deepEqual(
      toolCalls.map(call => call.payload.arguments).sort(),
      ['{"q":"乙"}', '{"q":"甲"}'].sort(),
    );
    // 脚本结果回到模型：值由两段宿主结果拼成。
    const results = events
      .filter(event => event.kind === 'event')
      .map(event => event.value)
      .filter(value => typeof value.toolResult === 'string' && value.toolName === 'codemode');
    assert.equal(results.length, 1);
    assert.match(results[0].toolResult, /tool:lookup\|tool:lookup/);
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('直接终端回执只向模型提供屏幕增量，带控制序列的原始流仍可在宿主重放', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => index === 0 ? {
    toolCall: { id: 'send', name: 'terminal_send', arguments: { sessionId: 's1', text: 'echo ok' } },
    usage: usageFixture,
  } : { text: '完成', usage: usageFixture });
  try {
    const receipt = JSON.stringify({ input_sent: true, screen: 'ok', raw_output: 'raw-before-clear\x1b[2Jok' });
    const recorder = createHostRecorder({ tool: () => ({ text: receipt }) });
    const { events, error } = await runOnce(new SessionHost(), {
      conversationId: 'terminal-direct', agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: { model: 'fixture', messages: [], tools: [toolOf('terminal_send')] },
      input: { text: 'run', images: [] }, maxTurns: 4,
    }, recorder);
    assert.equal(error, undefined);
    assert.equal(JSON.stringify(provider.requests[1].body).includes('raw-before-clear'), false);
    const saved = recorder.messages.find(m => m.message.role === 'tool').message;
    assert.equal(JSON.parse(saved.content).screen, 'ok');
    assert.equal(saved.providerMetadata.terminalReceipt, receipt);
    assert.equal(events.find(e => e.value?.toolResult).value.toolResult, receipt);
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('终端批次逐条回传并落到外层结果元数据，不污染下一次模型请求', async () => {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((_body, index) => index === 0 ? {
    toolCall: {
      id: 'batch', name: 'codemode', arguments: {
        code: 'for (let i = 0; i < 50; i++) await tools.terminal_send({sessionId:"s1",text:`part ${i}`}); return "done";',
      },
    }, usage: usageFixture,
  } : { text: '完成', usage: usageFixture });
  try {
    const data = 'A'.repeat(124944);
    let offset = 0;
    const recorder = createHostRecorder({ tool: () => {
      const part = data.slice(offset, offset + 2500);
      offset += part.length;
      return { text: JSON.stringify({ input_sent: true, screen: part, command_status: 'unknown' }) };
    } });
    const { events, error } = await runOnce(new SessionHost(), {
      conversationId: 'terminal-batch', agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: { model: 'fixture', messages: [], tools: [toolOf('terminal_send')] },
      input: { text: 'run', images: [] }, maxTurns: 4, codemode: { enabled: true },
    }, recorder);
    assert.equal(error, undefined);
    const calls = recorder.calls.filter(call => call.method === 'tool');
    assert.equal(calls.length, 50);
    assert.ok(calls.every(call => call.payload.conversationId === 'terminal-batch'));
    const live = events.filter(e => e.kind === 'event' && e.value.toolName === 'terminal_send').map(e => e.value);
    assert.equal(live.length, 100);
    assert.equal(live.filter(e => e.parentToolCallId === 'batch').length, 100);
    const saved = recorder.messages.map(m => m.message).filter(m => m.role === 'tool');
    assert.equal(saved.length, 1);
    const steps = saved[0].providerMetadata.terminalSteps;
    assert.equal(steps.length, 50);
    assert.equal(steps.map(step => JSON.parse(step.toolResult).screen).join('') === data, true);
    for (const [i, step] of steps.entries()) {
      assert.equal(step.toolCallId, live[2 * i].toolCallId);
      assert.equal(step.toolArguments, live[2 * i].toolArguments);
      assert.equal(step.toolStatus, live[2 * i + 1].toolStatus);
      assert.equal(step.toolResult === live[2 * i + 1].toolResult, true);
    }
    assert.equal(JSON.stringify(provider.requests[1].body).includes('A'.repeat(100)), false);
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('ask_user_question 回答里的图片作为工具结果图片进入下一次模型请求', async () => {
  const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aKDcAAAAASUVORK5CYII=';
  const workspace = await makeWorkspace();
  const bodies = [];
  const provider = await startFixtureProvider((body, index) => {
    bodies.push(body);
    if (index === 0) {
      return {
        toolCall: {
          id: 'call-ask',
          name: 'ask_user_question',
          arguments: { questions: [{ question: '选哪个？', options: ['A'] }] },
        },
        usage: usageFixture,
      };
    }
    return { text: '收到', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder({
      // 与 Dart 执行器一致：工具结果是 {text: <JSON>}，图片走宿主专用通道键。
      tool: () => ({
        text: JSON.stringify({
          answered: true,
          answer: '',
          answers: [{ question: '选哪个？', answered: true, answer: '', attachments: [{ id: 'f1', name: 'pasted.png', mimeType: 'image/png' }] }],
          __notemark_tool_images__: [{ mimeType: 'image/png', dataBase64: png, name: 'pasted.png' }],
        }),
      }),
    });
    const { error } = await runOnce(host, {
      conversationId: 'ask-user-image',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('ask_user_question')],
      },
      input: { text: '问用户', images: [] },
      maxTurns: 3,
    }, recorder);

    assert.equal(error, undefined);
    assert.equal(bodies.length, 2);
    const second = JSON.stringify(bodies[1] ?? {});
    // 图片必须真的进入第二次请求，而不只是留在工具结果的 JSON 文本里。
    assert.ok(second.includes('image_url'), '第二次请求应携带图片');
    assert.ok(second.includes(png.slice(0, 20)), '图片字节应出现在请求里');
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
