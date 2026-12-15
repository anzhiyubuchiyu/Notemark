import assert from 'node:assert/strict';
import test from 'node:test';

import { truncateWireBody } from '../src/runtime.mjs';

test('wire 请求体超过首尾上限时截断并保留首尾', () => {
  const text = `${'a'.repeat(40 * 1024)}${'b'.repeat(40 * 1024)}`;
  const truncated = truncateWireBody(text);
  assert.ok(truncated.length < 70 * 1024, `got ${truncated.length}`);
  assert.ok(truncated.startsWith('a'.repeat(32 * 1024)));
  assert.ok(truncated.endsWith('b'.repeat(32 * 1024)));
  assert.match(truncated, /中间省略 \d+ 字符/);
});

test('wire 请求体在首尾上限内保持原样', () => {
  const text = 'x'.repeat(64 * 1024);
  assert.equal(truncateWireBody(text), text);
});