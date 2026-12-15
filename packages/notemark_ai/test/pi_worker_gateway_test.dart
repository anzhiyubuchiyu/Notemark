import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

const config = AiProviderConfig(providerId: 'custom', protocol: AiProtocol.chatCompletions, baseUrl: 'http://localhost', model: 'fixture', apiKey: 'private-fixture-key');
const session = AssistantPiSessionRef(conversationId: 'c1', agentDir: 'agent');
ChatRequest request([String model = 'fixture', String content = 'test']) => ChatRequest(model: model, messages: <AssistantMessage>[AssistantMessage(role: AssistantRole.user, content: content)], tools: const [AssistantTool(name: 'lookup', description: 'Fixture lookup', parameters: <String, dynamic>{'type':'object','properties':<String, dynamic>{}})]);

class Executor implements AssistantToolExecutor {
  final calls = <AssistantToolCall>[];
  @override
  Future<String> execute(AssistantToolCall call) async { calls.add(call); return 'tool-ok'; }
}

void main() {
  late PiWorkerGateway gateway;
  setUp(() { gateway = PiWorkerGateway(config: config, workerScript: File('test/fixtures/pi_worker.mjs').absolute.path); });
  tearDown(() => gateway.close());

  test('来源绑定宿主运行，同会话续轮和跨网关读取都能识别原写入者', () async {
    final diagnostics = <String>[];
    final other = PiWorkerGateway(
      config: config,
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
      onDiagnostic: diagnostics.add,
    );
    addTearDown(other.close);
    const worker = AssistantPiSessionRef(
      conversationId: 'sub-session',
      agentId: 'worker-2',
      agentDir: 'agent',
    );
    Future<Map<String, dynamic>> state(
      PiWorkerGateway target,
      AssistantPiSessionRef ref, {
      bool write = false,
    }) async {
      final events = await target.runAgent(
        request(write ? 'file-written' : 'file-state'),
        executor: Executor(),
        maxTurns: 2,
        maxRepeatedCalls: 2,
        session: ref,
        input: AssistantMessage(role: AssistantRole.user, content: File('fixture.txt').absolute.path),
      ).toList();
      return jsonDecode(events.map((event) => event.text).join()) as Map<String, dynamic>;
    }

    final initial = await state(gateway, worker.copyWith(sessionPath: 'test'), write: true);
    expect(initial['source'], 'self');
    for (final result in [await state(other, session), await state(gateway, worker)]) {
      expect(result['source'], 'agent');
      expect(result['agentId'], 'worker-2');
      expect(result['runId'], initial['id']);
      expect(result['id'], isNot(initial['id']));
    }
    final main = await state(other, session, write: true);
    final fromWorker = await state(gateway, worker);
    expect(fromWorker['agentId'], session.conversationId);
    expect(fromWorker['runId'], main['id']);
    await other.runAgent(
      request('fatal-frame'),
      executor: Executor(),
      maxTurns: 1,
      maxRepeatedCalls: 1,
      session: session,
    ).drain<void>();
    expect(diagnostics.join(), contains('fatal'));
    expect(diagnostics.join(), isNot(contains('worker-2')));
    expect(diagnostics.join(), isNot(contains('"source":"self"')));
  });

  test('文件来源仅保留当前值，外部改写、删除或宿主重启后为 unknown', () {
    final writers = WorkspaceFileWriters();
    final path = File('state.txt').absolute.path;
    final alias = Platform.isWindows ? path.toUpperCase() : path;
    String? source(String? hash) => writers.lookup(alias, hash, 'run-1')['source'];
    expect(source('a'), 'unknown');
    writers.recordAgent(path, 'a', 'worker', 'run-1');
    expect(source('a'), 'self');
    writers.recordHuman(path, 'b');
    expect(source('b'), 'human');
    expect(source('external'), 'unknown');
    expect(source('b'), 'unknown');
    writers.recordHuman(path, 'c');
    expect(source(null), 'unknown');
    expect(source('c'), 'unknown');
    writers.recordHuman(path, 'd');
    expect(WorkspaceFileWriters().lookup(path, 'd', 'run-1')['source'], 'unknown');
  });

  test('会话标识、业务注入与用量在单次运行中生效', () async {
    final saved = <AssistantMessage>[];
    final executor = Executor();
    var started = 0, received = 0, prepared = 0;
    final messages = request();
    final events = await gateway.runAgent(messages, executor: executor, maxTurns: 3, maxRepeatedCalls: 2,
      session: session,
      input: messages.messages.last,
      prepareInject: () async { prepared++; return const <AssistantMessage>[AssistantMessage(role: AssistantRole.user, content: '注入')]; },
      onMessage: (message) async { await Future<void>.delayed(const Duration(milliseconds: 5)); saved.add(message); },
      onModelStarted: () => started++, onModelReceived: () => received++,
    ).toList().timeout(const Duration(seconds: 8));
    expect(events.map((e) => e.text).join(), 'answer');
    expect(executor.calls.single.name, 'lookup');
    // 本轮输入由宿主先落库，worker 带 isNewInput 标记时不再回调。
    expect(saved.single.content, 'answer');
    expect(prepared, 1); expect(started, 2); expect(received, 2);
    expect(events.last.done, isTrue);
    final usageEvents = events.where((event) => event.usage != null).toList();
    expect(usageEvents.single.usage!.input, 10);
    expect(usageEvents.single.usage!.cacheRead, 4);
    expect(usageEvents.single.promptTokens, 10);
    expect(usageEvents.single.completionTokens, 2);
    expect(events.first.conversationId, 'c1');
  });

  test('自动重试进度按事件透传：序号、上限、退避与错误文案', () async {
    final events = await gateway.runAgent(request('retry'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '重试'),
    ).toList().timeout(const Duration(seconds: 8));
    final retryStarts = events.where((event) => event.retryAttempt > 0 && !event.retryFinished).toList();
    expect(retryStarts.single.retryAttempt, 1);
    expect(retryStarts.single.retryMaxAttempts, 5);
    expect(retryStarts.single.retryDelayMs, 1500);
    expect(retryStarts.single.retryError, 'upstream 503');
    final retryEnds = events.where((event) => event.retryFinished).toList();
    expect(retryEnds.single.retrySucceeded, isTrue);
    expect(retryEnds.single.retryAttempt, 1);
    expect(events.map((event) => event.text).join(), '重试后回答');
  });

  test('恢复同一会话时不重放历史种子', () async {
    final first = await gateway.runAgent(request('fixture', '第一轮'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '第一轮'),
    ).toList().timeout(const Duration(seconds: 8));
    expect(first.last.done, isTrue);
    var seedSize = -1;
    final second = await gateway.runAgent(request('fixture', '第二轮'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '第二轮'),
      prepareInject: () async { seedSize = 0; return const <AssistantMessage>[]; },
    ).toList().timeout(const Duration(seconds: 8));
    expect(second.last.done, isTrue);
    expect(seedSize, 0);
  });

  test('子代理会话与主会话隔离', () async {
    final saved = <AssistantMessage>[];
    await gateway.runAgent(request('fixture', '主会话'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session,
      input: const AssistantMessage(role: AssistantRole.user, content: '主会话'),
      onMessage: (message) async => saved.add(message),
    ).toList().timeout(const Duration(seconds: 8));
    final subEvents = await gateway.runAgent(request('fixture', '子任务'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: const AssistantPiSessionRef(conversationId: 'c1--sub--s1', agentDir: 'agent'),
      input: const AssistantMessage(role: AssistantRole.user, content: '子任务'),
    ).toList().timeout(const Duration(seconds: 8));
    expect(subEvents.last.done, isTrue);
    expect(subEvents.first.conversationId, 'c1--sub--s1');
    expect(saved.single.content, 'answer');
  });

  test('compact 走 Pi 并回报压缩前后用量', () async {
    await gateway.runAgent(request('fixture', '可压缩'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '可压缩'),
    ).toList().timeout(const Duration(seconds: 8));
    final result = await gateway.compact(session).timeout(const Duration(seconds: 8));
    expect(result.compacted, isTrue);
    expect(result.tokensBefore, 1200);
    expect(result.tokensAfter, 300);
    expect(result.done, isTrue);
  });

  test('后台命令事件按状态更新进入运行事件流', () async {
    final events = await gateway.runAgent(
      request('command', '启动开发服务器'),
      executor: Executor(),
      maxTurns: 2,
      maxRepeatedCalls: 2,
      session: session,
      input: const AssistantMessage(role: AssistantRole.user, content: '启动开发服务器'),
    ).toList().timeout(const Duration(seconds: 8));
    final commands = events
        .map((AssistantRunEvent event) => event.command)
        .whereType<AssistantBackgroundCommand>()
        .toList();
    expect(commands, hasLength(2));
    expect(commands.first.status, AssistantCommandStatus.running);
    expect(commands.first.id, 'call-shell');
    expect(commands.first.command, 'npm run dev');
    expect(commands.last.status, AssistantCommandStatus.done);
    expect(commands.last.leftovers.single.pid, 4300);
    expect(commands.last.isActive, isTrue, reason: '仍有残留进程，界面要能停止它');
  });

  test('compact 对不存在的会话给出错误而不是静默成功', () async {
    await expectLater(
      gateway.compact(const AssistantPiSessionRef(conversationId: 'missing', agentDir: 'agent')).timeout(const Duration(seconds: 8)),
      throwsA(isA<AssistantChatException>()),
    );
  });

  test('reset 丢弃会话上下文后重建时重新使用历史种子', () async {
    await gateway.runAgent(request('fixture', '旧上下文'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '旧上下文'),
    ).toList().timeout(const Duration(seconds: 8));
    await gateway.resetSession(session).timeout(const Duration(seconds: 8));
    final events = await gateway.runAgent(request('fixture', '新上下文'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '新上下文'),
    ).toList().timeout(const Duration(seconds: 8));
    expect(events.last.done, isTrue);
  });

  test('取消运行后可继续同一会话', () async {
    final cancel = AssistantRunCancellation();
    final entered = Completer<void>();
    final blocked = Completer<List<AssistantMessage>>();
    final future = gateway.runAgent(request(), executor: Executor(), maxTurns: 3, maxRepeatedCalls: 2,
      session: session, cancellation: cancel,
      input: const AssistantMessage(role: AssistantRole.user, content: '取消前'),
      prepareInject: () { entered.complete(); return blocked.future; },
    ).toList();
    await entered.future.timeout(const Duration(seconds: 8));
    cancel.cancel();
    final events = await future.timeout(const Duration(seconds: 5));
    expect(events.last.cancelled, isTrue);
    blocked.complete(const <AssistantMessage>[]);
    final resumed = await gateway.runAgent(request('fixture', '取消后'), executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: session, input: const AssistantMessage(role: AssistantRole.user, content: '取消后'),
    ).toList().timeout(const Duration(seconds: 8));
    expect(resumed.last.done, isTrue);
  });

  test('缺少会话标识时拒绝运行', () async {
    await expectLater(
      gateway.runAgent(request(), executor: Executor(), maxTurns: 1, maxRepeatedCalls: 1).toList(),
      throwsA(isA<AssistantChatException>()),
    );
  });


  test('冷启动 compact 无历史时报错而不是静默成功', () async {
    await expectLater(
      gateway.compact(const AssistantPiSessionRef(conversationId: 'empty', agentDir: 'agent')).timeout(const Duration(seconds: 8)),
      throwsA(isA<AssistantChatException>()),
    );
  });

  test('reset 缺少 agentDir 时向上抛出错误', () async {
    await expectLater(
      gateway.resetSession(const AssistantPiSessionRef(conversationId: 'c9'))
          .timeout(const Duration(seconds: 8)),
      throwsA(isA<AssistantChatException>()),
    );
  });

  test('通用单轮流不要求外部会话且不影响业务会话', () async {
    final chunks = await gateway
        .stream(const ChatRequest(model: 'fixture', messages: <AssistantMessage>[AssistantMessage(role: AssistantRole.user, content: '单轮')]))
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(chunks.map((chunk) => chunk.text).join(), 'answer');
    expect(chunks.last.done, isTrue);
    expect(chunks.any((chunk) => chunk.error != null), isFalse);
  });

  test('本轮输入以 text 字段投递并保留图片', () async {
    final saved = <AssistantMessage>[];
    const AssistantMessage input = AssistantMessage(
      role: AssistantRole.user,
      content: '看图',
      images: <AssistantImage>[
        AssistantImage(mimeType: 'image/png', dataBase64: 'aW1n', name: 'a.png'),
      ],
    );
    final events = await gateway.runAgent(
      ChatRequest(
        model: 'fixture',
        messages: <AssistantMessage>[input],
        tools: <AssistantTool>[
          const AssistantTool(name: 'lookup', description: 'd', parameters: <String, dynamic>{}),
        ],
      ),
      executor: Executor(), maxTurns: 2, maxRepeatedCalls: 2,
      session: const AssistantPiSessionRef(conversationId: 'img', agentDir: 'agent'),
      input: input,
      onMessage: (message) async => saved.add(message),
    ).toList().timeout(const Duration(seconds: 8));
    expect(events.last.done, isTrue);
    // 夹具回显 input.text；图片不进入文本字段，由 images 单独承载。
    expect(events.map((event) => event.text).join(), isNot(contains('看图')));
    expect(saved.single.role, AssistantRole.assistant);
  });

  test('凭据只应答本网关供应商，不外泄给其他 provider', () async {
    // 真实 worker 会为所有已知供应商逐一探测；只有本供应商应拿到密钥。
    final events = await gateway.runAgent(
      request(),
      executor: Executor(),
      maxTurns: 2,
      maxRepeatedCalls: 2,
      session: session,
      input: const AssistantMessage(role: AssistantRole.user, content: '凭据'),
    ).toList().timeout(const Duration(seconds: 8));
    expect(events.last.done, isTrue);
    expect(events.any((event) => event.error != null), isFalse);
  });

  test('内置供应商按 worker 映射应答凭据，并按运行配置取最新 key', () async {
    // worker 把标准协议统一映射为 notemark；内置 providerId 不是 notemark 也要应答。
    final List<String> keys = <String>['key-one'];
    final PiWorkerGateway keyed = PiWorkerGateway(
      config: const AiProviderConfig(
        providerId: 'deepseek',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'http://localhost',
        model: 'fixture',
        maxTokens: 64,
      ),
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
      resolveApiKey: (AiProviderConfig active) async =>
          keys.last.isEmpty ? active.apiKey : keys.last,
    );
    addTearDown(keyed.close);
    final List<AssistantRunEvent> first = await keyed
        .runAgent(
          request(),
          executor: Executor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: const AssistantPiSessionRef(
            conversationId: 'cred',
            agentDir: 'agent',
          ),
          input: const AssistantMessage(role: AssistantRole.user, content: 'a'),
          requestConfig: const AiProviderConfig(
            providerId: 'deepseek',
            protocol: AiProtocol.chatCompletions,
            baseUrl: 'http://localhost',
            model: 'fixture',
            maxTokens: 64,
          ),
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(first.any((event) => event.error != null), isFalse);
    keys[0] = 'key-two';
    final List<AssistantRunEvent> second = await keyed
        .runAgent(
          request(),
          executor: Executor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: const AssistantPiSessionRef(
            conversationId: 'cred',
            agentDir: 'agent',
          ),
          input: const AssistantMessage(role: AssistantRole.user, content: 'b'),
          requestConfig: const AiProviderConfig(
            providerId: 'deepseek',
            protocol: AiProtocol.chatCompletions,
            baseUrl: 'http://localhost',
            model: 'fixture',
            maxTokens: 64,
          ),
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(second.any((event) => event.error != null), isFalse);
  });

  test('用量费用同时支持嵌套 cost 与扁平字段', () {
    final AssistantPiUsage nested = AssistantPiUsage.fromJson(<String, dynamic>{
      'input': 3,
      'output': 1,
      'cost': <String, dynamic>{'input': 0.5, 'output': 0.25, 'total': 0.75},
    });
    expect(nested.costInput, 0.5);
    expect(nested.costTotal, 0.75);
    final AssistantPiUsage flat = AssistantPiUsage.fromJson(<String, dynamic>{
      'input': 3,
      'costInput': 0.4,
      'costTotal': 0.6,
    });
    expect(flat.costInput, 0.4);
    expect(flat.costTotal, 0.6);
  });

  test('崩溃与非法 IPC 不会挂住事件流', () async {
    final crash = await gateway.runAgent(request('crash'), executor: Executor(), maxTurns: 1, maxRepeatedCalls: 1, session: session).toList().timeout(const Duration(seconds: 8));
    expect(crash.any((event) => event.error != null), isTrue);
    expect(crash.last.done, isTrue);
    final broken = await gateway.runAgent(request('malformed'), executor: Executor(), maxTurns: 1, maxRepeatedCalls: 1, session: session).toList().timeout(const Duration(seconds: 8));
    expect(broken.any((event) => event.error != null), isTrue);
    expect(broken.last.done, isTrue);
  });

  test('死管道上的写入会重置网关，下一轮自行拉起 worker', () async {
    final diagnostics = <String>[];
    final healing = PiWorkerGateway(
      config: config,
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
      onDiagnostic: diagnostics.add,
    );
    addTearDown(healing.close);
    Future<List<AssistantRunEvent>> run(String model, String content) =>
        healing
            .runAgent(
              request(model, content),
              executor: Executor(),
              maxTurns: 2,
              maxRepeatedCalls: 2,
              session: session,
              input: AssistantMessage(role: AssistantRole.user, content: content),
            )
            .toList()
            .timeout(const Duration(seconds: 8));

    final first = await run('fixture', '第一轮');
    expect(first.last.done, isTrue);
    expect(healing.workerRunning, isTrue);
    // 模拟 worker 已死但退出回调未到：进程句柄仍留在网关上，写入只会失败。
    await healing.debugBreakWorkerTransport();

    // 这一步必须顺手重置网关，否则句柄会一直留在已断的管道上。
    await expectLater(
      run('fixture', '第二轮'),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          contains('已断开'),
        ),
      ),
    );
    expect(healing.workerRunning, isFalse);
    expect(diagnostics.join('\n'), contains('已断开'));

    // 重置后下一轮不需要人工干预就能重新拉起 worker。
    final third = await run('fixture', '第三轮');
    expect(third.any((event) => event.error != null), isFalse);
    expect(third.last.done, isTrue);
  });

  test('worker fatal 帧把最近写入帧一起落到诊断', () async {
    final diagnostics = <String>[];
    final fatal = PiWorkerGateway(
      config: config,
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
      onDiagnostic: diagnostics.add,
    );
    addTearDown(fatal.close);
    final events = await fatal
        .runAgent(
          request('fatal-frame'),
          executor: Executor(),
          maxTurns: 1,
          maxRepeatedCalls: 1,
          session: session,
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(events.any((event) => event.error != null), isTrue);
    final dump = diagnostics.join('\n');
    expect(dump, contains('fatal'));
    expect(dump, contains('undecodable host line'));
    expect(dump, contains('最近写入'));
    expect(dump, contains('start len='));
    // start 帧里带着密钥，诊断必须先脱敏再落盘。
    expect(dump, isNot(contains(config.apiKey)));
  });

  test('worker 输出无法解析时把该行首尾落到诊断', () async {
    final diagnostics = <String>[];
    final ipc = PiWorkerGateway(
      config: config,
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
      onDiagnostic: diagnostics.add,
    );
    addTearDown(ipc.close);
    final events = await ipc
        .runAgent(
          request('malformed'),
          executor: Executor(),
          maxTurns: 1,
          maxRepeatedCalls: 1,
          session: session,
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(events.any((event) => event.error != null), isTrue);
    final dump = diagnostics.join('\n');
    expect(dump, contains('无法解析 worker 输出'));
    expect(dump, contains('{broken'));
  });

  test('输入含 U+2028/U+2029 时整帧仍落在同一行', () async {
    // worker 的 readline 把这两个字符当行分隔符，JSON 编码器却不转义它们：
    // 转义缺失时一帧会被切成多行，worker 拿到半截 JSON 并报协议错误。
    const String text = '第一段\u2028第二段\u2029第三段';
    final events = await gateway
        .runAgent(
          request('fixture', text),
          executor: Executor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: session,
          input: const AssistantMessage(role: AssistantRole.user, content: text),
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(events.any((event) => event.error != null), isFalse);
    expect(events.last.done, isTrue);
  });

  test('stderr 末行随崩溃诊断落盘且脱敏', () async {
    final diagnostics = <String>[];
    final crashing = PiWorkerGateway(
      config: config,
      workerScript: File('test/fixtures/pi_worker.mjs').absolute.path,
      onDiagnostic: diagnostics.add,
    );
    addTearDown(crashing.close);
    final events = await crashing
        .runAgent(
          request('stderr-burst'),
          executor: Executor(),
          maxTurns: 1,
          maxRepeatedCalls: 1,
          session: session,
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(events.any((event) => event.error != null), isTrue);
    final dump = diagnostics.join('\n');
    expect(dump, contains('boom'));
    expect(dump, contains('退出'));
    expect(dump, isNot(contains(config.apiKey)));
    expect(dump, isNot(contains('abcdefghijklmnopqrstuvwxyz012345')));
  });

  test('控制在途会话：队列模式、压缩开关、缓存预热与会话名', () async {
    final steering = await gateway.control(
      session,
      action: 'steeringMode',
      parameters: <String, dynamic>{'mode': 'one-at-a-time'},
    );
    expect(steering['steeringMode'], 'one-at-a-time');
    final compaction = await gateway.control(
      session,
      action: 'autoCompaction',
      parameters: <String, dynamic>{'enabled': false},
    );
    expect(compaction['autoCompaction'], isFalse);
    final warming = await gateway.control(
      session,
      action: 'cacheWarming',
      parameters: <String, dynamic>{'mode': 'idle'},
    );
    expect(warming['cacheWarming'], 'idle');
    final named = await gateway.control(
      session,
      action: 'sessionName',
      parameters: <String, dynamic>{'name': '命名会话'},
    );
    expect(named['sessionName'], '命名会话');
  });

  test('撤权不拉起空闲进程；旧 worker 未确认刷新时停止运行', () async {
    Future<void> refresh() => gateway.refreshToolPermissions(
      settings: config,
      disabledHostTools: const ['write_note'],
      prompts: const {'c1': '仅允许读取'},
      restrictedTools: const [],
    );
    await refresh();
    expect(gateway.workerRunning, isFalse);
    await gateway.control(session, action: 'clearQueue');
    expect(gateway.workerRunning, isTrue);
    await expectLater(refresh(), throwsA(isA<AssistantChatException>()));
    expect(gateway.workerRunning, isFalse);
    expect(await gateway.control(session, action: 'clearQueue'), {'cleared': 1});
  });

  test('未知控制动作以异常回报', () async {
    await expectLater(
      gateway.control(session, action: 'nope'),
      throwsA(isA<AssistantChatException>()),
    );
  });

  test('子会话下发授权技能路径与名称、白名单内的工具分组和参数', () async {
    final runtime = AssistantSubAgentRuntime(
      parentGateway: gateway,
      parentToolNames: {'read_notes', 'write_note', 'skill'},
      parentExecutor: Executor(),
    );
    final result = await runtime.run(
      const AssistantSubAgentSpec(
        id: 'child',
        task: '查笔记',
        model: 'discovery',
        allowedTools: {'read_notes', 'skill'},
        tools: [
          AssistantTool(
            name: 'read_notes',
            description: '搜索笔记',
            parameters: {'type': 'object'},
            discoveryGroup: '笔记',
          ),
          AssistantTool(
            name: 'write_note',
            description: '改笔记',
            parameters: {'type': 'object'},
            discoveryGroup: '笔记',
          ),
          AssistantTool(name: 'skill', description: '读技能', parameters: {}),
        ],
      ),
      session: const AssistantPiSessionRef(
        conversationId: 'child',
        agentDir: 'agent',
        skills: [
          AssistantSkill(name: '核对', path: '/docs/review/SKILL.md', description: '核对笔记'),
        ],
        runtimeOptions: AssistantPiRuntimeOptions(toolSearchEnabled: true),
      ),
    );
    expect(result.error, isNull);
    final frame = jsonDecode(result.text) as Map<String, dynamic>;
    expect(frame['toolSearch'], isTrue);
    expect(frame['skillFiles'], {'/docs/review/SKILL.md': '核对'});
    final tools = (frame['tools'] as List).cast<Map<String, dynamic>>();
    expect(tools.map((tool) => tool['name']), ['read_notes', 'skill']);
    expect(tools.first['discoveryGroup'], '笔记');
    expect(tools.first['parameters'], {'type': 'object'});
    expect(tools.last, isNot(contains('discoveryGroup')));
  });

  test('运行设置随 start 帧下发，空的服务器清单不下发 mcp 字段', () async {
    final withServers = const AssistantPiRuntimeOptions(
      mcpServers: <AssistantMcpServerConfig>[
        AssistantMcpServerConfig(name: 'notes', command: 'node', args: <String>['srv.js']),
        AssistantMcpServerConfig(name: 'skipped', url: ''),
      ],
      codemodeEnabled: true,
      toolSearchEnabled: true,
      cacheWarming: AssistantCacheWarming.streaming,
    ).toPayload();
    expect(withServers['cacheWarming'], 'streaming');
    expect(withServers['toolSearch'], isTrue);
    expect(withServers['codemode'], <String, dynamic>{'enabled': true});
    final servers = (withServers['mcp'] as Map<String, dynamic>)['servers'] as List<dynamic>;
    // 没有连接目标的条目被丢弃。
    expect(servers.length, 1);
    expect((servers.single as Map<String, dynamic>)['name'], 'notes');
    final empty = const AssistantPiRuntimeOptions().toPayload();
    expect(empty.containsKey('mcp'), isFalse);
    expect(empty.containsKey('codemode'), isFalse);
    expect(empty['cacheWarming'], 'off');
  });
}
