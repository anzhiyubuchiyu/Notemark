import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import test from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { createHostRecorder } from './fixtures/provider.mjs';
import { messages, scenario, tool, tools } from './fixtures/session_scenario.mjs';

const call = (id, name, args = {}) => ({ toolCall: { id, name, arguments: args } });

test('轮次上限保留 Pi 的工具结果和轮次事件，下一轮可继续同一会话', async t => {
  const { payload, run, requests, events, host, recorder } = await scenario(t, (_, i) =>
    i === 0 ? call('one', 'lookup') : { text: '下一轮回答' });
  const entry = join(payload.agentDir, 'turn.mjs');
  const file = join(payload.agentDir, 'events.txt');
  await writeFile(entry, `
    import { appendFileSync } from 'node:fs';
    export default pi => pi.on('turn_end', event => {
      appendFileSync(${JSON.stringify(file)}, String(event.toolResults.length));
    });
  `, 'utf8');
  payload.extensionFiles = [entry];
  payload.maxTurns = 1;
  payload.request.tools = [tool('lookup')];
  await run('达到上限');
  assert.equal(requests.length, 1);
  assert.deepEqual(events.filter(e => e.stop).map(e => e.stop), ['turn-limit']);
  assert.ok(!events.some(e => e.cancelled || e.error));
  assert.equal(recorder.messages.at(-1).message.role, 'tool');
  const session = host.conversations.get(payload.conversationId).session;
  await run('继续');
  assert.equal(host.conversations.get(payload.conversationId).session, session);
  assert.equal(requests.length, 2);
  assert.match(messages(requests[1]), /tool:lookup/);
  assert.equal(await readFile(file, 'utf8'), '10');
  assert.equal(events.filter(e => e.stop).length, 1);
});

test('Pi 复用会话时读取本轮回调、工具超时与文件并发设置', async t => {
  const { payload, host, recorder, requests, run } = await scenario(t, (_, i) => [
    call('read-a', 'read', { path: 'example.txt' }), call('quick', 'lookup'), null,
    call('read-b', 'read', { path: 'example.txt' }), call('slow', 'lookup'), null,
  ][i]);
  await writeFile(join(payload.cwd, 'example.txt'), '正文', 'utf8');
  payload.request.tools = [tool('lookup')];
  payload.fileConcurrency = false;
  payload.toolTimeoutMs = 5000;
  await run('第一轮');
  const session = host.conversations.get(payload.conversationId).session;
  assert.match(messages(requests[2]), /tool:lookup/);
  assert.equal(recorder.calls.filter(c => c.method === 'fileState').length, 0);
  const current = createHostRecorder({
    fileState: () => ({ source: 'human' }),
    tool: () => delay(1200, { text: '未按本轮期限结束' }),
  });
  payload.fileConcurrency = true;
  payload.toolTimeoutMs = 300;
  await run('第二轮', {}, current);
  assert.equal(host.conversations.get(payload.conversationId).session, session);
  assert.deepEqual(current.calls.filter(c => c.method === 'tool').map(c => c.payload.id), ['slow']);
  assert.equal(current.calls.filter(c => c.method === 'fileState').length, 1);
  assert.match(messages(requests[4]), /last_modified_by=human/);
  assert.match(messages(requests[5]), /工具执行超时/);
});

test('Pi 重建、重置和关闭时各投递一次 session_shutdown', async t => {
  const { payload, run, host } = await scenario(t);
  const entry = join(payload.agentDir, 'hooks.mjs');
  const file = join(payload.agentDir, 'shutdown.txt');
  await writeFile(entry, `
    import { appendFileSync } from 'node:fs';
    export default pi => pi.on('session_shutdown', event => {
      appendFileSync(${JSON.stringify(file)}, event.reason + '|');
    });
  `, 'utf8');
  payload.extensionFiles = [entry];
  await run('创建');
  await run('复用');
  payload.toolSearch = true;
  await run('重建');
  await host.reset({ ...payload, deleteFile: false });
  await run('恢复');
  await host.dispose();
  await host.dispose();
  assert.equal(await readFile(file, 'utf8'), 'reload|quit|quit|');
});

test('prepare 期间撤回工具时同步更新当前请求，保留其他能力和历史', async t => {
  const { payload, run, skill, requests, host } = await scenario(t, undefined, {
    prepare: async () => {
      if (requests.length === 1) {
        await host.control({ action: 'toolPermissions', builtinTools: [], disabledHostTools: ['skill'],
          prompts: { [payload.conversationId]: '当前权限说明' } });
      }
      return { inject: [] };
    },
  });
  await skill('review', '可用的审阅技能', '本轮不应载入');
  payload.request.tools.push(tool('lookup'));
  await run('保留第一轮');
  await run('$review');
  assert.deepEqual(tools(requests[1]), ['lookup']);
  assert.match(messages(requests[1]), /当前权限说明/);
  assert.match(messages(requests[1]), /保留第一轮/);
  assert.doesNotMatch(messages(requests[1]), /自定义宿主提示|可用的审阅技能|本轮不应载入/);
  assert.deepEqual(host.conversations.get(payload.conversationId).session.getCallableToolNames(), ['lookup']);
});
