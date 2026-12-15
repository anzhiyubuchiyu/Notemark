import 'agent_runtime.dart';
import 'attachment.dart';
import 'cancellation.dart';
import 'gateway.dart';
import 'models.dart';
import 'pi_worker_gateway.dart';
import 'providers.dart';

/// 能在运行中插入用户输入的网关。
///
/// 引导走会话自己的步骤边界，而不是宿主给请求拼一次性上下文：输入成为会话里的
/// 真实用户消息，此后每次模型请求都看得到。
abstract interface class AssistantSteeringGateway {
  /// 把一条引导交给会话。
  ///
  /// 返回处置：`queued` 已被会话接收（下一步骤边界生效），`handled` 被扩展或
  /// 斜杠命令直接处理，`parked` 会话当前不在运行（调用方按排队项处理）。
  Future<String> deliver(
    AssistantPiSessionRef session, {
    required String text,
    List<AssistantImage> images = const <AssistantImage>[],
  });

  /// 取回并清空会话里还没送达的引导正文，按投递顺序返回。
  ///
  /// 本轮结束时用它把真正未生效的输入交回宿主，不因为收尾时机静默丢掉。
  Future<List<String>> takePendingSteering(AssistantPiSessionRef session);

  /// 撤掉一条尚未送达的引导；返回是否真的撤掉了。
  ///
  /// 用户取消时用：只从会话的待注入队列里移除这一条，其余引导保持原顺序。
  Future<bool> dropPendingSteering(
    AssistantPiSessionRef session, {
    required String text,
  });
}

/// 能承载完整工具循环的网关；普通流式网关仍可用于测试或独立请求。
abstract interface class AssistantAgentGateway implements AssistantChatGateway {
  /// [session] 是 Pi 侧持久会话标识；[input] 是本轮新用户输入；
  /// [requestConfig] 是本轮实际使用的供应商配置。
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxTurns,
    required int maxRepeatedCalls,
    AssistantRunCancellation? cancellation,
    AssistantGoalContinuation? goalContinuation,
    Future<String?> Function(String reply)? finishCheck,
    Future<List<AssistantMessage>> Function()? prepareInject,
    Future<void> Function(AssistantMessage)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  });
}
