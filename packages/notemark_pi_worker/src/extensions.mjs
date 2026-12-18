/**
 * Pi 原生扩展装配：MCP、codemode 与 tool_search。
 *
 * SDK 会话默认不加载 CLI 的内置扩展，必须显式放进 DefaultResourceLoader 的
 * extensionFactories。三个扩展都会在 session_start 时自行准备：
 *   - MCP 扩展按宿主下发的服务器配置连接，工具注册为 `mcp__<server>__<tool>`；
 *   - codemode 与 tool_search 默认注册为未启用，由 MCP 扩展按 exposure 激活，
 *     或由宿主把它们加进工具选择列表。
 * 因此这里只负责构造工厂，连接与注入时机由 bindSession 的 bindExtensions 触发。
 */

import { createCodemodeExtension, createMcpExtension, createToolSearchExtension } from '@earendil-works/pi-coding-agent';

// Pi 将所有命中项暴露给下一次请求。完整名称只需要首项，重复查询避免加载近似名称。
function exactToolSearch(pi) {
  return createToolSearchExtension()({
    ...pi,
    registerTool(tool) {
      if (tool.name !== 'tool_search') return pi.registerTool(tool);
      return pi.registerTool({
        ...tool,
        async execute(id, args, ...rest) {
          const name = args.query.trim();
          if (pi.getActiveTools().includes(name)) {
            return { content: [{ type: 'text', text: name + ' 已在工具表中。' }], details: { loaded: [] } };
          }
          const exact = pi.getAllTools().some(t => t.name === name &&
            (t.exposure === 'deferred' || t.exposure === 'codemode'));
          const validLimit = args.limit == null || (Number.isInteger(args.limit) && args.limit > 0);
          return tool.execute(id, exact && validLimit ? { ...args, limit: 1 } : args, ...rest);
        },
      });
    },
  });
}

/** 工具在模型侧的可达方式；与 Pi 的 McpExposure 一致。 */
export const MCP_EXPOSURES = new Set(['codemode', 'deferred', 'direct', 'hidden']);

function exposureOf(value) {
  const text = String(value ?? '').trim();
  return MCP_EXPOSURES.has(text) ? text : undefined;
}

/**
 * 宿主下发的 MCP 服务器 → Pi 的 `mcpServers` 条目。
 *
 * 宿主只负责保存连接信息与可达方式，传输与鉴权全部交给 Pi 的 MCP 扩展。
 * 配置不合法的条目在这里丢弃：一条坏配置不应该让整个会话起不来。
 */
export function mcpServersOf(value) {
  const servers = {};
  if (!Array.isArray(value)) { return servers; }
  for (const entry of value) {
    if (!entry || typeof entry !== 'object') { continue; }
    const name = String(entry.name ?? '').trim();
    if (!name || servers[name]) { continue; }
    const config = { ...(entry.config && typeof entry.config === 'object' ? entry.config : {}) };
    const command = typeof config.command === 'string' ? config.command.trim() : '';
    const url = typeof config.url === 'string' ? config.url.trim() : '';
    // 只接受 stdio（command）或 HTTP（url）两种形态；二者都没有的条目没有连接目标。
    if (!command && !url) { continue; }
    const exposure = exposureOf(config.exposure);
    if (config.exposure !== undefined && !exposure) { delete config.exposure; }
    const filtered = { ...config };
    if (!command) { delete filtered.command; }
    if (!url) { delete filtered.url; }
    if (command) { delete filtered.url; } else { delete filtered.command; }
    servers[name] = exposure ? { ...filtered, exposure } : filtered;
  }
  return servers;
}

/**
 * 本次会话需要加载哪些发现型扩展。
 *
 * 来源取并集：宿主的全局开关，以及服务自身的可达方式。服务被标成 `codemode` /
 * `deferred` 时它的工具只能由对应扩展触达，此时即使全局开关关着也必须加载，
 * 否则会出现「服务已启用但工具调不到」的矛盾状态。
 */
export function extensionNeedsOf(options = {}) {
  const mcp = options.mcp && typeof options.mcp === 'object' ? options.mcp : {};
  const exposures = new Set(
    Object.values(mcpServersOf(mcp.servers)).map(server => server.exposure).filter(Boolean),
  );
  const codemode = options.codemode && typeof options.codemode === 'object' ? options.codemode : {};
  return {
    codemode: codemode.enabled === true || exposures.has('codemode'),
    toolSearch: options.toolSearch === true || exposures.has('deferred'),
  };
}

/** 扩展注册的工具名；宿主据此把这些工具并入本轮启用集合。 */
export const EXTENSION_TOOL_NAMES = Object.freeze(['codemode', 'tool_search']);

/**
 * 扩展提供的工具在启用集合里的名字。
 *
 * codemode 与 tool_search 注册后是未启用状态，必须列进初始工具集合才会出现在工具表与
 * 系统提示词里；MCP 工具由 MCP 扩展按 exposure 自行激活，不在这里列。
 */
export function extensionToolNamesOf(options) {
  const needs = extensionNeedsOf(options || {});
  const names = [];
  if (needs.codemode) { names.push('codemode'); }
  if (needs.toolSearch) { names.push('tool_search'); }
  return names.filter(name => EXTENSION_TOOL_NAMES.includes(name));
}

/**
 * 构造本次会话的扩展工厂列表。
 *
 * `options.mcp.servers` 为空时不加载 MCP 扩展，避免为不使用 MCP 的会话启动连接器。
 * codemode 与 tool_search 注册后是未启用状态：不激活就不出现在工具表与系统提示词里，
 * 代价只是多加载一个工厂。
 */
export function extensionFactoriesOf(options = {}) {
  const factories = [];
  const mcp = options.mcp && typeof options.mcp === 'object' ? options.mcp : {};
  const servers = mcpServersOf(mcp.servers);
  if (Object.keys(servers).length > 0) {
    factories.push({
      name: 'mcp',
      replaceable: true,
      factory: createMcpExtension({
        // 配置来自宿主，不读 agentDir/cwd 下的 mcp.json：全局与项目级的服务器清单
        // 都由宿主解析后下发，项目目录里的配置文件不参与。
        loadConfig: () => ({
          servers: Object.entries(servers).map(([name, config]) => ({
            name, config, source: 'notemark', scope: 'extension',
          })),
          autoEnableCodemode: mcp.autoEnableCodemode !== false,
          errors: [],
        }),
        startupWaitMs: Number.isFinite(Number(mcp.startupWaitMs))
          ? Math.max(0, Number(mcp.startupWaitMs))
          : undefined,
      }),
    });
  }
  const needs = extensionNeedsOf(options);
  const codemode = options.codemode && typeof options.codemode === 'object' ? options.codemode : {};
  if (needs.codemode) {
    factories.push({
      name: 'codemode',
      replaceable: true,
      factory: createCodemodeExtension({
        // `on`：脚本可调用全部工具；`only`：模型只能用脚本，不再直接声明工具。
        mode: codemode.mode === 'on' || codemode.mode === 'only' ? codemode.mode : undefined,
        inlineBudget: Number.isFinite(Number(codemode.inlineBudget))
          ? Math.max(0, Number(codemode.inlineBudget))
          : undefined,
        models: codemode.models !== false,
      }),
    });
  }
  if (needs.toolSearch) {
    factories.push({ name: 'tool_search', replaceable: true, factory: exactToolSearch });
  }
  return factories;
}
