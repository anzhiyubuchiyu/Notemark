import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  CommandTracker, descendantsOf, matchShellPid, withCommandTracking,
} from '../src/commands.mjs';

/** 固定的进程表：worker(100) 下有两个 shell，分别派生服务进程。 */
const WORKER_PID = 100;
const PROCESSES = [
  { pid: WORKER_PID, ppid: 1, name: 'node.exe', commandLine: 'node worker.mjs' },
  { pid: 200, ppid: WORKER_PID, name: 'bash.exe', commandLine: 'bash -c npm run dev' },
  { pid: 201, ppid: 200, name: 'node.exe', commandLine: 'node vite --port 5173' },
  { pid: 202, ppid: 201, name: 'node.exe', commandLine: 'esbuild --watch' },
  { pid: 300, ppid: WORKER_PID, name: 'powershell.exe', commandLine: 'powershell -Command Start-Sleep 5' },
  { pid: 400, ppid: 1, name: 'explorer.exe', commandLine: 'explorer' },
];

/**
 * worker 直接派生的 MCP 服务器进程树：cmd.exe(500) → node.exe(501)。
 *
 * 名字像 shell，命令行却不包含任何用户命令，正是把一次性命令误判成「有残留」的源头。
 */
const MCP_ONLY = [
  { pid: WORKER_PID, ppid: 1, name: 'node.exe', commandLine: 'node worker.mjs' },
  { pid: 500, ppid: WORKER_PID, name: 'cmd.exe', commandLine: 'cmd /c npx -y duckduckgo-mcp-server' },
  { pid: 501, ppid: 500, name: 'node.exe', commandLine: 'node .../duckduckgo-mcp-server/build/index.js' },
];

/** 上面的进程树再挂一个真正的命令残留：它不属于 worker 的子孙链，不会被登记为长期进程。 */
const MCP_PLUS_LEFTOVER = [
  ...MCP_ONLY,
  { pid: 201, ppid: 200, name: 'node.exe', commandLine: 'node vite --port 5173' },
];

/** 跟踪器默认参数：观察窗压到最短，测试不必真的等。 */
function tracker(overrides = {}) {
  return new CommandTracker({
    scan: async () => PROCESSES,
    terminate: async pids => pids,
    clock: () => 1000,
    selfPid: WORKER_PID,
    probeIntervalMs: 5,
    probeTimeoutMs: 30,
    leftoverSettleMs: 10,
    ...overrides,
  });
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

/**
 * 常驻命令场景：探测阶段 shell 还在，命令返回后 shell 退出、服务仍在。
 *
 * 返回 {track, toFinished}，测试用 [toFinished] 结束命令以模拟「命令返回但服务还在」。
 */
function residentTracker(overrides = {}) {
  let shellAlive = true;
  const track = tracker({
    scan: async () => (shellAlive ? PROCESSES : PROCESSES.filter(item => item.pid !== 200)),
    ...overrides,
  });
  return {
    track,
    shellExited: () => { shellAlive = false; },
  };
}

test('按父进程链取出全部子孙，不越界到无关进程', () => {
  const found = descendantsOf(PROCESSES, 200).map(item => item.pid);
  assert.deepEqual(found.sort(), [201, 202]);
  assert.deepEqual(descendantsOf(PROCESSES, 400), []);
});

test('只在 worker 的子进程里按命令行匹配 shell', () => {
  assert.equal(matchShellPid(PROCESSES, 'npm run dev', WORKER_PID), 200);
  assert.equal(matchShellPid(PROCESSES.slice(0, 1), 'npm run dev', WORKER_PID), 0);
  // 命令行被包装过（引号、换行）时仍按前缀命中。
  assert.equal(matchShellPid(PROCESSES, 'Start-Sleep 5', WORKER_PID), 300);
  // 多个同类 shell 且都匹配不上时不做猜测。
  assert.equal(matchShellPid(PROCESSES, '未知命令', WORKER_PID), 0);
});

test('普通命令跑完不留记录，也不播报', async () => {
  const emitted = [];
  const track = tracker({
    // 命令秒退：shell 已不在进程表里。
    scan: async () => PROCESSES.filter(item => item.pid !== 200 && item.pid !== 201 && item.pid !== 202),
  });
  const record = track.begin({
    id: 'call-fast',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'npm test',
    run: { emit: (kind, payload) => emitted.push(payload.command?.phase) },
  });
  await record.probe;
  const finished = await track.finish('call-fast');
  assert.equal(finished.leftoverCount, 0);
  assert.deepEqual(track.snapshot(), [], '普通命令不进入后台任务');
  assert.deepEqual(emitted, [], '普通命令不打扰面板');
});

test('命令返回但服务还在时登记为后台任务', async () => {
  const emitted = [];
  // shell 在探测阶段还在，命令返回后退出；它启动的服务仍在运行。
  let shellAlive = true;
  const track = tracker({
    scan: async () => (shellAlive ? PROCESSES : PROCESSES.filter(item => item.pid !== 200)),
  });
  const record = track.begin({
    id: 'call-dev',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'npm run dev',
    cwd: '/repo',
    run: { emit: (kind, payload) => emitted.push(payload.command) },
  });
  await record.probe;
  shellAlive = false;
  const finished = await track.finish('call-dev');
  assert.equal(finished.status, 'done');
  assert.deepEqual(finished.leftovers.map(item => item.pid), [201, 202]);
  assert.equal(track.snapshot().length, 1, '常驻服务留在面板里可停止');
  assert.deepEqual(emitted.map(item => item.phase), ['end']);
  assert.equal(emitted.at(-1).leftoverCount, 2);
});

test('瞬时子进程不算常驻：观察窗过后已退出的不登记', async () => {
  let scans = 0;
  const track = tracker({
    // 第一次快照看到子孙，第二次（观察窗后）已退出。
    scan: async () => {
      scans += 1;
      return scans === 1 ? PROCESSES.filter(item => item.pid !== 200) : PROCESSES.filter(item => item.pid < 201);
    },
  });
  const record = track.begin({
    id: 'call-transient',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'npm run build',
    run: { emit: () => {} },
  });
  await record.probe;
  const finished = await track.finish('call-transient');
  assert.equal(finished.leftoverCount, 0);
  assert.deepEqual(track.snapshot(), []);
});

test('执行中的命令不提前登记：只有返回后进程还在才算常驻', async () => {
  const emitted = [];
  const track = tracker({ scan: async () => PROCESSES });
  const record = track.begin({
    id: 'call-long',
    conversationId: 'conv-1',
    toolName: 'powershell',
    command: 'Start-Sleep 5',
    run: { emit: (kind, payload) => emitted.push(payload.command) },
  });
  await record.probe;
  // 跑得慢不等于常驻：慢构建同样会持续很久，不能只按耗时判定。
  assert.deepEqual(track.snapshot(), [], '执行中的命令还不算后台任务');
  assert.deepEqual(emitted, [], '执行中不播报，避免面板出现会立刻消失的行');
  // 命令返回且没有留下进程：仍然不登记。
  const finished = await track.finish('call-long');
  assert.equal(finished.status, 'done');
  assert.equal(finished.leftoverCount, 0);
  assert.deepEqual(track.snapshot(), []);
  assert.deepEqual(emitted, []);
});

test('停止后台任务会结束记录的残留进程', async () => {
  const killed = [];
  const { track, shellExited } = residentTracker({
    terminate: async pids => { killed.push(...pids); return pids; },
  });
  const record = track.begin({
    id: 'call-stop',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'npm run dev',
    run: { emit: () => {} },
  });
  await record.probe;
  shellExited();
  await track.finish('call-stop');
  const stopped = await track.kill('call-stop');
  assert.equal(stopped.status, 'killed');
  assert.equal(stopped.leftoverCount, 0);
  assert.deepEqual(killed.sort(), [201, 202]);
  assert.deepEqual(track.snapshot(), []);
});

test('执行中的命令不会进入后台任务，也停不了它', async () => {
  const killed = [];
  const track = tracker({
    terminate: async pids => { killed.push(...pids); return pids; },
  });
  const record = track.begin({
    id: 'call-live',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'npm run build',
    run: { emit: () => {} },
  });
  await record.probe;
  // 执行中的命令既不在面板里，也不会被误停：它由本轮的工具期限与停止生成管理。
  assert.deepEqual(track.snapshot(), []);
  assert.equal(await track.kill('call-live'), undefined);
  assert.deepEqual(killed, []);
});

test('会话隔离：快照只列出本会话的命令，跨会话停不掉', async () => {
  const killed = [];
  const { track, shellExited } = residentTracker({
    terminate: async pids => { killed.push(...pids); return pids; },
  });
  const record = track.begin({
    id: 'call-owned',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'npm run dev',
    run: { emit: () => {} },
  });
  await record.probe;
  shellExited();
  await track.finish('call-owned');

  // 所属会话能看到自己的常驻服务，其它会话看不到。
  assert.equal(track.snapshot({ conversationId: 'conv-1' }).length, 1);
  assert.deepEqual(
    track.snapshot({ conversationId: 'conv-2' }),
    [],
    '另一个会话看不到本会话留下的常驻服务',
  );

  // 跨会话停止必须被拒绝，且不能真的杀掉进程。
  assert.equal(
    await track.kill('call-owned', { conversationId: 'conv-2' }),
    undefined,
    '跨会话的 id 停不掉',
  );
  assert.deepEqual(killed, [], '被拒绝的停止不能结束任何进程');
  assert.equal(
    track.snapshot({ conversationId: 'conv-1' }).length,
    1,
    '记录仍然可停',
  );

  // 本会话自己停才生效。
  const stopped = await track.kill('call-owned', { conversationId: 'conv-1' });
  assert.equal(stopped.status, 'killed');
  assert.deepEqual(killed.sort(), [201, 202]);
});

test('无归属的遗留记录对每个会话可见且可停，避免变成停不掉的僵尸', async () => {
  const killed = [];
  const dir = await mkdtemp(join(tmpdir(), 'notemark-commands-'));
  try {
    const first = residentTracker().track;
    const record = first.begin({
      id: 'call-legacy',
      // 上次进程没记下会话：落盘后就是无归属的遗留记录。
      conversationId: '',
      toolName: 'bash',
      command: 'npm run dev',
      run: { emit: () => {} },
    });
    await record.probe;
    await first.finish('call-legacy');
    await first.persist(dir);

    const second = tracker({
      terminate: async pids => { killed.push(...pids); return pids; },
      clock: () => 2000,
    });
    await second.load(dir);
    assert.equal(
      second.snapshot({ conversationId: 'conv-1' }).length,
      1,
      '无归属的遗留记录不能对任何会话隐藏',
    );
    const stopped = await second.kill('call-legacy', { conversationId: 'conv-1' });
    assert.equal(stopped.status, 'killed');
    assert.deepEqual(killed.sort(), [201, 202]);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('记录可落盘并在下次启动时恢复，已退出的残留进程被剔除', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'notemark-commands-'));
  try {
    const first = residentTracker().track;
    const record = first.begin({
      id: 'call-store',
      conversationId: 'conv-1',
      toolName: 'bash',
      command: 'npm run dev',
      run: { emit: () => {} },
    });
    await record.probe;
    await first.finish('call-store');
    await first.persist(dir);
    const stored = JSON.parse(await readFile(join(dir, 'commands.json'), 'utf8'));
    assert.equal(stored.version, 1);
    assert.equal(stored.records.length, 1);
    assert.equal(stored.records[0].leftovers.length, 2);

    // 新进程里只有 201 还活着：202 应被清掉。
    const second = tracker({
      scan: async () => PROCESSES.filter(item => item.pid !== 200 && item.pid !== 202),
      clock: () => 2000,
    });
    await second.load(dir);
    const snapshot = second.snapshot();
    assert.equal(snapshot.length, 1);
    assert.deepEqual(snapshot[0].leftovers.map(item => item.pid), [201]);
    assert.equal(snapshot[0].status, 'done', '上次进程遗留的运行中状态按已结束处理');
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('内置命令工具包装后记录常驻结果，不改动返回值', async () => {
  let scans = 0;
  const track = tracker({
    // 首次快照（探测）看得到 shell，之后它退出、服务仍在。
    scan: async () => {
      scans += 1;
      return scans === 1 ? PROCESSES : PROCESSES.filter(item => item.pid !== 200);
    },
  });
  const tool = withCommandTracking({
    name: 'bash',
    description: 'run',
    parameters: { type: 'object' },
    async execute(_callId, params) {
      return { content: [{ type: 'text', text: `ran:${params.command}` }] };
    },
  }, track, { conversationId: 'conv-1', cwd: '/repo', run: { emit: () => {} } });
  const result = await tool.execute('call-wrap', { command: 'npm run dev' }, undefined, undefined, { cwd: '/repo' });
  assert.deepEqual(result, { content: [{ type: 'text', text: 'ran:npm run dev' }] });
  const snapshot = track.snapshot();
  assert.equal(snapshot.length, 1);
  assert.equal(snapshot[0].command, 'npm run dev');
  assert.equal(snapshot[0].status, 'done');
  assert.equal(snapshot[0].leftoverCount, 2);
});

test('普通成功命令的包装不留后台条目', async () => {
  const track = tracker({
    scan: async () => PROCESSES.filter(item => item.pid < 200),
  });
  const tool = withCommandTracking({
    name: 'powershell',
    description: 'run',
    parameters: { type: 'object' },
    async execute() { return { content: [{ type: 'text', text: 'ok' }] }; },
  }, track, { conversationId: 'conv-1', run: { emit: () => {} } });
  await tool.execute('call-plain', { command: 'Get-Date' }, undefined, undefined, {});
  assert.deepEqual(track.snapshot(), []);
});

test('非命令工具不受包装影响', () => {
  const track = new CommandTracker({ scan: async () => [], terminate: async () => [], clock: () => 0 });
  const read = { name: 'read', async execute() { return {}; } };
  assert.equal(withCommandTracking(read, track, {}), read);
});

test('worker 自己起的 MCP 服务器不会被当成命令 shell', async () => {
  // 命令 shell 在一个探测周期里就结束了，快照里只剩 MCP 服务器这棵常驻树。
  assert.equal(
    matchShellPid(MCP_ONLY, 'grep -rn group', WORKER_PID),
    0,
    '名字像 shell 不等于它是本次命令的 shell，不能拿唯一候选兜底',
  );
  const emitted = [];
  const track = tracker({ scan: async () => MCP_ONLY });
  const record = track.begin({
    id: 'call-grep',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'grep -rn group',
    run: { emit: (kind, payload) => emitted.push(payload.command) },
  });
  await record.probe;
  const finished = await track.finish('call-grep');
  assert.equal(finished.leftoverCount, 0, '一次性命令不能因为 MCP 服务器在跑就变成常驻');
  assert.deepEqual(track.snapshot(), [], '不能把 MCP 服务器播报成命令残留');
  assert.deepEqual(emitted, []);
});

test('登记长期子进程后，它们既不当 shell 也不当残留', async () => {
  const track = tracker({ scan: async () => MCP_ONLY });
  assert.equal(await track.adoptLongLived(), 2, 'MCP 树的 cmd.exe 与 node.exe 都登记为长期进程');
  assert.equal(track.isLongLived(500), true);
  assert.equal(track.isLongLived(501), true);
  assert.equal(track.isLongLived(WORKER_PID), false, 'worker 自己不算它自己的子进程');
  assert.equal(
    matchShellPid(MCP_ONLY, 'cmd /c npx -y duckduckgo-mcp-server', WORKER_PID, track.excluded),
    0,
    '即使命令行碰巧命中，长期进程也不会被采用',
  );

  // 已退出的 pid 必须及时释放：pid 会被复用，旧号留着会把新命令的 shell 挡在外面。
  const narrowed = tracker({ scan: async () => MCP_ONLY.filter(item => item.pid !== 501) });
  narrowed.exclude(501);
  await narrowed.adoptLongLived();
  assert.equal(narrowed.isLongLived(501), false);
});

test('有命令正在执行且没了 shell 号时不登记，避免把命令自己当成长期进程', async () => {
  const track = tracker({ scan: async () => PROCESSES });
  track.begin({
    id: 'call-busy',
    conversationId: 'conv-1',
    toolName: 'bash',
    // 进程表里的 shell 都匹配不上这条命令，shell 号会一直是 0。
    command: 'node build.js',
    run: { emit: () => {} },
  });
  assert.equal(await track.adoptLongLived(), 0);
  assert.equal(track.isLongLived(200), false, '执行中的命令 shell 不能被当成长期进程');
});

test('残留命中的都是长期进程时拒绝停止，也不抹掉记录', async () => {
  const killed = [];
  const dir = await mkdtemp(join(tmpdir(), 'notemark-commands-'));
  try {
    // 历史上误判出来的假阳性形状：一次性命令，残留却是 MCP 进程树。
    await writeFile(join(dir, 'commands.json'), JSON.stringify({
      version: 1,
      records: [{
        id: 'call-phantom',
        conversationId: 'conv-1',
        toolName: 'bash',
        command: 'grep -rn group',
        cwd: '/repo',
        startedAtMs: 1,
        endedAtMs: 2,
        status: 'done',
        shellPid: 500,
        leftovers: [{ pid: 500, name: 'cmd.exe' }, { pid: 501, name: 'node.exe' }],
      }],
    }), 'utf8');
    const track = tracker({
      scan: async () => MCP_ONLY,
      terminate: async pids => { killed.push(...pids); return pids; },
    });
    await track.adoptLongLived();
    await track.load(dir);
    const refused = await track.kill('call-phantom', { conversationId: 'conv-1' });
    assert.equal(refused.refused, true);
    assert.equal(refused.refusedReason, 'long-lived');
    assert.deepEqual(killed, [], '拒绝的停止不能结束任何进程');
    assert.equal(track.snapshot().length, 1, '记录仍然可见，不会因为点过停止就消失');
    assert.deepEqual(track.snapshot()[0].leftovers.map(item => item.pid), [500, 501]);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('只有部分命中的是长期进程时，只结束其余的', async () => {
  const killed = [];
  const dir = await mkdtemp(join(tmpdir(), 'notemark-commands-'));
  try {
    await writeFile(join(dir, 'commands.json'), JSON.stringify({
      version: 1,
      records: [{
        id: 'call-mixed',
        conversationId: 'conv-1',
        toolName: 'bash',
        command: 'npm run dev',
        cwd: '/repo',
        startedAtMs: 1,
        endedAtMs: 2,
        status: 'done',
        shellPid: 200,
        leftovers: [{ pid: 500, name: 'cmd.exe' }, { pid: 201, name: 'node.exe' }],
      }],
    }), 'utf8');
    const track = tracker({
      scan: async () => MCP_PLUS_LEFTOVER,
      terminate: async pids => { killed.push(...pids); return pids; },
    });
    await track.adoptLongLived();
    await track.load(dir);
    const stopped = await track.kill('call-mixed', { conversationId: 'conv-1' });
    assert.equal(stopped.refused, undefined);
    assert.deepEqual(killed, [201], '只结束真正的残留进程');
    assert.deepEqual(track.snapshot()[0].leftovers.map(item => item.pid), [500], '长期进程留在记录里');
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});


/**
 * Windows 上 bash 的 shell：命令行只有固定启动器，用户命令放在环境变量里。
 *
 * 任何命令的 shell 命令行都长这样，文本匹配永远认不出来，只能靠创建时间。
 */
const BASH_RUNNER = 'bash.exe -c ": \\"${PI_BASH_COMMAND?pi: the command was not passed in PI_BASH_COMMAND}\\"; eval -- \\"unset PI_BASH_COMMAND; $PI_BASH_COMMAND\\""';

/** 命令开始前就存在的常驻树：MCP 服务器（500 → 501）。 */
const OLD_MCP = [
  { pid: WORKER_PID, ppid: 1, name: 'node.exe', commandLine: 'node worker.mjs', createdAtMs: 100 },
  { pid: 500, ppid: WORKER_PID, name: 'cmd.exe', commandLine: 'cmd /c npx -y duckduckgo-mcp-server', createdAtMs: 200 },
  { pid: 501, ppid: 500, name: 'node.exe', commandLine: 'node .../duckduckgo-mcp-server/build/index.js', createdAtMs: 250 },
];

/** 命令开始后才创建的 shell（600）与它启动的服务（601）。 */
const FRESH_BASH = [
  ...OLD_MCP,
  { pid: 600, ppid: WORKER_PID, name: 'bash.exe', commandLine: BASH_RUNNER, createdAtMs: 10500 },
  { pid: 601, ppid: 600, name: 'node.exe', commandLine: 'node dev-server.js', createdAtMs: 10800 },
];

const COMMAND_STARTED_MS = 10000;
const EARLIEST_MS = COMMAND_STARTED_MS - 2000;

test('命令行里看不到命令文本时，只在命令开始后创建的候选里认出本次 shell', () => {
  assert.equal(
    matchShellPid(FRESH_BASH, 'cd /repo && ls', WORKER_PID, undefined, EARLIEST_MS),
    600,
    'Windows 上 bash 的命令行不含用户命令，创建时间是唯一可靠的归属依据',
  );
});

test('命令开始前就存在的常驻 shell 不会被当成命令 shell', () => {
  assert.equal(
    matchShellPid(OLD_MCP, 'cd /repo && ls', WORKER_PID, undefined, EARLIEST_MS),
    0,
    'MCP 服务器树早于命令创建，不能拿它顶替本次命令的 shell',
  );
  assert.equal(
    matchShellPid(OLD_MCP, 'cmd /c npx -y duckduckgo-mcp-server', WORKER_PID, undefined, EARLIEST_MS),
    0,
    '命令行碰巧命中时，创建时间仍要挡住旧进程',
  );
  assert.equal(
    matchShellPid(FRESH_BASH, 'cd /repo && ls', WORKER_PID, new Set([600]), EARLIEST_MS),
    0,
    '已登记的长期进程不进候选',
  );
});

test('创建时间未知的候选不做猜测', () => {
  assert.equal(
    matchShellPid(MCP_ONLY, 'cd /repo && ls', WORKER_PID, undefined, EARLIEST_MS),
    0,
    '没有创建时间就无法证明它是本次命令的 shell，宁可漏报',
  );
});

test('Windows 上 bash 命令留下的服务仍能被识别并登记', async () => {
  let shellAlive = true;
  const track = tracker({
    clock: () => COMMAND_STARTED_MS,
    scan: async () => (shellAlive ? FRESH_BASH : FRESH_BASH.filter(item => item.pid !== 600)),
  });
  const record = track.begin({
    id: 'call-bash-env',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'cd /repo && npm run dev',
    cwd: '/repo',
    run: { emit: () => {} },
  });
  await record.probe;
  assert.equal(record.shellPid, 600);
  shellAlive = false;
  const finished = await track.finish('call-bash-env');
  assert.deepEqual(finished.leftovers?.map(item => item.pid), [601]);
  assert.equal(track.snapshot().length, 1);
});

test('命令开始前就存在的子孙不计入残留', async () => {
  const withOldService = [
    ...FRESH_BASH,
    { pid: 502, ppid: 600, name: 'node.exe', commandLine: 'node legacy-worker.js', createdAtMs: 300 },
  ];
  let shellAlive = true;
  const track = tracker({
    clock: () => COMMAND_STARTED_MS,
    scan: async () => (shellAlive ? withOldService : withOldService.filter(item => item.pid !== 600)),
  });
  const record = track.begin({
    id: 'call-mixed-age',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'cd /repo && npm run dev',
    run: { emit: () => {} },
  });
  await record.probe;
  assert.equal(record.shellPid, 600, '探测阶段先认出本次命令的 shell');
  // 命令返回：shell 退出，树里更早创建的 502 与本次命令派生的 601 都还在。
  shellAlive = false;
  const finished = await track.finish('call-mixed-age');
  assert.deepEqual(finished.leftovers?.map(item => item.pid), [601], '只留命令开始后创建的进程');
});

test('复查快照失败时不保留未确认的残留', async () => {
  // 命令结束后的两次快照：第一次取子孙（成功），第二次是在观察窗后的复查（失败）。
  let afterClose = 0;
  const track = tracker({
    clock: () => COMMAND_STARTED_MS,
    scan: async () => {
      if (track.records.get('call-unconfirmed')?.closed) {
        afterClose += 1;
        if (afterClose >= 2) { throw new Error('scan failed'); }
      }
      return FRESH_BASH;
    },
  });
  const record = track.begin({
    id: 'call-unconfirmed',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'cd /repo && npm run dev',
    run: { emit: () => {} },
  });
  await record.probe;
  await sleep(5);
  const finished = await track.finish('call-unconfirmed');
  assert.equal(finished.leftoverCount, 0, '没有复查证据就不登记，避免一闪而过的条目');
  assert.deepEqual(track.snapshot(), []);
});

test('pid 被复用时按创建时间认出不是同一个进程', async () => {
  const reused = FRESH_BASH.map(item => item.pid === 601
    ? { ...item, name: 'other.exe', commandLine: 'other', createdAtMs: 90000 }
    : item);
  let afterClose = 0;
  const track = tracker({
    clock: () => COMMAND_STARTED_MS,
    scan: async () => {
      // 探测与结束快照都看到原服务，观察窗复查时同一个 pid 已属于别的进程。
      if (track.records.get('call-reused')?.closed) {
        afterClose += 1;
        if (afterClose >= 2) { return reused; }
      }
      return FRESH_BASH;
    },
  });
  const record = track.begin({
    id: 'call-reused',
    conversationId: 'conv-1',
    toolName: 'bash',
    command: 'cd /repo && npm run dev',
    run: { emit: () => {} },
  });
  await record.probe;
  await sleep(5);
  const finished = await track.finish('call-reused');
  assert.equal(finished.leftoverCount, 0, '创建时间对不上说明 pid 已被复用，不能当残留');
});
