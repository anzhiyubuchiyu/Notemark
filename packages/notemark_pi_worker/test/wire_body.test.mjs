import assert from 'node:assert/strict';
import test from 'node:test';

import { truncateWireBody } from '../src/runtime.mjs';
import { WireDiagnostics } from '../src/wire_diagnostics.mjs';

test('无响应、HTTP 失败与中断有独立状态，凭据和工具正文不进入摘要', () => {
  const wire = new WireDiagnostics();
  const begin = () => wire.begin({ tools: [{ name: 'read', description: 'secret' }] },
    'https://user:secret@example.org/api?token=secret', '', 0);
  begin();
  assert.equal(wire.take().diagnostics.stopReason, 'no_response');
  assert.equal(wire.take(), undefined);
  begin();
  wire.response({ status: 503, headers: { 'Set-Cookie': 'secret', 'x-request-id': '123' } });
  const failure = wire.take();
  assert.equal(failure.diagnostics.stopReason, 'http_error');
  assert.equal(failure.responseHeaders['x-request-id'], '123');
  assert.doesNotMatch(JSON.stringify(failure), /secret/);
  begin();
  assert.equal(wire.take(true).diagnostics.stopReason, 'aborted');
});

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