/**
 * Notemark IPC 消息与 Pi 消息之间的转换。
 *
 * Pi 侧消息类型来自 @earendil-works/pi-ai；宿主侧消息是 Dart 的 AssistantMessage 序列化结果。
 * 只有 adapter 边界需要这些转换，canonical 上下文由 Pi 的 SessionManager 维护。
 */

const emptyUsage = () => ({
  input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0,
  cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
});

export function textOf(message) {
  if (typeof message?.content === 'string') { return message.content; }
  if (!Array.isArray(message?.content)) { return ''; }
  return message.content.filter(block => block.type === 'text').map(block => block.text).join('');
}

export function thinkingOf(message) {
  if (!Array.isArray(message?.content)) { return ''; }
  return message.content.filter(block => block.type === 'thinking').map(block => block.thinking).join('');
}

export function imageBlocks(message) {
  if (!Array.isArray(message?.content)) { return []; }
  return message.content
    .filter(block => block.type === 'image')
    .map(block => ({ mimeType: block.mimeType, dataBase64: block.data }));
}

/**
 * 单次模型请求的用量。
 *
 * `cost` 保持嵌套结构，与宿主 Dart 侧的解析一致；顶层只给 token 计数。
 */
export function usageFields(usage) {
  const value = usage || emptyUsage();
  const cost = value.cost || {};
  return {
    input: Number(value.input || 0),
    output: Number(value.output || 0),
    cacheRead: Number(value.cacheRead || 0),
    cacheWrite: Number(value.cacheWrite || 0),
    totalTokens: Number(value.totalTokens || 0),
    cost: {
      input: Number(cost.input || 0),
      output: Number(cost.output || 0),
      cacheRead: Number(cost.cacheRead || 0),
      cacheWrite: Number(cost.cacheWrite || 0),
      total: Number(cost.total || 0),
    },
  };
}

/** Pi 消息 → 宿主消息。 */
export function fromPi(message) {
  if (message.role === 'system') {
    return { role: 'system', content: textOf(message), createdMs: message.timestamp };
  }
  if (message.role === 'user') {
    return {
      role: 'user', content: textOf(message), createdMs: message.timestamp,
      images: imageBlocks(message),
    };
  }
  if (message.role === 'toolResult') {
    return {
      role: 'tool', content: textOf(message), toolName: message.toolName, toolCallId: message.toolCallId,
      createdMs: message.timestamp, images: imageBlocks(message),
      providerMetadata: { isError: message.isError === true },
    };
  }
  const usage = message.usage || {};
  const cacheRead = Number(usage.cacheRead || 0);
  const cacheWrite = Number(usage.cacheWrite || 0);
  return {
    role: 'assistant', content: textOf(message), reasoning: thinkingOf(message), model: message.model,
    createdMs: message.timestamp,
    // 各供应商适配器把 usage.input 定义为“不含缓存”的输入 token；
    // 缓存读/写单独给出，供宿主计算真实上下文总量与缓存命中率。
    promptTokens: Number(usage.input || 0),
    completionTokens: Number(usage.output || 0),
    cachedTokens: cacheRead,
    cacheWriteTokens: cacheWrite,
    toolCalls: (Array.isArray(message.content) ? message.content : [])
      .filter(block => block.type === 'toolCall')
      .map(call => ({ id: call.id, name: call.name, arguments: JSON.stringify(call.arguments ?? {}) })),
    providerMetadata: { pi: message },
  };
}

/** 宿主历史消息 → Pi 消息，用于导入既有记录的首次种子。 */
export function toPi(message, model) {
  const timestamp = Number(message.createdMs || Date.now());
  if (message.role === 'system') {
    return { role: 'system', content: String(message.content ?? ''), timestamp };
  }
  if (message.role === 'user') {
    return {
      role: 'user',
      content: [
        { type: 'text', text: String(message.textForModel ?? message.content ?? '') },
        ...(Array.isArray(message.images) ? message.images : []).map(image => ({
          type: 'image', data: image.dataBase64, mimeType: image.mimeType,
        })),
      ],
      timestamp,
    };
  }
  if (message.role === 'tool') {
    return {
      role: 'toolResult', toolCallId: message.toolCallId, toolName: message.toolName,
      content: [
        { type: 'text', text: String(message.content ?? '') },
        ...(Array.isArray(message.images) ? message.images : []).map(image => ({
          type: 'image', data: image.dataBase64, mimeType: image.mimeType,
        })),
      ],
      isError: message.providerMetadata?.isError === true, timestamp,
    };
  }
  if (message.providerMetadata?.pi?.role === 'assistant') { return message.providerMetadata.pi; }
  return {
    role: 'assistant', api: model.api, provider: model.provider, model: message.model || model.id,
    content: [
      ...(message.reasoning ? [{ type: 'thinking', thinking: message.reasoning }] : []),
      ...(message.content ? [{ type: 'text', text: message.content }] : []),
      ...(Array.isArray(message.toolCalls) ? message.toolCalls : []).map(call => ({
        type: 'toolCall', id: call.id, name: call.name, arguments: safeJson(call.arguments),
      })),
    ],
    usage: emptyUsage(), stopReason: (Array.isArray(message.toolCalls) && message.toolCalls.length) ? 'toolUse' : 'stop',
    timestamp,
  };
}

function safeJson(value) {
  if (value && typeof value === 'object') { return value; }
  try { return JSON.parse(String(value || '{}')); } catch (_) { return {}; }
}

/** 宿主工具返回值 → Pi 工具结果。 */
export function toolResultOf(raw, isError = false) {
  let text = String(raw ?? '');
  let extra = [];
  try {
    const parsed = JSON.parse(text);
    // 入模图片走宿主专用通道键：业务 JSON 里同名键不会被误当作图片。
    if (Array.isArray(parsed.__notemark_tool_images__)) {
      extra = parsed.__notemark_tool_images__.slice(0, 8)
        .filter(image => typeof image?.dataBase64 === 'string'
          && ['image/png', 'image/jpeg', 'image/gif', 'image/webp'].includes(image.mimeType));
      delete parsed.__notemark_tool_images__;
      text = JSON.stringify(parsed);
    }
  } catch (_) { /* 非 JSON 工具输出原样返回。 */ }
  return {
    content: [
      { type: 'text', text },
      ...extra.map(image => ({ type: 'image', data: image.dataBase64, mimeType: image.mimeType })),
    ],
    details: null,
    isError,
  };
}
