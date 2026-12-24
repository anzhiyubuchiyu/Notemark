/**
 * 宿主工具定义到 Pi 扩展的适配。
 *
 * 业务操作经宿主回调执行，文件和命令操作沿用 Pi 内置实现。
 * `tool.name` 由会话按供应商约束预先规范化，回调只负责把执行结果换成 Pi 形状。
 */

import { toolResultOf } from './messages.mjs';

const HOST_NAMESPACE = 'notemark__';
export const GROUP_TOOL = 'load_tool_group';

/** 只有全局检索开关影响宿主。MCP 服务的 exposure 独立生效。 */
export function discoveryGroupOf(tool, toolSearch) {
  return toolSearch && typeof tool.discoveryGroup === 'string' ? tool.discoveryGroup.trim() : '';
}

/** 从 Pi 已授权的工具视图中识别宿主业务组。 */
export function registeredGroupOf(tool) {
  const name = tool.namespace?.name;
  return tool.exposure === 'deferred' && name?.startsWith(HOST_NAMESPACE)
    ? name.slice(HOST_NAMESPACE.length) : '';
}

/** Pi 负责按相关性检索。整组加载只处理本会话授权的 NoteMark 命名空间。 */
export function groupToolDefinition(pi, hostNames) {
  return {
    name: GROUP_TOOL,
    label: '加载业务工具组',
    description: 'Load all authorized tools in the same business group by group name at once. Use tool_search for a single operation.',
    exposure: 'model-only',
    parameters: {
      type: 'object', properties: { group: { type: 'string' } },
      required: ['group'], additionalProperties: false,
    },
    async execute(_id, { group }) {
      const name = group.trim();
      if (!name) throw new Error('Provide a tool group name.');
      const active = pi.getActiveTools();
      const loaded = pi.getAllTools()
        .filter(tool => hostNames.has(tool.name) && registeredGroupOf(tool) === name && !active.includes(tool.name))
        .map(tool => tool.name);
      if (loaded.length) pi.setActiveTools([...active, ...loaded]);
      const text = loaded.length
        ? `Available on the next request: ${loaded.join(', ')}.`
        : 'No additional tools can be loaded for that group; verify the current tool list and available group names.';
      return { content: [{ type: 'text', text }], details: { loaded } };
    },
  };
}

/** 单次宿主回调工具；`invoke` 由会话在每次运行时提供。 */
export function hostToolDefinition(tool, invoke, toolSearch = false) {
  const group = discoveryGroupOf(tool, toolSearch);
  return {
    name: tool.name,
    label: tool.name,
    ...(group ? {
      exposure: 'deferred',
      namespace: { name: HOST_NAMESPACE + group, aliases: [group] },
    } : {}),
    description: tool.description || tool.name,
    parameters: tool.parameters || { type: 'object', properties: {} },
    async execute(toolCallId, params, signal) {
      const result = await invoke(toolCallId, params ?? {}, signal);
      return toolResultOf(result?.text ?? '', result?.isError === true);
    },
  };
}

export function toolSignature(tool) {
  return JSON.stringify({ d: tool.description || '', p: tool.parameters || null, g: tool.discoveryGroup });
}
