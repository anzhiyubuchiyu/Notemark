/**
 * 宿主 provider 配置与 Pi provider 之间的映射。
 *
 * 所有协议统一注册到单一 provider，由 `api` 决定实际适配器；ChatGPT 授权使用
 * openai-codex-responses，凭据仍是宿主回调提供的访问令牌。
 */

export const PROVIDER_ID = 'notemark';

const API_BY_PROTOCOL = {
  'chat-completions': 'openai-completions',
  responses: 'openai-responses',
  messages: 'anthropic-messages',
};

const SUFFIX_BY_API = {
  'openai-completions': '/chat/completions',
  'openai-responses': '/responses',
  'anthropic-messages': '/messages',
  'openai-codex-responses': '/responses',
};

const DEFAULT_BASE_URL = {
  'openai-codex-responses': 'https://chatgpt.com/backend-api',
};

export function normalizeBaseUrl(baseUrl, api) {
  let value = String(baseUrl || '').trim().replace(/\/$/, '');
  const suffix = SUFFIX_BY_API[api];
  if (suffix && value.endsWith(suffix)) { value = value.slice(0, -suffix.length); }
  if (api === 'anthropic-messages' && value.endsWith('/v1')) { value = value.slice(0, -3); }
  return value;
}

/** 解析宿主配置为 Pi provider 注册信息。 */
export function providerFor(config) {
  const api = config.providerId === 'chatgpt'
    ? 'openai-codex-responses'
    : API_BY_PROTOCOL[config.protocol];
  if (!api) { throw new Error(`Unsupported AI protocol: ${config.protocol}`); }
  const baseUrl = normalizeBaseUrl(config.baseUrl || DEFAULT_BASE_URL[api] || '', api);
  return { api, providerId: PROVIDER_ID, baseUrl };
}

export function thinkingLevelOf(value) {
  return ['minimal', 'low', 'medium', 'high', 'xhigh', 'max'].includes(value) ? value : 'off';
}
