import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { SessionHost } from '../../src/runtime.mjs';
import { createHostRecorder, makeWorkspace, startFixtureProvider, usageFixture } from './provider.mjs';

export const tool = name => ({ name, description: name, parameters: { type: 'object', properties: {} } });
export const messages = request => request.body.messages.map(item => typeof item.content === 'string'
  ? item.content : (item.content ?? []).map(part => part.text).join('')).join('\n');
export const tools = request => request.body.tools?.map(item => item.function.name) ?? [];

export async function scenario(t, reply, overrides) {
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider((body, index) => ({
    usage: usageFixture, ...(reply?.(body, index) ?? { text: '收到' }),
  }));
  const host = new SessionHost();
  const recorder = createHostRecorder(overrides);
  t.after(async () => {
    await host.dispose();
    await provider.close();
    await workspace.cleanup();
  });
  const payload = {
    agentDir: workspace.dir, cwd: workspace.dir, conversationId: 'discovery',
    config: { providerId: 'custom', protocol: 'chat-completions', baseUrl: provider.baseUrl,
      model: 'fixture', maxTokens: 256, contextBudget: 32000 },
    request: { model: 'fixture', systemPrompt: '自定义宿主提示', messages: [], tools: [tool('skill')] },
    builtinTools: ['read'], skillFiles: {}, maxTurns: 5,
  };
  async function skill(name, description, body, flags = '') {
    const dir = join(workspace.dir, 'skills', name);
    await mkdir(dir, { recursive: true });
    const file = join(dir, 'SKILL.md');
    await writeFile(file, ['---', 'name: ' + name, 'description: ' + description, flags, '---', body].join('\n'), 'utf8');
    payload.skillFiles[file] = name;
  }
  const changes = [];
  const events = [];
  const run = (text, input = {}, current = recorder) => host.run({ ...payload, input: { text, ...input } },
    current.host, (kind, event) => {
      if (kind === 'event') events.push(event);
      if (event?.capability) changes.push(event.capability);
    }, new AbortController().signal);
  return { payload, run, skill, host, recorder, requests: provider.requests, changes, events };
}
