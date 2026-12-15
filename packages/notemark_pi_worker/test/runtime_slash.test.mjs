import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { createWorkerTransport } from '../src/worker.mjs';
import { makeWorkspace } from './fixtures/provider.mjs';

/** 最小宿主替身：只驱动控制帧，不启动模型运行。 */
function createHarness() {
  const input = new PassThrough();
  const output = new PassThrough();
  const frames = [];
  let buffer = '';
  output.on('data', chunk => {
    buffer += chunk.toString('utf8');
    let index = buffer.indexOf('\n');
    while (index >= 0) {
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      if (line) { frames.push(JSON.parse(line)); }
      index = buffer.indexOf('\n');
    }
  });
  const transport = createWorkerTransport(input, output);
  const send = frame => input.write(`${JSON.stringify({ version: 1, ...frame })}\n`);
  const waitFor = async (predicate, timeoutMs = 8000) => {
    const started = Date.now();
    while (Date.now() - started < timeoutMs) {
      const found = frames.find(predicate);
      if (found) { return found; }
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    throw new Error(`frame not found; got ${JSON.stringify(frames.map(frame => frame.type))}`);
  };
  return { transport, frames, send, waitFor };
}

/** 在临时目录里造一份技能目录与提示词模板目录。 */
async function makeToolkit(root) {
  const skillDir = join(root, 'toolkit', 'skills', 'pdf-extract');
  await mkdir(skillDir, { recursive: true });
  await writeFile(join(skillDir, 'SKILL.md'), [
    '---',
    'name: pdf-extract',
    'description: 从 PDF 里取正文',
    '---',
    '',
    '# PDF 提取',
    '正文内容。',
  ].join('\n'), 'utf8');

  const promptDir = join(root, 'toolkit', 'prompts');
  await mkdir(promptDir, { recursive: true });
  await writeFile(join(promptDir, 'summarize.md'), [
    '---',
    'description: 总结给定内容',
    'argument-hint: <内容>',
    '---',
    '',
    '请总结：$1',
  ].join('\n'), 'utf8');

  return {
    skillFiles: { [join(root, 'toolkit', 'skills', 'pdf-extract', 'SKILL.md')]: 'pdf-extract' },
    promptPaths: [promptDir],
  };
}

test('输入框还没有会话标识时按宿主下发的路径列出技能与模板', async () => {
  const workspace = await makeWorkspace();
  try {
    const toolkit = await makeToolkit(workspace.dir);
    const harness = createHarness();
    harness.send({
      type: 'slashCommands',
      id: 'slash-1',
      payload: { conversationId: '', agentDir: workspace.dir, ...toolkit },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'slash-1');
    const listed = event.payload.slashCommands;
    assert.equal(listed.skills.length, 1);
    assert.equal(listed.skills[0].name, 'pdf-extract');
    assert.equal(listed.skills[0].description, '从 PDF 里取正文');
    assert.equal(listed.prompts.length, 1);
    assert.equal(listed.prompts[0].name, 'summarize');
    assert.equal(listed.prompts[0].description, '总结给定内容');
    assert.equal(listed.prompts[0].argumentHint, '<内容>');
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'slash-1');
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('slashCommands 在没有技能与模板时返回空清单', async () => {
  const workspace = await makeWorkspace();
  try {
    const harness = createHarness();
    harness.send({
      type: 'slashCommands',
      id: 'slash-empty',
      payload: { conversationId: 'conv-empty', agentDir: workspace.dir },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'slash-empty');
    assert.deepEqual(event.payload.slashCommands, { prompts: [], skills: [] });
    await harness.waitFor(frame => frame.type === 'end' && frame.id === 'slash-empty');
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('单个 .md 使用宿主目录确定的技能名', async () => {
  const workspace = await makeWorkspace();
  try {
    const flat = join(workspace.dir, 'flat-skills');
    await mkdir(flat, { recursive: true });
    const file = join(flat, 'quick-note.md');
    await writeFile(file, '---\ndescription: 快速笔记\n---\n正文', 'utf8');
    const harness = createHarness();
    harness.send({
      type: 'slashCommands',
      id: 'slash-flat',
      payload: { conversationId: 'conv-flat', agentDir: workspace.dir, skillFiles: { [file]: 'quick-note' } },
    });
    const event = await harness.waitFor(frame => frame.type === 'event' && frame.id === 'slash-flat');
    const skills = event.payload.slashCommands.skills;
    assert.equal(skills.length, 1);
    assert.equal(skills[0].name, 'quick-note');
    assert.equal(skills[0].description, '快速笔记');
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});

test('steer 帧在没有运行中的会话时明确报错', async () => {
  const workspace = await makeWorkspace();
  try {
    const harness = createHarness();
    harness.send({
      type: 'steer',
      id: 'steer-1',
      payload: { conversationId: 'conv-idle', agentDir: workspace.dir, text: '补充' },
    });
    const errorFrame = await harness.waitFor(frame => frame.type === 'error' && frame.id === 'steer-1');
    assert.match(errorFrame.error, /没有运行中的会话/);
    await harness.transport.close();
  } finally {
    await workspace.cleanup();
  }
});
