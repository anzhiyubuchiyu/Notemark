/**
 * Notemark Pi 运行时使用的模型与凭据装配。
 *
 * 模型与鉴权统一交给 Pi 的 ModelRuntime 与 pi-ai provider；凭据每次请求都通过宿主回调解析，
 * 因此动态 key 立即生效，worker 不落盘任何凭据。
 */

import { ModelRuntime } from '@earendil-works/pi-coding-agent';
import { providerFor } from './protocols.mjs';

/**
 * 只服务宿主回调的内存凭据存储。
 *
 * 每次鉴权解析都会调用宿主拿到最新 key，`read` 是唯一读取路径。
 */
class HostCredentialStore {
  constructor(resolve) {
    this.resolve = resolve;
  }

  async read(providerId, options) {
    const key = await this.resolve(providerId, options?.signal);
    return key ? { type: 'api_key', key, providerId } : undefined;
  }

  async list() {
    return [];
  }

  async modify(_providerId, fn) {
    return fn(undefined);
  }

  async delete() { /* worker 不保存凭据，无需删除动作。 */ }
}

/**
 * 一个会话独立的模型运行时。
 *
 * 独立实例保证不同 conversation 的模型与凭据不会互相串用；`apply` 每次运行刷新模型定义。
 */
export class SessionModelRuntime {
  constructor(resolveCredential) {
    this.credentials = new HostCredentialStore(resolveCredential);
    this.runtime = undefined;
  }

  async ready() {
    if (!this.runtime) {
      this.runtime = await ModelRuntime.create({
        credentials: this.credentials,
        modelsPath: null,
        allowModelNetwork: false,
        refreshOnCreate: false,
      });
    }
    return this.runtime;
  }

  /** 注册并返回本次运行使用的 Pi 模型。 */
  async apply(config, request) {
    const runtime = await this.ready();
    const { api, providerId, baseUrl } = providerFor(config);
    const modelId = String(request.model || config.model || '').trim();
    if (!modelId) { throw new Error('缺少模型标识。'); }
    const model = {
      id: modelId,
      name: modelId,
      api,
      provider: providerId,
      baseUrl,
      // 推理能力取决于档位表是否启用，而不是「此刻是否选了具体档位」：
      // 关掉档位表才是真的不推理。声明为 false 时 pi-ai 不会夹思考预算，
      // 于是思考与正文共用 max_tokens，思考一长就把正文挤没。
      reasoning: config.reasoningEnabled !== false,
      // 宿主已把档位转换为 API 值。Pi 只接受显式声明的扩展档位，
      // 未声明时会在构造请求前把 xhigh 和 max 都降为 high。
      thinkingLevelMap: { xhigh: 'xhigh', max: 'max' },
      input: ['text', 'image'],
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
      contextWindow: Math.max(1, Number(config.contextBudget || 128000)),
      maxTokens: Math.max(1, Number(request.maxTokens || config.maxTokens || 8192)),
      // 显式使用 OpenAI 旧字段 max_tokens：网关/中间层普遍只认它，且本机
      // CodeArts 网关按 max_tokens 夹到模型输出上限；新字段
      // max_completion_tokens 会被原样透传并触发上游 001001005。
      //
      // 同时声明思考预算字段：pi-ai 会把档位预算写进该字段，并用
      // clampThinkingBudgetToAnswerRoom 保证至少留 1024 token 给正文，
      // 避免「思考吃光整个输出预算、一个字正文都没有」。
      //
      // supportsDeveloperRole 必须显式关掉：pi-ai 在 `model.reasoning` 为真时
      // 会把系统提示词的角色改成 `developer`（openai-completions.js 的
      // instructionRole），而本网关只接受 `system`。关掉后声明推理不会改变
      // 报文里的角色，只影响思考预算的夹取。
      ...(api === 'openai-completions'
        ? {
          compat: {
            maxTokensField: 'max_tokens',
            supportsDeveloperRole: false,
            supportsThinkingTokenBudget: true,
            thinkingTokenBudgetField: 'thinking_token_budget',
          },
        }
        : {}),
    };
    runtime.registerProvider(providerId, {
      name: config.providerName || 'Notemark',
      baseUrl,
      api,
      models: [model],
    });
    const registered = runtime.getModel(providerId, modelId);
    return registered ? { ...registered, maxTokens: model.maxTokens, contextWindow: model.contextWindow } : model;
  }

  async settle() {
    if (this.runtime) { await this.runtime.settleCredentialWrites(); }
  }
}
