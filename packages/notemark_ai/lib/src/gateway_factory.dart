import 'gateway.dart';
import 'pi_worker_gateway.dart';
import 'providers.dart';
import 'wire_history.dart';

/// 按协议创建 Pi worker 网关。
class AssistantGatewayFactory {
  const AssistantGatewayFactory._();

  static AssistantChatGateway create(
    AiProviderConfig config, {
    Object? client,
  }) {
    return PiWorkerGateway(
      config: config,
      onWireRecord: client is AssistantWireRecordingClient
          ? (String conversationId, AssistantWireRecord record) =>
                client.onRecord(record)
          : null,
    );
  }
}
