/**
 * 行为测试用的最小 MCP stdio 服务。
 *
 * 只实现行分隔 JSON-RPC 的握手与工具清单/调用，用来验证宿主下发 direct 暴露时
 * MCP 工具是否真的进入模型请求的工具表。
 */

const TOOLS = [
  {
    name: 'echo',
    description: '回显传入的文本。',
    inputSchema: {
      type: 'object',
      properties: { text: { type: 'string', description: '要回显的文本' } },
      required: ['text'],
    },
  },
];

let buffer = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', chunk => {
  buffer += chunk;
  let index = buffer.indexOf('\n');
  while (index >= 0) {
    const line = buffer.slice(0, index).trim();
    buffer = buffer.slice(index + 1);
    if (line) handle(line);
    index = buffer.indexOf('\n');
  }
});

function send(message) {
  process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...message })}\n`);
}

function handle(line) {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }
  if (message.method === 'initialize') {
    send({
      id: message.id,
      result: {
        protocolVersion: '2025-06-18',
        capabilities: { tools: {} },
        serverInfo: { name: 'fixture-mcp', version: '1.0.0' },
        instructions: '测试服务：只提供 echo 工具。',
      },
    });
    return;
  }
  if (message.method === 'notifications/initialized') {
    return;
  }
  if (message.method === 'tools/list') {
    send({ id: message.id, result: { tools: TOOLS } });
    return;
  }
  if (message.method === 'tools/call') {
    const text = message.params?.arguments?.text ?? '';
    send({
      id: message.id,
      result: { content: [{ type: 'text', text: `echo:${text}` }] },
    });
    return;
  }
  if (typeof message.id !== 'undefined') {
    send({ id: message.id, error: { code: -32601, message: 'Method not found' } });
  }
}