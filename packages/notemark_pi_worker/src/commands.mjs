/**
 * 后台命令跟踪与残留进程回收。
 *
 * 内置 bash/powershell 在 worker 里直接派生子 shell。普通命令（构建、测试、查询）返回时
 * 什么也没留下，不需要管理；但命令启动的常驻服务（开发服务器、监听任务）会在命令返回后
 * 变成孤儿进程继续运行，既不在工具记录里，也无法再从父进程树找到。
 *
 * 判定标准只有一条：**命令已返回，而它派生的进程仍在运行**。
 *
 * - 命令的 shell 从 worker 的直接子进程里按命令行辨认；命令行里看不到命令文本时
 *   （Windows 上 bash 把命令放在环境变量里），只在「创建时间晚于命令开始」的候选中
 *   唯一命中时采用，避免把常驻的 shell 当成命令 shell；
 * - 命令结束瞬间先快照子孙进程，再过观察窗 [LEFTOVER_SETTLE_MS] 复查：仍在运行的才是
 *   常驻服务，正在退出的临时子进程不算；早于命令开始创建的子孙也不计入；
 * - 只有这一类进入后台任务列表并对外播报；普通命令不留记录、不播报，界面不会出现
 *   一闪而过的条目，跑得慢的构建也不会被误当成常驻命令；
 * - 停止时结束记录的残留进程；命令本身若还在执行，先中止它（连带终止进程树）。
 *
 * 进程快照按平台实现；测试可注入 [scan] 与 [terminate] 以脱离真实进程运行。
 */

import { execFile } from 'node:child_process';
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';

/** 需要跟踪的后台命令工具。 */
export const COMMAND_TOOL_NAMES = new Set(['bash', 'powershell']);

/** 单进程最多保留的命令记录数；超出后丢弃最旧的已结束记录。 */
const MAX_RECORDS = 40;

/** 探测 shell 进程号的等待上限与轮询间隔。 */
const PID_PROBE_TIMEOUT_MS = 1500;
const PID_PROBE_INTERVAL_MS = 250;

/** 命令结束时间最多再等探测这么久：等太久会把工具结果拖延给用户。 */
const PROBE_SETTLE_MS = 400;

/** 结束后的残留进程要存活多久才算常驻服务，而不是正在退出的临时进程。 */
const LEFTOVER_SETTLE_MS = 1200;

/** 控制台宿主等伴随进程：不是命令启动的服务，不进停止列表。 */
const NOISE_PROCESS_NAMES = new Set(['conhost.exe', 'wmic.exe', 'werfault.exe']);

/** shell 可执行文件名（Windows 带 .exe）。 */
const SHELL_NAME = /^(bash|sh|zsh|powershell|pwsh|cmd)(\.exe)?$/i;

/** 进程快照命令自身的命令行片段：它也是 worker 的子进程，不能当成命令 shell。 */
const SCAN_MARKERS = [
  'ProcessId,ParentProcessId,Name,CommandLine',
  'CommandLine,CreationDate,Name,ParentProcessId,ProcessId',
  'Get-CimInstance Win32_Process',
];

/**
 * 命令与进程创建时间的容差。
 *
 * 命令 shell 只在命令开始之后才创建，因此早于这个时刻的进程一定不是本次命令的 shell；
 * 快照取不到亚秒精度时按这段容差兜住测量误差。
 */
const PROCESS_AGE_TOLERANCE_MS = 2000;

/** 记录落盘文件名，存放在 Pi 会话根目录（agentDir）下。 */
const STORE_FILE = 'commands.json';
const STORE_VERSION = 1;

/** 单条命令行参与匹配的最大长度。 */
const MATCH_TEXT_LIMIT = 4096;

const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

function systemRoot() {
  return process.env.SystemRoot || 'C:\\Windows';
}

function windowsPowerShell() {
  return join(systemRoot(), 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
}

function execFileAsync(file, args, options) {
  return new Promise((resolve, reject) => {
    execFile(file, args, options, (error, stdout, stderr) => {
      if (error) { reject(error); return; }
      resolve({ stdout, stderr });
    });
  });
}

/**
 * 列出当前所有进程。
 *
 * 返回 `{pid, ppid, name, commandLine, createdAtMs}` 数组；任何失败都向上抛出，
 * 由调用方降级处理。`createdAtMs` 是进程创建时刻（毫秒时间戳，取不到时为 0）。
 *
 * Windows 上优先用 WMIC（单次查询约 0.3 秒，且带命令行），它在新系统上可能缺省不装，
 * 因此按顺序回退到 CIM 查询；探测成功的后端会被记住，避免每条命令都先试错一次。
 */
let windowsScanner = '';

export async function scanProcesses() {
  if (process.platform === 'win32') {
    if (windowsScanner === 'cim') { return scanWithCim(); }
    if (windowsScanner === 'wmic') {
      try { return await scanWithWmic(); } catch (_) { windowsScanner = ''; }
    }
    if (!windowsScanner) {
      try {
        const rows = await scanWithWmic();
        windowsScanner = 'wmic';
        return rows;
      } catch (_) { /* WMIC 不可用，改用 CIM。 */ }
    }
    const rows = await scanWithCim();
    windowsScanner = 'cim';
    return rows;
  }
  // BSD 的 ps 没有 etimes：解析不到已运行时长时退化为不带创建时间的快照，
  // 由调用方按命令行文本识别 shell。
  let stdout;
  let withElapsed = true;
  try {
    ({ stdout } = await execFileAsync('ps', ['-A', '-o', 'pid=,ppid=,comm=,etimes=,args='], {
      maxBuffer: 16 * 1024 * 1024,
      timeout: 15000,
    }));
  } catch (_) {
    withElapsed = false;
    ({ stdout } = await execFileAsync('ps', ['-A', '-o', 'pid=,ppid=,comm=,args='], {
      maxBuffer: 16 * 1024 * 1024,
      timeout: 15000,
    }));
  }
  const now = Date.now();
  const rows = [];
  for (const line of String(stdout).split('\n')) {
    const match = withElapsed
      ? /^\s*(\d+)\s+(\d+)\s+(\S+)\s+(\d+)\s*(.*)$/.exec(line)
      : /^\s*(\d+)\s+(\d+)\s+(\S+)\s*(.*)$/.exec(line);
    if (!match) { continue; }
    rows.push({
      pid: Number(match[1]),
      ppid: Number(match[2]),
      name: match[3],
      createdAtMs: withElapsed ? now - Number(match[4]) * 1000 : 0,
      commandLine: (withElapsed ? match[5] : match[4]) || '',
    });
  }
  return rows;
}

/**
 * WMIC 的 CreationDate 解析。
 *
 * 形如 `20261209234805.123456+480`：本地时间加相对 UTC 的分钟数；微秒只取前三位。
 * 解析失败返回 0（当作创建时间未知）。
 */
function parseWmicCreationDate(value) {
  const match = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})\.(\d{1,6})([+-]\d{1,4})?$/
    .exec(String(value || '').trim());
  if (!match) { return 0; }
  const millis = Number(`${match[7]}000`.slice(0, 3));
  const utc = Date.UTC(
    Number(match[1]), Number(match[2]) - 1, Number(match[3]),
    Number(match[4]), Number(match[5]), Number(match[6]), millis,
  );
  const offsetMinutes = match[8] ? Number(match[8]) : 0;
  return utc - offsetMinutes * 60000;
}

/** CIM/ISO 的创建时间解析；`/Date(…)/`、ISO 字符串都能用，解析失败返回 0。 */
function parseIsoCreationDate(value) {
  const raw = String(value || '').trim();
  if (!raw) { return 0; }
  const epoch = /^\/Date\((-?\d+)/.exec(raw);
  if (epoch) { return Number(epoch[1]); }
  const parsed = Date.parse(raw);
  return Number.isFinite(parsed) ? parsed : 0;
}

/**
 * WMIC 输出解析。
 *
 * 用 `/format:list` 而不是 CSV：命令行里本身常带引号与逗号，CSV 的列会错位，
 * 带键名的一行一项则不会。
 */
async function scanWithWmic() {
  const { stdout } = await execFileAsync(
    'wmic',
    ['process', 'get', 'CommandLine,CreationDate,Name,ParentProcessId,ProcessId', '/format:list'],
    { windowsHide: true, maxBuffer: 32 * 1024 * 1024, timeout: 15000 },
  );
  const rows = [];
  let current = {};
  const flush = () => {
    const pid = Number(current.ProcessId);
    if (Number.isInteger(pid) && pid > 0) {
      rows.push({
        pid,
        ppid: Number(current.ParentProcessId) || 0,
        name: current.Name || '',
        createdAtMs: parseWmicCreationDate(current.CreationDate),
        commandLine: current.CommandLine || '',
      });
    }
    current = {};
  };
  for (const rawLine of String(stdout).split(/\r?\n/)) {
    const line = rawLine.trimEnd();
    if (!line.trim()) { flush(); continue; }
    const equals = line.indexOf('=');
    if (equals <= 0) { continue; }
    current[line.slice(0, equals)] = line.slice(equals + 1);
  }
  flush();
  return rows;
}

async function scanWithCim() {
  const script = 'Get-CimInstance Win32_Process | Select-Object ProcessId,ParentProcessId,Name,CommandLine,CreationDate | ConvertTo-Json -Compress -Depth 3';
  const { stdout } = await execFileAsync(
    windowsPowerShell(),
    ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script],
    { windowsHide: true, maxBuffer: 32 * 1024 * 1024, timeout: 15000 },
  );
  const parsed = stdout.trim() ? JSON.parse(stdout) : [];
  const list = Array.isArray(parsed) ? parsed : [parsed];
  return list.map(item => ({
    pid: Number(item?.ProcessId) || 0,
    ppid: Number(item?.ParentProcessId) || 0,
    name: String(item?.Name || ''),
    createdAtMs: parseIsoCreationDate(item?.CreationDate),
    commandLine: String(item?.CommandLine || ''),
  }));
}

/** 强制结束一批进程；单个失败不影响其余。 */
export async function killPids(pids) {
  const unique = [...new Set(pids.filter(pid => Number.isInteger(pid) && pid > 0))];
  for (const pid of unique) {
    if (process.platform === 'win32') {
      try {
        await execFileAsync(
          join(systemRoot(), 'System32', 'taskkill.exe'),
          ['/F', '/T', '/PID', String(pid)],
          { windowsHide: true, timeout: 10000 },
        );
      } catch (_) { /* 进程已退出或无权结束。 */ }
      continue;
    }
    try { process.kill(pid, 'SIGKILL'); } catch (_) { /* 进程已退出。 */ }
  }
  return unique;
}

/** 指定进程的全部存活子孙（不含自己）。 */
export function descendantsOf(processes, rootPid) {
  const children = new Map();
  for (const item of processes) {
    if (!children.has(item.ppid)) { children.set(item.ppid, []); }
    children.get(item.ppid).push(item);
  }
  const result = [];
  const queue = [...(children.get(rootPid) || [])];
  const seen = new Set([rootPid]);
  while (queue.length > 0) {
    const item = queue.shift();
    if (seen.has(item.pid)) { continue; }
    seen.add(item.pid);
    result.push(item);
    queue.push(...(children.get(item.pid) || []));
  }
  return result;
}

/** 命令行归一化：折叠空白，便于用用户命令文本匹配 shell 进程。 */
function normalizeCommand(value) {
  return String(value || '').replace(/\s+/g, ' ').trim();
}

/**
 * 一条记录是否归某个会话所有。
 *
 * 传入 [conversationId] 时只认两种记录：本会话自己启动的，以及**没有归属**的遗留记录
 * （上次进程退出后从 commands.json 恢复、当时没记下会话的）。没有归属的记录不属于任何
 * 当前会话，任何会话都该能看见并停止它，否则遗留的孤儿服务会变成谁也停不掉的僵尸；
 * 但它也绝不能被当作"自己的"记录去顶替隔离。
 *
 * 不传 [conversationId] 表示不做归属判断，只用于诊断与测试的全量快照。
 */
function recordVisibleTo(record, conversationId) {
  if (!conversationId) { return true; }
  return record.conversationId === conversationId || record.conversationId === '';
}

/** 记录对外播报的字段：宿主按同一形状更新面板。 */
function toPayload(record, phase) {
  return {
    phase,
    id: record.id,
    conversationId: record.conversationId,
    toolName: record.toolName,
    command: record.command,
    cwd: record.cwd,
    startedAtMs: record.startedAtMs,
    endedAtMs: record.endedAtMs,
    status: record.status,
    elapsedMs: (record.endedAtMs ?? Date.now()) - record.startedAtMs,
    shellPid: record.shellPid ?? 0,
    leftovers: record.leftovers,
    leftoverCount: record.leftovers.length,
  };
}

/**
 * 后台命令跟踪器；一个 worker 进程一个实例。
 *
 * 判定标准：命令已返回，而它派生的进程仍在运行。普通命令跑完什么都不留，不登记也
 * 不播报——它们已经显示在消息时间线里，再进后台任务只会让面板塞满一次性条目；
 * 跑得慢的命令也不会被误判，只有「命令结束了但进程还在」才算常驻。
 */
export class CommandTracker {
  constructor({
    platform = process.platform,
    scan = scanProcesses,
    terminate = killPids,
    clock = Date.now,
    selfPid = process.pid,
    probeTimeoutMs = PID_PROBE_TIMEOUT_MS,
    probeIntervalMs = PID_PROBE_INTERVAL_MS,
    leftoverSettleMs = LEFTOVER_SETTLE_MS,
  } = {}) {
    this.platform = platform;
    this.scan = scan;
    this.terminate = terminate;
    this.clock = clock;
    // 本 worker 进程号：命令 shell 与进程快照工具都是它的子进程。
    this.selfPid = selfPid;
    this.probeTimeoutMs = probeTimeoutMs;
    this.probeIntervalMs = probeIntervalMs;
    this.leftoverSettleMs = leftoverSettleMs;
    this.records = new Map();
    this.loadedStore = '';
    // 长期进程：worker 自己派生的 MCP 服务器、扩展与进程扫描工具。名字也可能像 shell，
    // 但既不是命令 shell，也不是命令留下的残留，两个方向都要排除。
    this.excluded = new Set();
  }

  /** 登记一次命令执行；返回记录，调用方在结束时调用 [finish]。 */
  begin({ id, conversationId, toolName, command, cwd, run }) {
    const record = {
      id,
      conversationId: conversationId || '',
      toolName: toolName || '',
      command: command || '',
      cwd: cwd || '',
      startedAtMs: this.clock(),
      endedAtMs: undefined,
      status: 'running',
      shellPid: 0,
      leftovers: [],
      // 探测阶段见过的子孙进程：命令结束后祖先可能已经退出，ppid 链就断了，
      // 只能靠这份在命令执行期间抓到的名单把常驻服务认回来。
      tracked: new Map(),
      closed: false,
      // 只有留下常驻进程的记录才会暴露给界面。
      visible: false,
      run,
      probe: undefined,
    };
    this.records.set(id, record);
    this._trim();
    record.probe = this._probeShellPid(record);
    return record;
  }

  /**
   * 命令执行结束。
   *
   * 结束时快照子孙进程，等一个观察窗后复查：只有过了观察窗仍在运行的才算命令留下的
   * 常驻服务，正在退出的临时子进程不算。没有常驻内容的记录直接从跟踪表移除。
   */
  async finish(id, { status = 'done' } = {}) {
    const record = this.records.get(id);
    if (!record) { return undefined; }
    record.closed = true;
    record.status = status;
    record.endedAtMs = record.endedAtMs ?? this.clock();
    try {
      // 探测最多再等一小段时间：命令已经结束，不该让工具结果卡在进程快照上。
      await Promise.race([record.probe, delay(PROBE_SETTLE_MS)]);
      const captured = await this._liveDescendants(record);
      if (captured.length > 0) {
        await delay(this.leftoverSettleMs);
        record.leftovers = (await this._survivors(captured))
          .map(item => ({ pid: item.pid, name: item.name }));
      }
    } catch (_) { /* 进程快照失败：退化为只上报命令结果。 */ }
    record.visible = record.leftovers.length > 0;
    if (record.visible) {
      this._emit(record, 'end');
    } else {
      this.records.delete(id);
    }
    this._trim();
    return toPayload(record, 'end');
  }

  /**
   * 停止一条后台任务：结束它留下的常驻进程。
   *
   * [conversationId] 给定时只允许停止本会话自己的记录（或无归属的遗留记录）：
   * worker 进程按空间共享，一个空间里的所有会话共用同一份记录表，跨会话停止必须
   * 在这里拦住，不能只靠宿主不传别人的 id。
   *
   * 已登记为长期进程的 pid 不受保护：MCP 服务器、扩展与扫描工具不是命令留下的残留，
   * 结束它们会让整个会话失去能力。全部命中长期进程时拒绝并返回原因，宿主据此提示；
   * 部分命中时只结束其余进程。
   */
  async kill(id, { conversationId = '' } = {}) {
    const record = this.records.get(id);
    // 只有「命令已返回、进程仍在跑」的记录才会暴露给界面，因此这里只处理残留进程；
    // 执行中的普通命令不属于后台任务，由本轮的工具期限与停止生成管理。
    if (!record || !record.visible) { return undefined; }
    if (!recordVisibleTo(record, conversationId)) { return undefined; }
    const guarded = record.leftovers.filter(item => this.isLongLived(item.pid));
    if (record.leftovers.length > 0 && guarded.length === record.leftovers.length) {
      return { ...toPayload(record, 'update'), refused: true, refusedReason: 'long-lived' };
    }
    const pids = record.leftovers
      .filter(item => !this.isLongLived(item.pid))
      .map(item => item.pid);
    if (pids.length > 0) {
      try { await this.terminate(pids); } catch (_) { /* 尽力结束。 */ }
    }
    record.status = 'killed';
    record.endedAtMs = record.endedAtMs ?? this.clock();
    // 受保护的进程留在记录里继续可追溯，不随这一次停止一起抹掉。
    record.leftovers = guarded;
    record.closed = true;
    record.visible = guarded.length > 0;
    if (!record.visible) { this.records.delete(id); }
    this._emit(record, 'update');
    return toPayload(record, 'update');
  }

  /** 登记一个长期进程：它既不是命令 shell，也不是命令留下的残留。 */
  exclude(pid) {
    const value = Number(pid);
    if (!Number.isInteger(value) || value <= 0) { return; }
    this.excluded.add(value);
  }

  /** 已登记的长期进程不受停止操作影响。 */
  isLongLived(pid) {
    return this.excluded.has(Number(pid));
  }

  /**
   * 把 worker 当前的全部长期子进程登记为排除集。
   *
   * worker 会直接派生 MCP 服务器、扩展与进程扫描工具：它们同样以 shell 名字起进程，
   * 但既不是命令 shell，也不是命令留下的残留。可停止的记录一旦把它们当成子孙，
   * 面板会出现永远停不掉的假条目，点到停止还会把 MCP 服务器整棵树杀掉。
   *
   * 调用时机是会话创建或重建完成之后：此刻没有命令在执行，登记到的才是真正的长期进程。
   * 返回新登记的个数；有命令正在执行且尚在探测 shell 时不登记，等下一次会话创建。
   */
  async adoptLongLived() {
    let processes;
    try { processes = await this.scan(); } catch (_) { return 0; }
    const alive = new Set(processes.map(item => item.pid));
    // 已退出的 pid 及时清掉：pid 会被复用，旧号留着会把新命令的 shell 挡在门外。
    for (const pid of [...this.excluded]) {
      if (!alive.has(pid)) { this.excluded.delete(pid); }
    }
    const busy = new Set([this.selfPid]);
    for (const record of this.records.values()) {
      if (record.status !== 'running') { continue; }
      if (!record.shellPid) { return 0; }
      busy.add(record.shellPid);
      for (const item of descendantsOf(processes, record.shellPid)) { busy.add(item.pid); }
    }
    let added = 0;
    for (const item of descendantsOf(processes, this.selfPid)) {
      if (busy.has(item.pid) || this.excluded.has(item.pid)) { continue; }
      this.excluded.add(item.pid);
      added += 1;
    }
    return added;
  }

  /** 当前对外可见的记录快照；可按会话过滤。 */
  snapshot({ conversationId = '' } = {}) {
    return [...this.records.values()]
      .filter(record => record.visible)
      .filter(record => recordVisibleTo(record, conversationId))
      .sort((a, b) => a.startedAtMs - b.startedAtMs)
      .map(record => toPayload(record, 'state'));
  }

  /** 重新校验残留进程是否仍存活，并丢弃已全部退出的记录。 */
  async refresh() {
    const records = [...this.records.values()].filter(record => record.leftovers.length > 0);
    if (records.length === 0) { return; }
    let processes;
    try {
      processes = await this.scan();
    } catch (_) {
      return;
    }
    const alive = new Set(processes.map(item => item.pid));
    for (const record of records) {
      record.leftovers = record.leftovers.filter(item => alive.has(item.pid));
      if (record.leftovers.length === 0 && record.status !== 'running') {
        record.visible = false;
        this.records.delete(record.id);
        this._emit(record, 'update');
        continue;
      }
      this._emit(record, 'update');
    }
  }

  /** 从 agentDir 恢复上次进程留下的记录，并剔除已经退出的残留进程。 */
  async load(agentDir) {
    if (!agentDir || this.loadedStore === agentDir) { return; }
    this.loadedStore = agentDir;
    let parsed;
    try {
      parsed = JSON.parse(await readFile(join(agentDir, STORE_FILE), 'utf8'));
    } catch (_) { return; }
    const stored = Array.isArray(parsed?.records) ? parsed.records : [];
    for (const item of stored) {
      const id = String(item?.id || '');
      if (!id || this.records.has(id)) { continue; }
      this.records.set(id, {
        id,
        conversationId: String(item.conversationId || ''),
        toolName: String(item.toolName || ''),
        command: String(item.command || ''),
        cwd: String(item.cwd || ''),
        startedAtMs: Number(item.startedAtMs) || this.clock(),
        endedAtMs: Number(item.endedAtMs) || undefined,
        // 上次进程退出时仍在运行的命令已不再由本进程跟踪，按已结束处理。
        status: item.status === 'running' ? 'done' : String(item.status || 'done'),
        shellPid: Number(item.shellPid) || 0,
        leftovers: Array.isArray(item.leftovers)
          ? item.leftovers.map(entry => ({
            pid: Number(entry?.pid) || 0,
            name: String(entry?.name || ''),
          })).filter(entry => entry.pid > 0)
          : [],
        closed: true,
        // 恢复出来的记录都带残留进程，直接视为可见的后台任务。
        visible: true,
        run: undefined,
        probe: Promise.resolve(),
      });
    }
    this._trim();
    await this.refresh();
  }

  /** 把仍有残留进程的记录写入 agentDir，供下次启动恢复。 */
  async persist(agentDir) {
    if (!agentDir) { return; }
    const records = [...this.records.values()]
      .filter(record => record.leftovers.length > 0)
      .map(record => ({
        id: record.id,
        conversationId: record.conversationId,
        toolName: record.toolName,
        command: record.command,
        cwd: record.cwd,
        startedAtMs: record.startedAtMs,
        endedAtMs: record.endedAtMs,
        status: record.status,
        shellPid: record.shellPid,
        leftovers: record.leftovers,
      }));
    const file = join(agentDir, STORE_FILE);
    try {
      await mkdir(dirname(file), { recursive: true });
      const temp = `${file}.tmp`;
      await writeFile(temp, JSON.stringify({ version: STORE_VERSION, records }), 'utf8');
      await rename(temp, file);
    } catch (_) { /* 落盘失败不影响运行。 */ }
  }

  /**
   * 探测本次命令的 shell 进程号，并在命令执行期间累积它派生的子孙。
   *
   * 命令的祖先链会在命令结束后一起退出（Windows 上 bash 还有一层启动器），ppid 图
   * 会断开，只靠结束那一刻的快照追不到已经变成孤儿的服务。因此在探测阶段把当时
   * 能看到的子孙先记下来，结束后再从这份名单里复查存活。
   */
  async _probeShellPid(record) {
    const attempts = Math.max(
      1,
      Math.ceil(this.probeTimeoutMs / Math.max(1, this.probeIntervalMs)),
    );
    const text = normalizeCommand(record.command).slice(0, MATCH_TEXT_LIMIT);
    // 命令 shell 只能在命令开始之后创建：早于这个时刻的进程既是别的命令的 shell，
    // 也可能是常驻服务，两者都不能当成本次命令的 shell。
    const earliest = record.startedAtMs - PROCESS_AGE_TOLERANCE_MS;
    for (let attempt = 0; attempt < attempts; attempt += 1) {
      // 命令先结束时不必继续探测：结束路径会读取已经拿到的进程号与名单。
      if (record.closed) { return record.shellPid; }
      try {
        const processes = await this.scan();
        if (!record.shellPid) {
          const pid = matchShellPid(processes, text, this.selfPid, this.excluded, earliest);
          if (pid > 0) { record.shellPid = pid; }
        }
        if (record.shellPid) { this._rememberDescendants(record, processes); }
        // 认出 shell 后只再抓几轮就收手：这段时间足够覆盖命令返回前的窗口，
        // 再多的快照只是重复成本。命令还长时链本身还在，结束那一刻能直接追到。
        if (record.shellPid && attempt >= 3) { return record.shellPid; }
      } catch (_) { /* 快照失败时继续重试。 */ }
      await delay(this.probeIntervalMs);
    }
    return record.shellPid;
  }

  /** 把一份快照里属于本命令的子孙记进名单；已记下的保留，新出现的补上。 */
  _rememberDescendants(record, processes) {
    if (!record.shellPid) { return; }
    const earliest = record.startedAtMs - PROCESS_AGE_TOLERANCE_MS;
    for (const item of descendantsOf(processes, record.shellPid)) {
      if (NOISE_PROCESS_NAMES.has(item.name.toLowerCase())) { continue; }
      if (this.excluded.has(item.pid)) { continue; }
      if (item.createdAtMs > 0 && item.createdAtMs < earliest) { continue; }
      record.tracked.set(item.pid, {
        name: item.name,
        createdAtMs: item.createdAtMs || 0,
      });
    }
  }

  /** 命令派生的、命令结束后仍需要复查的子孙。 */
  async _liveDescendants(record) {
    if (!record.shellPid) { return []; }
    const earliest = record.startedAtMs - PROCESS_AGE_TOLERANCE_MS;
    const processes = await this.scan();
    // 当前快照能顺着 ppid 链追到的子孙；祖先已经退出时补上探测阶段记下的名单。
    const found = new Map(record.tracked);
    for (const item of descendantsOf(processes, record.shellPid)) {
      if (NOISE_PROCESS_NAMES.has(item.name.toLowerCase())) { continue; }
      if (this.excluded.has(item.pid)) { continue; }
      if (item.createdAtMs > 0 && item.createdAtMs < earliest) { continue; }
      found.set(item.pid, { name: item.name, createdAtMs: item.createdAtMs || 0 });
    }
    return [...found.entries()]
      .map(([pid, item]) => ({ pid, name: item.name, createdAtMs: item.createdAtMs }));
  }

  /** 观察窗过后仍然存活的那些进程。 */
  async _survivors(candidates) {
    if (candidates.length === 0) { return []; }
    let processes;
    try {
      processes = await this.scan();
    } catch (_) {
      // 找不到复查用的快照就当作没有残留：残留进程必须被证据确认，
      // 不能把命令结束后正在退出的临时子进程留在可停止列表里。
      return [];
    }
    const alive = new Map(processes.map(item => [item.pid, item]));
    return candidates.filter(item => {
      const process = alive.get(item.pid);
      if (!process) { return false; }
      // pid 会被复用：创建时间对不上就是另一个进程，不能当残留。
      if (item.createdAtMs > 0 && process.createdAtMs > 0) {
        return Math.abs(process.createdAtMs - item.createdAtMs) <= 1000;
      }
      return true;
    });
  }

  _emit(record, phase) {
    const run = record.run;
    if (!run || typeof run.emit !== 'function') { return; }
    try { run.emit('event', { command: toPayload(record, phase) }); } catch (_) { /* 运行已结束。 */ }
  }

  /** 只保留最近的若干条记录，避免长时间运行后无限增长。 */
  _trim() {
    if (this.records.size <= MAX_RECORDS) { return; }
    const ordered = [...this.records.values()].sort((a, b) => a.startedAtMs - b.startedAtMs);
    for (const record of ordered.slice(0, this.records.size - MAX_RECORDS)) {
      if (record.status === 'running') { continue; }
      this.records.delete(record.id);
    }
  }
}

/**
 * 给内置命令工具套上后台跟踪。
 *
 * 只替换本次运行的工具表：命令开始登记记录并探测 shell 进程号，结束（成功、失败、
 * 超时或取消）时判断它是否留下常驻进程并据此播报。普通命令不播报，所以面板里
 * 不会出现一闪而过的条目。工具的入参、signal、返回值与 `isError` 语义完全不变。
 */
export function withCommandTracking(tool, tracker, context) {
  if (!tool || typeof tool.execute !== 'function' || !COMMAND_TOOL_NAMES.has(tool.name)) {
    return tool;
  }
  const execute = tool.execute;
  let sequence = 0;
  return {
    ...tool,
    async execute(toolCallId, params, signal, onUpdate, ctx) {
      const id = String(toolCallId || `${tool.name}-${++sequence}`);
      tracker.begin({
        id,
        conversationId: context?.conversationId || '',
        toolName: tool.name,
        command: String(params?.command ?? ''),
        cwd: String(ctx?.cwd ?? context?.cwd ?? ''),
        run: context?.run,
      });
      let status = 'done';
      try {
        return await execute(toolCallId, params, signal, onUpdate, ctx);
      } catch (error) {
        // 用户停止或超时结束的命令单独标注，面板据此区分「完成」与「被终止」。
        status = signal?.aborted ? 'killed' : 'failed';
        throw error;
      } finally {
        await tracker.finish(id, { status }).catch(() => {});
      }
    },
  };
}

/** 默认排除集为空：调用方可以传入长期进程集合。 */
const EMPTY_EXCLUDED = new Set();

/**
 * 在 worker 自己的子进程里找出本次命令的 shell。
 *
 * 只考虑父进程是当前 worker 且可执行文件名像 shell 的候选，排除已登记的长期进程
 * （worker 直接派生的 MCP 服务器同样以 `cmd.exe` 起，名字骗得过名字判定）。识别按三级：
 *
 * 1. 命令行包含完整命令文本；
 * 2. 命令行包含命令文本的前 120 字符（被引号、换行包装过的 shell）；
 * 3. 命令行认不出来、但只剩下一个创建时间在本次命令之后的候选。
 *
 * 第三级是 Windows 上 bash 命令的唯一识别途径：`bash.exe -c <固定启动器>` 把用户命令
 * 放在环境变量里，命令行本身不含任何命令文本。它必须同时要求创建时间在命令开始之后，
 * 否则命令结束时剩下的老是那个常驻的 shell（MCP 服务器树），每条一次性命令都会被
 * 判成有残留。创建时间未知的进程也不进第三级：宁可漏报，也不能误判。
 */
export function matchShellPid(
  processes,
  commandText,
  workerPid,
  excluded = EMPTY_EXCLUDED,
  earliestCreatedAtMs = 0,
) {
  const candidates = processes.filter(item =>
    item.ppid === workerPid
    && SHELL_NAME.test(item.name)
    && !SCAN_MARKERS.some(marker => item.commandLine.includes(marker))
    && !excluded.has(item.pid));
  if (candidates.length === 0) { return 0; }
  // 明确早于命令开始的进程不可能是本次命令的 shell；创建时间未知时留给文本匹配判断。
  const notTooOld = item => !(earliestCreatedAtMs > 0
    && item.createdAtMs > 0
    && item.createdAtMs < earliestCreatedAtMs);
  const text = normalizeCommand(commandText);
  if (text) {
    const hit = candidates.find(item => notTooOld(item)
      && normalizeCommand(item.commandLine).includes(text));
    if (hit) { return hit.pid; }
    const head = text.slice(0, 120);
    const partial = candidates.find(item => notTooOld(item)
      && normalizeCommand(item.commandLine).includes(head));
    if (partial) { return partial.pid; }
  }
  if (earliestCreatedAtMs <= 0) { return 0; }
  const fresh = candidates.filter(item => item.createdAtMs >= earliestCreatedAtMs);
  return fresh.length === 1 ? fresh[0].pid : 0;
}

