/**
 * Pi 公开接口与 NoteMark 运行策略的边界。每个会话拥有独立的工具注册与权限状态。
 */
import { isDeepStrictEqual } from 'node:util';
import { collapseSystemMessages, validateToolArguments } from '@earendil-works/pi-ai';
import { createEditToolDefinition, createWriteToolDefinition, formatSkillsForPrompt } from '@earendil-works/pi-coding-agent';
import { withCommandTracking } from './commands.mjs';
import { observeFileMutation, withWorkspaceConcurrency, WRITE_TOOL_NAMES } from './concurrency.mjs';
import { configureHostGroups } from './capability_discovery.mjs';
import { GROUP_TOOL, groupToolDefinition, registeredGroupOf } from './tools.mjs';

/**
 * 给单个工具执行套上截止时间。
 *
 * Pi 内置 bash/powershell 的 timeout 参数由模型自行决定且可以缺省；一条不返回的命令
 * （后台进程继续占用管道、交互式命令、被杀后仍持有管道的子进程等）会让整轮永远停在
 * 「调用中」。每次调用按当前运行配置设定期限：到期后中止派生 signal（尽力终止进程树），
 * 并以抛出错误结束，由 Pi 记为工具失败结果交给模型与界面。
 */
function withToolDeadline(tool, timeoutMs, mutation) {
  if (!tool || typeof tool.execute !== 'function') { return tool; }
  const execute = tool.execute;
  return {
    ...tool,
    async execute(toolCallId, params, signal, onUpdate, ctx) {
      const controller = new AbortController();
      const relayAbort = () => controller.abort(signal.reason);
      if (signal?.aborted) { relayAbort(); } else { signal?.addEventListener('abort', relayAbort, { once: true }); }
      let timer;
      const deadline = new Promise((_, reject) => {
        timer = setTimeout(() => {
          const reason = `工具执行超时：超过 ${Math.round(timeoutMs / 1000)} 秒未返回。`;
          const error = new Error(reason + (mutation ? mutation.status() : '已中止。'));
          reject(error);
          // 即使底层等待不能及时返回（例如后台进程仍持有管道），调用方也不再等待。
          controller.abort(error);
        }, timeoutMs);
      });
      try {
        return await Promise.race([
          execute(toolCallId, params, controller.signal, onUpdate, ctx),
          deadline,
        ]);
      } finally {
        clearTimeout(timer);
        signal?.removeEventListener('abort', relayAbort);
      }
    },
  };
}

// 脚本结束时 Pi 可先把仍在执行的调用标为 cancelled，写入结果随后才能确定。
function noteCancelledWrites(result) {
  if (!result?.details?.calls?.some(call => call.status === 'cancelled' && WRITE_TOOL_NAMES.has(call.name))) {
    return result;
  }
  return {
    ...result,
    content: [...result.content, {
      type: 'text', text: 'Cancelled edit/write calls may still finish writing. Re-read the affected files before modifying them again.',
    }],
  };
}

/** 只在实际调用时取本轮配置，避免复用会话时沿用上轮的 signal、期限或工作区记录。 */
function withRunPolicy(definition, runtime, host, createFileTool, operations) {
  return {
    ...definition,
    execute(...args) {
      if (runtime.revokedTools.has(definition.name)) throw new Error('此工具的权限已撤销。');
      const context = {
        conversationId: runtime.conversationId, cwd: runtime.cwd, run: runtime.run,
        enabled: runtime.fileGuardEnabled,
      };
      if (createFileTool && host.workspaceGuard && context.enabled !== false) {
        const mutation = observeFileMutation(operations);
        const tool = createFileTool(context.cwd, { operations: mutation.operations });
        // 超时只结束调用方的等待。Pi 仍可能落笔，认领与基线由实际执行完成后收尾。
        const guarded = withWorkspaceConcurrency(tool, host.workspaceGuard, { ...context, mutation });
        const timed = runtime.toolTimeoutMs > 0 ? withToolDeadline(guarded, runtime.toolTimeoutMs, mutation) : guarded;
        return timed.execute(...args);
      }
      // 提问等待的是用户输入，退出由取消和宿主的提问期限控制。
      const timed = runtime.toolTimeoutMs > 0 && definition.name !== 'ask_user_question'
        ? withToolDeadline(definition, runtime.toolTimeoutMs) : definition;
      const tracked = withCommandTracking(timed, host.commands, context);
      const execution = withWorkspaceConcurrency(tracked, host.workspaceGuard, context).execute(...args);
      return definition.name === 'codemode' ? execution.then(noteCancelledWrites) : execution;
    },
  };
}

/** 使用公开 registerTool 替换同名定义，Pi 自行刷新声明、检索索引和脚本可调用集合。 */
export function sessionTools(runtime, host, hostDefinitions, mcpServers = {}) {
  const names = new Set(hostDefinitions.map(tool => tool.name));
  const hasGroups = hostDefinitions.some(registeredGroupOf);
  const protect = tool => withRunPolicy(tool, runtime, host);
  let api;
  function extension(pi) {
    api = pi;
    for (const tool of hostDefinitions) pi.registerTool(protect(tool));
    if (hasGroups) pi.registerTool(groupToolDefinition(pi, names));
  }

  function installBuiltins(session, builtinNames, operations) {
    for (const name of builtinNames) {
      const definition = session.getToolDefinition(name);
      if (!definition) throw new Error(`Pi 未注册已授权的内置工具 ${name}`);
      const factory = name === 'edit' ? createEditToolDefinition : name === 'write' ? createWriteToolDefinition : undefined;
      api.registerTool(withRunPolicy(definition, runtime, host, factory, operations));
    }
  }

  function restrict(session, name, restriction) {
    const definition = session.getToolDefinition(name);
    if (!definition) return;
    if (!restriction) {
      api.registerTool({
        name, label: name, description: '', exposure: 'hidden',
        parameters: { type: 'object', properties: {} },
        async execute() { throw new Error('此工具的权限已撤销。'); },
      });
    } else {
      api.registerTool({
        ...definition, description: restriction.description, parameters: restriction.parameters,
      });
    }
    // 同名冲突或 Pi 接口变化时不可继续使用旧声明。
    const applied = session.getToolDefinition(name);
    if (restriction ? !isDeepStrictEqual(applied?.parameters, restriction.parameters) : applied?.exposure !== 'hidden') {
      throw new Error(`Pi 未应用工具权限变更 ${name}`);
    }
  }

  function activate(session, builtins, extensions) {
    const active = session.getActiveToolNames().filter(name => !names.has(name));
    const direct = hostDefinitions.filter(t => !registeredGroupOf(t)).map(t => t.name);
    session.setActiveToolsByName([...new Set([
      ...active, ...builtins, ...direct, ...extensions, ...(hasGroups ? [GROUP_TOOL] : []),
    ])]);
  }

  // 只为配置未变且尚未注册工具的服务保留上次名单。它只用于变更通知，不参与工具激活。
  const pendingMcp = new Set(Object.keys(mcpServers).filter(name =>
    mcpServers[name].enabled !== false && mcpServers[name].exposure !== 'hidden' &&
    isDeepStrictEqual(mcpServers[name], runtime.lastTools?.mcpServers[name])));
  const mcpOwners = new Map();
  let baseline;
  function toolBaseline(toolNames) {
    const names = new Set(toolNames);
    const previous = runtime.lastTools;
    if (previous && pendingMcp.size) {
      for (const [name, server] of previous.mcpOwners) {
        // 资源工具由所有支持资源的服务共享，没有独立的服务名。
        if (!previous.names.has(name) || (server && !pendingMcp.has(server))) continue;
        names.add(name);
        mcpOwners.set(name, server);
      }
    }
    baseline = names;
    return { names, mcpServers, mcpOwners };
  }

  // 只记录 Pi 内置 MCP 扩展注册的命令，其他扩展也可能注册同名命令。
  let mcpStatus;
  function observeMcpStartup(session) {
    if (!pendingMcp.size) return;
    const settled = () => pendingMcp.clear();
    if (!mcpStatus) return settled();
    // Worker 使用无界面的命令上下文。无参数 /mcp 等待所有启动连接结束，包含失败和空清单。
    // 只在后台等它完成，首个模型请求沿用 Pi 自己的等待策略。
    void mcpStatus.handler('', session.extensionRunner.createCommandContext()).then(settled, settled);
  }

  // MCP 可在首个模型请求之后才注册工具，包括没有服务名前缀的资源工具。
  function extensionFactory(entry) {
    if (entry.name !== 'mcp' && entry.name !== 'codemode') return entry;
    return {
      ...entry,
      factory: pi => entry.factory({
        ...pi,
        registerCommand(name, command) {
          if (entry.name === 'mcp' && name === 'mcp') mcpStatus = command;
          return pi.registerCommand(name, command);
        },
        registerTool(tool) {
          const result = pi.registerTool(protect(tool));
          if (entry.name === 'mcp') {
            // Pi 按服务批量注册，别名保留未经工具名规范化的配置名。
            const server = tool.namespace?.aliases?.[0];
            pendingMcp.delete(server);
            if (tool.exposure !== 'hidden') {
              mcpOwners.set(tool.name, server);
              baseline?.add(tool.name);
            } else {
              mcpOwners.delete(tool.name);
            }
          }
          return result;
        },
      }),
    };
  }

  return { extension, extensionFactory, installBuiltins, restrict, activate, observeMcpStartup, toolBaseline };
}

/** 在途调用可能已通过旧 schema 校验，在宿主回调前按当前权限复核。 */
export function hostArguments(runtime, name, args) {
  const wire = runtime.wireToolName(name);
  if (runtime.revokedTools.has(wire) || !runtime.toolNames.has(name)) {
    throw new Error('工具不在当前请求白名单内。');
  }
  const restriction = runtime.restrictedTools.get(wire);
  return JSON.stringify(restriction
    ? validateToolArguments(restriction, { name: wire, arguments: args }) : args);
}

/** 权限收紧后只调整发往模型的当前投影，不改写 Pi 的会话历史或内部提示词选项。 */
export function restrictedContext(runtime, messages, pi) {
  if (!runtime.permissionsChanged) return;
  const { messages: projected } = collapseSystemMessages({ messages });
  const head = projected[0];
  if (head?.role !== 'system') throw new Error('Pi 请求缺少系统消息。');
  const active = pi.getActiveTools();
  const sections = { ...head.sections };
  if (runtime.promptChanged) sections.preamble = runtime.wireSystemPrompt(runtime.systemPrompt);
  // context_with_system 接收已渲染的分段，只替换权限变化涉及的部分。
  const updated = {};
  configureHostGroups({ sections: updated }, pi.getAllTools(), active);
  delete sections.notemark_tools;
  if (!active.includes('skill') && ['skill', 'read', 'bash'].some(name => runtime.revokedTools.has(name))) {
    delete sections.skills;
    const reader = ['read', 'bash'].find(name => active.includes(name));
    if (reader) {
      const skills = runtime.session.resourceLoader.getSkills().skills;
      const catalog = formatSkillsForPrompt(skills, reader).trim();
      if (catalog) updated.skills = catalog;
    }
  }
  for (const [name, content] of Object.entries(updated)) {
    sections[name] = `<${name}>\n${content}\n</${name}>`;
  }
  head.sections = sections;
  // prepare 回调期间也可能收到撤权。此时本次请求已拍下上一份工具声明。
  if (head.toolsAdded) {
    head.toolsAdded = head.toolsAdded
      .filter(tool => !runtime.revokedTools.has(tool.name))
      .map(tool => {
        const change = runtime.restrictedTools.get(tool.name);
        return change ? { ...tool, description: change.description, parameters: change.parameters } : tool;
      });
  }
  return { messages: projected };
}

/**
 * turn_end 的 continue 只控制额外续跑，不能结束仍有工具结果的循环。
 * 串接 Agent 公开的 finishTurn 回调，先让 Pi 完成边界事件和持久化。
 */
export function installTurnBudget(session, runtime, reason) {
  const agent = session.agent;
  const finish = agent.finishTurn;
  if (typeof finish !== 'function') throw new Error('Pi 缺少轮次结束回调 finishTurn。');
  agent.finishTurn = async (turn, signal) => {
    runtime.turnCount++;
    const decision = await finish.call(agent, turn, signal);
    if (decision?.action === 'end') return decision;
    if (runtime.turnCount >= runtime.maxTurns && (turn.toolResults.length || decision?.action === 'continue')) {
      runtime.stopError = reason;
      runtime.stopInfo ??= { kind: 'turn-limit', reason };
      return { action: 'end' };
    }
    return decision;
  };
}

export async function closePiSession(runtime, reason = 'quit') {
  const session = runtime.session;
  if (!session) return;
  runtime.session = undefined;
  runtime.piTools = undefined;
  runtime.signature = undefined;
  try {
    await session.abort();
  } finally {
    try {
      await session.extensionRunner.emit({ type: 'session_shutdown', reason });
    } finally {
      session.dispose();
    }
  }
}
