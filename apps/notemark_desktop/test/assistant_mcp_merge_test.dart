import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_runtime.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

void main() {
  const AssistantMcpServer tavily = AssistantMcpServer(
    id: 'mcp-tavily',
    name: 'tavily',
    transport: AssistantMcpTransportKind.http,
    baseUrl: 'https://mcp.example.test/mcp',
    fullAccess: true,
  );

  const AssistantAociProject project = AssistantAociProject(
    root: r'C:\repo',
    executable: r'C:\repo\aoci.exe',
  );

  test('非项目会话只连用户配置的 MCP', () {
    final List<AssistantMcpServer> merged = AssistantService.mergeMcpServers(
      project: null,
      configured: <AssistantMcpServer>[tavily],
    );
    expect(merged.map((AssistantMcpServer s) => s.id), <String>['mcp-tavily']);
  });

  test('AOCI 会话在项目认知之外保留用户配置的全部 MCP', () {
    final List<AssistantMcpServer> merged = AssistantService.mergeMcpServers(
      project: project,
      configured: <AssistantMcpServer>[tavily],
    );
    expect(
      merged.map((AssistantMcpServer s) => s.id),
      <String>[AssistantAociProject.serverId, 'mcp-tavily'],
      reason: '项目认知服务存在时不能把用户启用的 MCP 整体替换掉',
    );
  });

  test('用户配置里与项目认知同 id 的服务被排除，避免重复连接', () {
    final List<AssistantMcpServer> merged = AssistantService.mergeMcpServers(
      project: project,
      configured: <AssistantMcpServer>[
        const AssistantMcpServer(
          id: AssistantAociProject.serverId,
          name: '手工添加的同名服务',
          transport: AssistantMcpTransportKind.stdio,
          command: 'x',
        ),
        tavily,
      ],
    );
    expect(merged.map((AssistantMcpServer s) => s.id), <String>[
      AssistantAociProject.serverId,
      'mcp-tavily',
    ], reason: '同 id 的只会保留项目认知那一份');
  });
}
