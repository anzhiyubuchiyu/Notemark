import { lstat, readFile } from 'node:fs/promises';
import { dirname, join, normalize } from 'node:path';
import { parse } from 'yaml';
import { GROUP_TOOL, registeredGroupOf } from './tools.mjs';

const oneLine = value => String(value ?? '').replace(/\s+/g, ' ').trim();

/** 只解析技能附带的选择策略和服务名，不按依赖声明安装或连接服务。 */
export async function skillPolicy(file) {
  const path = join(dirname(file), 'agents', 'openai.yaml');
  try {
    const info = await lstat(path);
    if (!info.isFile() || info.size > 65536) return { explicitOnly: true };
    const metadata = parse(await readFile(path, 'utf8'));
    const tools = metadata?.dependencies?.tools;
    return {
      explicitOnly: metadata?.policy?.allow_implicit_invocation === false,
      mcp: Array.isArray(tools)
        ? tools.filter(item => item?.type === 'mcp' && typeof item.value === 'string').map(item => item.value)
        : [],
    };
  } catch (error) {
    // 配置缺失时正常发现；无法确认策略时仍允许用户显式点名。
    return error.code === 'ENOENT' ? undefined : { explicitOnly: true };
  }
}

export function applySkillPolicies(result, metadata, servers) {
  const remaining = new Map(metadata);
  const skills = result.skills.map(skill => {
    const path = normalize(skill.filePath);
    const entry = remaining.get(path);
    if (!entry) return skill;
    remaining.delete(path);
    const policy = entry.policy;
    const deps = policy?.mcp?.filter(name => Object.hasOwn(servers, name) && servers[name].exposure !== 'hidden') ?? [];
    return {
      ...skill,
      name: entry.name,
      disableModelInvocation: skill.disableModelInvocation || policy?.explicitOnly === true,
      description: deps.length ? `[MCP ${deps.join('、')}] ${skill.description}` : skill.description,
    };
  });
  // 无有效描述的文件只接受明确点名，不能从正文猜测用途并泄露到自动清单。
  for (const [filePath, { name }] of remaining) {
    if (!skills.some(skill => skill.name === name)) {
      skills.push({ name, description: '', filePath, baseDir: dirname(filePath), disableModelInvocation: true });
    }
  }
  return { ...result, skills };
}

function shorten(text, limit) {
  if (text.length <= limit) return text;
  if (limit < 2) return '';
  return text.slice(0, limit - 1).toWellFormed().trimEnd() + '…';
}

/** 优先保留所有入口名。短说明用不完的预算交给长说明。 */
function catalogLines(entries, budget) {
  let remaining = budget - entries.reduce((n, item) => n + item.name.length + 5, 0);
  const sorted = [...entries].sort((a, b) => a.summary.length - b.summary.length);
  for (const [i, item] of sorted.entries()) {
    item.summary = shorten(item.summary, Math.floor(remaining / (sorted.length - i)));
    remaining -= item.summary.length;
  }
  return entries.map(({ name, summary }) => summary ? `- ${name} · ${summary}` : `- ${name}`).join('\n');
}

/** 宿主按名读取时只保留一份清单。没有按名入口时由 Pi 根据可用文件工具渲染路径。 */
export function configureSkillCatalog(options, skills, active, contextBudget) {
  delete options.sections.skills;
  options.skills = skills;
  if (!active.includes('skill')) return;
  const entries = skills.filter(skill => !skill.disableModelInvocation).map(skill => ({
    name: oneLine(skill.name), summary: shorten(oneLine(skill.description), 1024),
  }));
  options.skills = [];
  if (!entries.length) return;
  // 约占上下文的 2%，按每个 token 约四字节折算，中文说明按实际字节比例缩放。
  const sample = entries.map(item => item.name + item.summary).join('\n');
  const budget = contextBudget > 0
    ? Math.floor(contextBudget * 0.02 * 4 * sample.length / Buffer.byteLength(sample)) : 8000;
  options.sections.skills = '可用技能（按名称调用 skill 读取 SKILL.md）\n' + catalogLines(entries, budget);
}

/** 只列出本轮授权的业务组。按名称声明具体参数仍由 Pi 的下一次工具装配负责。 */
export function configureHostGroups(options, tools, active) {
  delete options.sections.notemark_tools;
  if (!active.includes('tool_search')) return;
  const groups = [...new Set(tools.map(registeredGroupOf).filter(Boolean))];
  if (!groups.length) return;
  options.sections.notemark_tools = [
    `NoteMark 按需工具组：${groups.join('、')}。`,
    '仅搜索未声明的工具。已知完整工具名时直接用它作 tool_search 查询，否则用动作和对象并设 limit 为 1–3。按下次请求的声明调用。',
    active.includes(GROUP_TOOL) ? `同组多项操作可用 ${GROUP_TOOL} 加载整组，group 须填上列组名。` : '',
  ].join('\n');
}

/** Pi 在 mcp_servers 中列出需要检索或脚本的服务。这里列出已注册且可直接调用的服务。 */
export function directMcpSection(tools, active) {
  const services = new Map();
  for (const { name, namespace, exposure } of tools) {
    if (exposure !== 'direct' || !active.has(name) || !namespace?.name.startsWith('mcp__')) continue;
    const summary = oneLine(namespace.description) || oneLine(namespace.instructions);
    if (summary) services.set(namespace.name, shorten(summary, 250));
  }
  if (!services.size) return '';
  const entries = [...services.keys()].sort().map(name => ({ name, summary: services.get(name) }));
  return '可直接调用的 MCP 服务及用途（按已声明的工具名调用）\n' + catalogLines(entries, 4096);
}

const environmentNames = new Set([
  'PATH', 'HOME', 'USER', 'SHELL', 'PWD', 'TMPDIR', 'TEMP', 'TMP', 'LANG', 'TERM', 'XDG_CONFIG_HOME',
]);

/** 只匹配已注册的技能。链接中的地址只用于比对，不作为额外的文件读取来源。 */
function mentionedSkills(text, skills) {
  if (!text.includes('$')) return [];
  const plain = text.replace(/```[\s\S]*?(?:```|$)|`[^`\n]*`/g, ' ');
  const selected = new Set();
  const mentions = /\[\$([^\]\n]+)\]\s*\(([^)\n]+)\)|(?<![\\$])\$([\w:-]+|[\p{L}\p{N}_-]+)/gu;
  for (const [, , link, name] of plain.matchAll(mentions)) {
    if (name && environmentNames.has(name.toUpperCase())) continue;
    const path = link && normalize(link.trim().replace(/^skill:\/\//, ''));
    const skill = skills.find(item => path ? normalize(item.filePath) === path : item.name === name);
    if (skill) selected.add(skill);
  }
  return selected;
}

/** 点名正文只随本轮模型请求投影，工具轮与重试复用，不改写会话或引导原文。 */
export class TurnSkillMentions {
  constructor(skills) {
    this.skills = skills;
    this.pending = new Set();
    this.loaded = new Map();
    this.remaining = 24000;
  }

  accept(text) {
    if (!this.skills.length) return;
    const slash = /^\/skill:([^\s]+)/.exec(text)?.[1];
    for (const skill of mentionedSkills(text, this.skills)) {
      if (skill.name !== slash && !this.loaded.has(skill)) this.pending.add(skill);
    }
  }

  async context() {
    for (const skill of this.pending) {
      const { filePath, name } = skill;
      let block;
      try {
        const source = this.remaining > 0 ? await readFile(filePath, 'utf8') : '';
        let length = Math.min(this.remaining, source.length);
        if (length && source.codePointAt(length - 1) > 0xffff) length--;
        const rest = !length || length < source.length
          ? `\n请继续调用 skill 读取，name=${name}，offset=${length}。` : '';
        block = `【本轮点名技能 ${name} · ${filePath}】\n${source.slice(0, length)}${rest}`;
        this.remaining -= length;
      } catch {
        block = `点名技能 ${name} 读取失败，请说明并使用可用的替代方式。`;
      }
      this.loaded.set(skill, block);
    }
    this.pending.clear();
    return [...this.loaded.values()].join('\n\n');
  }
}
