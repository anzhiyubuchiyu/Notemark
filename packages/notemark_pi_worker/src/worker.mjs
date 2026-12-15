import readline from 'node:readline';
import { pathToFileURL } from 'node:url';
import { decodeFrame, encodeFrame } from './protocol.mjs';
import { SessionHost } from './runtime.mjs';

const DEFAULT_TOOL_TIMEOUT_MS = 10 * 60 * 1000;
const DEFAULT_HOST_TIMEOUT_MS = 2 * 60 * 1000;
/** 工具宿主回调比工具执行期限多留的余量，让执行侧先给出工具结果。 */
const TOOL_CALLBACK_SLACK_MS = 30 * 1000;
/**
 * 提问宿主回调的期限。
 *
 * `ask_user_question` 等的是用户回答，不是工具执行：用远长于工具期限的上限兜底，
 * 让用户离开一会儿回来仍能作答；停止与取消仍会立即结束等待。
 */
const QUESTION_CALLBACK_TIMEOUT_MS = 24 * 60 * 60 * 1000;
const MAX_TIMEOUT_MS = 2_147_483_647;

function timeoutOf(value, fallback) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0) { return fallback; }
  return Math.min(parsed, MAX_TIMEOUT_MS);
}

export function createWorkerTransport(
  input = process.stdin,
  output = process.stdout,
  { exitOnStdinClose = false, sessions: sessionsOverride = undefined } = {},
) {
  const runs = new Map();
  let closed = false;
  const write = frame => {
    if (!closed) { output.write(encodeFrame(frame)); }
  };
  const fail = (id, error) => write({ type: 'error', id, error: String(error?.message || error) });
  // 会话宿主可注入：测试用替身驱动控制帧，不启动真实运行时。
  const sessions = sessionsOverride ?? new SessionHost();

  /** 释放一个 run 的在途宿主回调。 */
  const settle = (run, reason) => {
    for (const entry of run.pending.values()) {
      if (entry.timer) { clearTimeout(entry.timer); }
      entry.reject(new Error(reason));
    }
    run.pending.clear();
    runs.delete(run.id);
  };

  /**
   * 建立 run 的宿主桥接：串行请求 ID；取消时立即结束在途回调。
   *
   * 每个回调都带期限：宿主侧卡住（例如工具执行器不返回）时以错误结束，让本轮
   * 收尾而不是永久等待。工具回调使用工具期限并留出回报余量，提问回调使用提问
   * 期限（等待用户回答），其余宿主回调使用较短的请求期限。
   */
  const bindRun = (id, controller, limits) => {
    const pending = new Map();
    const run = {
      id,
      controller,
      pending,
      requests: 0,
      host: (method, payload) => {
        if (controller.signal.aborted) { return Promise.reject(new Error('Run cancelled')); }
        const requestId = `${id}:${++run.requests}`;
        const isQuestion = method === 'tool' && payload?.name === 'ask_user_question';
        const timeoutMs = isQuestion
          ? QUESTION_CALLBACK_TIMEOUT_MS
          : (method === 'tool' ? limits.toolTimeoutMs + TOOL_CALLBACK_SLACK_MS : limits.hostTimeoutMs);
        return new Promise((resolve, reject) => {
          const timer = setTimeout(() => {
            pending.delete(requestId);
            reject(new Error(`宿主回调 ${method} 超时（超过 ${Math.round(timeoutMs / 1000)} 秒未返回）。`));
          }, timeoutMs);
          pending.set(requestId, { resolve, reject, timer });
          try {
            write({ type: 'request', id, requestId, method, payload });
          } catch (error) {
            pending.delete(requestId);
            clearTimeout(timer);
            reject(error);
          }
        });
      },
      emit: (kind, payload) => write({ type: kind, id, payload }),
    };
    controller.signal.addEventListener('abort', () => settle(run, 'Run cancelled'), { once: true });
    return run;
  };

  /** 执行一类带 run 语义的帧；无论成功、失败或取消都发 end。 */
  const execute = async (frame, task) => {
    const id = String(frame.id || '');
    if (!id || runs.has(id)) {
      fail(id, new Error('Duplicate or missing run id'));
      return;
    }
    const limits = {
      toolTimeoutMs: timeoutOf(frame.payload?.toolTimeoutMs, DEFAULT_TOOL_TIMEOUT_MS),
      hostTimeoutMs: timeoutOf(frame.payload?.hostTimeoutMs, DEFAULT_HOST_TIMEOUT_MS),
    };
    const run = bindRun(id, new AbortController(), limits);
    runs.set(id, run);
    try {
      await task(run);
    } catch (error) {
      fail(id, error);
    } finally {
      settle(run, 'Run ended');
      write({ type: 'end', id });
    }
  };

  const handle = async frame => {
    const id = String(frame.id || '');
    switch (frame.type) {
      case 'ping':
        write({ type: 'pong', id });
        return;
      case 'cancel':
        runs.get(id)?.controller.abort();
        return;
      case 'close':
        closed = true;
        for (const run of runs.values()) { run.controller.abort(); }
        await sessions.dispose();
        return;
      case 'start':
        await execute(frame, run => sessions.run(frame.payload || {}, run.host, run.emit, run.controller.signal));
        return;
      case 'compact':
        await execute(frame, run => sessions.compact(frame.payload || {}, run.host, run.emit, run.controller.signal));
        return;
      case 'reset':
        await execute(frame, async run => {
          const result = await sessions.reset(frame.payload || {});
          run.emit('event', { done: true, ...result });
        });
        return;
      case 'abort':
        await sessions.abort(frame.payload || {});
        return;
      case 'steer':
      case 'followUp': {
        // 补充指令直接应答，不走运行事件：宿主只关心是否入队。
        const disposition = await sessions.deliver(frame.payload || {}, frame.type);
        write({ type: 'event', id, payload: { disposition } });
        write({ type: 'end', id });
        return;
      }
      case 'state': {
        const state = await sessions.state(frame.payload || {});
        write({ type: 'event', id, payload: { state: state ?? null } });
        write({ type: 'end', id });
        return;
      }
      case 'control': {
        // 运行期状态控制：清队列、投递模式、重试/压缩开关、缓存预热、会话命名。
        const result = await sessions.control(frame.payload || {});
        write({ type: 'event', id, payload: { control: result ?? {} } });
        write({ type: 'end', id });
        return;
      }
      case 'commands': {
        const payload = frame.payload || {};
        // 恢复上次进程留下的记录：面板打开时要能看到仍可停止的旧进程。
        if (payload.agentDir) { await sessions.commands.load(payload.agentDir); }
        await sessions.commands.refresh();
        write({
          type: 'event',
          id,
          payload: { commands: sessions.commands.snapshot({ conversationId: payload.conversationId || '' }) },
        });
        write({ type: 'end', id });
        return;
      }
      case 'slashCommands': {
        // 输入框补全用的斜杠命令与技能清单。
        const listed = await sessions.listCommands(frame.payload || {});
        write({ type: 'event', id, payload: { slashCommands: listed } });
        write({ type: 'end', id });
        return;
      }
      case 'killCommand': {
        const payload = frame.payload || {};
        // 带会话标识时只允许停本会话自己的记录；跨会话的 id 在这里被拒绝，
        // 而不是只在宿主侧靠"不传别人的 id"约定。
        const killed = await sessions.commands.kill(String(payload.commandId || ''), {
          conversationId: payload.conversationId || '',
        });
        // 命中的是长期进程（MCP 服务器或扩展）：拒绝结束，把原因抛给宿主提示用户。
        if (killed?.refused) {
          throw new Error(
            '这条记录命中的是常驻服务（MCP 服务器或扩展进程），不能从后台命令里停止；'
            + '结束它会让当前会话失去能力。',
          );
        }
        if (payload.agentDir) { await sessions.commands.persist(payload.agentDir); }
        write({ type: 'event', id, payload: { command: killed ?? null } });
        write({ type: 'end', id });
        return;
      }
      default:
        fail(id, new Error(`Unknown IPC frame type: ${frame.type}`));
    }
  };

  const rl = readline.createInterface({ input, crlfDelay: Infinity });
  rl.on('line', line => {
    if (!line.trim()) { return; }
    let frame;
    try { frame = decodeFrame(line); } catch (error) {
      write({ type: 'fatal', error: String(error?.message || error) });
      return;
    }
    if (frame.type === 'response') {
      const run = runs.get(String(frame.id || ''));
      const entry = run?.pending.get(String(frame.requestId || ''));
      if (!entry) { return; }
      run.pending.delete(String(frame.requestId));
      if (entry.timer) { clearTimeout(entry.timer); }
      if (frame.ok === false) { entry.reject(new Error(String(frame.error || 'Host request failed'))); }
      else { entry.resolve(frame.result); }
      return;
    }
    void handle(frame).catch(error => fail(frame.id, error));
  });
  rl.on('close', () => {
    closed = true;
    for (const run of runs.values()) { run.controller.abort(); }
    void sessions.dispose().finally(() => {
      // 宿主进程（Flutter）异常退出时 stdin 会关闭。若仍留在事件循环里，
      // 这个 Node worker 会变成没有宿主的孤儿进程继续占用 CPU 与内存。
      // 只在真实 worker 入口启用，测试构造的 transport 不受影响。
      if (exitOnStdinClose) { setTimeout(() => process.exit(0), 1000); }
    });
  });
  return {
    close: async () => {
      rl.close();
      await sessions.dispose();
    },
  };
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  createWorkerTransport(process.stdin, process.stdout, {
    exitOnStdinClose: true,
  });
}
