/**
 * 模型供应商对 JSON Schema 的支持比本地校验器窄。
 *
 * 部分 MCP 工具（例如 AOCI 的 aoci_update_entry）会用 `oneOf` + `not`
 * 表达互斥字段。Pi 的本地校验器支持它，但 OpenAI 严格 schema 编译器会拒绝
 * `not`，导致整个请求失败。这里只处理最终发往模型的 payload，保留原始工具
 * schema 给本地 validateToolArguments 使用。
 */

const UNSUPPORTED_PROVIDER_SCHEMA_KEYS = new Set([
  'not',
]);

function isRecord(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/**
 * 从工具参数 schema 中移除当前严格编译器不支持的组合关键字。
 *
 * 去掉 `not` 只影响模型看到的参数提示；真正的字段约束仍由本地工具 schema
 * 和工具执行器校验，避免改变已有调用语义。返回新对象，不修改原 schema。
 */
export function providerToolParameters(parameters) {
  if (!isRecord(parameters)) return parameters;
  let changed = false;
  const visit = value => {
    if (Array.isArray(value)) {
      let arrayChanged = false;
      const next = value.map(item => {
        const converted = visit(item);
        if (converted !== item) arrayChanged = true;
        return converted;
      });
      if (arrayChanged) changed = true;
      return arrayChanged ? next : value;
    }
    if (!isRecord(value)) return value;
    let objectChanged = false;
    const next = {};
    for (const [key, child] of Object.entries(value)) {
      if (UNSUPPORTED_PROVIDER_SCHEMA_KEYS.has(key)) {
        objectChanged = true;
        changed = true;
        continue;
      }
      const converted = visit(child);
      if (converted !== child) objectChanged = true;
      next[key] = converted;
    }
    return objectChanged ? next : value;
  };
  const converted = visit(parameters);
  return changed ? converted : parameters;
}

/**
 * 归一化 provider payload 中的所有工具声明。
 *
 * Responses 的增量工具可能位于 input[].tools 或 input[].toolsAdded，普通
 * Responses/Chat Completions 工具位于顶层 tools。这里只遍历这些已知位置，
 * 不触碰消息正文、图片或其他请求字段。
 */
export function sanitizeProviderPayload(payload) {
  if (!isRecord(payload)) return payload;
  let changed = false;
  const sanitizeToolList = tools => {
    if (!Array.isArray(tools)) return tools;
    let listChanged = false;
    const next = tools.map(tool => {
      if (!isRecord(tool)) return tool;
      if (isRecord(tool.function) && isRecord(tool.function.parameters)) {
        const parameters = providerToolParameters(tool.function.parameters);
        if (parameters === tool.function.parameters) return tool;
        listChanged = true;
        changed = true;
        return { ...tool, function: { ...tool.function, parameters } };
      }
      if (isRecord(tool.parameters)) {
        const parameters = providerToolParameters(tool.parameters);
        if (parameters === tool.parameters) return tool;
        listChanged = true;
        changed = true;
        return { ...tool, parameters };
      }
      return tool;
    });
    return listChanged ? next : tools;
  };

  const nextPayload = { ...payload };
  if (Array.isArray(payload.tools)) {
    nextPayload.tools = sanitizeToolList(payload.tools);
  }
  if (Array.isArray(payload.input)) {
    let inputChanged = false;
    const nextInput = payload.input.map(item => {
      if (!isRecord(item)) return item;
      let itemChanged = false;
      const nextItem = { ...item };
      if (Array.isArray(item.tools)) {
        nextItem.tools = sanitizeToolList(item.tools);
        if (nextItem.tools !== item.tools) itemChanged = true;
      }
      if (Array.isArray(item.toolsAdded)) {
        nextItem.toolsAdded = sanitizeToolList(item.toolsAdded);
        if (nextItem.toolsAdded !== item.toolsAdded) itemChanged = true;
      }
      if (itemChanged) {
        inputChanged = true;
        changed = true;
      }
      return itemChanged ? nextItem : item;
    });
    if (inputChanged) nextPayload.input = nextInput;
  }
  return changed ? nextPayload : payload;
}
