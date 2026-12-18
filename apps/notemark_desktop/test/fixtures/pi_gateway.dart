import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/tools/assistant_tool_catalog.dart';

/// 真实桌面工具目录与网关，只有业务落库由测试替身接收。
class _Recorder implements AssistantToolExecutor {
  final calls = <String>[];

  @override
  Future<String> execute(AssistantToolCall call) async {
    calls.add(call.name);
    return '回调到桌面端 ${call.name} ${call.argumentsJson}';
  }
}

Future<void> main(List<String> args) async {
  final [node, bundle, root, baseUrl, ...queries] = args;
  final skills = await const AssistantSkillCatalog().discover(['$root/skills']);
  AiProviderConfig config(bool full) => AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: baseUrl,
    model: 'fixture',
    apiKey: 'fixture',
    allowWrites: full,
    mode: full
        ? AssistantPermissionMode.fullAccess
        : AssistantPermissionMode.readonly,
  );
  final wires = <AssistantWireRecord>[];
  final gateway = PiWorkerGateway(
    onWireRecord: (_, record) async =>
        wires.add(AssistantWireRecord.fromJson(record.toJson())),
    config: config(true),
    workerScript: bundle,
    nodeExecutable: node,
    workingDirectory: root,
  );
  final recorder = _Recorder();
  Future<void> run(
    String id,
    String text, {
    bool full = true,
    bool search = true,
  }) async {
    final current = config(full);
    final events = await gateway
        .runAgent(
          ChatRequest(
            model: current.model,
            messages: const [],
            maxTokens: 256,
            systemPrompt: '你是 NoteMark 助手。',
            tools: availableDesktopTools(current),
          ),
          session: AssistantPiSessionRef(
            conversationId: id,
            agentDir: root,
            skills: id == '技能与检索' ? skills.skills : const [],
            runtimeOptions: AssistantPiRuntimeOptions(
              toolSearchEnabled: search,
            ),
          ),
          requestConfig: current,
          input: AssistantMessage(role: AssistantRole.user, content: text),
          executor: recorder,
          maxTurns: 4,
          maxRepeatedCalls: 2,
        )
        .toList();
    if (events.any((e) => e.cancelled || e.error != null) ||
        !events.map((e) => e.text).join().contains('收到')) {
      throw StateError(
        '运行失败 $id ${events.map((e) => e.error).whereType<String>()}',
      );
    }
  }

  try {
    for (final full in [true, false]) {
      await run('全部-$full', '查看数据', full: full, search: false);
      await run('按需-$full', '查看数据', full: full);
    }
    for (final query in queries) {
      await run(query, query);
    }
    await run('技能与检索', r'$review 搜索笔记');
    await run('技能与检索', '换一个问题');
    if (wires.isEmpty ||
        wires.any((w) => w.diagnostics?['stopReason'] == null) ||
        !wires.any(
          (w) => (w.diagnostics?['calls'] as List).any(
            (c) => c['name'] == 'read_notes' && c['state'] == 'success',
          ),
        )) {
      throw StateError('模型请求缺少摘要或未关联已执行的工具');
    }
    if (recorder.calls.length != 1 || recorder.calls.single != 'read_notes') {
      throw StateError('宿主调用异常 ${recorder.calls}');
    }
  } finally {
    await gateway.close();
  }
}
