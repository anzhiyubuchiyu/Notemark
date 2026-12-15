import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdir } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { SessionManager } from '@earendil-works/pi-coding-agent';
import { sessionFileFor } from '../src/runtime.mjs';
import { makeWorkspace } from './fixtures/provider.mjs';

test('会话路径与宿主一致，子代理与主会话各自独立', () => {
  const ids = ['conv-a', 'conv-a--sub--1', '会话#1', '../project'];
  const files = ids.map(id => sessionFileFor('agent', id));
  assert.equal(new Set(files).size, ids.length);
  for (const [i, id] of ids.entries()) {
    const hash = createHash('sha256').update(id, 'utf8').digest('hex');
    assert.equal(files[i], join('agent', 'sessions', 'notemark', hash + '.jsonl'));
    assert.equal(sessionFileFor('agent', ' ' + id + ' '), files[i]);
  }
});

test('Pi 通过指定路径建档并在工作目录切换后恢复同一会话', async t => {
  const workspace = await makeWorkspace();
  t.after(workspace.cleanup);
  const file = sessionFileFor(workspace.dir, 'conv-abc');
  const dir = dirname(file);
  await mkdir(dir, { recursive: true });
  const first = SessionManager.open(file, dir, workspace.dir);
  first.appendMessage({ role: 'user', content: '保留的上下文', timestamp: Date.now() });
  const second = SessionManager.open(file, dir, dir);
  assert.equal(second.getSessionFile(), file);
  assert.equal(second.getSessionId(), first.getSessionId());
  assert.equal(second.getCwd(), dir);
  assert.equal(second.buildSessionContext().messages.at(-1).content, '保留的上下文');
});
