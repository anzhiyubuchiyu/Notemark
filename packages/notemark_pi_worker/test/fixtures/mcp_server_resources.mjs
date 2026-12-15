/**
 * 声明 resources 能力的最小 MCP stdio 服务。
 *
 * Pi 的 MCP 扩展对带 resources 能力的服务会额外注册 list_mcp_resources、
 * list_mcp_resource_templates 与 read_mcp_resource 三个 direct 工具。它们由扩展
 * 自己激活、不带 `mcp__` 前缀，用来验证宿主每轮重置活动工具表时是否保留它们。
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
        capabilities: { tools: {}, resources: {} },
        serverInfo: { name: 'fixture-mcp-resources', version: '1.0.0' },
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
  if (message.method === 'resources/list') {
    send({ id: message.id, result: { resources: [] } });
    return;
  }
  if (message.method === 'resources/templates/list') {
    send({ id: message.id, result: { resourceTemplates: [] } });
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
