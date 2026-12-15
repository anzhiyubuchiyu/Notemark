import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  group('MCP 服务的可达方式', () {
    test('默认直接声明，旧配置缺字段时保持直接声明', () {
      const AssistantMcpServer fresh = AssistantMcpServer(
        id: 's1',
        name: 'notes',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
      );
      expect(fresh.exposure, AssistantMcpExposure.direct);

      final AssistantMcpServer legacy = AssistantMcpServer.fromJson(
        <String, dynamic>{
          'id': 's2',
          'name': 'legacy',
          'transport': 'stdio',
          'command': 'node',
          'fullAccess': true,
        },
      );
      expect(legacy.exposure, AssistantMcpExposure.direct);
    });

    test('可达方式随服务配置往返', () {
      for (final AssistantMcpExposure exposure in AssistantMcpExposure.values) {
        final AssistantMcpServer saved = AssistantMcpServer(
          id: 's1',
          name: 'notes',
          transport: AssistantMcpTransportKind.http,
          baseUrl: 'https://example.test/mcp',
          exposure: exposure,
        );
        final AssistantMcpServer restored = AssistantMcpServer.fromJson(
          saved.toJson(),
        );
        expect(restored.exposure, exposure);
      }
    });

    test('未知取值回落到直接声明，不让配置损坏服务', () {
      final AssistantMcpServer restored = AssistantMcpServer.fromJson(
        <String, dynamic>{
          'id': 's1',
          'name': 'notes',
          'transport': 'stdio',
          'command': 'node',
          'exposure': 'something-else',
        },
      );
      expect(restored.exposure, AssistantMcpExposure.direct);
    });

    test('copyWith 只改可达方式时保留其余字段', () {
      const AssistantMcpServer server = AssistantMcpServer(
        id: 's1',
        name: 'notes',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
        arguments: <String>['srv.js'],
        fullAccess: true,
      );
      final AssistantMcpServer updated = server.copyWith(
        exposure: AssistantMcpExposure.deferred,
      );
      expect(updated.exposure, AssistantMcpExposure.deferred);
      expect(updated.command, 'node');
      expect(updated.arguments, <String>['srv.js']);
      expect(updated.fullAccess, isTrue);
    });

    test('下发给 worker 的服务器条目携带可达方式', () {
      const AssistantPiRuntimeOptions options = AssistantPiRuntimeOptions(
        mcpServers: <AssistantMcpServerConfig>[
          AssistantMcpServerConfig(
            name: 'notes',
            command: 'node',
            exposure: AssistantMcpExposure.deferred,
          ),
        ],
      );
      final Object? servers =
          (options.toPayload()['mcp'] as Map<String, dynamic>)['servers'];
      final Map<String, dynamic> first =
          (servers as List<dynamic>).first as Map<String, dynamic>;
      final Map<String, dynamic> config =
          first['config'] as Map<String, dynamic>;
      expect(config['exposure'], 'deferred');
    });
  });
}
