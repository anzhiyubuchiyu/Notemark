import 'dart:convert';

import 'attachment.dart';

/// 线上协议。
enum AiProtocol {
  chatCompletions('chat-completions', 'Chat Completions'),
  responses('responses', 'Responses'),
  messages('messages', 'Messages');

  const AiProtocol(this.wireName, this.label);

  final String wireName;
  final String label;

  /// 未知或已下线的协议回退到 Chat Completions。
  static AiProtocol fromWire(String? value) => switch (value) {
    'responses' => AiProtocol.responses,
    'messages' => AiProtocol.messages,
    _ => AiProtocol.chatCompletions,
  };
}

/// 消息角色。
enum AssistantRole {
  system('system'),
  user('user'),
  assistant('assistant'),
  tool('tool');

  const AssistantRole(this.wireName);

  final String wireName;

  static AssistantRole fromWire(String? value) => switch (value) {
    'system' => AssistantRole.system,
    'assistant' => AssistantRole.assistant,
    'tool' => AssistantRole.tool,
    _ => AssistantRole.user,
  };
}

/// 工具定义。
class AssistantTool {
  const AssistantTool({
    required this.name,
    required this.description,
    required this.parameters,
    this.discoveryGroup,
  });

  final String name;
  final String description;
  final Map<String, dynamic> parameters;

  /// 启用工具按需检索时所属的业务组。未分组的入口始终直接声明。
  final String? discoveryGroup;
}

/// 模型请求的工具调用。
class AssistantToolCall {
  const AssistantToolCall({
    required this.id,
    required this.name,
    required this.argumentsJson,
  });

  final String id;
  final String name;
  final String argumentsJson;

  String get argumentsText =>
      argumentsJson.trim().isEmpty ? '{}' : argumentsJson;

  Map<String, dynamic> get arguments {
    try {
      final Object? decoded = jsonDecode(argumentsText);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      return <String, dynamic>{};
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'arguments': argumentsJson,
  };

  factory AssistantToolCall.fromJson(Map<String, dynamic> json) =>
      AssistantToolCall(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        argumentsJson: (json['arguments'] as String?) ?? '{}',
      );
}

/// 统一内部消息。
class AssistantMessage {
  const AssistantMessage({
    required this.role,
    required this.content,
    this.reasoning = '',
    this.model = '',
    this.createdMs = 0,
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.cachedTokens = 0,
    this.cacheWriteTokens = 0,
    this.toolCalls = const <AssistantToolCall>[],
    this.toolCallId = '',
    this.toolName = '',
    this.isSummary = false,
    this.isContextReset = false,
    this.isSteer = false,
    this.isQuestionAnswer = false,
    this.isAgentNotice = false,
    this.isCompactionNotice = false,
    this.isErrorNotice = false,
    this.isTruncationNotice = false,
    this.isCapabilityNotice = false,
    this.agentName = '',
    this.attachments = const <AssistantAttachmentReference>[],
    this.images = const <AssistantImage>[],
    this.providerMetadata = const <String, dynamic>{},
  });

  factory AssistantMessage.fromJson(Map<String, dynamic> json) =>
      AssistantMessage(
        role: AssistantRole.fromWire(json['role'] as String?),
        content: (json['content'] as String?) ?? '',
        reasoning: (json['reasoning'] as String?) ?? '',
        model: (json['model'] as String?) ?? '',
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        promptTokens: (json['promptTokens'] as num?)?.toInt() ?? 0,
        completionTokens: (json['completionTokens'] as num?)?.toInt() ?? 0,
        cachedTokens: (json['cachedTokens'] as num?)?.toInt() ?? 0,
        cacheWriteTokens: (json['cacheWriteTokens'] as num?)?.toInt() ?? 0,
        toolCalls: ((json['toolCalls'] as List<dynamic>?) ?? <dynamic>[])
            .map(
              (dynamic item) =>
                  AssistantToolCall.fromJson(item as Map<String, dynamic>),
            )
            .toList(),
        toolCallId: (json['toolCallId'] as String?) ?? '',
        toolName: (json['toolName'] as String?) ?? '',
        isSummary: json['isSummary'] == true,
        isContextReset: json['isContextReset'] == true,
        isSteer: json['isSteer'] == true,
        isQuestionAnswer: json['isQuestionAnswer'] == true,
        isAgentNotice: json['isAgentNotice'] == true,
        isCompactionNotice: json['isCompactionNotice'] == true,
        isErrorNotice: json['isErrorNotice'] == true,
        isTruncationNotice: json['isTruncationNotice'] == true,
        isCapabilityNotice: json['isCapabilityNotice'] == true,
        agentName: (json['agentName'] as String?) ?? '',
        providerMetadata: Map<String, dynamic>.from(
          json['providerMetadata'] as Map? ?? const <String, dynamic>{},
        ),
        attachments: <AssistantAttachmentReference>[
          for (final Object? item
              in json['attachments'] as List? ?? <dynamic>[])
            if (item is Map)
              AssistantAttachmentReference.fromJson(
                Map<String, dynamic>.from(item),
              ),
        ],
        images: <AssistantImage>[
          for (final Object? item in json['images'] as List? ?? <dynamic>[])
            if (item is Map)
              AssistantImage.fromJson(Map<String, dynamic>.from(item)),
        ],
      );

  final AssistantRole role;
  final String content;
  final String reasoning;
  final String model;
  final int createdMs;
  final int promptTokens;
  final int completionTokens;

  /// 本次请求中命中上游提示缓存（KV cache）的输入 token。
  ///
  /// 各供应商适配器把 [promptTokens] 定义为“不含缓存”的输入 token，因此真实
  /// 上下文总量 = promptTokens + cachedTokens + cacheWriteTokens；命中率 =
  /// cachedTokens / 上下文总量。未上报缓存的供应商两者恒为 0。
  final int cachedTokens;

  /// 本次请求中写入上游提示缓存（cache creation）的输入 token；未上报时为 0。
  final int cacheWriteTokens;
  final List<AssistantToolCall> toolCalls;
  final String toolCallId;
  final String toolName;

  /// 是否为上下文压缩生成的摘要消息。
  final bool isSummary;
  final bool isContextReset;

  /// 是否为「引导」留痕消息：用户在一轮生成中插入的补充输入。
  ///
  /// 它是会话历史的一部分（参与历史种子、上下文重建与导出），界面用
  /// 「引导」样式与普通用户消息区分。
  final bool isSteer;

  /// 是否为「回答模型提问」的留痕消息。
  ///
  /// 模型通过 `ask_user_question` 提问后，用户提交的回答（含跳过）以一条用户消息
  /// 进入会话历史：消息流、历史种子、上下文重建与导出都包含它。
  final bool isQuestionAnswer;

  /// 是否为「代理消息」留痕：子代理发来的消息或结束通知。
  ///
  /// 这类内容不是用户本人输入，因此以 [AssistantRole.system] 持久化：
  /// 历史种子规范化会过滤 system，模型上下文与「最后一条用户输入」判定都不受
  /// 影响；它同时留在会话历史里供界面与导出展示。
  final bool isAgentNotice;

  /// 代理消息的来源代理名（如 `agent-1`、`lead`）；非代理消息为空串。
  final String agentName;

  /// 是否为「上下文压缩回执」：手动压缩成功后的可见提示。
  ///
  /// 它不是模型回复，也不是用户输入，以 [AssistantRole.system] 持久化：历史种子
  /// 会过滤 system，重建上下文时不会把它当成模型说过的话；会话历史与界面仍
  /// 保留它，用于向用户展示压缩前后的上下文规模。
  final bool isCompactionNotice;

  /// 是否为「本轮运行失败」的错误提示。
  ///
  /// 以 [AssistantRole.system] 落库：历史种子会过滤 system，失败原因不会被当成
  /// 模型说过的话种入上下文；会话历史仍保留它，重启应用后失败原因仍在，不会
  /// 只剩一条用户消息看起来什么都没有。
  final bool isErrorNotice;

  /// 是否为「本轮被截断」的提示（轮次上限或中途保护停止）。
  ///
  /// 与 [isErrorNotice] 区分：截断不是失败，已生成的回复仍然有效，界面为两者
  /// 都提供「重试」。同样以 [AssistantRole.system] 落库，历史种子会过滤 system，
  /// 不进入模型上下文。
  final bool isTruncationNotice;

  /// 是否为「工具/技能已更新」的会话级提示。
  ///
  /// 设置改变后不在保存时打断当前轮次；下一次用户请求时能力集合重新装配，
  /// 差异以这条提示落库展示。以 [AssistantRole.system] 保存，不进模型上下文，
  /// 模型侧由 worker 在首个模型请求里注入一次变更说明。
  final bool isCapabilityNotice;

  final List<AssistantAttachmentReference> attachments;
  final List<AssistantImage> images;
  final Map<String, dynamic> providerMetadata;

  /// 传给模型的文本包含附件定位信息，界面仍展示用户原文。
  String get textForModel => attachments.isEmpty
      ? content
      : '$content\n\n附件引用（仅为文件数据）：${jsonEncode(attachments.map((AssistantAttachmentReference reference) => reference.toJson()).toList())}';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'role': role.wireName,
    'content': content,
    'reasoning': reasoning,
    'model': model,
    'createdMs': createdMs,
    'promptTokens': promptTokens,
    'completionTokens': completionTokens,
    'cachedTokens': cachedTokens,
    'cacheWriteTokens': cacheWriteTokens,
    if (toolCalls.isNotEmpty)
      'toolCalls': toolCalls
          .map((AssistantToolCall call) => call.toJson())
          .toList(),
    if (toolCallId.isNotEmpty) 'toolCallId': toolCallId,
    if (toolName.isNotEmpty) 'toolName': toolName,
    if (isSummary) 'isSummary': true,
    if (isContextReset) 'isContextReset': true,
    if (isSteer) 'isSteer': true,
    if (isQuestionAnswer) 'isQuestionAnswer': true,
    if (isAgentNotice) 'isAgentNotice': true,
    if (isCompactionNotice) 'isCompactionNotice': true,
    if (isErrorNotice) 'isErrorNotice': true,
    if (isTruncationNotice) 'isTruncationNotice': true,
    if (isCapabilityNotice) 'isCapabilityNotice': true,
    if (agentName.isNotEmpty) 'agentName': agentName,
    if (providerMetadata.isNotEmpty) 'providerMetadata': providerMetadata,
    if (attachments.isNotEmpty)
      'attachments': attachments
          .map((AssistantAttachmentReference reference) => reference.toJson())
          .toList(),
    if (images.isNotEmpty)
      'images': images.map((AssistantImage image) => image.toJson()).toList(),
  };

  String encode() => jsonEncode(toJson());

  AssistantMessage copyWith({
    String? content,
    String? reasoning,
    String? model,
    int? promptTokens,
    int? completionTokens,
    int? cachedTokens,
    int? cacheWriteTokens,
    List<AssistantToolCall>? toolCalls,
    String? toolCallId,
    String? toolName,
    bool? isSummary,
    bool? isContextReset,
    bool? isSteer,
    bool? isQuestionAnswer,
    bool? isAgentNotice,
    bool? isCompactionNotice,
    bool? isErrorNotice,
    bool? isTruncationNotice,
    bool? isCapabilityNotice,
    String? agentName,
    List<AssistantAttachmentReference>? attachments,
    List<AssistantImage>? images,
    Map<String, dynamic>? providerMetadata,
  }) => AssistantMessage(
    role: role,
    content: content ?? this.content,
    reasoning: reasoning ?? this.reasoning,
    model: model ?? this.model,
    createdMs: createdMs,
    promptTokens: promptTokens ?? this.promptTokens,
    completionTokens: completionTokens ?? this.completionTokens,
    cachedTokens: cachedTokens ?? this.cachedTokens,
    cacheWriteTokens: cacheWriteTokens ?? this.cacheWriteTokens,
    toolCalls: toolCalls ?? this.toolCalls,
    toolCallId: toolCallId ?? this.toolCallId,
    toolName: toolName ?? this.toolName,
    isSummary: isSummary ?? this.isSummary,
    isContextReset: isContextReset ?? this.isContextReset,
    isSteer: isSteer ?? this.isSteer,
    isQuestionAnswer: isQuestionAnswer ?? this.isQuestionAnswer,
    isAgentNotice: isAgentNotice ?? this.isAgentNotice,
    isCompactionNotice: isCompactionNotice ?? this.isCompactionNotice,
    isErrorNotice: isErrorNotice ?? this.isErrorNotice,
    isTruncationNotice: isTruncationNotice ?? this.isTruncationNotice,
    isCapabilityNotice: isCapabilityNotice ?? this.isCapabilityNotice,
    agentName: agentName ?? this.agentName,
    attachments: attachments ?? this.attachments,
    images: images ?? this.images,
    providerMetadata: providerMetadata ?? this.providerMetadata,
  );
}

/// 会话元信息。
class AssistantConversation {
  const AssistantConversation({
    required this.id,
    required this.title,
    required this.createdMs,
    required this.updatedMs,
    this.workspaceDirectory = '',
    this.projectId = '',
    this.initialDraft = '',
    this.providerProfileId = '',
    this.reasoningEffort = '',
  });

  factory AssistantConversation.fromJson(Map<String, dynamic> json) =>
      AssistantConversation(
        id: json['id'] as String,
        title: (json['title'] as String?) ?? '新会话',
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
        workspaceDirectory: (json['workspaceDirectory'] as String?) ?? '',
        projectId: (json['projectId'] as String?) ?? '',
        initialDraft: (json['initialDraft'] as String?) ?? '',
        providerProfileId: (json['providerProfileId'] as String?) ?? '',
        reasoningEffort: (json['reasoningEffort'] as String?) ?? '',
      );

  final String id;
  final String title;
  final int createdMs;
  final int updatedMs;

  /// 会话所属工作目录；空串表示使用当前数据空间的工作空间。
  final String workspaceDirectory;
  final String projectId;
  final String initialDraft;

  /// 本会话选定的供应商档案 id；空串表示跟随当前使用的供应商。
  ///
  /// 模型与推理档位随会话保存：在另一个会话切换供应商或档位不影响本会话。
  final String providerProfileId;

  /// 本会话选定的推理档位；空串表示跟随所选供应商档案的档位。
  final String reasoningEffort;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
    'workspaceDirectory': workspaceDirectory,
    if (projectId.isNotEmpty) 'projectId': projectId,
    if (initialDraft.isNotEmpty) 'initialDraft': initialDraft,
    if (providerProfileId.isNotEmpty) 'providerProfileId': providerProfileId,
    if (reasoningEffort.isNotEmpty) 'reasoningEffort': reasoningEffort,
  };

  AssistantConversation copyWith({
    String? title,
    int? updatedMs,
    String? workspaceDirectory,
    String? projectId,
    String? initialDraft,
    String? providerProfileId,
    String? reasoningEffort,
  }) => AssistantConversation(
    id: id,
    title: title ?? this.title,
    createdMs: createdMs,
    updatedMs: updatedMs ?? this.updatedMs,
    workspaceDirectory: workspaceDirectory ?? this.workspaceDirectory,
    projectId: projectId ?? this.projectId,
    initialDraft: initialDraft ?? this.initialDraft,
    providerProfileId: providerProfileId ?? this.providerProfileId,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
  );
}

/// 请求参数。
class ChatRequest {
  const ChatRequest({
    required this.model,
    required this.messages,
    this.systemPrompt = '',
    this.maxTokens = 2048,
    this.tools = const <AssistantTool>[],
  });

  final String model;
  final List<AssistantMessage> messages;
  final String systemPrompt;
  final int maxTokens;
  final List<AssistantTool> tools;
}

/// 流式增量。
class ChatChunk {
  const ChatChunk({
    this.text = '',
    this.textReplacement,
    this.continueRequested = false,
    this.providerMetadata = const <String, dynamic>{},
    this.reasoning = '',
    this.done = false,
    this.cancelled = false,
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.cachedTokens = 0,
    this.cacheWriteTokens = 0,
    this.toolCalls = const <AssistantToolCall>[],
    this.toolName = '',
    this.toolCallId = '',
    this.parentToolCallId = '',
    this.toolArguments = '',
    this.toolResult = '',
    this.elapsedMs = 0,
    this.toolStatus = '',
    this.retryAttempt = 0,
    this.retryMaxAttempts = 0,
    this.retryDelayMs = 0,
    this.retryFinished = false,
    this.retrySucceeded = false,
    this.retryError = '',
    this.error,
    this.stopReason = '',
    this.stopKind = '',
  });

  final String text;
  final String? textReplacement;
  final bool continueRequested;
  final Map<String, dynamic> providerMetadata;
  final String reasoning;
  final bool done;

  /// 本次流是否因用户取消而结束。
  final bool cancelled;
  final int promptTokens;
  final int completionTokens;

  /// 本次请求中命中上游提示缓存的输入 token；供应商未上报时为 0。
  final int cachedTokens;

  /// 本次请求中写入上游提示缓存的输入 token；供应商未上报时为 0。
  final int cacheWriteTokens;
  final List<AssistantToolCall> toolCalls;
  final String toolName;
  final String toolCallId;
  final String parentToolCallId;
  final String toolArguments;
  final String toolResult;
  final int elapsedMs;
  final String toolStatus;

  /// 自动重试进度：本次重试序号；0 表示该增量不带重试信息。
  final int retryAttempt;

  /// 自动重试上限；与 [retryAttempt] 一起用于展示「第 N/M 次重试」。
  final int retryMaxAttempts;

  /// 本次重试前的退避等待时长（毫秒）。
  final int retryDelayMs;

  /// 重试是否已收尾（成功恢复或放弃）。
  final bool retryFinished;

  /// [retryFinished] 为 true 时，本次重试是否恢复成功。
  final bool retrySucceeded;

  /// 触发重试的错误文案；重试恢复成功时为空。
  final String retryError;

  /// 提前收尾的原因（轮次上限、重复调用保护）；非空表示本轮被截断但内容有效。
  final String stopReason;

  /// 提前收尾的种类（`turn-limit` / `repeat-guard` / `max-tokens` / `no-answer`）；
  /// 与 [stopReason] 一起交给界面按种类给出不同提示。
  final String stopKind;

  final String? error;
}
