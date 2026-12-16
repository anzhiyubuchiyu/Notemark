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

test('无参数工具连续调用不受重复保护限制', async () => {
  const workspace = await makeWorkspace();
  let requests = 0;
  const provider = await startFixtureProvider((_body, index) => {
    requests += 1;
    // 每批维护都要重新调用同一个无参工具：重复出现是正常流程。
    return index < 8
      ? { toolCall: { id: `call-${index}`, name: 'aoci_maintain', arguments: {} }, usage: usageFixture }
      : { text: '维护完成', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await runOnce(host, {
      conversationId: 'repeat-no-args',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('aoci_maintain')],
      },
      input: { text: '开始维护', images: [] },
      maxTurns: 20,
    }, recorder);
    assert.equal(error, undefined, `运行不应失败：${error?.message}`);
    const toolCalls = recorder.calls.filter(call => call.method === 'tool');
    assert.equal(toolCalls.length, 8, '8 次无参调用都应执行');
    assert.ok(
      !events.some(entry => entry.kind === 'event' && entry.value.error),
      '不应因重复保护收尾',
    );
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('逐批维护只要求附带说明时，与无参领取一样不累计重复次数', async () => {
  const workspace = await makeWorkspace();
  const host = new SessionHost();
  const provider = await startFixtureProvider((_body, index) => {
    if (index >= 16) return { text: '完成', usage: usageFixture };
    const claim = index % 2 === 0;
    return {
      toolCall: {
        id: `batch-${index}`,
        name: claim ? 'aoci_maintain' : 'aoci_update_entry',
        arguments: claim ? { include_instructions: true } : { code_batch_id: String(index) },
      },
      usage: usageFixture,
    };
  });
  try {
    const recorder = createHostRecorder();
    const { events, error } = await runOnce(host, {
      conversationId: 'repeat-maintain',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        tools: [toolOf('aoci_maintain'), toolOf('aoci_update_entry')],
        messages: [],
      },
      input: { text: '逐批维护', images: [] },
      maxTurns: 20,
    }, recorder);
    assert.equal(error, undefined);
    assert.equal(recorder.calls.filter(c => c.method === 'tool' && c.payload.name === 'aoci_maintain').length, 8);
    assert.ok(!events.some(e => e.value?.stop === 'repeat-guard'));
  } finally {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  }
});

test('指定同一批次的重复领取仍受保护', async t => {
  const host = new SessionHost();
  t.after(() => host.dispose());
  const runtime = { maxRepeats: 1, toolCallCounts: new Map() };
  const call = { toolName: 'aoci_maintain', input: { batch_id: 'a'.repeat(64), include_instructions: true } };
  assert.equal(host.checkToolCall(runtime, call), undefined);
  const blocked = host.checkToolCall(runtime, call);
  assert.equal(blocked.block, true);
  assert.match(blocked.reason, /aoci_maintain.*本轮.*等待/);
  assert.ok(!blocked.reason.includes(call.input.batch_id));
});

test('等待类工具连续调用不受重复保护限制', async () => {
  const workspace = await makeWorkspace();
  let requests = 0;
  const provider = await startFixtureProvider((_body, index) => {
    requests += 1;
    // 主 agent 反复用相同参数等待同一目标：这是正常等待，不是死循环。
    return index < 8
      ? {
          toolCall: {
            id: `call-${index}`,
            name: 'wait_agent',
            arguments: { until: 'progress', timeout_ms: 60000 },
          },
          usage: usageFixture,
        }
      : { text: '成员已完成', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await runOnce(host, {
      conversationId: 'repeat-polling',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('wait_agent')],
      },
      input: { text: '等待成员', images: [] },
      maxTurns: 20,
    }, recorder);
    assert.equal(error, undefined, `运行不应失败：${error?.message}`);
    const toolCalls = recorder.calls.filter(call => call.method === 'tool');
    assert.equal(toolCalls.length, 8, '8 次等待都应执行');
    assert.ok(
      !events.some(entry => entry.kind === 'event' && entry.value.error),
      '等待不应触发重复保护收尾',
    );
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});

test('同参数工具调用越界先拦一次，继续越界才以提前收尾结束', async () => {
  const workspace = await makeWorkspace();
  let requests = 0;
  const provider = await startFixtureProvider((_body, index) => {
    requests += 1;
    // 前 8 轮反复提交同一批次：第 6、7 次应被拦下并回给模型原因，
    // 第 8 次才整轮截断。
    return requests <= 8
      ? {
        toolCall: {
          id: `call-${index}`,
          name: 'aoci_update_entry',
          arguments: { batch_identity: 'same-batch' },
        },
        usage: usageFixture,
      }
      : { text: '批次已提交，测试通过。', usage: usageFixture };
  });
  try {
    const host = new SessionHost();
    const recorder = createHostRecorder();
    const { events, error } = await runOnce(host, {
      conversationId: 'repeat-with-args',
      agentDir: workspace.dir,
      config: configFor(provider.baseUrl),
      request: {
        model: 'fixture',
        systemPrompt: '',
        maxTokens: 128,
        messages: [],
        tools: [toolOf('aoci_update_entry')],
      },
      input: { text: '反复提交', images: [] },
      maxTurns: 20,
    }, recorder);
    assert.equal(error, undefined, `提前收尾不应抛错：${error?.message}`);
    const toolCalls = recorder.calls.filter(call => call.method === 'tool');
    assert.equal(toolCalls.length, 5, '只有前 5 次真正执行，越界的调用被拦下');
    // 提前收尾有独立的停止信号。
    const stops = events.filter(entry => entry.kind === 'event' && entry.value.stop);
    const errors = events.filter(entry => entry.kind === 'event' && entry.value.error);
    assert.equal(errors.length, 0, '提前收尾不得上报为运行错误');
    assert.equal(stops.length, 1, '重复提交第八次须明确提前收尾');
    for (const stop of stops) {
      assert.equal(stop.value.stop, 'repeat-guard');
      assert.match(stop.value.stopReason, /重复调用保护/);
      assert.match(stop.value.stopReason, /aoci_update_entry.*8.*5/);
    }
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
