import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import { spawn } from 'node:child_process';
import { join } from 'node:path';
import { createWorkerTransport } from '../src/worker.mjs';
import { CommandTracker } from '../src/commands.mjs';
import { makeWorkspace } from './fixtures/provider.mjs';

/** 最小宿主替身：只驱动命令控制帧，不启动模型运行。 */
function createHarness({ sessions } = {}) {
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
  const transport = createWorkerTransport(input, output, { sessions });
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

test('commands 控制帧返回后台命令列表', async () => {
  const workspace = await makeWorkspace();
  try {
    const harness = createHarness();
    harness.send({
      type: 'commands',
      id: 'cmd-list',
      payload: { agentDir: workspace.dir },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'cmd-list');
    assert.deepEqual(event.payload.commands, []);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'cmd-list');
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('commands 控制帧恢复上次进程留下的记录', async () => {
  const workspace = await makeWorkspace();
  try {
    const { writeFile } = await import('node:fs/promises');
    // 记录里放当前进程号：它一定活着，refresh 不会把它剔除。
    await writeFile(join(workspace.dir, 'commands.json'), JSON.stringify({
      version: 1,
      records: [{
        id: 'call-old',
        conversationId: 'conv-1',
        toolName: 'bash',
        command: 'npm run dev',
        cwd: 'C:\\repo',
        startedAtMs: 1000,
        endedAtMs: 2000,
        status: 'done',
        shellPid: 4242,
        leftovers: [{ pid: process.pid, name: 'node.exe' }],
      }],
    }), 'utf8');
    // 恢复逻辑只需要确认残留进程仍存活；注入固定快照，避免系统进程扫描拖慢协议测试。
    const tracker = new CommandTracker({
      scan: async () => [{
        pid: process.pid,
        ppid: 0,
        name: 'node.exe',
        createdAtMs: Date.now(),
        commandLine: '',
      }],
    });
    const harness = createHarness({
      sessions: {
        commands: tracker,
        async dispose() {},
      },
    });
    harness.send({
      type: 'commands',
      id: 'cmd-restore',
      payload: { agentDir: workspace.dir },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'cmd-restore');
    assert.equal(event.payload.commands.length, 1);
    assert.equal(event.payload.commands[0].id, 'call-old');
    assert.equal(event.payload.commands[0].command, 'npm run dev');
    assert.equal(event.payload.commands[0].leftoverCount, 1);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'cmd-restore');
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('killCommand 控制帧结束记录的残留进程', async () => {
  const workspace = await makeWorkspace();
  const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], {
    stdio: 'ignore',
    windowsHide: true,
  });
  try {
    const { writeFile, readFile } = await import('node:fs/promises');
    await writeFile(join(workspace.dir, 'commands.json'), JSON.stringify({
      version: 1,
      records: [{
        id: 'call-stop',
        conversationId: 'conv-1',
        toolName: 'bash',
        command: 'npm run dev',
        startedAtMs: 1000,
        endedAtMs: 2000,
        status: 'done',
        leftovers: [{ pid: child.pid, name: 'node.exe' }],
      }],
    }), 'utf8');
    // 停止路径只关心 PID 仍存活；用固定快照隔离系统进程扫描耗时。
    const tracker = new CommandTracker({
      scan: async () => [{
        pid: child.pid,
        ppid: 0,
        name: 'node.exe',
        createdAtMs: Date.now(),
        commandLine: '',
      }],
    });
    const harness = createHarness({
      sessions: {
        commands: tracker,
        async dispose() {},
      },
    });
    // 先恢复记录，再停止它：停止不存在的命令返回 null。
    harness.send({ type: 'commands', id: 'cmd-load', payload: { agentDir: workspace.dir } });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'cmd-load');
    // 退出监听要在发停止请求之前挂上：子进程可能在应答帧之前就已经退出。
    const exited = new Promise(resolve => {
      if (child.exitCode !== null || child.signalCode !== null) { resolve(true); return; }
      child.once('exit', () => resolve(true));
    });
    harness.send({ type: 'killCommand', id: 'cmd-stop', payload: { commandId: 'call-stop', agentDir: workspace.dir } });
    const stopped = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'cmd-stop');
    assert.equal(stopped.payload.command.status, 'killed');
    assert.equal(stopped.payload.command.leftoverCount, 0);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'cmd-stop');
    // 残留进程真的被结束了：子进程退出即证明。
    const done = await Promise.race([
      exited,
      new Promise(resolve => setTimeout(() => resolve(false), 5000)),
    ]);
    assert.equal(done, true, '残留进程应被强制结束');
    // 结束后清理落盘记录，避免下次启动把已停止的命令再列出来。
    const stored = JSON.parse(await readFile(join(workspace.dir, 'commands.json'), 'utf8'));
    assert.deepEqual(stored.records, []);
    await harness.transport.close();
  } finally {
    if (child.exitCode === null && child.signalCode === null) { child.kill(); }
    await workspace.cleanup();
  }
});

test('killCommand 遇到未知命令返回空记录', async () => {
  const workspace = await makeWorkspace();
  try {
    const harness = createHarness();
    harness.send({ type: 'killCommand', id: 'cmd-missing', payload: { commandId: 'nope' } });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'cmd-missing');
    assert.equal(event.payload.command, null);
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'cmd-missing');
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('killCommand 拒绝结束长期进程时报错给宿主，且不落盘', async () => {
  let persisted = false;
  const sessions = {
    commands: {
      async kill() { return { id: 'call-phantom', refused: true, refusedReason: 'long-lived' }; },
      async persist() { persisted = true; },
    },
    async dispose() {},
  };
  const harness = createHarness({ sessions });
  harness.send({
    type: 'killCommand',
    id: 'cmd-guard',
    payload: { commandId: 'call-phantom', agentDir: 'C:\\agent' },
  });
  const failed = await harness.waitFor(frame => frame.type === 'error' && frame.id === 'cmd-guard');
  assert.match(failed.error, /常驻服务/);
  assert.equal(persisted, false, '拒绝的停止不能落盘');
  assert.equal(
    harness.frames.some(frame => frame.type === 'event' && frame.id === 'cmd-guard'),
    false,
    '拒绝时不播报停止事件：记录要原样留在面板里',
  );
  await harness.transport.close();
});
