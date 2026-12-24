import test from 'node:test';
import assert from 'node:assert/strict';
import { access, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { createCodemodeExtension, createEditToolDefinition, createWriteToolDefinition } from '@earendil-works/pi-coding-agent';
import { WorkspaceGuard, sha256Of } from '../src/concurrency.mjs';
import { sessionTools } from '../src/pi_session.mjs';

async function workspace(t) {
  const root = resolve(import.meta.dirname, '../../../dshtmp');
  await mkdir(root, { recursive: true });
  const cwd = await mkdtemp(join(root, 'nm-mutation-'));
  t.after(() => rm(cwd, { recursive: true, force: true }));
  const path = join(cwd, 'a.txt');
  const guard = new WorkspaceGuard();
  const written = [];
  const run = { host: async (method, payload) => { if (method === 'fileWritten') written.push(payload); } };
  function install(overrides, options = {}) {
    const runtime = { cwd, conversationId: 'a', revokedTools: new Set(), run, ...options };
    const operations = overrides && { access, readFile, mkdir: dir => mkdir(dir, { recursive: true }), writeFile, ...overrides };
    const definitions = {
      edit: createEditToolDefinition(cwd, { operations }),
      write: createWriteToolDefinition(cwd, { operations }),
    };
    const tools = sessionTools(runtime, { workspaceGuard: guard }, []);
    const installed = {};
    tools.extension({ registerTool(tool) { installed[tool.name] = tool; } });
    tools.installBuiltins({ getToolDefinition: name => definitions[name] }, Object.keys(definitions), operations);
    return installed;
  }
  return { path, guard, written, install };
}

test('Pi CodeMode 并行失败先返回 cancelled 时，提示核实文件，后台写入仍刷新基线', { timeout: 10000 }, async t => {
  const { guard, path, install, written } = await workspace(t);
  const started = Promise.withResolvers();
  const resume = Promise.withResolvers();
  const write = install({ async writeFile(file, content) {
    started.resolve();
    await resume.promise;
    await writeFile(file, content, 'utf8');
  } }).write;
  const runtime = { conversationId: 'a', revokedTools: new Set() };
  const tools = sessionTools(runtime, { workspaceGuard: guard }, []);
  let script;
  tools.extensionFactory({ name: 'codemode', factory: createCodemodeExtension({ models: false }) }).factory({
    registerTool: tool => { script = tool; }, getAllTools: () => [],
  });
  let nested;
  const ctx = {
    sessionManager: { getBranch: () => [] },
    tools: [write, { name: 'fail', description: 'fail', parameters: { type: 'object', properties: {} } }],
    async executeTool(name, args, { signal }) {
      if (name === 'fail') {
        await started.promise;
        return { toolCall: { id: name }, isError: true, result: { content: [{ type: 'text', text: 'parallel failure' }] } };
      }
      nested = write.execute(name, args, signal).catch(error => error);
      const error = await nested;
      return { toolCall: { id: name }, isError: true, result: { content: [{ type: 'text', text: error.message }] } };
    },
  };
  const code = `await Promise.all([tools.write({path: ${JSON.stringify(path)}, content: 'two'}), tools.fail({})])`;
  const result = await script.execute('script', { code }, undefined, undefined, ctx);
  try {
    assert.equal(result.isError, true);
    assert.equal(result.details.calls.find(call => call.name === 'write')?.status, 'cancelled');
    assert.match(result.content.map(item => item.text).join(''), /parallel failure[\s\S]*Re-read the affected files/);
    assert.equal(guard.claims.size, 1);
  } finally {
    resume.resolve();
    await nested;
  }
  assert.deepEqual(written, [{ path, sha256: sha256Of('two') }]);
  assert.equal(guard.expectedHash('a', path).sha256, sha256Of('two'));
});

test('整轮先取消，即使没有单次工具信号也不应新建文件', async t => {
  const { path, guard, written, install } = await workspace(t);
  const run = { signal: AbortSignal.abort(), host: async (_, payload) => written.push(payload) };
  await assert.rejects(install({}, { run }).write.execute('cancel', { path, content: 'new' }), /未写入.*read/);
  await assert.rejects(readFile(path), { code: 'ENOENT' });
  assert.equal(guard.expectedHash('a', path), undefined);
  assert.deepEqual(written, []);
});

test('整轮在落笔期间取消，宿主已关闭也保留核实过的本地基线', async t => {
  const { path, guard, install } = await workspace(t);
  const controller = new AbortController();
  const run = { signal: controller.signal, host: async () => { throw new Error('Run cancelled'); } };
  const write = install({ async writeFile(file, content) {
    controller.abort();
    await writeFile(file, content, 'utf8');
  } }, { run }).write;
  await assert.rejects(write.execute('cancel', { path, content: 'new' }), /已写入.*read/);
  assert.equal(guard.expectedHash('a', path).sha256, sha256Of('new'));
  assert.equal(guard.claims.size, 0);
});

test('默认文件操作保留 Pi 的成功结果、编辑差异与来源，普通匹配失败不更新基线', async t => {
  const { path, guard, install, written } = await workspace(t);
  const { edit, write } = install();
  await write.execute('new', { path: 'a.txt', content: 'one' });
  const result = await edit.execute('change', { path: 'a.txt', edits: [{ oldText: 'one', newText: 'two' }] });
  assert.match(result.details.diff, /two/);
  await assert.rejects(edit.execute('miss', { path, edits: [{ oldText: 'one', newText: 'three' }] }), /Could not find/);
  assert.deepEqual(written, [{ path, sha256: sha256Of('one') }, { path, sha256: sha256Of('two') }]);
  assert.equal(guard.expectedHash('a', path).sha256, sha256Of('two'));
});

for (const reason of ['落笔操作抛错', '文件被删除']) {
  test(`取消时${reason}，不凭目标内容认领写入`, async t => {
    const { path, guard, install, written } = await workspace(t);
    await writeFile(path, 'one', 'utf8');
    guard.recordRead('a', path, sha256Of('one'), 3);
    const controller = new AbortController();
    const write = install({ async writeFile(file, content) {
      controller.abort();
      await writeFile(file, content, 'utf8');
      if (reason === '落笔操作抛错') throw new Error('I/O error');
      await rm(file);
    } }).write;
    await assert.rejects(write.execute('cancel', { path, content: 'two' }, controller.signal), /无法核实.*read/);
    assert.deepEqual(written, []);
    assert.equal(guard.expectedHash('a', path).sha256, sha256Of('one'));
    assert.equal(guard.claims.size, 0);
  });
}

for (const name of ['edit', 'write']) {
  test(`Pi ${name} 等待期间外部改写，实际落笔前仍能阻止覆盖`, async t => {
    const { path, guard, written, install } = await workspace(t);
    await writeFile(path, 'one', 'utf8');
    guard.recordRead('a', path, sha256Of('one'), 3);
    const change = () => writeFile(path, 'other', 'utf8');
    const tool = install({ mkdir: change, async readFile(file) {
      const buffer = await readFile(file);
      await change();
      return buffer;
    } })[name];
    const params = name === 'edit' ? { path, edits: [{ oldText: 'one', newText: 'two' }] } : { path, content: 'two' };
    await assert.rejects(tool.execute('race', params), /已被修改.*read/);
    assert.equal(await readFile(path, 'utf8'), 'other');
    assert.deepEqual(written, []);
    assert.equal(guard.expectedHash('a', path).sha256, sha256Of('one'));
  });

  test(`Pi ${name} 在真正写入前取消，保留原基线，不认领外部的同内容改动`, async t => {
    const { path, guard, written, install } = await workspace(t);
    await writeFile(path, 'one', 'utf8');
    guard.recordRead('a', path, sha256Of('one'), 3);
    const controller = new AbortController();
    async function interrupt() {
      controller.abort();
      await writeFile(path, 'two', 'utf8');
    }
    const tool = install({ mkdir: interrupt, access: interrupt })[name];
    const params = name === 'edit' ? { path, edits: [{ oldText: 'one', newText: 'two' }] } : { path, content: 'two' };
    await assert.rejects(tool.execute('cancel', params, controller.signal), /Operation aborted.*未写入.*read/);
    assert.deepEqual(written, []);
    assert.equal(guard.expectedHash('a', path).sha256, sha256Of('one'));
    await assert.rejects(install().write.execute('continue', { path, content: 'three' }), /已被修改/);
  });

  test(`Pi ${name} 取消后磁盘被第三方改动，来源和基线均不能认领`, async t => {
    const { path, guard, written, install } = await workspace(t);
    await writeFile(path, 'one', 'utf8');
    const controller = new AbortController();
    const tool = install({ async writeFile(file, content) {
      controller.abort();
      await writeFile(file, content, 'utf8');
      await writeFile(file, 'third party', 'utf8');
    } })[name];
    const params = name === 'edit' ? { path, edits: [{ oldText: 'one', newText: 'two' }] } : { path, content: 'two' };
    await assert.rejects(tool.execute('cancel', params, controller.signal), /Operation aborted.*无法核实.*read/);
    assert.deepEqual(written, []);
    assert.equal(guard.expectedHash('a', path), undefined);
    await assert.rejects(install().write.execute('retry', { path, content: 'three' }), /read/);
    assert.equal(await readFile(path, 'utf8'), 'third party');
    guard.recordRead('a', path, sha256Of('third party'), 11);
    await install().write.execute('continue', { path, content: 'four' });
    assert.equal(await readFile(path, 'utf8'), 'four');
  });

  test(`Pi ${name} 超时先返回时，同一路径保持互斥，落笔后才释放并刷新基线`, { timeout: 5000 }, async t => {
    const { path, guard, written, install } = await workspace(t);
    await writeFile(path, 'one', 'utf8');
    guard.recordRead('a', path, sha256Of('one'), 3);
    const started = Promise.withResolvers();
    const resume = Promise.withResolvers();
    const finished = Promise.withResolvers();
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const tool = install({ async writeFile(file, content) {
      started.resolve();
      await resume.promise;
      await writeFile(file, content, 'utf8');
      finished.resolve();
    } }, { toolTimeoutMs: 1000 })[name];
    const params = name === 'edit' ? { path, edits: [{ oldText: 'one', newText: 'two' }] } : { path, content: 'two' };
    const pending = tool.execute('slow', params).catch(error => error);
    await started.promise;
    t.mock.timers.tick(1001);
    const error = await pending;
    try {
      assert.match(error.message, /工具执行超时.*写入.*read/);
      assert.equal(guard.claims.size, 1);
      for (const conversationId of ['a', 'b']) {
        const retry = install({}, { conversationId }).write.execute('retry', { path, content: 'lost' });
        await assert.rejects(retry, /占用|写入中/);
      }
    } finally {
      resume.resolve();
      await finished.promise;
    }
    while (guard.claims.size) await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(written, [{ path, sha256: sha256Of('two') }]);
    await install().write.execute('continue', { path, content: 'three' });
    assert.equal(await readFile(path, 'utf8'), 'three');
  });

  test(`Pi ${name} 在写入中取消，已落笔的版本允许同一会话继续写入`, async t => {
    const { path, guard, written, install } = await workspace(t);
    const initial = 'one\r\n末行';
    const after = 'two\r\n末行';
    await writeFile(path, initial, 'utf8');
    guard.recordRead('a', path, sha256Of(initial), Buffer.byteLength(initial));
    const controller = new AbortController();
    const tool = install({ async writeFile(file, content) {
      controller.abort();
      await writeFile(file, content, 'utf8');
    } })[name];
    const params = name === 'edit' ? { path, edits: [{ oldText: 'one', newText: 'two' }] } : { path, content: after };
    const error = await tool.execute('cancel', params, controller.signal).catch(error => error);
    assert.equal(await readFile(path, 'utf8'), after);
    await install().write.execute('continue', { path, content: 'three' });
    assert.deepEqual(written, [{ path, sha256: sha256Of(after) }, { path, sha256: sha256Of('three') }]);
    assert.match(error.message, /Operation aborted.*已写入.*read/);
    assert.equal(guard.claims.size, 0);
  });
}
