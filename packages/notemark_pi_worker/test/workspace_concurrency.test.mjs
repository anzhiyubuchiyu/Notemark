import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile, mkdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  WorkspaceGuard,
  withWorkspaceConcurrency,
  fileGuardEnabledOf,
  sha256Of,
  FILE_TOOL_NAMES,
} from '../src/concurrency.mjs';

/** 建立临时工作目录，测试结束自动清理。 */
async function withWorkspace(fn) {
  const dir = await mkdtemp(join(tmpdir(), 'nm-concurrency-'));
  try {
    return await fn(dir);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

/**
 * 构造与 Pi 内置工具同形的最小文件工具：参数用 path，行为落到真实文件系统，
 * 便于验证包裹层的认领与 CAS 逻辑（不依赖 pi SDK）。
 */
function fakeTool(name) {
  if (name === 'read') {
    return {
      name: 'read',
      async execute(_id, params, _signal, _onUpdate, ctx) {
        const text = await readFile(join(ctx.cwd, params.path), 'utf8');
        return { content: [{ type: 'text', text }] };
      },
    };
  }
  if (name === 'write') {
    return {
      name: 'write',
      async execute(_id, params, _signal, _onUpdate, ctx) {
        const absolute = join(ctx.cwd, params.path);
        await mkdir(join(absolute, '..'), { recursive: true }).catch(() => {});
        await writeFile(absolute, params.content, 'utf8');
        return { content: [{ type: 'text', text: `wrote ${params.path}` }] };
      },
    };
  }
  // edit：按 edits[] 逐个替换（与 Pi 的 oldText→newText 语义一致）。
  return {
    name: 'edit',
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const absolute = join(ctx.cwd, params.path);
      let text = await readFile(absolute, 'utf8');
      for (const edit of params.edits) {
        text = text.replace(edit.oldText, () => edit.newText);
      }
      await writeFile(absolute, text, 'utf8');
      return { content: [{ type: 'text', text: `edited ${params.path}` }] };
    },
  };
}

const ctxOf = cwd => ({ cwd });

test('fileGuardEnabledOf 缺省启用、显式 false 关闭', () => {
  assert.equal(fileGuardEnabledOf(undefined), true);
  assert.equal(fileGuardEnabledOf(true), true);
  assert.equal(fileGuardEnabledOf({}), true);
  assert.equal(fileGuardEnabledOf({ enabled: true }), true);
  assert.equal(fileGuardEnabledOf(false), false);
  assert.equal(fileGuardEnabledOf({ enabled: false }), false);
});

test('FILE_TOOL_NAMES 只覆盖内置 read/write/edit', () => {
  assert.deepEqual([...FILE_TOOL_NAMES].sort(), ['edit', 'read', 'write']);
});

test('read 记录版本基线，write 在文件未变时成功并刷新基线', async () => {
  await withWorkspace(async dir => {
    await writeFile(join(dir, 'a.txt'), 'hello', 'utf8');
    const guard = new WorkspaceGuard();
    const read = withWorkspaceConcurrency(fakeTool('read'), guard, { conversationId: 's1' });
    const write = withWorkspaceConcurrency(fakeTool('write'), guard, { conversationId: 's1' });

    await read.execute('c1', { path: 'a.txt' }, undefined, undefined, ctxOf(dir));
    const base = guard.expectedHash('s1', join(dir, 'a.txt'));
    assert.equal(base.sha256, sha256Of(Buffer.from('hello', 'utf8')));

    await write.execute('c2', { path: 'a.txt', content: 'world' }, undefined, undefined, ctxOf(dir));
    assert.equal(await readFile(join(dir, 'a.txt'), 'utf8'), 'world');
    // 写入后基线更新为新内容，供同一会话后续操作使用。
    assert.equal(guard.expectedHash('s1', join(dir, 'a.txt')).sha256, sha256Of(Buffer.from('world', 'utf8')));
  });
});

test('read 之后文件被外部改写，write 被 CAS 拒绝且不覆盖', async () => {
  await withWorkspace(async dir => {
    await writeFile(join(dir, 'a.txt'), 'hello', 'utf8');
    const guard = new WorkspaceGuard();
    const read = withWorkspaceConcurrency(fakeTool('read'), guard, { conversationId: 's1' });
    const write = withWorkspaceConcurrency(fakeTool('write'), guard, { conversationId: 's1' });

    await read.execute('c1', { path: 'a.txt' }, undefined, undefined, ctxOf(dir));
    // 模拟另一个会话/编辑器在读取之后改写了文件。
    await writeFile(join(dir, 'a.txt'), 'changed by other', 'utf8');

    await assert.rejects(
      () => write.execute('c2', { path: 'a.txt', content: 'mine' }, undefined, undefined, ctxOf(dir)),
      /已被修改/,
    );
    // 拒绝后磁盘内容保持他人的版本。
    assert.equal(await readFile(join(dir, 'a.txt'), 'utf8'), 'changed by other');
  });
});

test('同一会话连续 edit 可用：每次写入后刷新基线', async () => {
  await withWorkspace(async dir => {
    await writeFile(join(dir, 'a.txt'), 'one', 'utf8');
    const guard = new WorkspaceGuard();
    const read = withWorkspaceConcurrency(fakeTool('read'), guard, { conversationId: 's1' });
    const edit = withWorkspaceConcurrency(fakeTool('edit'), guard, { conversationId: 's1' });

    await read.execute('r', { path: 'a.txt' }, undefined, undefined, ctxOf(dir));
    await edit.execute('e1', { path: 'a.txt', edits: [{ oldText: 'one', newText: 'two' }] }, undefined, undefined, ctxOf(dir));
    await edit.execute('e2', { path: 'a.txt', edits: [{ oldText: 'two', newText: 'three' }] }, undefined, undefined, ctxOf(dir));
    assert.equal(await readFile(join(dir, 'a.txt'), 'utf8'), 'three');
  });
});

test('跨会话认领互斥：路径被别的存活会话占用时拒绝写入', async () => {
  await withWorkspace(async dir => {
    await writeFile(join(dir, 'a.txt'), 'hello', 'utf8');
    const guard = new WorkspaceGuard();
    const abs = join(dir, 'a.txt');
    // 会话 A 占用该路径。
    assert.equal(guard.claim(abs, 'A').ok, true);

    const writeB = withWorkspaceConcurrency(fakeTool('write'), guard, { conversationId: 'B' });
    await assert.rejects(
      () => writeB.execute('c', { path: 'a.txt', content: 'b' }, undefined, undefined, ctxOf(dir)),
      /占用/,
    );
    // 内容未被会话 B 改动。
    assert.equal(await readFile(abs, 'utf8'), 'hello');
  });
});

test('认领带租约：过期后可被其它会话认领', () => {
  let now = 1000;
  const guard = new WorkspaceGuard({ clock: () => now, leaseMs: 500 });
  const abs = '/tmp/x/lease.txt';
  assert.equal(guard.claim(abs, 'A').ok, true);
  // 未过期时其他会话被拒。
  assert.equal(guard.claim(abs, 'B').ok, false);
  // 时间前进到租约之外，A 的认领失效，B 可以认领。
  now += 600;
  assert.equal(guard.claim(abs, 'B').ok, true);
});

test('认领只能由持有者释放，释放后他人可认领', () => {
  const guard = new WorkspaceGuard();
  const abs = '/tmp/x/release.txt';
  guard.claim(abs, 'A');
  guard.release(abs, 'B'); // 非持有者释放无效
  assert.equal(guard.claim(abs, 'B').ok, false);
  guard.release(abs, 'A');
  assert.equal(guard.claim(abs, 'B').ok, true);
});

test('write 新建文件成功并建立基线', async () => {
  await withWorkspace(async dir => {
    const guard = new WorkspaceGuard();
    const write = withWorkspaceConcurrency(fakeTool('write'), guard, { conversationId: 's1' });
    await write.execute('c', { path: 'new/dir/file.txt', content: 'fresh' }, undefined, undefined, ctxOf(dir));
    assert.equal(await readFile(join(dir, 'new/dir/file.txt'), 'utf8'), 'fresh');
    assert.equal(
      guard.expectedHash('s1', join(dir, 'new/dir/file.txt')).sha256,
      sha256Of(Buffer.from('fresh', 'utf8')),
    );
  });
});

test('requireReadBeforeEdit 开启时，未读就 edit 既有文件被拒', async () => {
  await withWorkspace(async dir => {
    await writeFile(join(dir, 'a.txt'), 'hello', 'utf8');
    const guard = new WorkspaceGuard({ requireReadBeforeEdit: true });
    const edit = withWorkspaceConcurrency(fakeTool('edit'), guard, { conversationId: 's1' });
    await assert.rejects(
      () => edit.execute('e', { path: 'a.txt', edits: [{ oldText: 'hello', newText: 'x' }] }, undefined, undefined, ctxOf(dir)),
      /先 read/,
    );
    assert.equal(await readFile(join(dir, 'a.txt'), 'utf8'), 'hello');
  });
});

test('禁用时原样返回工具，不改变行为', async () => {
  await withWorkspace(async dir => {
    await writeFile(join(dir, 'a.txt'), 'hello', 'utf8');
    const guard = new WorkspaceGuard();
    const raw = fakeTool('write');
    const wrapped = withWorkspaceConcurrency(raw, guard, { conversationId: 's1', enabled: false });
    assert.equal(wrapped, raw);
  });
});

test('失败、取消和抛错都不登记写入来源或改变基线', async () => {
  await withWorkspace(async dir => {
    const guard = new WorkspaceGuard();
    const calls = [];
    const controller = new AbortController();
    const run = { host: async method => calls.push(method), signal: controller.signal, fileNotes: new Map() };
    const write = execute => withWorkspaceConcurrency({ name: 'write', execute }, guard, { conversationId: 's', cwd: dir, run });
    const args = { path: 'failed', content: 'never' };
    await assert.rejects(write(async () => { throw new Error('failed'); }).execute('error', args), /failed/);
    await write(async () => ({ isError: true })).execute('failed', args);
    await write(async () => { controller.abort(); return {}; }).execute('aborted', args);
    assert.deepEqual(calls, []);
    assert.equal(guard.expectedHash('s', join(dir, args.path)), undefined);
    assert.equal(guard.claims.size, 0);
  });
});

test('宿主无法确认来源时为 unknown，删除后仍拒绝覆盖，外部来源不冒充 human', async () => {
  await withWorkspace(async dir => {
    const guard = new WorkspaceGuard();
    const path = join(dir, 'file.txt');
    await writeFile(path, 'old');
    const run = { fileNotes: new Map(), host: async () => { throw new Error('offline'); } };
    const tool = name => withWorkspaceConcurrency(fakeTool(name), guard, { conversationId: 's', cwd: dir, run });
    await tool('read').execute('r', { path: 'file.txt' }, undefined, undefined, ctxOf(dir));
    assert.equal(run.fileNotes.get('r').header, '[FileState: last_modified_by=unknown]');
    await rm(path);
    await assert.rejects(tool('write').execute('w', { path: 'file.txt', content: 'mine' }), /已被修改/);
    assert.equal(run.fileNotes.get('w').header, '[FileConflict: modified_by=unknown]');
    await assert.rejects(readFile(path), { code: 'ENOENT' });
  });
});

test('guard 为 null 时不包裹', () => {
  const raw = fakeTool('read');
  const wrapped = withWorkspaceConcurrency(raw, null, { conversationId: 's1' });
  assert.equal(wrapped, raw);
});
