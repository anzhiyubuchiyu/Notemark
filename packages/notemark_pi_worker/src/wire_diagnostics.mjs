import { createHash, randomUUID } from 'node:crypto';

function endpoint(value) {
  try {
    const url = new URL(value);
    return url.origin + url.pathname;
  } catch { return ''; }
}

// 一次 run 中只保留当前请求，下一次请求或本轮结束时工具执行状态已可用。
export class WireDiagnostics {
  runId = randomUUID();
  sequence = 0;
  pending;

  begin(payload, url, requestBody, originalLength) {
    const tools = Array.isArray(payload.tools) ? payload.tools : [];
    const diagnostics = {
      runId: this.runId, sequence: ++this.sequence, requestId: randomUUID(), startedMs: Date.now(),
      requestChars: originalLength, truncated: requestBody.length < originalLength || originalLength > 65536,
      toolCount: tools.length,
      tools: tools.slice(0, 256).map(t => String(t?.function?.name ?? t?.name ?? t?.type ?? '').slice(0, 128)),
      toolsSha256: createHash('sha256').update(JSON.stringify(tools)).digest('hex'),
      calls: [],
    };
    this.pending = { method: 'POST', url: endpoint(url), requestHeaders: {}, requestBody,
      responseBody: '', responseHeaders: {}, diagnostics };
    return { url: this.pending.url, diagnostics: { ...diagnostics, calls: [] } };
  }

  response({ status, headers }) {
    if (!this.pending) return;
    this.pending.statusCode = status;
    this.pending.responseHeaders = Object.fromEntries(Object.entries(headers ?? {}).filter(([key]) =>
      /^(content-type|date|retry-after|x-request-id|request-id)$/i.test(key)));
  }

  observe(event) {
    const trace = this.pending?.diagnostics;
    if (!trace) return;
    const m = event.message;
    if (event.type === 'message_end' && m?.role === 'assistant') {
      trace.stopReason = m.stopReason ?? 'unknown';
      trace.endedMs = Date.now();
      const blocks = Array.isArray(m.content) ? m.content : [];
      trace.textChars = blocks.reduce((n, b) => n + (b.type === 'text' ? b.text?.length ?? 0 : 0), 0);
      const calls = blocks.filter(b => b.type === 'toolCall');
      trace.callCount = calls.length;
      trace.calls = calls.slice(0, 64).map(b => ({ id: String(b.id).slice(0, 256),
        name: String(b.name).slice(0, 128), state: 'requested' }));
    } else if (event.type === 'tool_execution_start' || event.type === 'tool_execution_end' ||
        (event.type === 'message_end' && m?.role === 'toolResult')) {
      const call = trace.calls.find(c => c.id === (event.toolCallId ?? m?.toolCallId));
      if (!call) return;
      call.state = event.type === 'tool_execution_start' ? 'running'
        : (event.isError ?? m?.isError) ? 'error' : 'success';
    }
  }

  take(aborted = false) {
    const record = this.pending;
    this.pending = undefined;
    if (!record) return;
    const trace = record.diagnostics;
    trace.stopReason ??= aborted ? 'aborted' : record.statusCode == null ? 'no_response'
      : record.statusCode >= 400 ? 'http_error' : 'incomplete';
    trace.endedMs ??= Date.now();
    return record;
  }
}
