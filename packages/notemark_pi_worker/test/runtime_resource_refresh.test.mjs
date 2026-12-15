import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, writeFile, utimes } from 'node:fs/promises';
import { join } from 'node:path';
import { resourceFingerprint, SessionHost } from '../src/runtime.mjs';
import { makeWorkspace } from './fixtures/provider.mjs';

const config = {
  providerId: 'custom',
  protocol: 'chat-completions',
  baseUrl: 'http://example.invalid',
  model: 'fixture',
  maxTokens: 256,
  contextBudget: 32000,
  reasoningEffort: '',
};
const request = { model: 'fixture', tools: [], messages: [] };

async function putSkill(root, name, body) {
  const dir = join(root, name);
  await mkdir(dir, { recursive: true });
  await writeFile(join(dir, 'SKILL.md'), [
    '---',
    `name: ${name}`,
    `description: ${name}`,
    '---',
    '',
    body,
  ].join('\n'), 'utf8');
}

test('资源指纹：skill 内容不变则稳定，新增与修改都会变化', async () => {
  const workspace = await makeWorkspace();
  try {
    const skills = join(workspace.dir, 'skills');
    await putSkill(skills, 'alpha', '第一版');
    const files = { [join(skills, 'alpha', 'SKILL.md')]: 'alpha' };
    const first = JSON.stringify(await resourceFingerprint(files, []));

    const second = JSON.stringify(await resourceFingerprint(files, []));
    assert.equal(second, first, '内容不变时指纹应稳定');

    await putSkill(skills, 'beta', '新增技能');
    files[join(skills, 'beta', 'SKILL.md')] = 'beta';
    const added = JSON.stringify(await resourceFingerprint(files, []));
    assert.notEqual(added, first, '新增 skill 应改变指纹');

    // 仅正文变化（mtime/size 改变）也必须反映到指纹。
    const future = new Date(Date.now() + 10_000);
    await writeFile(join(skills, 'alpha', 'SKILL.md'), [
      '---',
      'name: alpha',
      'description: alpha',
      '---',
      '',
      '第二版正文明显更长一些',
    ].join('\n'), 'utf8');
    await utimes(join(skills, 'alpha', 'SKILL.md'), future, future);
    const modified = JSON.stringify(await resourceFingerprint(files, []));
    assert.notEqual(modified, added, '修改 skill 正文应改变指纹');
  } finally {
    await workspace.cleanup();
  }
});

test('会话签名：skill 目录内容变化会改变签名，MCP 配置变化也会改变签名', async () => {
  const workspace = await makeWorkspace();
  try {
    const host = new SessionHost();
    const skills = join(workspace.dir, 'skills');
    await putSkill(skills, 'alpha', '第一版');

    const files = { [join(skills, 'alpha', 'SKILL.md')]: 'alpha' };
    const fp1 = await resourceFingerprint(files, []);
    const paths = { skills: files, prompts: [], extensions: {} };
    const sig1 = host.signatureOf(config, request, [], paths, fp1);
    const sig2 = host.signatureOf(config, request, [], paths, fp1);
    assert.equal(sig2, sig1, '相同资源与配置签名稳定');

    await putSkill(skills, 'beta', '新增技能');
    const fp2 = await resourceFingerprint({ ...files, [join(skills, 'beta', 'SKILL.md')]: 'beta' }, []);
    const sig3 = host.signatureOf(config, request, [], paths, fp2);
    assert.notEqual(sig3, sig1, 'skill 内容变化应改变会话签名，触发重建');

    const mcpPaths = {
      skills: [skills],
      prompts: [],
      extensions: { mcp: { servers: [{ name: 'one', config: { url: 'http://a' } }] } },
    };
    const sigMcp1 = host.signatureOf(config, request, [], mcpPaths, fp2);
    const mcpPathsChanged = {
      ...mcpPaths,
      extensions: { mcp: { servers: [{ name: 'one', config: { url: 'http://b' } }] } },
    };
    const sigMcp2 = host.signatureOf(config, request, [], mcpPathsChanged, fp2);
    assert.notEqual(sigMcp2, sigMcp1, 'MCP 配置变化应改变会话签名，触发重建');

    const sigCwdA = host.signatureOf(config, request, [], paths, fp2, 'C:\\repo-a');
    const sigCwdB = host.signatureOf(config, request, [], paths, fp2, 'C:\\repo-b');
    assert.notEqual(sigCwdA, sigCwdB, '会话工作目录变化必须重建会话');
    await host.dispose();
  } finally {
    await workspace.cleanup();
  }
});

test('会话签名：宿主授权的 Pi 全局扩展清单变化会改变签名', async () => {
  const workspace = await makeWorkspace();
  try {
    const host = new SessionHost();
    const paths = {
      skills: [],
      prompts: [],
      extensions: {},
      extensionFiles: ['C:/pi/agent/extensions/cbmem.ts'],
    };
    const sig1 = host.signatureOf(config, request, [], paths, undefined);
    const sig2 = host.signatureOf(config, request, [], paths, undefined);
    assert.equal(sig2, sig1, '扩展清单不变时签名稳定');

    const withoutFiles = { ...paths, extensionFiles: [] };
    const sigNoFiles = host.signatureOf(config, request, [], withoutFiles, undefined);
    assert.notEqual(sigNoFiles, sig1, '授权扩展被撤销必须重建会话');

    const otherFile = {
      ...paths,
      extensionFiles: ['C:/pi/agent/extensions/other.ts'],
    };
    const sigOther = host.signatureOf(config, request, [], otherFile, undefined);
    assert.notEqual(sigOther, sig1, '授权清单换成别的文件必须重建会话');
    await host.dispose();
  } finally {
    await workspace.cleanup();
  }
});
