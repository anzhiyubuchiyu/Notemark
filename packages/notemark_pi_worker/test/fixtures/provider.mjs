/**
 * 行为测试夹具：本地假 HTTP provider + 内存宿主。
 *
 * 请求真正经过 pi-ai 适配器（真实 HTTP、真实 SSE 解析），只把模型供应商换成本地服务。
 */

import { createServer } from 'node:http';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

/** 一次 chat-completions 的 SSE 响应体。 */
function sseChunks({ text, reasoning, toolCall, usage }) {
  const chunks = [];
  if (toolCall) {
    chunks.push({
      id: 'chatcmpl-fixture',
      object: 'chat.completion.chunk',
      model: 'fixture',
      choices: [{
        index: 0,
        delta: {
          role: 'assistant',
          tool_calls: [{
            index: 0,
            id: toolCall.id,
            type: 'function',
            function: { name: toolCall.name, arguments: JSON.stringify(toolCall.arguments ?? {}) },
          }],
        },
        finish_reason: null,
      }],
    });
    chunks.push({
      id: 'chatcmpl-fixture',
      object: 'chat.completion.chunk',
      model: 'fixture',
      choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
      usage,
    });
  } else {
    // 思考增量走供应商的 reasoning_content 字段：它与正文共用输出预算。
    if (typeof reasoning === 'string' && reasoning.length > 0) {
      chunks.push({
        id: 'chatcmpl-fixture',
        object: 'chat.completion.chunk',
        model: 'fixture',
        choices: [{ index: 0, delta: { role: 'assistant', reasoning_content: reasoning }, finish_reason: null }],
      });
    }
    if (typeof text === 'string' && text.length > 0) {
      chunks.push({
        id: 'chatcmpl-fixture',
        object: 'chat.completion.chunk',
        model: 'fixture',
        choices: [{ index: 0, delta: { role: 'assistant', content: text }, finish_reason: null }],
      });
    }
    chunks.push({
      id: 'chatcmpl-fixture',
      object: 'chat.completion.chunk',
      model: 'fixture',
      choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
      usage,
    });
  }
  return chunks;
}

/**
 * 启动假 provider。
 *
 * `reply(body, index, request)` 决定每次请求的响应，支持以下结果：
 * - `{text, usage}` 正常流式回答
 * - `{toolCall, usage}` 工具调用
 * - `{status, errorBody}` 直接返回 HTTP 错误（触发对端重试/失败）
 * - `{text, usage, failAfterText: true}` 先吐出一个文本增量再断流（模拟流中途失败）
 * - `{reasoning, usage}` 只输出思考、没有正文（模拟思考吃光输出预算）
 * - `{usage}` 既无思考也无正文，只有一个正常完成态（模拟空回复）
 * - `{text, usage, delayMs}` 延迟指定毫秒后再响应（模拟响应头前的网络黑洞）
 * - `{destroyBeforeHeaders: true}` 不写响应头直接断开连接（模拟连接建立阶段的网络错误）
 */
export async function startFixtureProvider(reply) {
  const requests = [];
  let answerIndex = 0;
  const server = createServer((request, response) => {
    const chunks = [];
    request.on('data', chunk => chunks.push(chunk));
    request.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8');
      let body;
      try { body = JSON.parse(raw); } catch (_) { body = { raw }; }
      requests.push({ url: request.url, headers: request.headers, body });
      const result = reply(body, answerIndex++, request);
      if (result?.destroyBeforeHeaders) {
        request.socket.destroy();
        return;
      }
      const write = () => {
        if (response.destroyed || response.writableEnded) { return; }
        if (result?.status) {
          const payload = JSON.stringify(result.errorBody ?? {
            error: { message: result.message || 'fixture failure', type: 'server_error' },
          });
          response.writeHead(result.status, { 'content-type': 'application/json' });
          response.end(payload);
          return;
        }
        response.writeHead(200, {
          'content-type': 'text/event-stream',
          'cache-control': 'no-cache',
          connection: 'keep-alive',
        });
        if (result?.failAfterText) {
          // 先 flush 头部与已产生的文本增量，确保客户端真的收到半截内容，
          // 再延迟断流，模拟"流中途失败"而不是握手失败。
          response.flushHeaders?.();
          const chunks = sseChunks({ text: result.text, usage: result.usage });
          response.write(`data: ${JSON.stringify(chunks[0])}\n\n`);
          setTimeout(() => { response.destroy(); }, result.failDelayMs ?? 30);
          return;
        }
        for (const chunk of sseChunks(result)) {
          response.write(`data: ${JSON.stringify(chunk)}\n\n`);
        }
        response.write('data: [DONE]\n\n');
        response.end();
      };
      if (result?.delayMs > 0) {
        setTimeout(write, result.delayMs);
      } else {
        write();
      }
    });
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  return {
    baseUrl: `http://127.0.0.1:${port}/v1`,
    requests,
    close: () => new Promise(resolve => {
      server.closeAllConnections?.();
      server.close(resolve);
    }),
  };
}

/** 临时 agentDir。 */
export async function makeWorkspace() {
  const dir = await mkdtemp(join(tmpdir(), 'notemark-pi-'));
  return { dir, cleanup: () => rm(dir, { recursive: true, force: true }) };
}

/** 收集宿主回调并自动应答。 */
export function createHostRecorder(overrides = {}) {
  const calls = [];
  const messages = [];
  const host = async (method, payload) => {
    calls.push({ method, payload });
    if (method === 'message') { messages.push(payload); }
    const override = overrides[method];
    if (override) { return override(payload, calls); }
    switch (method) {
      case 'credentials':
        return { apiKey: 'fixture-key' };
      case 'tool':
        return { text: `tool:${payload.name}` };
      case 'prepare':
        return { inject: [] };
      case 'finish':
        return {};
      case 'wire':
        return { ok: true };
      case 'message':
        return { ok: true };
      default:
        return {};
    }
  };
  return { host, calls, messages };
}

export const usageFixture = {
  prompt_tokens: 100,
  completion_tokens: 20,
  total_tokens: 120,
  prompt_tokens_details: { cached_tokens: 40 },
};
