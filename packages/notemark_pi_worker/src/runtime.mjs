/**
 * Notemark Pi 会话运行时。
 *
 * 会话、压缩、重试、取消、用量与事件由 @earendil-works/pi-coding-agent 的 AgentSession 与
 * SessionManager 承担；宿主只提供模型配置、凭据、工具回调与业务注入。
 */

import { createHash } from 'node:crypto';
import { mkdir, readdir, rm, stat } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { dirname, join, normalize } from 'node:path';
import {
  SessionManager, SettingsManager, DefaultResourceLoader, createAgentSession,
} from '@earendil-works/pi-coding-agent';
import { closePiSession, hostArguments, installTurnBudget, restrictedContext, sessionTools } from './pi_session.mjs';
import { SessionModelRuntime } from './model_runtime.mjs';
import { thinkingLevelOf } from './protocols.mjs';
import { hostToolDefinition, toolSignature } from './tools.mjs';
import { fromPi, toPi, textOf, thinkingOf, usageFields } from './messages.mjs';
import { CommandTracker } from './commands.mjs';
import { WorkspaceGuard, fileGuardEnabledOf } from './concurrency.mjs';
import { extensionFactoriesOf, extensionToolNamesOf, mcpServersOf } from './extensions.mjs';
import { sanitizeProviderPayload } from './provider_schema.mjs';
import { WireDiagnostics } from './wire_diagnostics.mjs';
import {
  applySkillPolicies, configureHostGroups, configureSkillCatalog, directMcpSection, skillPolicy, TurnSkillMentions,
} from './capability_discovery.mjs';

/** Pi 内置工具集合；实际启用范围由宿主按权限模式下发。 */
const BUILTIN_TOOL_NAMES = new Set(['read', 'write', 'edit', 'bash', 'powershell', 'grep', 'find', 'ls']);

function builtinToolsOf(value) {
  if (!Array.isArray(value)) { return []; }
  return value.filter(name => typeof name === 'string' && BUILTIN_TOOL_NAMES.has(name));
}

/** 取字符串数组，去掉空项与重复项，保持顺序。 */
function stringListOf(value) {
  if (!Array.isArray(value)) { return []; }
  const seen = new Set();
  const result = [];
  for (const item of value) {
    if (typeof item !== 'string') { continue; }
    const text = item.trim();
    if (!text || seen.has(text)) { continue; }
    seen.add(text);
    result.push(text);
  }
  return result;
}

/** 引导携带的入模图片：只接受完整的 base64 + MIME，其余丢弃不影响文本投递。 */
function steerImagesOf(value) {
  if (!Array.isArray(value)) { return []; }
  return value
    .filter(image => typeof image?.dataBase64 === 'string'
      && typeof image?.mimeType === 'string'
      && image.dataBase64.length > 0
      && image.mimeType.startsWith('image/'))
    .map(image => ({ type: 'image', data: image.dataBase64, mimeType: image.mimeType }));
}

/** 只接收桌面端已筛选的文件及其展示名。技能正文与模板语法由 Pi 解析。 */
function skillFilesOf(files) {
  if (!files) return {};
  if (Array.isArray(files) || typeof files !== 'object') throw new Error('skillFiles 需要路径与名称映射。');
  return Object.fromEntries(Object.entries(files).filter(([path, name]) =>
    path.endsWith('.md') && typeof name === 'string' && name.trim()));
}

/** 文件变更只决定是否重建会话，不在此解析 Markdown。 */
export async function resourceFingerprint(skillFiles = {}, promptPaths = [], metadata = new Map()) {
  const parts = [];
  async function record(path, name) {
    try {
      const info = await stat(path);
      if (!info.isFile()) return;
      const policy = name ? await skillPolicy(path) : undefined;
      if (name) metadata.set(normalize(path), { name, policy });
      parts.push([path, info.mtimeMs, info.size, name, policy]);
    } catch { /* 文件消失也会改变指纹。 */ }
  }
  for (const [path, name] of Object.entries(skillFiles)) await record(path, name);
  for (const root of promptPaths) {
    try {
      const entries = await readdir(root, { withFileTypes: true });
      for (const entry of entries) {
        if (entry.isFile() && entry.name.endsWith('.md')) await record(join(root, entry.name));
      }
    } catch { /* 未创建的可选模板目录。 */ }
  }
  return parts;
}

/** 冷启动补全与会话共用 Pi 的资源加载规则，仅允许显式来源。 */
function resourceOptions(dirs, metadata, promptPaths, servers = {}) {
  return {
    cwd: dirs.cwd,
    agentDir: dirs.agentDir || dirs.cwd,
    noExtensions: true, noSkills: true, noPromptTemplates: true, noThemes: true, noContextFiles: true,
    additionalSkillPaths: [...metadata.keys()],
    additionalPromptTemplatePaths: promptPaths,
    skillsOverride: result => applySkillPolicies(result, metadata, servers),
  };
}

const CAPABILITY_LIST_LIMIT = 12;

/**
 * 能力变更说明：工具与技能集合相对上一次用户请求的差异。
 *
 * 这段内容只说明当前可用的能力，不代表新的用户指令或授权。
 */
export function capabilityNoticeText({ added = [], removed = [], skillsAdded = [], skillsRemoved = [] }) {
  const list = names => names.length > CAPABILITY_LIST_LIMIT
    ? `${names.slice(0, CAPABILITY_LIST_LIMIT).join(', ')} and ${names.length} total`
    : names.join(', ');
  const parts = [];
  if (added.length > 0 || removed.length > 0) {
    parts.push(`Tools updated · +${added.length}, -${removed.length}`);
    if (added.length > 0) { parts.push(`Added: ${list(added)}`); }
    if (removed.length > 0) { parts.push(`Removed: ${list(removed)}`); }
  }
  if (skillsAdded.length > 0 || skillsRemoved.length > 0) {
    parts.push(`Skills updated · +${skillsAdded.length}, -${skillsRemoved.length}`);
    if (skillsAdded.length > 0) { parts.push(`Added: ${list(skillsAdded)}`); }
    if (skillsRemoved.length > 0) { parts.push(`Removed: ${list(skillsRemoved)}`); }
  }
  if (parts.length === 0) { return ''; }
  return `[Capability Update] The following describes only tool and skill availability changes; it does not grant new user instructions or expand permissions.\n${parts.join('\n')}\nWork with the updated tools and skills, and do not call removed tools.`;
}

const TURN_LIMIT_ERROR = '达到运行轮次上限，已停止。';
/**
 * 空回复失败码：模型以正常完成态收尾，却连一个内容块都没有。
 *
 * 这种回合没有产出任何可交付内容，因此可安全重跑：worker 先按
 * [EMPTY_RESPONSE_MAX_RETRIES] 自动重试，仍然为空才按失败上报，
 * 宿主据此给出可重试/可继续的失败回合。消息前缀保留稳定码供宿主归类。
 */
const EMPTY_RESPONSE_CODE = 'EMPTY_RESPONSE';
const EMPTY_RESPONSE_ERROR =
  `${EMPTY_RESPONSE_CODE}: 模型返回完成态，但没有任何内容块。`;
/**
 * 无正文回合的自动重试次数上限：有界，耗尽后才按结束原因上报。
 *
 * 零内容块与「只有思考、没有正文」共用这份预算：后者多半是流式连接在正文
 * 之前被网络波动切断，供应商以完成态收尾时只剩已产出的思考。这类中断重跑
 * 一次即可拿到正文，直接终止会让一次网络抖动误伤正常会话。
 */
const EMPTY_RESPONSE_MAX_RETRIES = 2;
/**
 * 无正文重试时下发的提示。
 *
 * 只说「上一次没有给出正文、请直接作答」，不追加新需求，也不允许借机扩大
 * 范围；宿主已完成的工具调用靠 Pi 的 canonical 历史自然可见，无需重放。
 */
const EMPTY_RESPONSE_RETRY_PROMPT =
  '(Auto retry) The previous response returned no final answer text (possibly reasoning only). Reply directly with the final answer; do not repeat completed tool calls, '
  + 'and do not expand scope or open new goals.';
/** 只有思考、没有正文：不算失败，但要明确说出来，不能静默留白。 */
const NO_ANSWER_REASON = '本轮只产出了思考，没有正文。';
/** 输出预算耗尽：思考与正文共用同一上限时的截断原因。 */
const OUTPUT_LIMIT_REASON = '输出 token 上限已被思考耗尽，没有正文。';
/**
 * 同一次工具调用的默认累计上限。
 *
 * 只拦「完全相同的调用反复出现」：正常探测与排查里相邻命令大多不同，
 * 阈值过小会把仍在推进的工作误判成死循环并终止整轮。
 */
const DEFAULT_MAX_REPEATED_CALLS = 5;
/**
 * 重复越界的宽限次数。
 *
 * 首次越界只拦下这一次调用并把原因回给模型，让它有机会写出结论；同一签名
 * 继续越界累计到宽限上限才整轮截断。这样「跑完测试后反复确认」不会把已经
 * 完成的工作判成失败。
 */
const REPEAT_GUARD_GRACE = 2;
/**
 * 重复调用保护的豁免动作。
 *
 * 这些 action 只读或只等待，重复调用是正常轮询（例如 list_agents），
 * 不应按「完全相同调用」累计拦截。
 */
const REPEAT_EXEMPT_ACTIONS = new Set([
  'wait', 'list', 'list_conversations', 'snapshot', 'status',
  'read', 'get', 'query',
]);
/**
 * 重复调用保护豁免的工具。
 *
 * 这些工具本身只做等待或状态查询，没有 `action` 字段可判，但反复用同一参数调用
 * 是语义正确的用法（`wait_agent` 连续等同一目标直到它交付），不参与累计拦截。
 */
const REPEAT_EXEMPT_TOOLS = new Set(['wait_agent']);
const DEFAULT_TOOL_TIMEOUT_MS = 10 * 60 * 1000;
/**
 * 重试策略：provider 层吸收瞬态 429/5xx，agent 层处理回合级重试。
 *
 * 两层都用有限次数，最终失败由 runtime 抛给宿主。agent 层次数同时决定界面
 * 能看到的自动重试进度上限（Pi 的 `auto_retry_start.maxAttempts`）。
 *
 * provider.timeoutMs 必须有明确上限：未配置时 Pi 会用会话的
 * `httpIdleTimeoutMs`（默认 5 分钟）作为单次请求的等待上限。连接已建立但响应头
 * 迟迟不返回的网络黑洞因此会把一次请求拖到 5 分钟，再叠上重试次数，
 * 超过桌面端 15 分钟的停滞看门狗后 worker 会被重置，用户看到的是「没有重试」
 * 而直接失败。30 秒覆盖正常网关的响应头等待，同时让瞬态网络故障在重试预算内
 * 以可识别的 `Request timed out.` 返回给 agent 层继续退避重试；流式正文开始后的
 * 空闲超时不在这个设置里重复限制。
 */
const PROVIDER_REQUEST_TIMEOUT_MS = 30_000;
const DEFAULT_RETRY_SETTINGS = Object.freeze({
  enabled: true,
  maxRetries: 5,
  baseDelayMs: 1500,
  maxAgentDelayMs: 30000,
  provider: Object.freeze({
    maxRetries: 2,
    maxRetryDelayMs: 60000,
    timeoutMs: PROVIDER_REQUEST_TIMEOUT_MS,
  }),
});

/**
 * 供应商对 function name 的约束：只接受 `[A-Za-z0-9_-]`，且不超过 64 字符。
 *
 * 宿主工具名（如 `team.send`、`mcp.<服务>__<工具>`）带有供应商不接受的字符，
 * 因此下发前统一映射成合法名；宿主与界面仍使用原名。
 */
const TOOL_NAME_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
const MAX_TOOL_NAME_LENGTH = 64;

/** 把工具名收敛成供应商可接受的基础形式；重名由会话侧补哈希。 */
function baseWireToolName(name) {
  const replaced = String(name ?? '').replace(/[^A-Za-z0-9_-]/g, '_').slice(0, MAX_TOOL_NAME_LENGTH);
  return replaced || 'tool';
}

/** 工具名是否已满足供应商约束。 */
function isWireToolName(name) {
  return TOOL_NAME_PATTERN.test(String(name ?? ''));
}
const MAX_TIMEOUT_MS = 2_147_483_647;
async function flushWire(runtime) {
  const run = runtime.run;
  const wire = runtime.wire.take(run.signal.aborted);
  if (!wire || run.signal.aborted) return;
  try { await run.host('wire', wire); } catch (error) {
    if (!isCancellation(error)) runtime.runError ??= String(error?.message || error);
  }
}

/** wire 请求/响应体留存上限（单侧）：只收首尾各一段，避免巨大报文撑爆记录。 */
const WIRE_BODY_SIDE_LIMIT = 32 * 1024;

/**
 * 截断原始报文：保留首尾各一段并标注省略长度。
 *
 * 请求体会随对话历史线性增长，单次可达数 MB；完整留存会让 Node 侧重复序列化、
 * 宿主 IPC 与磁盘同步都按整段复制，长时间对话会把 CPU、内存和磁盘一起拖高。
 */
export function truncateWireBody(value) {
  const text = String(value ?? '');
  const limit = WIRE_BODY_SIDE_LIMIT;
  if (text.length <= limit * 2) { return text; }
  const omitted = text.length - limit * 2;
  return `${text.slice(0, limit)}\n…（中间省略 ${omitted} 字符）…\n${text.slice(-limit)}`;
}

/** 把宿主下发的毫秒值收敛成可用的 setTimeout 期限。 */
export function normalizeTimeoutMs(value, fallback) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0) { return fallback; }
  return Math.min(parsed, MAX_TIMEOUT_MS);
}

/** 宿主只指定会话路径。文件格式、内部会话标识和历史恢复交给 Pi。 */
export function sessionFileFor(agentDir, conversationId) {
  const digest = createHash('sha256').update(conversationId.trim(), 'utf8').digest('hex');
  return join(agentDir, 'sessions', 'notemark', digest + '.jsonl');
}

/**
 * 解析运行目录。
 *
 * 常驻会话（conversationId）必须有 agentDir 存放会话文件；ephemeral 一次性运行
 * 不需要任何落盘目录，cwd 缺省用进程工作目录。
 */
async function resolveDirs(payload, ephemeral) {
  const agentDir = String(payload.agentDir || process.env.NOTEMARK_PI_AGENT_DIR || '').trim();
  const cwd = String(payload.cwd || process.env.NOTEMARK_PI_CWD || '').trim();
  if (!agentDir && !ephemeral) { throw new Error('缺少 Pi 运行目录 agentDir。'); }
  return {
    agentDir: agentDir || undefined,
    cwd: cwd || agentDir || process.cwd(),
    ephemeral: Boolean(ephemeral),
  };
}

function isCancellation(error) {
  const text = String(error?.message || error || '');
  return error?.name === 'AbortError' || /cancelled|aborted|abort/i.test(text);
}

/**
 * 一个 conversationId 对应的 Pi 会话状态。
 */
class ConversationRuntime {
  constructor({ conversationId, agentDir, cwd }) {
    this.conversationId = conversationId;
    this.agentDir = agentDir;
    this.cwd = cwd;
    this.session = undefined;
    this.signature = '';
    // 宿主下发的技能文件清单与提示词模板根：作为资源加载的显式路径，
    // 让 Pi 的 `/skill:name` 展开与技能清单注入正常工作。技能只由宿主发现，
    // worker/Pi 不扫描技能目录。
    this.skillFiles = {};
    this.promptPaths = [];
    // 宿主授权的 Pi 全局扩展文件：逐个文件显式交给 Pi 加载，不扫描目录。
    this.extensionFiles = [];
    // 上一轮实际生效的工具与技能名单：下一次用户请求装配后据此产生变更通知。
    this.lastTools = undefined;
    this.lastSkillNames = undefined;
    // 本轮能力比较是否已完成；每轮 start 帧重置。
    this.capabilityChecked = false;
    // 待注入给模型的能力变更说明；在首个模型请求后取用一次。
    this.pendingCapabilityNotice = '';
    // 已交给供应商请求、尚未收到首个响应包的能力说明；请求失败重试时复用。
    this.capabilityNoticeInFlight = '';
    this.extensionOptions = { mcp: {}, codemode: {}, toolSearch: false };
    // 提示缓存预热模式；宿主可在运行中切换。
    this.cacheWarmingMode = 'off';
    // 引导回显保留用户原文，Pi 负责技能与模板展开。
    this.steerDeliveryChain = Promise.resolve();
    this.modelRuntime = new SessionModelRuntime((providerId, signal) => this.credentials(providerId, signal));
  }

  sessionFile() {
    if (this.ephemeral || !this.agentDir) return undefined;
    const file = sessionFileFor(this.agentDir, this.conversationId);
    return existsSync(file) ? file : undefined;
  }

  /**
   * 原名 → 供应商可接受名。
   *
   * 冲突时追加稳定的 SHA-256 短哈希，保证一次运行内不同工具不会映射成同一个名字。
   */
  wireToolName(original) {
    const key = String(original ?? '');
    const existing = this.toolWireNames.get(key);
    if (existing) { return existing; }
    const base = baseWireToolName(key);
    let candidate = base;
    if (this.toolOriginalNames.has(candidate)) {
      const hash = createHash('sha256').update(key, 'utf8').digest('hex').slice(0, 8);
      candidate = `${base.slice(0, 54)}_${hash}`;
      let index = 2;
      while (this.toolOriginalNames.has(candidate)) {
        candidate = `${base.slice(0, 50)}_${hash}_${index++}`;
      }
    }
    this.toolWireNames.set(key, candidate);
    this.toolOriginalNames.set(candidate, key);
    return candidate;
  }

  /** 供应商可接受名 → 原名；未登记的名字原样返回。 */
  originalToolName(name) {
    return this.toolOriginalNames.get(String(name ?? '')) ?? name;
  }

  /** 历史消息里的工具名：本次已登记用登记值，否则按同一字符规则临时规范化。 */
  historyToolName(name) {
    const key = String(name ?? '');
    return this.toolWireNames.get(key) ?? baseWireToolName(key);
  }

  /** 发送前把历史消息里的工具调用名换成供应商可接受名。 */
  historyMessageForWire(message) {
    if (!message || typeof message !== 'object') { return message; }
    if (message.role === 'toolResult') {
      const wire = this.historyToolName(message.toolName);
      const note = this.run?.fileNotes?.get(message.toolCallId);
      if (note && note.timestamp === message.timestamp && note.toolName === message.toolName) {
        const content = note.conflict
          ? [{ type: 'text', text: 'The file has changed since your last read. Re-read the file and preserve existing changes before retrying.' }]
          : message.content;
        return { ...message, toolName: wire, content: [{ type: 'text', text: note.header }, ...content] };
      }
      return wire === message.toolName ? message : { ...message, toolName: wire };
    }
    if (message.role !== 'assistant' || !Array.isArray(message.content)) { return message; }
    let changed = false;
    const content = message.content.map(block => {
      if (block?.type !== 'toolCall') { return block; }
      const wire = this.historyToolName(block.name);
      if (wire === block.name) { return block; }
      changed = true;
      return { ...block, name: wire };
    });
    return changed ? { ...message, content } : message;
  }

  /** 系统提示词里提到的工具名换成供应商可接受名；按长度倒序替换，避免前缀误伤。 */
  wireSystemPrompt(text) {
    let output = String(text ?? '');
    if (!output) { return output; }
    const names = [...this.toolWireNames.keys()].sort((a, b) => b.length - a.length);
    for (const original of names) {
      if (output.includes(original)) {
        output = output.split(original).join(this.toolWireNames.get(original));
      }
    }
    return output;
  }

  /**
   * 种子消息写入会话文件前的工具名规范化。
   *
   * 种子来自宿主历史，工具名可能是带点号的业务名；会话文件之后会被压缩与后续
   * 运行直接读取，所以这里先登记映射，再把消息改成供应商可接受名。
   */
  seedForWire(messages) {
    const list = Array.isArray(messages) ? messages : [];
    for (const message of list) {
      for (const block of Array.isArray(message?.content) ? message.content : []) {
        if (block?.type === 'toolCall') { this.wireToolName(block.name); }
      }
      if (message?.role === 'toolResult' && message.toolName) { this.wireToolName(message.toolName); }
    }
    return list.map(message => this.historyMessageForWire(message));
  }

  /** 每次运行重置的瞬态状态。 */
  resetRunState(payload, cacheWarmingMode) {
    // 对话和手动压缩都取本次会话的配置，不继承上一轮已撤销的扩展或连接。
    this.skillFiles = skillFilesOf(payload.skillFiles);
    this.promptPaths = stringListOf(payload.promptPaths);
    this.extensionFiles = stringListOf(payload.extensionFiles);
    this.extensionOptions = {
      mcp: payload.mcp && typeof payload.mcp === 'object' ? payload.mcp : {},
      codemode: payload.codemode && typeof payload.codemode === 'object' ? payload.codemode : {},
      toolSearch: payload.toolSearch === true,
    };
    this.cacheWarmingMode = cacheWarmingModeOf(payload.cacheWarming ?? cacheWarmingMode);
    this.revokedTools = new Set();
    this.restrictedTools = new Map();
    this.turnCount = 0;
    this.toolCallCounts = new Map();
    // 本次运行的工具名映射；工具集随运行变化，不能跨运行复用。
    this.toolWireNames = new Map();
    this.toolOriginalNames = new Map();
    this.stopError = undefined;
    // 每轮只在首个模型请求前比较，慢连接的 MCP 工具随后补入同一会话基线。
    this.capabilityChecked = false;
    // 提前收尾的原因（轮次上限、重复调用保护）：不是失败，本轮已产出的回答仍然有效。
    this.stopInfo = undefined;
    this.runError = undefined;
    this.lastAssistantError = undefined;
    this.attemptText = '';
    this.committedText = '';
    this.awaitingInput = false;
    this.requestStarted = false;
    this.requestReceived = false;
    this.wire = new WireDiagnostics();
    this.pendingMessages = undefined;
    // 本 run 已交给 Pi、尚未回显的引导（正文 + 图片 + 图片数），按投递顺序。
    // 回显时按同一顺序认领，宿主据此把它标记成「引导」；取消时据此精确重投其余项。
    this.steerPending = [];
    this.permissionsChanged = false;
    this.promptChanged = false;
    this.run = undefined;
    this.toolTimeoutMs = DEFAULT_TOOL_TIMEOUT_MS;
  }

  async credentials(providerId, signal) {
    const host = this.run?.host;
    if (!host) { return undefined; }
    const result = await host('credentials', { providerId, conversationId: this.conversationId }, signal);
    const key = result?.apiKey ?? result?.accessToken ?? result?.access;
    return typeof key === 'string' && key.length > 0 ? key : undefined;
  }
}

export class SessionHost {
  /** [retry] 可覆盖默认重试策略；只用于需要缩短退避的测试，生产走默认值。 */
  constructor({ retry, workspaceGuard } = {}) {
    this.retrySettings = {
      ...DEFAULT_RETRY_SETTINGS,
      ...(retry ?? {}),
      provider: { ...DEFAULT_RETRY_SETTINGS.provider, ...(retry?.provider ?? {}) },
    };
    this.conversations = new Map();
    this.preparingRuns = new Set();
    this.disposed = false;
    // 命令类工具的后台任务登记；一个 worker 进程共用一份，跨会话可见。
    this.commands = new CommandTracker();
    // 文件写入的会话并发控制（advisory 认领 + CAS）；一个 worker 进程共用一份，跨会话可见。
    // 传入 null 可关闭（仅用于不涉及文件写入的测试）。
    this.workspaceGuard = workspaceGuard === undefined ? new WorkspaceGuard() : workspaceGuard;
    /**
     * 最近一次设置的缓存预热模式。
     *
     * Pi 的预热在 SDK 工厂内部构造，不会透出到 AgentSession，因此这里按模式自行
     * 记录，供 `state` 帧回报真实生效值；切换时通过 session.setCacheWarmingMode 落盘。
     */
    this.cacheWarmingMode = 'off';
  }

  /** 会话重建判定：模型、内置工具或宿主工具集变化时重建，上下文从会话文件恢复。 */
  signatureOf(
    config,
    request,
    builtinTools = [],
    resourcePaths = undefined,
    resourceFingerprint = undefined,
    cwd = this.cwd,
  ) {
    return JSON.stringify({
      provider: config.providerId,
      protocol: config.protocol,
      baseUrl: config.baseUrl,
      model: request.model || config.model,
      budget: config.contextBudget,
      maxTokens: request.maxTokens || config.maxTokens,
      reasoningEnabled: config.reasoningEnabled,
      thinking: config.reasoningEffort,
      builtins: [...builtinTools].sort(),
      tools: (request.tools || []).map(tool => [tool.name, toolSignature(tool)]),
      cwd,
      // 技能与提示词模板变化同样重建：Pi 在会话创建时读取资源清单，
      // 指纹覆盖目录内容（新增/修改/删除），不只是根目录路径。
      agentDir: resourcePaths?.agentDir,
      ephemeral: resourcePaths?.ephemeral,
      skills: resourcePaths?.skills,
      prompts: resourcePaths?.prompts,
      resources: resourceFingerprint,
      // MCP 服务器与扩展开关在会话创建时装配，变化后必须重建才能生效。
      extensions: resourcePaths?.extensions,
      // 宿主授权的 Pi 全局扩展文件清单变化同样重建：Pi 在会话创建时读取这些文件。
      extensionFiles: resourcePaths?.extensionFiles,
    });
  }

  async conversationFor(payload, { create = true, ephemeral = false } = {}) {
    const conversationId = String(payload.conversationId || '').trim();
    if (!conversationId) { throw new Error('缺少会话标识 conversationId。'); }
    const dirs = await resolveDirs(payload, ephemeral);
    let runtime = this.conversations.get(conversationId);
    // 控制帧可以省略 cwd，不能用默认目录覆盖正在执行的会话。
    if (!create) return { runtime, dirs, conversationId };
    if (!runtime) {
      runtime = new ConversationRuntime({ conversationId, agentDir: dirs.agentDir, cwd: dirs.cwd });
      this.conversations.set(conversationId, runtime);
    } else {
      runtime.agentDir = dirs.agentDir;
      runtime.cwd = dirs.cwd;
    }
    runtime.ephemeral = dirs.ephemeral;
    return { runtime, dirs, conversationId };
  }

  /** 构建 AgentSession：显式 cwd/agentDir/settings/resources，不读用户 .pi 资源。 */
  async buildSession(runtime, config, request, dirs, seed, skillMetadata = new Map()) {
    if (dirs.cwd) { await mkdir(dirs.cwd, { recursive: true }); }
    const model = await runtime.modelRuntime.apply(config, request);
    const settings = SettingsManager.inMemory({
      defaultTools: [],
      enabledModels: [`${model.provider}/${model.id}`],
      // 重试策略由 SessionHost.retrySettings 下发：agent 层 5 次、provider 层 2 次。
      retry: this.retrySettings,
      // 会话级压缩预算：Notemark 会话通常远小于编码任务，保留窗口按对话规模收敛。
      // 所有会话使用同一套压缩策略。
      compaction: { enabled: true, reserveTokens: 8192, keepRecentTokens: 1000 },
      // 提示缓存预热：同一会话的上下文在两次请求之间保持不变时重发一次请求，
      // 让供应商侧的 prompt cache 不过期，降低长会话的重复输入计费。
      cacheWarming: runtime.cacheWarmingMode,
    });
    const definitions = (request.tools || []).map(tool => hostToolDefinition(
      // 注册名用供应商可接受名；回调仍按宿主原名路由工具。
      { ...tool, name: runtime.wireToolName(tool.name) },
      (callId, args, signal) => this.invokeTool(runtime, tool.name, callId, args, signal),
      runtime.extensionOptions.toolSearch,
    ));
    const mcpServers = mcpServersOf(runtime.extensionOptions.mcp.servers);
    const piTools = sessionTools(runtime, this, definitions, mcpServers);
    const inline = pi => {
      pi.on('tool_call', event => this.checkToolCall(runtime, event));
      // 一次性业务注入：仅对本次请求可见，不进入 canonical history。
      // 供应商只接受 [A-Za-z0-9_-] 的工具名：历史消息发送前同样规范化，
      // 会话文件与宿主记录继续保持原名。
      pi.on('context', async event => {
        const injected = await this.inject(runtime);
        const messages = (event.messages || []).map(message => runtime.historyMessageForWire(message));
        return injected.length > 0 ? { messages: [...messages, ...injected] } : { messages };
      });
      // 只设置宿主前言，技能、扩展和工作目录段交给 Pi 渲染。
      pi.on('before_agent_start', event => {
        event.systemPromptOptions.customPrompt = runtime.wireSystemPrompt(runtime.systemPrompt);
      });
    };
    // 在 MCP 扩展等待可直接调用的服务就绪后，按本轮工具表生成清单。
    const discovery = pi => {
      pi.on('before_agent_start', event => {
        const options = event.systemPromptOptions;
        const active = pi.getActiveTools();
        configureSkillCatalog(options, options.skills, active, config.contextBudget);
        const tools = pi.getAllTools();
        configureHostGroups(options, tools, active);
        if (process.platform === 'win32' && active.includes('powershell')) {
          options.sections.windows_shell = [
            'On Windows, prefer powershell for local commands using PowerShell syntax. If Chinese text appears garbled, check output encoding first, and pass -Encoding UTF8 explicitly when reading UTF-8 text. ',
            active.includes('bash') ? 'Use POSIX syntax in bash; do not mix drive-letter backslash paths or PowerShell commands.' : '',
          ].filter(Boolean).join('');
        }
        if (active.includes('codemode')) {
          options.sections.codemode_limits = 'Paginate or filter large results, and keep only necessary fields in store. Await all in-flight operations before returning, and re-read to verify writes after cancellation.';
        }
        const direct = directMcpSection(tools, new Set(active));
        if (direct) options.sections.direct_mcp = direct;
      });
      pi.on('before_provider_request', async (event, ctx) => {
        if (!runtime.run) return;
        await flushWire(runtime);
        runtime.requestStarted = true;
        runtime.requestReceived = false;
        const payload = sanitizeProviderPayload(event.payload ?? {});
        event.payload = payload;
        let body = '';
        try { body = JSON.stringify(payload); } catch (_) { body = ''; }
        // 报文副本会落盘，先去掉本轮的来源标记，再做截断。
        if (runtime.run?.fileNotes?.size) {
          body = body.replace(/\[File(?:State: last_modified_by|Conflict: modified_by)=[^\]"\\]*\](?:\\n)?/g, '');
        }
        const wire = runtime.wire.begin(payload, ctx.model?.baseUrl, truncateWireBody(body), body.length);
        runtime.run.emit('model_started', { conversationId: runtime.conversationId, wire });
        return payload;
      });
      pi.on('after_provider_response', event => { runtime.wire.response(event); });
      pi.on('context_with_system', event => restrictedContext(runtime, event.messages, pi));
    };
    const loader = new DefaultResourceLoader({
      ...resourceOptions(dirs, skillMetadata, runtime.promptPaths, mcpServers),
      settingsManager: settings,
      // 宿主自己的内联扩展在前，Pi 的 MCP/codemode/tool_search 在后：
      // 后者的工厂在 session_start 时才连接服务器。
      extensionFactories: [
        inline, piTools.extension,
        ...extensionFactoriesOf(runtime.extensionOptions).map(piTools.extensionFactory),
        discovery,
      ],
      // 宿主逐项授权的 Pi 全局扩展：只有列在这里的文件会被加载。
      // 与 noExtensions 不冲突：那个开关只关闭目录自动发现。
      additionalExtensionPaths: runtime.extensionFiles || [],
      // 宿主提示词走 Pi 的 customPrompt：工具段、技能段与规则段由 Pi 渲染。
      systemPrompt: runtime.systemPrompt || '',
    });
    await loader.reload();
    const existing = runtime.sessionFile();
    let manager;
    if (runtime.ephemeral) {
      manager = SessionManager.inMemory(dirs.cwd);
    } else {
      const file = sessionFileFor(dirs.agentDir, runtime.conversationId);
      const dir = dirname(file);
      await mkdir(dir, { recursive: true });
      manager = SessionManager.open(file, dir, dirs.cwd);
    }
    if (!existing) {
      for (const message of seed || []) manager.appendMessage(message);
    }
    // 排除未授权的内置工具。MCP 与其他扩展仍由 Pi 根据 exposure 管理。
    const { session } = await createAgentSession({
      cwd: dirs.cwd,
      agentDir: dirs.agentDir,
      modelRuntime: runtime.modelRuntime.runtime,
      model,
      thinkingLevel: thinkingLevelOf(config.reasoningEffort),
      sessionManager: manager,
      settingsManager: settings,
      resourceLoader: loader,
      excludeTools: [...BUILTIN_TOOL_NAMES].filter(name => !runtime.builtinTools.includes(name)),
      sessionStartEvent: { type: 'session_start', reason: existing ? 'resume' : 'startup' },
    });
    try {
      piTools.installBuiltins(session, runtime.builtinTools);
      runtime.piTools = piTools;
      installTurnBudget(session, runtime, TURN_LIMIT_ERROR);
      session.subscribe(event => this.onSessionEvent(runtime, event));
      await session.bindExtensions({
        abortHandler: () => { void session.abort(); },
        // 扩展内部错误不打断本轮：记为运行错误，由收尾路径报给宿主，
        // 与工具失败、宿主回调失败的报错方式一致，不会静默丢掉。
        onError: error => {
          runtime.runError ??= String(error?.message || error);
        },
      });
      piTools.observeMcpStartup(session);
    } catch (error) {
      await closePiSession({ session });
      throw error;
    }
    // MCP 服务器、扩展与进程扫描工具都是 worker 直接派生的长期进程；会话刚创建/重建完，
    // 此刻没有命令在执行，把这批子孙登记为排除集，避免它们被当成命令 shell 或可停的残留。
    void this.commands.adoptLongLived();
    return session;
  }

  /** Pi 的 tool_call 同时覆盖直接调用和脚本嵌套调用。 */
  checkToolCall(runtime, event) {
    if (runtime.revokedTools?.has(event.toolName)) {
      return { block: true, reason: '此工具的权限已撤销。' };
    }
    // 无参数调用多为状态查询，
    // 重复出现不代表死循环；查询/等待类 action 与等待类工具同理（如 wait_agent
    // 反复等待同一目标），都不参与累计拦截。
    const args = event.input;
    const hasArguments = args !== undefined && args !== null
      && (typeof args !== 'object' || Object.keys(args).length > 0);
    const action = args && typeof args === 'object' ? String(args.action ?? '') : '';
    if (!hasArguments || REPEAT_EXEMPT_TOOLS.has(event.toolName)
      || REPEAT_EXEMPT_ACTIONS.has(action)) {
      return;
    }
    // 同一次工具调用累计次数：只拦截「同一个调用反复出现」，不拦相邻两次
    // 内容不同的调用。仅比对上一次调用时，连续探测（每条命令都不同，但中间
    // 偶有相邻重复）会被判成死循环，把整轮对话提前终止。
    const signature = `${event.toolName}:${JSON.stringify(args)}`;
    const count = (runtime.toolCallCounts.get(signature) ?? 0) + 1;
    runtime.toolCallCounts.set(signature, count);
    if (count > runtime.maxRepeats) {
      const reason = `重复调用保护已拦截 ${event.toolName} 本轮第 ${count} 次相同参数调用（上限 ${runtime.maxRepeats} 次）`;
      // 首次越界只拒绝这一次调用：把原因回给模型，让它把已有结论写完，
      // 而不是把整轮打断成运行错误。
      if (count <= runtime.maxRepeats + REPEAT_GUARD_GRACE) {
        return { block: true, reason: `${reason}。等待不会重置计数，请使用已有结果，继续重复将提前结束本轮。` };
      }
      // 同一签名继续越界：整轮截断，但按「提前收尾」上报，不判失败。
      runtime.stopError = reason;
      runtime.stopInfo = { kind: 'repeat-guard', reason };
      return { block: true, reason, terminate: true };
    }
  }

  onSessionEvent(runtime, event) {
    const run = runtime.run;
    if (run) runtime.wire?.observe(event);
    switch (event?.type) {
      case 'message_end':
        if (event.message?.role === 'toolResult') {
          // Pi 发送前会深拷贝消息。绑定本次结果的时间戳和工具名，避免命中复用调用 ID 的历史。
          const note = run?.fileNotes?.get(event.message.toolCallId);
          if (note && note.timestamp === undefined && note.conflict === event.message.isError) {
            note.timestamp = event.message.timestamp;
            note.toolName = event.message.toolName;
          }
        }
        if (run && event.message?.role === 'assistant') {
          const message = event.message;
          if (message.stopReason === 'error') {
            // 失败尝试不是最终回复：记录错误、不落库，避免宿主把半截内容当结果保存。
            runtime.lastAssistantError = message.errorMessage || '模型请求失败。';
            break;
          }
          // 后续成功响应说明重试已恢复，旧的失败不该再让本次运行失败。
          runtime.lastAssistantError = undefined;
          // 完成态即使没有文本 delta 也说明 provider 已收到注入内容。
          runtime.capabilityNoticeInFlight = '';
          // 成功完成的回答进入"已提交"文本，重试时只回退到它，不重写更早轮次。
          const replyText = textOf(message);
          if (replyText) { runtime.committedText = (runtime.committedText || '') + replyText; }
          runtime.attemptText = '';
          const usage = usageFields(message.usage);
          // 每次模型请求都上报用量，整段命中缓存时 input/output 可能为 0，
          // 此时靠 cacheRead/cacheWrite 也要让侧栏得到这次请求的用量。
          if (usage.totalTokens > 0 || usage.input > 0 || usage.output > 0 ||
              usage.cacheRead > 0 || usage.cacheWrite > 0) {
            run.emit('event', {
              usage,
              promptTokens: usage.input,
              completionTokens: usage.output,
              // 上游提示缓存命中量；供应商未上报时为 0。
              cachedTokens: usage.cacheRead,
              conversationId: runtime.conversationId,
            });
          }
        }
        this.queueMessage(runtime, event.message);
        break;
      case 'message_update': {
        if (!run) { break; }
        const assistant = event.assistantMessageEvent;
        // 任一 delta（文本、思考、工具调用）都证明 provider 已有响应，
        // 工具调用型响应同样要让宿主停止"等待首包"状态。
        const arrived = assistant?.type?.endsWith('_delta') === true && runtime.requestStarted;
        if (arrived && !runtime.requestReceived) {
          runtime.requestReceived = true;
          run.emit('model_received', { conversationId: runtime.conversationId });
          runtime.capabilityNoticeInFlight = '';
        }
        if (assistant?.type === 'text_delta') {
          runtime.attemptText = (runtime.attemptText || '') + assistant.delta;
          run.emit('event', { text: assistant.delta, conversationId: runtime.conversationId });
        }
        if (assistant?.type === 'thinking_delta') {
          run.emit('event', { reasoning: assistant.delta, conversationId: runtime.conversationId });
        }
        break;
      }
      case 'tool_execution_start':
      case 'tool_execution_end': {
        if (!run) break;
        const toolName = runtime.originalToolName(event.toolName);
        const { toolCallId, parentToolCallId } = event;
        const started = event.type === 'tool_execution_start';
        const update = started ? {
          toolArguments: safeString(event.args),
          toolStatus: `正在调用工具：${toolName}`,
        } : {
          toolResult: run.terminalReceipts?.get(toolCallId) ?? textOf(event.result),
          elapsedMs: event.durationMs || 0,
          toolStatus: event.isError === true ? `工具失败：${toolName}` : `工具完成：${toolName}`,
        };
        const activity = { toolName, toolCallId, ...update };
        if (parentToolCallId && toolName.startsWith('terminal_')) {
          // Pi 的 nestedCalls 不保留输出，且会按数量和参数长度裁剪。按开始顺序记录完整事件。
          activity.parentToolCallId = parentToolCallId;
          const batches = run.terminalBatches ??= new Map();
          let steps = batches.get(parentToolCallId);
          if (!steps) batches.set(parentToolCallId, steps = new Map());
          steps.set(toolCallId, { ...steps.get(toolCallId), ...activity });
          if (!started) run.terminalReceipts?.delete(toolCallId);
        }
        run.emit('event', { ...activity, conversationId: runtime.conversationId });
        break;
      }
      case 'queue_update':
        // Pi 在入队时发布展开后的实际正文，按本次串行投递保存它与原文的对应关系。
        if (runtime.enqueuingSteer && event.steering.length) {
          runtime.enqueuingSteer.expanded = event.steering.at(-1);
        }
        run?.emit('event', {
          queue: { steering: event.steering.length, followUp: event.followUp.length },
          conversationId: runtime.conversationId,
        });
        break;
      case 'compaction_start':
        run?.emit('event', {
          compaction: { type: 'start', reason: event.reason },
          conversationId: runtime.conversationId,
        });
        break;
      case 'compaction_end':
        run?.emit('event', {
          compaction: {
            type: 'end',
            reason: event.reason,
            aborted: event.aborted === true,
            tokensBefore: event.result?.tokensBefore ?? 0,
            tokensAfter: event.result?.estimatedTokensAfter ?? 0,
            keptEntryId: event.result?.firstKeptEntryId,
            error: event.errorMessage,
          },
          conversationId: runtime.conversationId,
        });
        break;
      case 'auto_retry_start':
        // 只清除当前 attempt 已流出的半截文本，保留此前已成功提交的轮次文本。
        // 宿主按 textReplacement 覆盖、再追加后续 delta，最终得到"历史轮次 + 本次完整回答"。
        if (runtime.attemptText) {
          runtime.attemptText = '';
          run?.emit('event', {
            textReplacement: runtime.committedText || '',
            text: '',
            conversationId: runtime.conversationId,
          });
        }
        run?.emit('event', {
          retry: {
            attempt: event.attempt, maxAttempts: event.maxAttempts,
            delayMs: event.delayMs, error: event.errorMessage,
          },
          conversationId: runtime.conversationId,
        });
        break;
      case 'auto_retry_end':
        run?.emit('event', {
          retry: {
            finished: true, success: event.success === true,
            attempt: event.attempt, error: event.finalError,
          },
          conversationId: runtime.conversationId,
        });
        break;
      default:
        break;
    }
  }

  /** 按 Pi 的 message_end 顺序回传宿主，不扫描会话分支。 */
  queueMessage(runtime, message) {
    if (!message || !['user', 'assistant', 'toolResult'].includes(message.role)) { return; }
    // 零内容的完成态回复不落库：它没有正文也没有工具调用，落库只会在会话里
    // 留下一条看不见的空助手行，重载后还会把上一轮的分析块切开。重试成功时
    // 真正要说的话由重试后的那条消息承载。
    if (message.role === 'assistant' && isContentlessCompletion(message)) { return; }
    const run = runtime.run;
    if (!run) return;
    const payload = fromPi(this.restoreToolNames(runtime, message));
    if (message.role === 'toolResult') {
      const receipt = run.terminalReceipts?.get(message.toolCallId);
      if (receipt) {
        payload.providerMetadata.terminalReceipt = receipt;
        run.terminalReceipts.delete(message.toolCallId);
      }
      const steps = run.terminalBatches?.get(message.toolCallId);
      if (steps) {
        // 只扩充宿主投影，不修改 Pi 消息、脚本返回值或模型工具调用序列。
        payload.providerMetadata.terminalSteps = [...steps.values()];
        run.terminalBatches.delete(message.toolCallId);
      }
    }
    let isNewInput = false;
    if (message.role === 'user') {
      const text = textOf(message);
      const index = runtime.steerPending.findIndex(item => item.expanded === text);
      if (index >= 0) {
        const [delivered] = runtime.steerPending.splice(index, 1);
        payload.isSteer = true;
        payload.providerMetadata = { ...payload.providerMetadata, steerText: delivered.text };
        run.mentions?.accept(delivered.text);
      } else if (runtime.awaitingInput) {
        isNewInput = true;
        runtime.awaitingInput = false;
      }
    }
    const task = () => run.host('message', {
      message: payload, conversationId: runtime.conversationId, isNewInput,
    });
    runtime.pendingMessages = (runtime.pendingMessages ?? Promise.resolve())
      .then(task)
      .catch(error => {
        if (!isCancellation(error)) { runtime.runError ??= String(error?.message || error); }
      });
  }


  /** Pi 侧消息里的工具名还原成宿主原名，落库与界面不出现供应商内部名。 */
  restoreToolNames(runtime, message) {
    if (!message || typeof message !== 'object') { return message; }
    if (message.role === 'toolResult') {
      const original = runtime.originalToolName(message.toolName);
      return original === message.toolName ? message : { ...message, toolName: original };
    }
    if (message.role !== 'assistant' || !Array.isArray(message.content)) { return message; }
    let changed = false;
    const content = message.content.map(block => {
      if (block?.type !== 'toolCall') { return block; }
      const original = runtime.originalToolName(block.name);
      if (original === block.name) { return block; }
      changed = true;
      return { ...block, name: original };
    });
    return changed ? { ...message, content } : message;
  }


  /** 业务注入：每次模型请求前向宿主取一次性上下文，取消单独处理。 */
  async inject(runtime) {
    const run = runtime.run;
    if (!run || run.signal.aborted) { return []; }
    let result;
    try {
      result = await run.host('prepare', {
        conversationId: runtime.conversationId,
        messages: [],
        reason: 'model_request',
      }, run.signal);
    } catch (error) {
      if (isCancellation(error) || run.signal.aborted) { return []; }
      runtime.runError ??= String(error?.message || error);
      return [];
    }
    const items = Array.isArray(result?.inject) ? result.inject : [];
    const piOf = item => toPi(item, runtime.session.model);
    // 一次性注入分两类：用户正文（如带图片的引导）保持 user 通道；
    // 上下文读数（时间、代理通知等）以 system 注入，避免模型误认为是用户发出的。
    const injected = items
      .filter(item => item && typeof item === 'object' &&
        (item.role === 'user' || item.role === 'system'))
      .map(piOf);
    if (run.mentions && !runtime.revokedTools.has('skill')) {
      const content = await run.mentions.context();
      if (content) injected.push(piOf({ role: 'user', content, createdMs: Date.now() }));
    }
    // 每轮仅在第一次请求前比较，稍后就绪的 MCP 工具由当前会话补入基线。
    if (runtime.session) { this.notifyCapabilityChange(runtime, runtime.session, runtime.run.emit); }
    if (!runtime.capabilityNoticeInFlight && runtime.pendingCapabilityNotice) {
      runtime.capabilityNoticeInFlight = runtime.pendingCapabilityNotice;
      runtime.pendingCapabilityNotice = '';
    }
    const notice = runtime.capabilityNoticeInFlight;
    if (notice) {
      injected.push(piOf({ role: 'user', content: notice, createdMs: Date.now() }));
    }
    return injected;
  }

  /**
   * 比较本次装配后的工具与技能集合，与上一次用户请求生效的集合对比。
   *
   * 在首个模型请求前执行一次（每轮只一次）：设置改动不打断进行中的轮次；
   * 下一次用户请求重新装配后，差异随事件回给宿主落库，并在同一处注入给模型。
   *
   * MCP 连接等待有时限，超时后异步注册的工具仍属于本次装配。
   */
  notifyCapabilityChange(runtime, session, emit) {
    if (runtime.capabilityChecked) { return; }
    runtime.capabilityChecked = true;
    let toolNames;
    try {
      // 发现或收起按需工具并未改变权限，基线包含所有可检索入口。
      const active = new Set(session.getActiveToolNames());
      toolNames = session.getAllTools()
        .filter(tool => active.has(tool.name) || tool.exposure === 'deferred' || tool.exposure === 'codemode')
        .map(tool => tool.name);
    } catch (_) {
      return;
    }
    let skillNames = [];
    try {
      skillNames = ((session.resourceLoader?.getSkills?.().skills) || [])
        .filter(skill => !skill.disableModelInvocation)
        .map(skill => skill.name);
    } catch (_) { /* 技能清单不可读：只比较工具。 */ }
    const previousTools = runtime.lastTools?.names;
    const previousSkills = runtime.lastSkillNames;
    runtime.lastTools = runtime.piTools.toolBaseline(toolNames);
    runtime.lastSkillNames = new Set(skillNames);
    // 首次建立基线不通知：没有上一次用户请求可比较。
    if (!previousTools || !previousSkills) { return; }
    const added = toolNames.filter(name => !previousTools.has(name));
    const removed = [...previousTools].filter(name => !runtime.lastTools.names.has(name));
    const skillsAdded = skillNames.filter(name => !previousSkills.has(name));
    const skillsRemoved = [...previousSkills].filter(name => !runtime.lastSkillNames.has(name));
    if (added.length + removed.length + skillsAdded.length + skillsRemoved.length === 0) { return; }
    runtime.pendingCapabilityNotice = capabilityNoticeText({ added, removed, skillsAdded, skillsRemoved });
    emit('event', { capability: { added, removed, skillsAdded, skillsRemoved } });
  }

  async invokeTool(runtime, name, callId, args, signal) {
    const run = runtime.run;
    if (!run) { throw new Error('运行已结束。'); }
    const result = await run.host('tool', {
      id: callId, name, arguments: hostArguments(runtime, name, args), conversationId: runtime.conversationId,
    }, signal);
    // PTY 原始流供宿主查看。脚本与模型只消费结构化回执，不把清屏前的文本再读一遍。
    if (name === 'terminal_send' || name === 'terminal_read') {
      let receipt;
      try { receipt = JSON.parse(result?.text); } catch { /* 非结构化错误原样返回。 */ }
      if (typeof receipt?.raw_output === 'string') {
        (run.terminalReceipts ??= new Map()).set(callId, result.text);
        delete receipt.raw_output;
        return { ...result, text: JSON.stringify(receipt) };
      }
    }
    return result ?? { text: '' };
  }

  /** 取用或重建会话。 */
  async ensureSession(runtime, config, request, dirs, seed) {
    // 每轮请求都重新读取技能文件与提示词模板的内容指纹：只有内容变化时签名才变，
    // 旧会话据此重建，Pi 才能看到最新的 skill；内容不变则复用会话，不做无谓重建。
    const skillMetadata = new Map();
    const fingerprint = await resourceFingerprint(
      runtime.skillFiles,
      runtime.promptPaths,
      skillMetadata,
    );
    const signature = this.signatureOf(
      config, request, runtime.builtinTools || [], {
        agentDir: dirs.agentDir,
        ephemeral: runtime.ephemeral,
        skills: runtime.skillFiles,
        prompts: runtime.promptPaths,
        extensions: runtime.extensionOptions,
        extensionFiles: runtime.extensionFiles,
      },
      fingerprint,
      dirs.cwd,
    );
    if (runtime.session && runtime.signature === signature) { return runtime.session; }
    await closePiSession(runtime, 'reload');
    const session = await this.buildSession(runtime, config, request, dirs, seed, skillMetadata);
    runtime.session = session;
    runtime.signature = signature;
    return session;
  }

  /** 一次运行：宿主 start 帧驱动。 */
  async run(payload, host, emit, signal) {
    // 会话目录与 Pi 注册表异步加载期间也可能收到撤权帧。
    const changes = [];
    this.preparingRuns.add(changes);
    try {
      return await this.runWithPermissions(payload, host, emit, signal, changes);
    } finally {
      this.preparingRuns.delete(changes);
    }
  }

  async runWithPermissions(payload, host, emit, signal, changes) {
    const config = payload.config || {};
    const request = payload.request || {};
    const input = payload.input || {};
    const ephemeral = payload.ephemeral === true;
    const { runtime, dirs } = await this.conversationFor(payload, { ephemeral });
    runtime.resetRunState(payload, this.cacheWarmingMode);
    runtime.builtinTools = builtinToolsOf(payload.builtinTools);
    runtime.toolTimeoutMs = normalizeTimeoutMs(payload.toolTimeoutMs, DEFAULT_TOOL_TIMEOUT_MS);
    // 文件并发控制默认启用；宿主可用 fileConcurrency:false 关闭。
    runtime.fileGuardEnabled = fileGuardEnabledOf(payload.fileConcurrency);
    runtime.maxTurns = Math.max(1, Math.min(1024, Number(payload.maxTurns || config.maxTurns || 128)));
    runtime.maxRepeats = Math.max(1, Number(payload.maxRepeatedCalls || config.maxRepeatedCalls || DEFAULT_MAX_REPEATED_CALLS));
    runtime.systemPrompt = String(request.systemPrompt || '');
    // 供应商要求 function name 只含 [A-Za-z0-9_-]：先建立映射，会话注册与事件都用它；
    // 宿主白名单与工具回调继续用原名。
    for (const tool of request.tools || []) { runtime.wireToolName(tool.name); }
    runtime.toolNames = new Set((request.tools || []).map(tool => tool.name));
    const fileNotes = new Map();
    runtime.run = { host, emit, signal, fileNotes };
    // 恢复上次进程留下的后台命令记录：其中仍在运行的残留进程仍可被停止。
    if (dirs.agentDir) { await this.commands.load(dirs.agentDir); }
    const existing = runtime.sessionFile();
    const opening = existing === undefined;
    // 本轮输入与历史种子一起解析：输入来自历史末条 user 时按位置从种子排除，保证只投递一次。
    const turn = resolveTurn(request.messages, input);
    const seed = opening ? runtime.seedForWire(seedMessages(turn.seedHistory, request)) : undefined;
    const session = await this.ensureSession(runtime, config, request, dirs, seed);
    await session.setThinkingLevel(thinkingLevelOf(config.reasoningEffort));
    runtime.piTools.activate(session, runtime.builtinTools, extensionToolNamesOf(runtime.extensionOptions));
    this.preparingRuns.delete(changes);
    if (!ephemeral) {
      for (const change of changes) this.restrictTools(runtime, change);
    }
    changes.length = 0;
    // 本轮的装配结果不在这里比较：MCP 扩展此时还在异步连接，工具表不完整。
    emit('event', {
      conversationId: runtime.conversationId,
      sessionPath: session.sessionFile,
      sessionName: session.sessionName ?? '',
      resumed: !opening,
      messageCount: session.messages.length,
    });
    const pause = () => { void session.abort(); };
    signal.addEventListener('abort', pause, { once: true });
    runtime.awaitingInput = true;
    try {
      // 入模图片的缩放、转码与超限降级由 Pi 在 prompt() 内完成
      // （_normalizePromptImages → processImage，受 images.autoResize 与模型
      // inputLimits.images.resize 约束，超限时以文本提示替换该图）。
      const images = turn.images
        .filter(image => typeof image?.dataBase64 === 'string' && typeof image?.mimeType === 'string')
        .map(image => ({ type: 'image', data: image.dataBase64, mimeType: image.mimeType }));
      // 已存在的会话不重放历史：迟到的历史末条 user 也不再当作本轮输入。
      const promptText = opening || inputTextOf(input) ? turn.text : '';
      if (promptText || images.length > 0) {
        if (runtime.toolNames.has('skill') && !runtime.revokedTools.has('skill')) {
          runtime.run.mentions = new TurnSkillMentions(session.resourceLoader.getSkills().skills);
          // 只识别本轮用户正文，不对历史种子、附件引用或自动唤醒事件做点名解析。
          runtime.run.mentions.accept(inputTextOf(input).slice(0, input.userTextLength));
        }
        // 展开提示词模板与 `/skill:name`：技能与模板由宿主按会话下发，
        // 输入框里的斜杠命令因此能落到 Pi 原生的展开逻辑上。
        await session.prompt(promptText, { images, expandPromptTemplates: true, source: 'rpc' });
      }
      // 本轮新输入的标记到此结束：后续续跑、steer、followUp 产生的用户消息都必须由宿主落库。
      runtime.awaitingInput = false;
      // 业务续跑：仅在正常运行结束且宿主要求时追加一轮。
      while (!signal.aborted) {
        if (runtime.stopError || runtime.runError) { break; }
        const last = lastAssistant(session);
        if (!last) { break; }
        if (last.stopReason === 'error' || last.stopReason === 'aborted') { break; }
        const checked = await host('finish', {
          reply: textOf(last), conversationId: runtime.conversationId,
        }, signal);
        const next = typeof checked?.message === 'string' ? checked.message.trim() : '';
        if (!next) { break; }
        // 轮次上限只阻止额外的下一轮，不影响已完成的回答。
        if (runtime.turnCount >= runtime.maxTurns) {
          runtime.stopError = TURN_LIMIT_ERROR;
          runtime.stopInfo = { kind: 'turn-limit', reason: TURN_LIMIT_ERROR };
          break;
        }
        // 续跑提示来自宿主业务逻辑，同样按普通用户输入处理模板展开。
        await session.prompt(next, { expandPromptTemplates: true, source: 'rpc' });
      }
      // 空回复自动重试：Pi 的重试钩子只认 `stopReason === 'error'`，完成态零内容
      // 不会进它的重试预算，因此这里按同一语义自己重跑有界次数。重试提示明确
      // 要求「直接给出正文、不重复已完成的工具调用」，避免变成新一轮扩范围。
      let emptyRetries = 0;
      while (!signal.aborted && !runtime.stopError && !runtime.runError
        && isEmptyAnswerCompletion(lastAssistant(session))
        && emptyRetries < EMPTY_RESPONSE_MAX_RETRIES) {
        emptyRetries += 1;
        // 与 Pi 的 auto_retry_start 同形：界面因此显示「第 N/M 次重试」。
        emit('event', {
          retry: {
            attempt: emptyRetries,
            maxAttempts: EMPTY_RESPONSE_MAX_RETRIES,
            delayMs: 0,
            error: '模型返回完成态，但没有正文',
          },
          conversationId: runtime.conversationId,
        });
        await session.prompt(EMPTY_RESPONSE_RETRY_PROMPT, {
          expandPromptTemplates: true,
          source: 'rpc',
        });
      }
      if (emptyRetries > 0 && !signal.aborted) {
        emit('event', {
          retry: {
            finished: true,
            success: !isEmptyAnswerCompletion(lastAssistant(session)),
            attempt: emptyRetries,
          },
          conversationId: runtime.conversationId,
        });
      }
      // 完成态但没有可交付内容：分三种情况明确收尾，绝不留白；这三种都在上面
      // 的有界重试用尽之后才到达。
      // 1) 连一个内容块都没有：自动重试后仍为空，按失败上报；
      // 2) 撞到输出上限：思考吃光预算，按截断上报，界面给「继续」；
      // 3) 只有思考没有正文：不是失败，但以截断原因写明「没有正文」。
      if (!signal.aborted && !runtime.stopError && !runtime.runError) {
        const last = lastAssistant(session);
        if (isContentlessCompletion(last)) {
          runtime.runError = EMPTY_RESPONSE_ERROR;
        } else if (last?.stopReason === 'length') {
          runtime.stopInfo = { kind: 'max-tokens', reason: OUTPUT_LIMIT_REASON };
        } else if (isReasoningOnlyCompletion(last)) {
          runtime.stopInfo = { kind: 'no-answer', reason: NO_ANSWER_REASON };
        }
      }
    } finally {
      runtime.awaitingInput = false;
      runtime.run.mentions = undefined;
      fileNotes.clear();
      signal.removeEventListener('abort', pause);
      await runtime.pendingMessages;
      await flushWire(runtime);
      // 一次性运行不保留内存会话，避免常驻 worker 泄漏。
      if (runtime.ephemeral) { await this.dropRuntime(runtime); }
      // 本轮开始的后台命令记录落盘，下次启动仍能回收仍在运行的残留进程。
      if (dirs.agentDir) { await this.commands.persist(dirs.agentDir); }
      if (runtime.stopInfo && !signal.aborted) {
        // 提前收尾不是失败：宿主据此保留本轮回答，只标注结束原因。
        emit('event', {
          stop: runtime.stopInfo.kind,
          stopReason: runtime.stopInfo.reason,
          conversationId: runtime.conversationId,
        });
      }
      if (runtime.runError && !signal.aborted) {
        throw new Error(runtime.runError);
      }
      // Pi 的自动重试已耗尽：最终失败必须让宿主看到错误，而不是成功空回复。
      // 取消不是错误，保持 cancelled 语义。
      if (!signal.aborted && !runtime.stopError && !runtime.runError
        && runtime.lastAssistantError) {
        throw new Error(runtime.lastAssistantError);
      }
    }
  }

  /** 释放某会话的内存实例（不触碰会话文件）。 */
  async dropRuntime(runtime) {
    await closePiSession(runtime);
    this.conversations.delete(runtime.conversationId);
  }

  /** 手动压缩：内存无会话时从会话文件恢复后再压缩。 */
  async compact(payload, host, emit, signal) {
    const { runtime, dirs } = await this.conversationFor(payload);
    runtime.resetRunState(payload, this.cacheWarmingMode);
    runtime.builtinTools = [];
    runtime.run = { host, emit, signal };
    const config = payload.config || {};
    const modelId = String(payload.model || config.model || '').trim();
    const request = {
      model: modelId,
      systemPrompt: '',
      tools: [],
      maxTokens: config.maxTokens,
    };
    runtime.systemPrompt = '';
    runtime.toolNames = new Set();
    runtime.maxTurns = 128;
    runtime.maxRepeats = DEFAULT_MAX_REPEATED_CALLS;
    if (!runtime.sessionFile()) throw new Error('当前会话没有可压缩的上下文。');
    if (!modelId) throw new Error('缺少模型标识，无法压缩会话。');
    const session = await this.ensureSession(runtime, config, request, dirs);
    session.setActiveToolsByName([]);
    const pause = () => { session.abortCompaction(); };
    signal.addEventListener('abort', pause, { once: true });
    try {
      const result = await session.compact(payload.instructions);
      const tokensBefore = result?.tokensBefore ?? 0;
      const tokensAfter = result?.estimatedTokensAfter ?? 0;
      emit('event', {
        done: true,
        conversationId: runtime.conversationId,
        sessionPath: session.sessionFile,
        compacted: true,
        tokensBefore,
        tokensAfter,
        keptEntryId: result?.firstKeptEntryId,
        // 与压缩过程事件同形，宿主两种形状都可解析。
        compaction: {
          type: 'end', reason: 'manual', aborted: false, tokensBefore, tokensAfter,
          keptEntryId: result?.firstKeptEntryId,
        },
        usage: usageFields(result?.usage),
      });
      return true;
    } finally {
      signal.removeEventListener('abort', pause);
      await flushWire(runtime);
    }
  }

  /** 丢弃某会话的 Pi 状态；deleteFile 为真时只删除该会话的会话文件。 */
  async reset(payload) {
    const { runtime, dirs, conversationId } = await this.conversationFor(payload, { create: false });
    if (runtime) await this.dropRuntime(runtime);
    const path = sessionFileFor(dirs.agentDir, conversationId);
    const file = existsSync(path) ? path : undefined;
    if (payload.deleteFile !== false && file) await rm(file, { force: true });
    return { conversationId, reset: true, deleted: payload.deleteFile !== false, sessionPath: file };
  }

  /**
   * 运行中投递用户补充输入。
   *
   * `steer` 进入当前轮的下一步骤边界（与 dsh 的 steering 语义一致）：Pi 把它作为
   * 真实 user 消息写入会话，此后的每次模型请求都看得到，不只是下一次。
   * `parked` 表示会话当前没有在跑，宿主应按排队项处理这条输入，而不是丢掉。
   */
  async deliver(payload, mode) {
    const { runtime } = await this.conversationFor(payload, { create: false });
    if (!runtime?.session) { throw new Error('当前没有运行中的会话可投递。'); }
    const text = String(payload.text || '');
    const images = steerImagesOf(payload.images);
    if (!text && images.length === 0) { throw new Error('缺少投递内容。'); }
    if (!runtime.session.isStreaming) { return 'parked'; }
    if (mode === 'steer') {
      const pending = { text, images };
      runtime.steerPending.push(pending);
      const delivery = runtime.steerDeliveryChain.then(() => this.enqueueSteer(runtime, pending));
      runtime.steerDeliveryChain = delivery.catch(() => undefined);
      return delivery;
    }
    return runtime.session.followUp(text, images);
  }

  async enqueueSteer(runtime, pending) {
    runtime.enqueuingSteer = pending;
    try {
      const disposition = await runtime.session.steer(pending.text, pending.images, { source: 'rpc' });
      if (disposition === 'queued') return disposition;
      runtime.steerPending = runtime.steerPending.filter(item => item !== pending);
      return disposition;
    } catch (error) {
      runtime.steerPending = runtime.steerPending.filter(item => item !== pending);
      throw error;
    } finally {
      runtime.enqueuingSteer = undefined;
    }
  }

  /** 按当前会话取交集，保留扩展和 MCP 工具，也不扩大子代理白名单。 */
  restrictTools(runtime, payload) {
    const session = runtime.session;
    if (runtime.ephemeral || !session) return;
    const allowed = new Set(payload.builtinTools);
    const disabled = new Set(payload.disabledHostTools);
    const revoked = runtime.revokedTools ??= new Set();
    const changes = new Map();
    for (const name of runtime.builtinTools ?? []) {
      if (!allowed.has(name) && !revoked.has(name)) changes.set(name, null);
    }
    for (const name of runtime.toolNames) {
      const wire = runtime.wireToolName(name);
      if (revoked.has(wire)) continue;
      if (disabled.has(name)) changes.set(wire, null);
      else if (Object.hasOwn(payload.restrictedTools ?? {}, name)) {
        changes.set(wire, payload.restrictedTools[name]);
      }
    }
    const prompt = payload.prompts?.[runtime.conversationId];
    if (typeof prompt === 'string' && prompt !== runtime.systemPrompt) {
      runtime.systemPrompt = prompt;
      runtime.promptChanged = true;
    } else if (!changes.size) {
      return;
    }
    runtime.signature = undefined;
    runtime.permissionsChanged = true;
    for (const [name, restriction] of changes) {
      if (restriction) runtime.restrictedTools.set(name, restriction);
      else revoked.add(name);
      runtime.piTools.restrict(session, name, restriction);
    }
  }

  /**
   * 运行期状态控制。
   *
   * 覆盖三类宿主需要即时生效、且不该重建会话的操作：
   *   - 队列：清空排队消息、切换投递模式；
   *   - 重试：中止当前退避、开关自动重试；
   *   - 压缩：开关自动压缩。
   * 会话尚未建立时按"没有可控制的运行"报错，让宿主据此提示而不是静默忽略。
   */
  async control(payload) {
    if (payload.action === 'toolPermissions') {
      for (const changes of this.preparingRuns) changes.push(payload);
      for (const runtime of this.conversations.values()) this.restrictTools(runtime, payload);
      return { refreshed: true };
    }
    const { runtime } = await this.conversationFor(payload, { create: false });
    const session = runtime?.session;
    if (!session) { throw new Error('当前没有可控制的会话。'); }
    const action = String(payload.action || '').trim();
    switch (action) {
      case 'clearQueue':
        runtime.steerPending = [];
        return session.clearQueue();
      // 取回并清空尚未送达的引导：宿主把取回项转成排队输入，不丢用户这一次投递。
      case 'clearSteering': {
        const cleared = session.clearQueue();
        runtime.steerPending = [];
        return { steering: cleared.steering, followUp: cleared.followUp };
      }
      // 撤掉一条尚未送达的引导（用户取消）。Pi 只提供整体清空，因此清空后按
      // 本地记录把其余项连同图片按原顺序重投，语义等于「只删这一条」。
      case 'dropSteering': {
        const target = String(payload.text || '');
        const index = runtime.steerPending.findIndex(item => item.text === target);
        if (index < 0) { return { dropped: '' }; }
        const remaining = runtime.steerPending.splice(index, 1)[0];
        session.clearQueue();
        for (const item of runtime.steerPending) { await this.enqueueSteer(runtime, item); }
        return { dropped: remaining.text };
      }
      case 'steeringMode':
        session.setSteeringMode(modeOf(payload.mode, 'all'));
        return { steeringMode: session.steeringMode };
      case 'followUpMode':
        session.setFollowUpMode(modeOf(payload.mode, 'all'));
        return { followUpMode: session.followUpMode };
      case 'abortRetry':
        session.abortRetry();
        return { retryAttempt: session.retryAttempt };
      case 'autoRetry':
        session.setAutoRetryEnabled(payload.enabled !== false);
        return { autoRetry: payload.enabled !== false };
      case 'autoCompaction':
        session.setAutoCompactionEnabled(payload.enabled !== false);
        return { autoCompaction: session.autoCompactionEnabled };
      case 'cacheWarming': {
        const mode = cacheWarmingModeOf(payload.mode);
        session.setCacheWarmingMode(mode);
        runtime.cacheWarmingMode = mode;
        return { cacheWarming: mode };
      }
      case 'sessionName': {
        const name = String(payload.name ?? '').trim();
        session.setSessionName(name);
        return { sessionName: name };
      }
      default:
        throw new Error(`未知的会话控制动作：${action || '(空)'}`);
    }
  }

  /** 输入框补全可早于会话创建，按当前授权装载，不读取或改变运行中的会话。 */
  async listCommands(payload) {
    const dirs = await resolveDirs(payload, true);
    const metadata = new Map();
    await resourceFingerprint(skillFilesOf(payload.skillFiles), [], metadata);
    const loader = new DefaultResourceLoader({
      ...resourceOptions(dirs, metadata, stringListOf(payload.promptPaths)),
      settingsManager: SettingsManager.inMemory({}),
    });
    await loader.reload();
    const prompts = loader.getPrompts().prompts.map(({ name, description = '', argumentHint = '' }) =>
      ({ name, description, argumentHint }));
    const skills = loader.getSkills().skills.map(({ name, description = '', filePath }) =>
      ({ name, description, path: filePath }));
    return { prompts, skills };
  }

  async abort(payload) {
    const { runtime } = await this.conversationFor(payload, { create: false });
    if (runtime?.session) { await runtime.session.abort(); }
  }

  async state(payload) {
    const { runtime } = await this.conversationFor(payload, { create: false });
    if (!runtime?.session) { return undefined; }
    const session = runtime.session;
    return {
      conversationId: runtime.conversationId,
      sessionPath: session.sessionFile,
      model: session.model?.id,
      thinkingLevel: session.thinkingLevel,
      messageCount: session.messages.length,
      activeTools: session.getActiveToolNames(),
      stats: session.getSessionStats(),
      contextUsage: session.getContextUsage(),
    };
  }

  async dispose() {
    this.disposed = true;
    for (const runtime of this.conversations.values()) {
      try { await closePiSession(runtime); } catch (_) { /* 继续释放其他会话。 */ }
      await runtime.modelRuntime.settle();
    }
    this.conversations.clear();
  }
}

/** 系统的缓存预热模式取值；非法值按关闭处理。 */
function cacheWarmingModeOf(value) {
  const text = String(value ?? '').trim();
  return text === 'streaming' || text === 'idle' ? text : 'off';
}

/** 队列模式取值；非法值按 all（一次投递全部排队消息）处理。 */
function modeOf(value, fallback) {
  const text = String(value ?? '').trim();
  return text === 'all' || text === 'one-at-a-time' ? text : fallback;
}

function lastAssistant(session) {
  const messages = session?.messages ?? [];
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    if (messages[index]?.role === 'assistant') { return messages[index]; }
  }
  return undefined;
}

/**
 * 是否为「完成态但连一个内容块都没有」：正常结束且 content 为空数组。
 *
 * 这一档按失败处理：没有正文、没有思考、也没有工具调用，宿主与用户都拿不到
 * 任何可处理的东西，静默成功只会留下一个看不出发生过什么的空回合。
 */
function isContentlessCompletion(message) {
  if (!message || message.role !== 'assistant') { return false; }
  if (message.stopReason !== 'stop') { return false; }
  if (!Array.isArray(message.content)) { return false; }
  return message.content.length === 0;
}

/**
 * 是否为「只有思考、没有正文也没有工具调用」的完成态。
 *
 * 不算失败：思考本身是一次真实产出，宿主已落库可回看；但它不是回答，
 * 因此要以截断原因明确写出「没有正文」，让界面给出「继续」入口。
 */
function isReasoningOnlyCompletion(message) {
  if (!message || message.role !== 'assistant') { return false; }
  if (message.stopReason !== 'stop') { return false; }
  if (textOf(message).trim() !== '') { return false; }
  if (!Array.isArray(message.content)) { return false; }
  if (message.content.some(block => block?.type === 'toolCall')) { return false; }
  return thinkingOf(message).trim() !== '';
}

/**
 * 是否为「完成态但没有可交付正文」：零内容块，或只有思考。
 *
 * 两者都拿不到可读回答，重跑一次就可能拿到正文，因此并入同一份有界自动重试
 * 预算；重试用尽仍无正文时才收尾（零内容按失败上报，只有思考给截断提示）。
 */
function isEmptyAnswerCompletion(message) {
  return isContentlessCompletion(message) || isReasoningOnlyCompletion(message);
}

function safeString(value) {
  if (typeof value === 'string') { return value; }
  try { return JSON.stringify(value ?? {}); } catch (_) { return ''; }
}

function inputTextOf(input) {
  return typeof input?.text === 'string' ? input.text : '';
}

/** 首次建立会话时把宿主历史导入 Pi transcript。 */
function seedMessages(history, request) {
  const model = { api: 'openai-completions', provider: 'notemark', id: request.model || 'notemark' };
  return history
    .filter(message => message && ['user', 'assistant', 'tool'].includes(message.role))
    .map(message => toPi(message, model));
}

/**
 * 解析本轮输入与历史种子。
 *
 * 显式 `input` 存在时它是本轮输入，`request.messages` 是**纯历史种子**，末条 user 是更早的
 * 未回答历史消息，必须保留（宿主主链已在 seed 中排除本轮）。没有显式 `input` 时，
 * 历史末条 user 才是本轮输入，按位置从种子排除。全程不做文本比对。
 */
function resolveTurn(history, input) {
  const messages = (Array.isArray(history) ? history : [])
    .filter(message => message && ['user', 'assistant', 'tool'].includes(message.role));
  const explicitText = inputTextOf(input);
  const explicitImages = Array.isArray(input?.images) ? input.images : [];
  if (explicitText || explicitImages.length > 0) {
    return { seedHistory: messages, text: explicitText, images: explicitImages };
  }
  const last = messages[messages.length - 1];
  if (last?.role === 'user') {
    return {
      seedHistory: messages.slice(0, -1),
      text: String(last.textForModel ?? last.content ?? ''),
      images: Array.isArray(last.images) ? last.images : [],
    };
  }
  return { seedHistory: messages, text: '', images: [] };
}
