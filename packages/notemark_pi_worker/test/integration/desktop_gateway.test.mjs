import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { makeWorkspace, startFixtureProvider, usageFixture } from '../fixtures/provider.mjs';

const expected = new Map([
  ['搜索笔记', 'read_notes'], ['查询待办', 'read_todos'], ['搜索知识库', 'read_library_items'],
  ['新建待办', 'todo_update'], ['搜索项目记忆', 'search_memory_graph'],
  ['查看会话记录', 'read_conversation_history'], ['更新主题', 'write_theme'], ['读取附件', 'list_attachments'],
]);
const bytes = data => Buffer.byteLength(JSON.stringify(data));
const names = request => request.body.tools.map(t => t.function.name);
const search = query => ({ name: 'tool_search', arguments: { query, limit: 1 } });

test('桌面工具目录 → Dart 网关 → 打包版 Pi Worker → 本地模型服务', async t => {
  const workspace = await makeWorkspace();
  const skill = join(workspace.dir, 'skills', 'review');
  await mkdir(skill, { recursive: true });
  await writeFile(join(skill, 'SKILL.md'), '---\nname: review\ndescription: 核查数据\n---\n核对项目附表', 'utf8');
  const queries = [...expected.keys()];
  const steps = [
    null, null, null, null,
    ...queries.flatMap(query => [search(query), null]),
    search('搜索笔记'), { name: 'read_notes', arguments: { action: 'search', query: '预算' } }, null, null,
  ];
  const provider = await startFixtureProvider((_, index) => ({
    usage: usageFixture,
    ...(steps[index] ? { toolCall: { id: 'c' + index, ...steps[index] } } : { text: '收到' }),
  }));
  t.after(async () => {
    await provider.close();
    await workspace.cleanup();
  });
  const local = path => fileURLToPath(new URL(path, import.meta.url));
  // Windows 上 Flutter 的 dart 命令是批处理，直接使用工作区 SDK 可避免启动 shell。
  const { flutterRoot } = JSON.parse(await readFile(local('../../../../.dart_tool/package_config.json'), 'utf8'));
  const dart = flutterRoot && process.platform === 'win32'
    ? join(fileURLToPath(flutterRoot), 'bin', 'cache', 'dart-sdk', 'bin', 'dart.exe') : 'dart';
  await promisify(execFile)(dart, [
    local('../../../../apps/notemark_desktop/test/fixtures/pi_gateway.dart'),
    process.execPath, local('../../dist/worker.mjs'),
    workspace.dir, provider.baseUrl, ...queries,
  ], { cwd: local('../../../../'), windowsHide: true, timeout: 60000 });
  const requests = provider.requests;
  assert.equal(requests.length, steps.length);
  for (const [i, mode] of [[0, '全权限'], [2, '只读']]) {
    const all = requests[i], lean = requests[i + 1];
    assert.ok(names(all).includes('read_notes'));
    assert.ok(!names(lean).includes('read_notes'));
    assert.ok(names(lean).includes('tool_search') && names(lean).includes('load_tool_group'));
    assert.equal(names(all).includes('write_note'), i === 0);
    assert.ok(bytes(lean.body.tools) < bytes(all.body.tools));
    t.diagnostic(`${mode} 首包工具数 ${names(all).length} → ${names(lean).length}，工具 JSON 字节 ${bytes(all.body.tools)} → ${bytes(lean.body.tools)}，请求字节 ${bytes(all.body)} → ${bytes(lean.body)}`);
  }
  for (const [i, query] of queries.entries()) {
    const before = names(requests[4 + i * 2]);
    const added = names(requests[5 + i * 2]).filter(name => !before.includes(name));
    assert.deepEqual(added, [expected.get(query)], query);
  }
  for (const request of requests.slice(-4, -1)) {
    assert.match(JSON.stringify(request.body.messages), /核对项目附表/);
  }
  assert.match(JSON.stringify(requests.at(-2).body.messages), /回调到桌面端 read_notes.*预算/);
  assert.doesNotMatch(JSON.stringify(requests.at(-1).body.messages), /核对项目附表/);
  assert.ok(!names(requests.at(-1)).includes('read_notes'));
  const digest = createHash('sha256').update('技能与检索').digest('hex');
  assert.ok(existsSync(join(workspace.dir, 'sessions', 'notemark', digest + '.jsonl')));
});
