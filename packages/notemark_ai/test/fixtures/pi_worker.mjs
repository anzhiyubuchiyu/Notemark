import readline from 'node:readline';

// Pi worker 测试夹具：模拟会话持久、首轮种子、本轮 input、compact、reset，
// 以及工具挂起、宿主无应答、取消无应答、进程异常退出等卡死场景。
const runs = new Map(), pending = new Map();
const sessions = new Map();
// 收到 cancel 也不收尾的运行：模拟底层命令无法被 abort 中止。
const deafCancel = new Set();
const write = frame => process.stdout.write(JSON.stringify({version: 1, ...frame}) + '\n');
let seq = 0;
const host = (id, method, payload) => new Promise(resolve => {
  const requestId = `${id}:${++seq}`;
  pending.set(requestId, resolve);
  write({type:'request', id, requestId, method, payload});
});
const settlePending = id => {
  for (const key of [...pending.keys()]) {
    if (!key.startsWith(`${id}:`)) { continue; }
    pending.get(key)({__error: 'Run cancelled'});
    pending.delete(key);
  }
};
const endRun = id => {
  write({type:'event', id, payload:{done:true}});
  write({type:'end', id});
  runs.delete(id);
};
const usageOf = () => ({
  input: 10, output: 2, cacheRead: 4, cacheWrite: 0, totalTokens: 12,
  cost: {input: 0.5, output: 0.25, cacheRead: 0.1, cacheWrite: 0, total: 0.85},
});

async function start(frame) {
  const id = frame.id;
  try {
    await runStart(frame);
  } catch (error) {
    // 真实 worker 以 error 帧收尾而不是让进程崩溃。
    if (!runs.has(id)) { return; }
    write({type:'error', id, error: String(error?.message || error)});
    write({type:'end', id});
    runs.delete(id);
  }
}

async function runStart(frame) {
  const {id, payload} = frame;
  const {conversationId, request, input, ephemeral, agentDir} = payload;
  runs.set(id, true);
  if (request.model === 'deaf-cancel') { deafCancel.add(id); }
  if (!agentDir && !ephemeral) { write({type:'error', id, error:'缺少 agentDir，无法定位 Pi 会话。'}); write({type:'end', id}); runs.delete(id); return; }
  if (request.model === 'crash') process.exit(7);
  if (request.model === 'malformed') { process.stdout.write('{broken\n'); return; }
  // 进程活着但永远不写任何帧：模拟 worker 卡死/无输出。
  if (request.model === 'stall') { await new Promise(() => {}); return; }
  // 静默退出（退出码 0）：模拟管道关闭但本轮尚未收尾。
  if (request.model === 'silent-exit') { process.exit(0); }
  // worker 自报 fatal：模拟它收到一行解不开的宿主帧。
  if (request.model === 'fatal-frame') {
    write({type:'fatal', error:'undecodable host line: {broken'});
    await new Promise(() => {});
    return;
  }
  // stderr 先吐一行带鉴权信息的错误，再异常退出：验证诊断脱敏。
  if (request.model === 'stderr-burst') {
    process.stderr.write('boom Bearer abcdefghijklmnopqrstuvwxyz012345 private-fixture-key\n');
    setTimeout(() => process.exit(11), 100);
    return;
  }

  const known = !ephemeral && sessions.has(conversationId);
  const seed = known ? [] : request.messages;
  // 本轮新输入以 input.text 为主字段。
  const turn = input ? {role:'user', content: String(input.text ?? '')} : (known ? null : request.messages[request.messages.length - 1] || null);
  const transcript = sessions.get(conversationId) || [];
  transcript.push(...seed);
  if (turn) transcript.push(turn);
  if (!ephemeral) sessions.set(conversationId, transcript);

  const prepared = await host(id, 'prepare', {conversationId, seed: seed.length, known});
  if (prepared?.__error) throw Error(prepared.__error);
  if (!prepared || !Array.isArray(prepared.inject)) throw Error('prepare must return inject');
  const credentials = await host(id, 'credentials', {});
  if (!credentials || typeof credentials.apiKey !== 'string') throw Error(credentials?.__error || 'credentials missing');

  write({type:'model_started', id}); write({type:'model_received', id});
  const hasTools = Array.isArray(request.tools) && request.tools.length > 0;

  if (request.model === 'discovery') {
    const text = JSON.stringify({
      tools: request.tools, toolSearch: payload.toolSearch, skillFiles: payload.skillFiles,
    });
    write({ type: 'event', id, payload: { text } });
    endRun(id);
    return;
  }

  if (request.model === 'file-written' || request.model === 'file-state') {
    const file = { path: input.text, sha256: 'a'.repeat(64) };
    if (request.model === 'file-written') {
      await host(id, 'fileWritten', { ...file, agentId: 'spoof', runId: 'spoof' });
    }
    const state = await host(id, 'fileState', file);
    write({ type: 'event', id, payload: { text: JSON.stringify({ id, ...state }) } });
    endRun(id);
    return;
  }

  // 工具请求永不返回：由 Dart 侧超时后以工具错误结果应答。
  if (request.model === 'tool-hang') {
    const result = await host(id, 'tool', {id:'call-hang', name:'lookup', arguments:'{}'});
    if (!runs.has(id)) { return; }
    write({type:'event', id, payload:{
      toolName:'lookup', toolCallId:'call-hang',
      toolResult: String(result?.text ?? result?.__error ?? ''),
      toolStatus: result?.isError === true ? '工具失败：lookup' : '工具完成：lookup',
      elapsedMs: 0, conversationId,
    }});
    write({type:'event', id, payload:{text:'工具已返回。', usage: usageOf(), promptTokens: 10, completionTokens: 2, conversationId}});
    endRun(id);
    return;
  }
  // 收到取消也不收尾、也不再写任何帧：模拟底层命令既无法 abort 也永不返回。
  if (request.model === 'deaf-cancel') {
    write({type:'model_started', id, payload:{wire:{url:'https://fixture.invalid', diagnostics:{requestId:'cancel-id'}}}});
    await host(id, 'tool', {id:'call-hang', name:'lookup', arguments:'{}'});
    await new Promise(() => {});
    return;
  }
  // 工具请求发出后进程异常退出：验证挂起的宿主请求会被立即以错误 settle。
  if (request.model === 'exit-mid-tool') {
    void host(id, 'tool', {id:'call-exit', name:'lookup', arguments:'{}'});
    setTimeout(() => process.exit(9), 30);
    return;
  }

  // 自动重试进度：start → 半截文本回退 → 成功后收尾，供宿主透传验证。
  if (request.model === 'retry') {
    write({type:'event', id, payload:{retry:{attempt:1, maxAttempts:5, delayMs:1500, error:'upstream 503'}, conversationId}});
    write({type:'event', id, payload:{textReplacement:'', text:'', conversationId}});
    write({type:'event', id, payload:{retry:{finished:true, success:true, attempt:1}, conversationId}});
    write({type:'event', id, payload:{text:'重试后回答', usage: usageOf(), promptTokens: 10, completionTokens: 2, conversationId}});
    endRun(id);
    return;
  }

  if (request.model === 'summary') {
    write({type:'event', id, payload:{text:'summary'}});
  } else if (request.model === 'command') {
    // 命令类工具的后台状态：先报运行中，再报结束并带回残留进程。
    write({type:'event', id, payload:{command:{
      phase:'start', id:'call-shell', conversationId, toolName:'bash',
      command:'npm run dev', cwd:'/repo', startedAtMs:1000,
      status:'running', shellPid:4242, leftovers:[],
    }}});
    write({type:'event', id, payload:{command:{
      phase:'end', id:'call-shell', conversationId, toolName:'bash',
      command:'npm run dev', cwd:'/repo', startedAtMs:1000, endedAtMs:2000,
      status:'done', shellPid:4242, leftovers:[{pid:4300,name:'node.exe'}],
    }}});
  } else if (hasTools) {
    const toolResult = await host(id, 'tool', {id:'call-1',name:'lookup',arguments:'{}'});
    if (toolResult?.__error) { throw Error(toolResult.__error); }
    if (toolResult.text !== 'tool-ok') {
      throw Error('tool callback missing');
    }
    // 工具结果之后的第二个模型请求。
    write({type:'model_started', id}); write({type:'model_received', id});
  }

  if (request.model !== 'summary') {
    const answer = known ? `answer:known=true` : 'answer';
    write({type:'event', id, payload:{
      text: answer,
      usage: usageOf(),
      promptTokens: 10, completionTokens: 2, conversationId,
    }});
    // 只有本轮 input 产生的用户消息带 isNewInput。
    if (turn) {
      await host(id, 'message', {
        message: turn, conversationId, isNewInput: Boolean(input),
      });
    }
    await host(id, 'message', {message: {role:'assistant', content:'answer'}, conversationId});
    // 收尾钩子：宿主可要求续跑一轮。
    const finished = await host(id, 'finish', {reply: answer, conversationId});
    if (finished && typeof finished.message === 'string' && finished.message.trim()) {
      await host(id, 'message', {
        message: {role:'user', content: finished.message}, conversationId, isNewInput: false,
      });
      write({type:'event', id, payload:{text:'继续', usage: usageOf(), promptTokens: 10, completionTokens: 2, conversationId}});
    }
  } else {
    write({type:'event', id, payload:{text:'summary'}});
    await host(id, 'message', {message: {role:'assistant', content:'summary'}, conversationId});
  }
  if (!runs.has(id)) return;
  endRun(id);
}

readline.createInterface({input:process.stdin}).on('line', line => {
  const frame = JSON.parse(line);
  if (frame.type === 'response') {
    const entry = pending.get(frame.requestId);
    pending.delete(frame.requestId);
    if (entry) entry(frame.ok === false ? {__error: String(frame.error || '')} : frame.result);
  }
  if (frame.type === 'start') void start(frame);
  if (frame.type === 'compact') {
    const {id, payload} = frame;
    if (!payload.agentDir) { write({type:'error', id, error:'缺少 agentDir，无法定位 Pi 会话。'}); write({type:'end', id}); return; }
    if (!payload.config || !payload.config.model) { write({type:'error', id, error:'缺少模型标识，无法压缩会话。'}); write({type:'end', id}); return; }
    if (!sessions.has(payload.conversationId)) {
      write({type:'error', id, error:'当前会话没有可压缩的上下文。'}); write({type:'end', id}); return;
    }
    write({type:'event', id, payload:{
      done:true, compacted:true, conversationId:payload.conversationId,
      sessionPath:`${payload.agentDir}/sessions/x.jsonl`,
      tokensBefore: 1200, tokensAfter: 300, keptEntryId: 'kept-1',
      compaction: {type:'end', reason:'manual', tokensBefore: 1200, tokensAfter: 300},
      usage: usageOf(),
    }});
    write({type:'end', id});
    return;
  }
  if (frame.type === 'reset') {
    const {id, payload} = frame;
    if (!payload.agentDir) { write({type:'error', id, error:'缺少 agentDir，无法定位 Pi 会话。'}); write({type:'end', id}); return; }
    const existed = sessions.has(payload.conversationId);
    if (payload.deleteFile !== false) sessions.delete(payload.conversationId);
    write({type:'event', id, payload:{
      done:true, reset:true, conversationId:payload.conversationId,
      deleted: existed && payload.deleteFile !== false,
      sessionPath:`${payload.agentDir}/sessions/x.jsonl`,
    }});
    write({type:'end', id});
    return;
  }
  if (frame.type === 'control') {
    const {id, payload} = frame;
    const action = String(payload.action || '');
    if (action === 'nope') {
      write({type:'error', id, error:'未知的会话控制动作：nope'});
      write({type:'end', id});
      return;
    }
    const result = action === 'steeringMode' ? {steeringMode: payload.mode}
      : action === 'autoCompaction' ? {autoCompaction: payload.enabled !== false}
        : action === 'cacheWarming' ? {cacheWarming: payload.mode}
          : action === 'sessionName' ? {sessionName: String(payload.name ?? '')}
            : action === 'clearQueue' ? {cleared: 1}
              : {};
    write({type:'event', id, payload:{control: result}});
    write({type:'end', id});
    return;
  }
  if (frame.type === 'cancel') {
    // 无应答运行：不 settle、不写 end，模拟底层命令无法中止。
    if (deafCancel.has(frame.id)) { return; }
    runs.delete(frame.id);
    settlePending(frame.id);
    write({type:'event',id:frame.id,payload:{done:true,cancelled:true}});
    write({type:'end',id:frame.id});
  }
  if (frame.type === 'close') process.exit(0);
}).on('close', () => process.exit(0));
