import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  group('MCP 工具调用方式', () {
    test('三种调用方式沿用对应的协议值', () {
      expect(
        {
          for (final mode in AssistantMcpExposure.callModes)
            mode.wireName: mode.label,
        },
        {'direct': '直接调用', 'deferred': '检索后调用', 'codemode': '脚本调用'},
      );
    });

    test('Pi 隐藏状态保留协议值，服务不进入提示词或 Worker 清单', () {
      final exposure = AssistantMcpExposure.fromWire('hidden');
      expect(exposure, AssistantMcpExposure.hidden);
      expect(exposure.label, '已隐藏');
      final server = AssistantMcpServerConfig(
        name: 'private',
        command: 'node',
        exposure: exposure,
      );
      final options = AssistantPiRuntimeOptions(mcpServers: [server]);
      expect(server.toPayload(), isNull);
      expect(options.activeMcpServers, isEmpty);
      expect(options.toPayload(), isNot(contains('mcp')));
    });

    test('新服务和缺少调用方式的旧配置默认直接调用', () {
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

    test('调用方式随服务配置往返', () {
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

    test('未知取值回落到直接调用', () {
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

    test('copyWith 只改调用方式时保留其余字段', () {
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

    test('下发给 worker 的服务配置携带调用方式', () {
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
