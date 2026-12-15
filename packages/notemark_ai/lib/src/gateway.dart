import 'models.dart';

/// 网关错误（统一中文提示）。
class AssistantChatException implements Exception {
  const AssistantChatException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 统一流式聊天网关。
abstract interface class AssistantChatGateway {
  Stream<ChatChunk> stream(ChatRequest request);

  Future<void> close();
}
