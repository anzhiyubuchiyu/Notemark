/**
 * 文件写入的会话并发控制：advisory 认领锁 + 乐观并发（CAS）。
 *
 * 多个 AGENT 会话（同一 worker 进程内按 conversationId 区分）会通过 Pi 内置的
 * read / write / edit 修改同一个工作区目录。两个会话同时改一个文件时，最后一个写会
 * 静默覆盖前一个（丢失更新）；一个会话「读完之后、写之前」文件被别的会话或应用内编辑器
 * 改掉，也会被基于旧内容的写入冲掉。Git 只在两端各自提交后才看得到冲突，覆盖不到这个窗口。
 *
 * 本模块把两层机制叠在 Pi 内置文件工具外面（与 commands.mjs 的 withCommandTracking 同一接入点）：
 *
 * - 认领锁（advisory，非阻塞）：写入中独占目标路径，直到实际执行结束。单独认领受租约限制。
 * - 乐观并发（CAS）：read 时把「读到的那一版」的内容哈希记入本会话的版本账本；write / edit
 *   前比对磁盘现状，若已不是自己读过的那一版就拒绝写入，提示重新读取。
 *
 * Pi 排队或计算编辑结果期间，外部编辑器仍可保存文件。落笔前复核磁盘版本，完成后再核对
 * 实际写入的内容。检查和写入并非跨进程原子操作，不能完全排除外部程序同时改写。
 */

import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { access, mkdir, readFile, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

/** Pi 内置只读文件工具：读取后记录版本基线。 */
export const READ_TOOL_NAMES = new Set(['read']);

/** Pi 内置写入文件工具：写入前做认领与 CAS 校验。 */
export const WRITE_TOOL_NAMES = new Set(['write', 'edit']);

/** 受并发控制管理的全部内置文件工具。 */
export const FILE_TOOL_NAMES = new Set([...READ_TOOL_NAMES, ...WRITE_TOOL_NAMES]);

/** 认领默认租约：到期未续即视为失效，允许其它会话认领。 */
const DEFAULT_LEASE_MS = 120_000;

/** 会话标识（conversationId）与路径之间的账本键分隔符，不会出现在正常路径里。 */
const KEY_SEPARATOR = '\u0000';

/** 计算缓冲区的内容哈希（sha256 十六进制）。 */
export function sha256Of(buffer) {
  return createHash('sha256').update(buffer).digest('hex');
}

/**
 * Windows 路径大小写不敏感：进入映射表前统一成小写，避免同一文件因大小写不同而绕过认领。
 * 非 Windows 原样返回。
 */
function claimKeyOf(absolutePath) {
  return process.platform === 'win32' ? absolutePath.toLowerCase() : absolutePath;
}

function ledgerKeyOf(owner, absolutePath) {
  return `${owner}${KEY_SEPARATOR}${claimKeyOf(absolutePath)}`;
}

/** 与 Pi 文件工具接受的路径写法对齐，认领、版本和来源使用同一绝对路径。 */
function filePathOf(cwd, path) {
  let value = path.replace(/^@/, '').replace(/\p{Zs}/gu, ' ');
  if (process.platform === 'win32') {
    value = value.replace(/^\/(?:mnt\/|cygdrive\/)?([a-z])(?:\/|$)/i, '$1:/');
  }
  if (value === '~' || value.startsWith('~/') || (process.platform === 'win32' && value.startsWith('~\\'))) {
    return resolve(homedir(), value.slice(2));
  }
  return resolve(cwd, value.startsWith('file://') ? fileURLToPath(value) : value);
}

/** 来源仅附在本次模型请求的工具结果副本上，原始结果仍交给 Pi 和宿主。 */
async function noteFileSource(run, toolCallId, path, sha256, conflict = false) {
  if (!run?.fileNotes || run.signal?.aborted) { return; }
  let writer = 'unknown';
  try {
    const state = await run.host('fileState', { path, sha256 });
    if (state?.source === 'self' || state?.source === 'human') {
      writer = state.source;
    } else if (state?.source === 'agent' && state.agentId && state.runId) {
      writer = `agent, agent_id=${encodeURIComponent(state.agentId)}, run_id=${encodeURIComponent(state.runId)}`;
    }
  } catch (_) { /* 来源不可用时仍返回读取结果或拒绝冲突写入。 */ }
  const header = conflict ? `[FileConflict: modified_by=${writer}]` : `[FileState: last_modified_by=${writer}]`;
  run.fileNotes.set(toolCallId, { header, conflict });
}

/**
 * 判断某次运行是否启用文件并发控制。
 *
 * 宿主可在 start 帧里下发 `fileConcurrency`：缺省、`true` 或对象（未显式 `enabled:false`）
 * 均视为启用；传 `false` 或 `{ enabled: false }` 关闭。
 */
export function fileGuardEnabledOf(value) {
  if (value === false) { return false; }
  if (value && typeof value === 'object' && value.enabled === false) { return false; }
  return true;
}

/**
 * 一个 worker 进程内共享的并发控制状态。
 *
 * - `claims`：路径 → { owner, expiresAt, writing }。认领以「路径」为键，跨会话共享；
 * - `ledger`：会话 + 路径 → { sha256, size, at }，记录每个会话读到（或写入）的那一版；
 * - `unverified`：上次写入无法核实的会话与路径，覆盖现存文件前需要先重新读取。
 */
export class WorkspaceGuard {
  constructor({ clock = Date.now, leaseMs = DEFAULT_LEASE_MS, requireReadBeforeEdit = false } = {}) {
    this.clock = clock;
    this.leaseMs = leaseMs;
    // 是否要求 edit 前必须 read 过（建立基线）。默认关闭：write 覆盖新文件与既有文件都不强制，
    // 只在存在基线时才做 CAS 校验。
    this.requireReadBeforeEdit = requireReadBeforeEdit;
    this.claims = new Map();
    this.ledger = new Map();
    this.unverified = new Set();
  }

  /** 惰性回收：路径上的认领若已过期则移除，返回当前仍有效的认领。 */
  _liveClaim(absPath) {
    const key = claimKeyOf(absPath);
    const claim = this.claims.get(key);
    if (claim && !claim.writing && claim.expiresAt <= this.clock()) {
      this.claims.delete(key);
      return undefined;
    }
    return claim;
  }

  /**
   * 认领一个路径。
   *
   * 单独认领时同一持有者可以续租。工具在执行期间独占路径，同一会话并发调用也不得
   * 提前通过 CAS，避免 Pi 排队期间基线变化。写入结束后由调用方在 finally 释放。
   */
  claim(absPath, owner, { writing = false } = {}) {
    const existing = this._liveClaim(absPath);
    if (existing && (existing.owner !== owner || existing.writing)) {
      return { ok: false, owner: existing.owner };
    }
    this.claims.set(claimKeyOf(absPath), { owner, expiresAt: this.clock() + this.leaseMs, writing });
    return { ok: true };
  }

  /** 释放认领；只有持有者本人能释放，避免误删别人的认领。 */
  release(absPath, owner) {
    const key = claimKeyOf(absPath);
    const existing = this.claims.get(key);
    if (existing && existing.owner === owner) {
      this.claims.delete(key);
    }
  }

  /** 记录某会话读到的版本，作为后续写入的 CAS 基线。 */
  recordRead(owner, absPath, sha256, size) {
    const key = ledgerKeyOf(owner, absPath);
    this.unverified.delete(key);
    this.ledger.set(key, { sha256, size, at: this.clock() });
  }

  /** 取某会话对某路径的版本基线；没有则返回 undefined。 */
  expectedHash(owner, absPath) {
    return this.ledger.get(ledgerKeyOf(owner, absPath));
  }

  /** 写入成功后刷新该会话的版本基线。 */
  commitWrite(owner, absPath, sha256, size) {
    this.recordRead(owner, absPath, sha256, size);
  }

  /** 当前磁盘上某文件的版本；文件不存在返回 `{ exists: false }`。 */
  async currentHash(absPath) {
    let buffer;
    try {
      buffer = await readFile(absPath);
    } catch (error) {
      if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR' || error.code === 'EISDIR')) {
        return { exists: false };
      }
      throw error;
    }
    return { exists: true, sha256: sha256Of(buffer), size: buffer.length };
  }
}

const diskOperations = {
  access: path => access(path, constants.R_OK | constants.W_OK),
  readFile: path => readFile(path),
  mkdir: async dir => { await mkdir(dir, { recursive: true }); },
  writeFile: (path, content) => writeFile(path, content, 'utf8'),
};

/** 每次调用独立记录 Pi 最终交给文件系统的字节，保留其编辑、换行和写队列语义。 */
export function observeFileMutation(operations = diskOperations) {
  const mutation = {
    status() {
      if (!mutation.started) return '本次未写入文件，请重新 read 核对后再修改。';
      if (mutation.verified) return '文件已写入，请重新 read 核对后再修改。';
      return '写入结果尚未核实，文件仍可能改变，请稍后重新 read 核对后再修改。';
    },
    operations: {
      ...operations,
      async writeFile(path, content) {
        await mutation.beforeWrite(path);
        if (mutation.signal?.aborted) throw new Error('Operation aborted');
        mutation.started = true;
        await operations.writeFile(path, content);
        mutation.written = { path, sha256: sha256Of(content), size: Buffer.byteLength(content) };
      },
    },
  };
  return mutation;
}

/** Pi 在落笔后仍会检查信号并抛错，只有实际写入且内容复核一致才更新账本和来源。 */
async function executeMutation(execute, args, guard, context, owner, absolutePath, current) {
  const { mutation, run } = context;
  const [toolCallId, params, signal, onUpdate, ctx] = args;
  const effectiveSignal = run?.signal && signal ? AbortSignal.any([run.signal, signal]) : signal ?? run?.signal;
  mutation.signal = effectiveSignal;
  mutation.beforeWrite = async path => {
    if (claimKeyOf(path) !== claimKeyOf(absolutePath)) {
      throw new Error('写入路径与认领路径不一致，本次未写入，请重新 read 核对路径。');
    }
    const latest = await guard.currentHash(path);
    if (latest.sha256 !== current.sha256) {
      guard.unverified.add(ledgerKeyOf(owner, absolutePath));
      await noteFileSource(run, toolCallId, path, latest.sha256, true);
      throw new Error(`文件 ${params.path} 在写入前已被修改，请重新 read 该文件后再修改。`);
    }
  };
  let result, failure;
  try {
    result = await execute(toolCallId, params, effectiveSignal, onUpdate, ctx);
  } catch (error) {
    failure = error;
  }
  if (!mutation.started) {
    if (failure && effectiveSignal?.aborted) {
      throw new Error(`${failure.message}。${mutation.status()}`, { cause: failure });
    }
    if (failure) throw failure;
    return result;
  }
  const { written } = mutation;
  const after = written && await guard.currentHash(absolutePath).catch(() => undefined);
  if (!written || after?.sha256 !== written.sha256) {
    guard.unverified.add(ledgerKeyOf(owner, absolutePath));
    const reason = failure ? `${failure.message}。` : '';
    throw new Error(`${reason}无法核实 ${absolutePath} 的写入结果，请重新 read 核对后再修改。`, { cause: failure });
  }
  mutation.verified = true;
  guard.commitWrite(owner, absolutePath, written.sha256, written.size);
  try {
    await run?.host('fileWritten', { path: absolutePath, sha256: written.sha256 });
  } catch (_) { /* 宿主可能已取消运行，已核实的本地基线仍然有效。 */ }
  if (failure || effectiveSignal?.aborted) {
    throw new Error(`${failure?.message ?? 'Operation aborted'}。${mutation.status()}`, { cause: failure });
  }
  return result;
}

/**
 * 给 Pi 内置文件工具套上并发控制。
 *
 * - `read`：执行成功后把读到的版本记入账本（供之后的写入做 CAS 基线），读取语义不变；
 * - `write` / `edit`：执行前先认领路径（被别的存活会话占用则拒绝），再用账本基线做 CAS 校验
 *   （磁盘现状与读到的版本不一致则拒绝），通过后交给原工具写入，成功后刷新基线并释放认领。
 *
 * `context` 提供 `conversationId`（认领持有者与账本归属）、`cwd`（相对路径解析基准）、
 * `enabled`（本次运行是否启用）。禁用时原样返回工具，行为与未接入完全一致。
 */
export function withWorkspaceConcurrency(tool, guard, context) {
  if (!tool || typeof tool.execute !== 'function' || !FILE_TOOL_NAMES.has(tool.name)) {
    return tool;
  }
  if (!guard || context?.enabled === false) {
    return tool;
  }
  const execute = tool.execute;
  const owner = String(context?.conversationId || '');
  const defaultCwd = String(context?.cwd || process.cwd());

  const run = context?.run;
  const absoluteOf = (params, ctx) => filePathOf(
    String(ctx?.cwd || defaultCwd),
    String(params?.path ?? ''),
  );

  if (READ_TOOL_NAMES.has(tool.name)) {
    return {
      ...tool,
      async execute(toolCallId, params, signal, onUpdate, ctx) {
        const result = await execute(toolCallId, params, signal, onUpdate, ctx);
        if (result?.isError || signal?.aborted || run?.signal?.aborted) { return result; }
        // 读取成功后才记基线；记录失败不影响读取结果本身。
        const absolutePath = absoluteOf(params, ctx);
        let current;
        try {
          current = await guard.currentHash(absolutePath);
          if (current.exists && owner) {
            guard.recordRead(owner, absolutePath, current.sha256, current.size);
          }
        } catch (_) { /* 基线记录失败不影响读取。 */ }
        await noteFileSource(run, toolCallId, absolutePath, current?.sha256);
        return result;
      },
    };
  }

  // write / edit：认领 + CAS 校验 + 写入 + 刷新基线。
  return {
    ...tool,
    async execute(toolCallId, params, signal, onUpdate, ctx) {
      const absolutePath = absoluteOf(params, ctx);
      const displayPath = String(params?.path ?? absolutePath);

      const claim = guard.claim(absolutePath, owner, { writing: true });
      if (!claim.ok) {
        throw new Error(
          `文件 ${displayPath} 正被会话（${claim.owner || '未知'}）占用，本次写入已取消。`
          + '请稍后重新 read 核对，或先处理其它文件。',
        );
      }

      try {
        const current = await guard.currentHash(absolutePath);
        const expected = owner ? guard.expectedHash(owner, absolutePath) : undefined;

        if (current.exists && guard.unverified.has(ledgerKeyOf(owner, absolutePath))) {
          throw new Error(`上次写入 ${displayPath} 的结果无法核实，请重新 read 该文件后再修改。`);
        }
        if (expected) {
          // 磁盘现状已经不是自己读到的那一版：被别的会话、编辑器或人工改过，拒绝覆盖。
          if (!current.exists || current.sha256 !== expected.sha256) {
            await noteFileSource(run, toolCallId, absolutePath, current.sha256, true);
            throw new Error(
              `文件 ${displayPath} 自你上次读取后已被修改，为避免覆盖他人改动已取消本次写入。`
              + '请重新 read 该文件后再修改。',
            );
          }
        } else if (guard.requireReadBeforeEdit && tool.name === 'edit' && current.exists) {
          throw new Error(`修改 ${displayPath} 前请先 read 该文件，以建立并发基线。`);
        }

        if (context?.mutation) {
          const args = [toolCallId, params, signal, onUpdate, ctx];
          return await executeMutation(execute, args, guard, context, owner, absolutePath, current);
        }
        const result = await execute(toolCallId, params, signal, onUpdate, ctx);
        if (result?.isError || signal?.aborted || run?.signal?.aborted) { return result; }

        // 写入成功后刷新基线：write 的新内容可由入参直接算出，edit 由磁盘现状读取。
        try {
          let after;
          if (tool.name === 'write') {
            const content = Buffer.from(String(params?.content ?? ''), 'utf8');
            after = { sha256: sha256Of(content), size: content.length };
          } else {
            after = await guard.currentHash(absolutePath);
          }
          if (after.sha256 && !signal?.aborted && !run?.signal?.aborted) {
            guard.commitWrite(owner, absolutePath, after.sha256, after.size);
            await run?.host('fileWritten', { path: absolutePath, sha256: after.sha256 });
          }
        } catch (_) { /* 刷新基线或登记来源失败不改变已完成的写入。 */ }

        return result;
      } finally {
        guard.release(absolutePath, owner);
      }
    },
  };
}
