import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { join } from 'node:path';
import { PassThrough } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { startFixtureProvider, makeWorkspace, usageFixture } from './fixtures/provider.mjs';

/**
 * 发布形态（dist/worker.mjs 单文件 bundle）下的图片入模回归。
 *
 * bundle 是 ESM，图片缩放依赖的 photon 是 CommonJS 包、用 `__dirname` 定位自身 wasm。
 * 缺 `__dirname` 或把 wasm 漏在 bundle 外，photon 都会加载失败，而失败被 Pi 静默降级成
 * 文本提示，用户看到的只是「图片没有传进去」。这里跑一次真实带图运行，断言图片以
 * base64 落在 provider 请求体里。
 */

const distMain = fileURLToPath(new URL('../dist/worker.mjs', import.meta.url));

/** 一个合法的 1x1 PNG；Pi 的归一化不会改写它，请求体里的 base64 与输入逐字节相同。 */
const IMAGE_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

const configFor = baseUrl => ({
  providerId: 'custom',
  protocol: 'chat-completions',
  baseUrl,
  model: 'fixture',
  maxTokens: 128,
  contextBudget: 32000,
  reasoningEffort: '',
});

/** 最小宿主替身：按帧驱动 worker，自动应答 request 帧。 */
function createHostHarness(transport) {
  const input = new PassThrough();
  const output = new PassThrough();
  const frames = [];
  const answered = [];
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
  transport(input, output);
  const send = frame => input.write(`${JSON.stringify({ version: 1, ...frame })}\n`);
  const waitFor = async (predicate, timeoutMs = 9000) => {
    const started = Date.now();
    while (Date.now() - started < timeoutMs) {
      const found = frames.find(predicate);
      if (found) { return found; }
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    throw new Error(`frame not found; got ${JSON.stringify(frames.map(frame => frame.type))}`);
  };
  /** 持续应答宿主回调，直到运行结束。 */
  const answer = async () => {
    const started = Date.now();
    while (Date.now() - started < 9000) {
      const request = frames.find(frame => frame.type === 'request' && !answered.includes(frame.requestId));
      if (request) {
        answered.push(request.requestId);
        let result = {};
        if (request.method === 'credentials') { result = { apiKey: 'k' }; }
        else if (request.method === 'prepare') { result = { inject: [] }; }
        send({ type: 'response', id: request.id, requestId: request.requestId, ok: true, result });
        continue;
      }
      await new Promise(resolve => setTimeout(resolve, 5));
    }
  };
  return { frames, send, waitFor, answer };
}

test('dist bundle 里带图的输入以真实 base64 进入 provider 请求体', async () => {
  if (!existsSync(distMain)) {
    // 未打包时跳过；发布前会先跑 scripts/bundle.mjs。
    return;
  }
  const { createWorkerTransport } = await import(new URL('../dist/worker.mjs', import.meta.url).href);
  const workspace = await makeWorkspace();
  const provider = await startFixtureProvider(() => ({ text: '收到图片', usage: usageFixture }));
  try {
    let transport;
    const harness = createHostHarness((input, output) => {
      transport = createWorkerTransport(input, output);
    });
    const answering = harness.answer();

    harness.send({
      type: 'start',
      id: 'run-image',
      payload: {
        conversationId: 'bundled-image',
        agentDir: workspace.dir,
        config: configFor(provider.baseUrl),
        request: { model: 'fixture', systemPrompt: '提示', tools: [], messages: [] },
        input: {
          text: '看图',
          images: [{ dataBase64: IMAGE_BASE64, mimeType: 'image/png' }],
        },
        maxTurns: 1,
      },
    });

    const endFrame = await harness.waitFor(
      frame => frame.type === 'end' && frame.id === 'run-image',
    );
    assert.equal(endFrame.id, 'run-image');
    const errors = harness.frames.filter(frame => frame.type === 'error');
    assert.deepEqual(errors, [], `不应报错：${JSON.stringify(errors)}`);

    assert.equal(provider.requests.length, 1, 'provider 必须收到一次请求');
    const wire = JSON.stringify(provider.requests[0].body);
    assert.ok(
      wire.includes(IMAGE_BASE64),
      '图片字节必须进入请求体；缺失说明图片被降级成文本提示（photon 未加载）',
    );
    assert.ok(wire.includes('data:image/png;base64,'), '图片必须以 data URL 形式携带');
    assert.ok(
      !wire.includes('could not be resized'),
      '不应出现「could not be resized」降级提示',
    );

    answering.catch(() => undefined);
    await transport.close();
  } finally {
    await provider.close();
    await workspace.cleanup();
  }
});
