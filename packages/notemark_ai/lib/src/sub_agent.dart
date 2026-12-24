import 'attachment.dart';
import 'agent_gateway.dart';
import 'agent_runtime.dart';
import 'cancellation.dart';
import 'gateway.dart';
import 'models.dart';
import 'pi_worker_gateway.dart';
import 'providers.dart';
import 'sub_agent_registry.dart';

/// 子代理任务规格。
class AssistantSubAgentSpec {
  const AssistantSubAgentSpec({
    required this.id,
    required this.task,
    required this.model,
    this.allowedTools = const <String>{},
    this.tools = const <AssistantTool>[],
    this.contextMessages = const <AssistantMessage>[],
    this.taskImages = const <AssistantImage>[],
    this.maxTurns = 8,
    this.maxTokens = 2048,
    this.systemPrompt = defaultSystemPrompt,
    this.teamMember = false,
  });

  final String id;
  final String task;
  final String model;

  /// 请求使用的工具名；运行时仅保留父代理工具集中的子集。
  final Set<String> allowedTools;
  final List<AssistantTool> tools;

  /// 父会话继承的上下文；仅在子代理会话首次建立时作为历史种子。
  final List<AssistantMessage> contextMessages;

  /// 派发任务附带的图片：与任务文本同一条 user 消息进入子代理会话。
  ///
  /// 跨代理传图只走附件 id，由宿主解析成图片后放在这里；上限与工具读图一致。
  final List<AssistantImage> taskImages;
  final int maxTurns;
  final int maxTokens;
  final String systemPrompt;
  final bool teamMember;

  /// 子代理任务规则；身份与工具限制由宿主身份段负责。
  static const String defaultSystemPrompt =
      'Complete the dispatched task without expanding to unrelated goals. '
      'Confirm paths and current versions before writing files; when multiple executors may edit in parallel, modify only your own scope. '
      'Include in the final report: completed work, key evidence, remaining issues, and verification results.';
}

/// 父代理派发子代理的行为规范。
String subAgentDelegationInstructionFor({bool canPersist = false}) =>
    'Dispatch subagent only for independent, parallelizable work. Specify goal, boundaries, attachments, and deliverables clearly in tasks. Track each run by run_id.'
    '${canPersist ? ' Use team member management tools to register persistent members when ongoing contact is needed.' : ''}'
    ' Verify sub-agent results, file conflicts, and verification evidence before delivery.';

/// 子代理运行结果。
class AssistantSubAgentResult {
  const AssistantSubAgentResult({
    required this.id,
    required this.text,
    required this.toolCalls,
    required this.cancelled,
    this.error,
    this.stopReason = '',
    this.history = const <AssistantMessage>[],
  });

  final String id;
  final String text;
  final int toolCalls;
  final bool cancelled;
  final String? error;

  /// 提前收尾的原因（轮次上限、重复调用保护）；空表示正常结束。
  ///
  /// 提前收尾不算失败：已有正文照常作为报告交付，调用方只额外说明结束原因。
  final String stopReason;
  final List<AssistantMessage> history;
}

/// 子代理运行时：工具白名单为父代理工具集的子集，权限由父配置决定。
class AssistantSubAgentRuntime {
  AssistantSubAgentRuntime({
    required this.parentGateway,
    required this.parentToolNames,
    required this.parentExecutor,
    this.registry,
  });

  final AssistantChatGateway parentGateway;
  final Set<String> parentToolNames;
  final AssistantToolExecutor parentExecutor;
  final AssistantSubAgentRegistry? registry;

  /// 只有主代理（根）能用的工具：派发与等待其他代理、向用户提问、建队与团队调度、
  /// 后台终端与后台任务。
  ///
  /// 终端与后台任务都以「发起会话」作为归属：子代理的会话不在界面里，它启动的
  /// 终端无人可见、任务完成通知也只会落到父会话，让父代理收到一批自己没启动过的
  /// 任务 id。
  static const Set<String> _leadOnlyNames = <String>{
    'sub_agent',
    'wait_agent',
    'agent_result',
    'team.manage_member',
    'team.update_goal',
    'interrupt_agent',
    'ask_user_question',
    'team.create_team',
    'team.mode',
  };

  /// 团队成员比普通子代理多出来的工具：团队通信与共享任务板。
  ///
  /// 与 [_leadOnlyNames] 互不相交，两者合起来完整划出「谁能拿到哪些工具」，
  /// 白名单、工具下发与权限闸门三处都从这里取口径，不再各写一份。
  static const Set<String> _teamMemberNames = <String>{
    'send_message',
    'team.snapshot',
    'team.create_task',
    'team.update_task',
  };

  /// 团队成员可用的团队工具。
  static Set<String> get teamMemberTools => _teamMemberNames;

  /// 是否属于禁止普通子代理调用的工具：子代理不能再派子代理、不能再向用户
  /// 提问、不能建队或切团队调度，也不能打开后台终端或后台任务。
  ///
  /// 团队工具需要团队身份（回调与收件箱），因此整类不发给普通子代理；
  /// [whitelistFor] 在 teamMember 为真时单独放回 [_teamMemberNames]。
  static bool isNonDelegatable(String name) =>
      _leadOnlyNames.contains(name) ||
      name.startsWith('terminal_') ||
      name == 'remote_file' ||
      name.startsWith('job_') ||
      name.startsWith('team.');

  static bool isTeamMemberTool(String name) => _teamMemberNames.contains(name);

  /// 角色只能收窄主会话本轮已开放的工具。
  static bool canDelegate(String name, {required bool teamMember}) =>
      !isNonDelegatable(name) || (teamMember && isTeamMemberTool(name));

  /// 请求的工具集与父代理工具集取交集（父子集语义），并剔除可再派发/建团队的工具。
  ///
  /// 写入与否由父配置（mode/allowWrites）在父执行器内裁决，白名单不再做只读降级。
  Set<String> whitelistFor(Set<String> requested, {bool teamMember = false}) =>
      <String>{
        for (final String name in requested)
          if (parentToolNames.contains(name) &&
              canDelegate(name, teamMember: teamMember))
            name,
      };

  /// [session] 必须是独立于父会话的 Pi 会话标识；子任务绝不写入父会话。
  Future<AssistantSubAgentResult> run(
    AssistantSubAgentSpec spec, {
    AssistantRunCancellation? cancellation,
    AssistantPiSessionRef? session,
    AiProviderConfig? requestConfig,
    Future<List<AssistantMessage>> Function()? prepareInject,
    void Function()? onModelReceived,
    Future<void> Function(AssistantMessage message)? onMessage,
  }) async {
    // 网关的异步宿主请求可能晚于事件流结束。只允许本轮处理回调。
    final runId = registry?.runIdOf(spec.id);
    var open = true;
    bool current() => registry?.runIdOf(spec.id) == runId;
    bool acceptsCallback() => open && current();
    final Set<String> whitelist = whitelistFor(
      spec.allowedTools,
      teamMember: spec.teamMember,
    );
    final AssistantMessage taskMessage = AssistantMessage(
      role: AssistantRole.user,
      content: spec.task,
      images: spec.taskImages,
      createdMs: DateTime.now().millisecondsSinceEpoch,
    );
    final List<AssistantMessage> originalHistory = <AssistantMessage>[
      ...spec.contextMessages,
      taskMessage,
    ];
    // 待投递消息：只有确认模型已接收后才标记送达；模型请求失败重试时会再次注入。
    final Set<int> inflightMessages = <int>{};
    // 已确认接收的补充指令：本子任务余下各轮继续随上下文投影。
    final Set<int> acceptedMessages = <int>{};
    final Set<int> recordedMessages = <int>{};
    final AssistantChatGateway runGateway = _SubAgentGateway(
      parentGateway,
      onStarted: () {
        if (acceptsCallback()) registry?.recordModelRequest(spec.id);
      },
      onReceived: () {
        if (!acceptsCallback()) return;
        onModelReceived?.call();
        if (inflightMessages.isEmpty) return;
        acceptedMessages.addAll(inflightMessages);
        registry?.markDelivered(spec.id, List<int>.of(inflightMessages));
        inflightMessages.clear();
      },
      onModelFailed: () {
        // 请求未成功：撤销在途标记，下一轮 prepare 继续注入。
        inflightMessages.clear();
      },
    );
    final AssistantAgentRuntime runtime = AssistantAgentRuntime(
      gateway: runGateway,
      executor: _WhitelistExecutor(parentExecutor, whitelist, acceptsCallback),
      maxTurns: spec.maxTurns,
    );
    final StringBuffer text = StringBuffer();
    final StringBuffer canonicalText = StringBuffer();
    registry?.recordMessage(spec.id, taskMessage);
    await onMessage?.call(taskMessage);
    var toolCalls = 0;
    final Set<String> countedToolCalls = <String>{};
    var cancelled = false;
    String? error;
    var stopReason = '';
    try {
      await for (final AssistantRunEvent event in runtime.run(
        ChatRequest(
          model: spec.model,
          maxTokens: spec.maxTokens,
          systemPrompt: spec.systemPrompt,
          messages: <AssistantMessage>[...spec.contextMessages, taskMessage],
          tools: <AssistantTool>[
            for (final AssistantTool tool in spec.tools)
              if (whitelist.contains(tool.name)) tool,
          ],
        ),
        cancellation: cancellation,
        session: session,
        input: taskMessage,
        requestConfig: requestConfig,
        onMessage: (AssistantMessage message) async {
          if (!acceptsCallback()) return;
          originalHistory.add(message);
          registry?.recordMessage(spec.id, message);
          if (message.role == AssistantRole.assistant) {
            canonicalText.write(message.content);
          }
          await onMessage?.call(message);
        },
        // 子任务补充指令作为一次性业务上下文交给 Pi：注入后仍留在在途集合里，
        // 直到模型真正接收（onReceived）才标记送达；失败重试会重新注入。
        // 已接收的补充指令在本子任务余下每一轮继续投影，避免工具轮后模型遗忘。
        prepareInject: () async {
          if (!acceptsCallback()) return const [];
          final List<AssistantMessage> inject = <AssistantMessage>[
            ...?await prepareInject?.call(),
          ];
          if (!acceptsCallback()) return const [];
          final Set<int> accepted = <int>{
            ...acceptedMessages,
            ...?registry?.pendingMessageIds(spec.id),
          };
          for (final int index in accepted) {
            if (!acceptsCallback()) return const [];
            final AssistantMessage? pending = registry?.messageContentAt(
              spec.id,
              index,
            );
            if (pending == null || pending.content.isEmpty) {
              continue;
            }
            inflightMessages.add(index);
            final AssistantMessage message = pending;
            inject.add(message);
            if (recordedMessages.add(index)) {
              originalHistory.add(message);
              registry?.recordMessage(spec.id, message);
              await onMessage?.call(message);
            }
          }
          return inject;
        },
      )) {
        if (!current()) {
          cancelled = true;
          break;
        }
        registry?.recordEvent(spec.id, event);
        if (event.textReplacement != null) {
          text
            ..clear()
            ..write(event.textReplacement);
        }
        if (event.text.isNotEmpty) {
          text.write(event.text);
        }
        if (event.toolCallId.isNotEmpty &&
            event.toolName.isNotEmpty &&
            countedToolCalls.add(event.toolCallId)) {
          toolCalls++;
        }
        if (event.cancelled) {
          cancelled = true;
        }
        if (event.stopReason.isNotEmpty) {
          // 提前收尾只记录原因，不判失败。
          stopReason = event.stopReason;
        } else if (event.error != null) {
          error = event.error;
        }
      }
    } catch (caught) {
      error = '$caught';
      cancelled = cancellation?.isCancelled ?? false;
    } finally {
      open = false;
    }
    if (current() && canonicalText.isEmpty && text.isNotEmpty) {
      final message = AssistantMessage(
        role: AssistantRole.assistant,
        content: text.toString(),
        model: spec.model,
        createdMs: DateTime.now().millisecondsSinceEpoch,
      );
      originalHistory.add(message);
      registry?.recordMessage(spec.id, message);
      await onMessage?.call(message);
    }
    return AssistantSubAgentResult(
      id: spec.id,
      text: canonicalText.isNotEmpty
          ? canonicalText.toString()
          : text.toString(),
      toolCalls: toolCalls,
      cancelled: cancelled || (cancellation?.isCancelled ?? false),
      error: error,
      stopReason: stopReason,
      history: originalHistory,
    );
  }
}

class _WhitelistExecutor implements AssistantToolExecutor {
  _WhitelistExecutor(this.parent, this.whitelist, this.acceptsCallback);

  final AssistantToolExecutor parent;
  final Set<String> whitelist;
  final bool Function() acceptsCallback;

  @override
  Future<String> execute(AssistantToolCall call) async {
    if (!acceptsCallback()) throw const AssistantChatException('运行已结束。');
    if (!whitelist.contains(call.name)) {
      return 'subagent 未获准调用工具：${call.name}';
    }
    // 权限（只读 / 写入 / 确认）由父执行器内的 AssistantPermissionGate 按父 config 裁决。
    return parent.execute(call);
  }
}

class _SubAgentGateway implements AssistantAgentGateway {
  _SubAgentGateway(
    this.parent, {
    required this.onStarted,
    required this.onReceived,
    required this.onModelFailed,
  });
  final AssistantChatGateway parent;
  final void Function() onStarted, onReceived, onModelFailed;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    onStarted();
    var received = false;
    try {
      await for (final ChatChunk chunk in parent.stream(request)) {
        if (chunk.error != null && !received) {
          onModelFailed();
        }
        if (!received) {
          received = true;
          onReceived();
        }
        yield chunk;
      }
    } on Object {
      if (!received) onModelFailed();
      rethrow;
    }
  }

  @override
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
  }) async* {
    final AssistantChatGateway value = parent;
    onModelStarted?.call();
    if (value is AssistantAgentGateway) {
      yield* value.runAgent(
        request,
        executor: executor,
        maxTurns: maxTurns,
        maxRepeatedCalls: maxRepeatedCalls,
        cancellation: cancellation,
        goalContinuation: goalContinuation,
        finishCheck: finishCheck,
        prepareInject: prepareInject,
        onMessage: onMessage,
        onModelStarted: onStarted,
        onModelReceived: () {
          onReceived();
          onModelReceived?.call();
        },
        session: session,
        input: input,
        requestConfig: requestConfig,
      );
      return;
    }
    // 父网关只有单轮流：注入内容随本轮请求一起发送，工具循环不会回到 Dart。
    var current = request;
    final List<AssistantMessage> inject =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    if (inject.isNotEmpty) {
      current = ChatRequest(
        model: request.model,
        messages: <AssistantMessage>[...request.messages, ...inject],
        systemPrompt: request.systemPrompt,
        maxTokens: request.maxTokens,
        tools: request.tools,
      );
    }
    onStarted();
    var received = false;
    try {
      await for (final ChatChunk chunk in value.stream(current)) {
        if (chunk.error != null && !received) {
          onModelFailed();
        }
        if (!received) {
          received = true;
          onReceived();
        }
        yield AssistantRunEvent(
          text: chunk.text,
          textReplacement: chunk.textReplacement,
          reasoning: chunk.reasoning,
          toolName: chunk.toolName,
          toolCallId: chunk.toolCallId,
          parentToolCallId: chunk.parentToolCallId,
          toolArguments: chunk.toolArguments,
          toolResult: chunk.toolResult,
          elapsedMs: chunk.elapsedMs,
          toolStatus: chunk.toolStatus,
          done: chunk.done,
          cancelled: chunk.cancelled,
          promptTokens: chunk.promptTokens,
          completionTokens: chunk.completionTokens,
          cachedTokens: chunk.cachedTokens,
          error: chunk.error,
        );
      }
    } on Object {
      if (!received) onModelFailed();
      rethrow;
    }
    if (cancellation?.isCancelled == true) {
      yield const AssistantRunEvent(done: true, cancelled: true);
    }
  }

  @override
  Future<void> close() => parent.close();
}
