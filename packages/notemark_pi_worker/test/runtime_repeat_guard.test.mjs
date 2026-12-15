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
    // 第 8 次才整轮截断；随后模型正常写出结论。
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
    // 被拦下的调用把原因回给模型，模型仍能写出结论，不是运行失败。
    const stops = events.filter(entry => entry.kind === 'event' && entry.value.stop);
    const errors = events.filter(entry => entry.kind === 'event' && entry.value.error);
    assert.equal(errors.length, 0, '提前收尾不得上报为运行错误');
    for (const stop of stops) {
      assert.equal(stop.value.stop, 'repeat-guard');
      assert.match(stop.value.stopReason, /重复调用保护/);
    }
    await host.dispose();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});