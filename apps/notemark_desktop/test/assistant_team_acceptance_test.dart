import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/codebase_runtime.dart';

import 'codebase_fixture.dart';

import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

/// 独立团队协作端到端验收。
///
/// 全程使用真实 [AssistantService]（真实协调器、真实 SQLite store、真实权限闸门），
/// 只把"模型"换成 [ScriptedTeamGateway]；它仍通过宿主注入的
/// AssistantToolExecutor 执行 team.* 工具。任何"方法/按钮存在但消息/唤醒没接通"
/// 都会在这里失败，而不是被 fake service 掩盖。
void main() {
  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test',
    runtimeMemoryEnabled: false,
  );

  // 正向写权限验收：主 config 显式 fullAccess + allowWrites，成员继承该写权限。
  const AiProviderConfig writeConfig = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test',
    runtimeMemoryEnabled: false,
    allowWrites: true,
    mode: AssistantPermissionMode.fullAccess,
  );

  const String spaceId = 's1';
  const String leadConv = 'lead-conv';
  const String userTask = '组建团队并撰写验收报告';

  late Directory root;
  late NotemarkV2PathsImpl paths;
  late AssistantService service;

  NotemarkDatabase openSpace() =>
      NotemarkDatabase.openSpace(paths.databaseFile(spaceId));

  Future<List<AssistantMessage>> loadMessages(String conversationId) async {
    final NotemarkDatabase database = openSpace();
    try {
      return await SqliteAssistantRepository(database)
          .listMessages(conversationId);
    } finally {
      database.close();
    }
  }

  Future<void> seedUserTask() async {
    final NotemarkDatabase database = openSpace();
    try {
      await SqliteAssistantRepository(database).appendMessage(
        leadConv,
        AssistantMessage(
          role: AssistantRole.user,
          content: userTask,
          createdMs: 10,
        ),
        nowMs: 11,
      );
    } finally {
      database.close();
    }
  }

  Future<List<ContentEntity>> notes() async {
    final NotemarkDatabase database = openSpace();
    try {
      return await SqliteContentRepository(database)
          .list(kind: ContentKind.note);
    } finally {
      database.close();
    }
  }

  Future<ContentEntity?> noteById(String id) async {
    final NotemarkDatabase database = openSpace();
    try {
      return await SqliteContentRepository(database).findById(id);
    } finally {
      database.close();
    }
  }

  Future<ContentBody?> noteBody(String id) async {
    final NotemarkDatabase database = openSpace();
    try {
      return await SqliteContentRepository(database).readBody(id);
    } finally {
      database.close();
    }
  }

  Future<AssistantTeamSnapshot> snapshot() =>
      service.teamSnapshot(spaceId, leadConv);

  String memberIdOf(AssistantTeamSnapshot snap, String name) => snap.members
      .firstWhere((AssistantTeamMember member) => member.name == name)
      .id;

  String leadMemberIdOf(AssistantTeamSnapshot snap) =>
      snap.members.firstWhere((AssistantTeamMember member) => member.isLead).id;

  Future<Map<String, dynamic>> snapshotViaTool(RunContext ctx) async {
    final String raw = await ctx.execute('team.snapshot', <String, dynamic>{});
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  List<dynamic> toolMembers(Map<String, dynamic> snap) =>
      snap['members'] as List<dynamic>;

  String toolMemberId(List<dynamic> members, String name) =>
      (members.firstWhere(
            (dynamic m) => (m as Map<String, dynamic>)['name'] == name,
          ) as Map<String, dynamic>)['id']
          as String;

  /// 成员会话 id 不在模型可见快照里：测试从宿主侧完整快照取。
  Future<String> memberConversationOf(String name) async {
    final AssistantTeamSnapshot snap = await snapshot();
    return snap.members
        .firstWhere((AssistantTeamMember member) => member.name == name)
        .conversationId;
  }

  Future<AssistantTeamMessage?> teamMessageByBody(
    String teamId,
    String bodyFragment,
  ) async {
    final AssistantTeamSnapshot snap = await snapshot();
    for (final AssistantTeamMessage message in snap.messages) {
      if (message.body.contains(bodyFragment)) return message;
    }
    return null;
  }

  /// 等待成员状态离开 busy。后端在 run 的 finally 里回写状态，
  /// 这里用有限的 microtask yield + 真实快照读取，不做固定毫秒 sleep。
  Future<AssistantTeamMember> awaitMemberNotBusy(String memberId) async {
    for (int attempt = 0; attempt < 50; attempt++) {
      await Future<void>.delayed(Duration.zero);
      final AssistantTeamSnapshot snap = await snapshot();
      final AssistantTeamMember? member = snap.members
          .where((AssistantTeamMember m) => m.id == memberId)
          .firstOrNull;
      if (member != null && member.status != AssistantTeamMemberStatus.busy) {
        return member;
      }
    }
    throw StateError('成员 $memberId 在有限次 microtask yield 后仍为 busy');
  }

  Future<AssistantTeam> createTeamWithMembers({
    required AiProviderConfig createConfig,
  }) async {
    final AssistantTeam team = await service.createTeam(
      spaceId: spaceId,
      conversationId: leadConv,
      projectId: 'p1',
      name: '验收团队',
      goal: '验证协作链路',
      config: createConfig,
    );
    await service.addTeamMember(spaceId: spaceId, teamId: team.id, name: 'A');
    await service.addTeamMember(spaceId: spaceId, teamId: team.id, name: 'B');
    return team;
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_team_acceptance_');
    paths = NotemarkV2PathsImpl(root.path);
    service = AssistantService(
      paths: paths,
      secureStorage: _MemoryStorage(),
      codebaseRuntime: CodebaseRuntime(
        bundleDirectory: Directory('assets').absolute.path,
        transport: (root) => CodebaseFixture(root),
      ),
    );
    final NotemarkDatabase database = openSpace();
    try {
      await SqliteAssistantRepository(database)
          .createConversation(id: leadConv, title: 'lead', nowMs: 1);
    } finally {
      database.close();
    }
    await seedUserTask();
  });

  tearDown(() {
    service.dispose();
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 偶发句柄释放滞后，目录清理失败不影响断言。
    }
  });

  test('同名会话在两个空间可分别恢复运行和建团，状态与交付互不影响', () async {
    final db = NotemarkDatabase.openSpace(paths.databaseFile('s2'));
    try {
      await SqliteAssistantRepository(db)
          .createConversation(id: leadConv, title: '另一空间', nowMs: 1);
    } finally {
      db.close();
    }
    for (final space in ['s1', 's2']) {
      final team = await service.createTeam(
        spaceId: space,
        conversationId: leadConv,
        projectId: '',
        name: '协作',
        config: config,
      );
      final member = await service.addTeamMember(
        spaceId: space,
        teamId: team.id,
        name: 'reviewer',
      );
      final snapshot = await service.teamSnapshot(space, leadConv);
      expect(snapshot.members.where((m) => !m.isLead).single.id, member.id);
      final registry = service.subAgentRegistryFor(space);
      registry.registerStart(
        'shared-id',
        conversationId: leadConv,
        agentName: 'helper',
      );
      registry.registerResult(
        AssistantSubAgentResult(
          id: 'shared-id',
          text: space,
          toolCalls: 0,
          cancelled: false,
        ),
      );
    }
    for (final space in ['s1', 's2']) {
      final registry = service.subAgentRegistryFor(space);
      expect(registry.runText('shared-id'), space);
      expect(registry.idsOfKind(AssistantSubAgentKind.team), hasLength(1));
    }
  });

  for (final partial in ['已核对第一项', '']) {
    test('成员提前收尾时通知负责人并保留停止原因，部分正文长度 ${partial.length}', () async {
      final gateway = ScriptedTeamGateway();
      service.gatewayFactory = (_) => gateway;
      final team = await createTeamWithMembers(createConfig: config);
      final initial = await snapshot();
      final member = initial.members.firstWhere((m) => m.name == 'A');
      final leadId = leadMemberIdOf(initial);
      final received = Completer<void>();
      gateway.handlers[leadConv] = (ctx) async {
        ctx.reply('收到进度');
        if (!received.isCompleted) received.complete();
      };
      gateway.drivers[member.conversationId] = (driver) async {
        driver.received();
        driver.stopReason = '达到输出上限';
        driver.done(partial);
      };
      await service.sendTeamMessage(
        spaceId: spaceId,
        teamId: team.id,
        fromMemberId: leadId,
        toMemberId: member.id,
        body: '核对数据',
        kind: AssistantTeamMessageKind.taskAssignment,
      );
      await received.future.timeout(const Duration(seconds: 5));
      final reports = (await snapshot()).messages.where(
        (m) => m.fromMemberId == member.id && m.toMemberId == leadId,
      );
      expect(reports.single.kind, AssistantTeamMessageKind.text);
      expect(reports.single.body, contains('提前收尾'));
      expect(reports.single.body, contains('达到输出上限'));
      if (partial.isNotEmpty) expect(reports.single.body, contains(partial));
      expect(
        service.subAgentRegistryFor(spaceId).result(member.id)?.stopReason,
        '达到输出上限',
      );
    });
  }

  test('同一负责人被消息再次唤醒时使用新的派发轮次', () async {
    final gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final team = await createTeamWithMembers(createConfig: config);
    final initial = await snapshot();
    final lead = leadMemberIdOf(initial);
    final member = memberIdOf(initial, 'A');
    final turns = <String?>[];
    gateway.handlers[leadConv] = (ctx) async {
      turns.add((ctx.executor as DesktopToolExecutor).turnId);
      ctx.reply('收到');
    };
    for (final message in ['第一批', '第二批']) {
      final done = Completer<void>();
      gateway.onRunDone = (id) {
        if (id == leadConv && !done.isCompleted) done.complete();
      };
      await service.sendTeamMessage(
        spaceId: spaceId,
        teamId: team.id,
        fromMemberId: member,
        toMemberId: lead,
        body: message,
        kind: AssistantTeamMessageKind.text,
      );
      await done.future.timeout(const Duration(seconds: 5));
    }
    expect(turns, hasLength(2));
    expect(turns.toSet(), hasLength(2));
    expect(turns, everyElement(isNotEmpty));
    expect(gateway.maxActiveFor(leadConv), 1);
  });

  test('成员用 lead 汇报与自动结论走同一收件箱且只送一次', () async {
    final gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final team = await createTeamWithMembers(createConfig: config);
    final initial = await snapshot();
    final member = initial.members.firstWhere((m) => m.name == 'A');
    final lead = leadMemberIdOf(initial);
    final done = Completer<void>();
    const report = '已复核焦点链路';
    gateway.handlers[leadConv] = (ctx) async => ctx.reply('收到');
    gateway.handlers[member.conversationId] = (ctx) async {
      await ctx.execute('send_message', {'agent': 'lead', 'message': report});
      await ctx.execute('send_message', {'agent': lead, 'message': report});
      await ctx.execute('send_message', {'agent': 'lead', 'message': '补充复核记录'});
      ctx.reply(report);
      done.complete();
    };
    await service.createTeamTask(
      spaceId: spaceId,
      teamId: team.id,
      title: '复核',
      description: '检查输入框',
      assignedTo: member.id,
      notify: true,
    );
    await done.future.timeout(const Duration(seconds: 5));
    await awaitMemberNotBusy(member.id);
    final reports = (await snapshot()).messages.where(
      (m) =>
          m.fromMemberId == member.id &&
          m.toMemberId == lead &&
          m.body == report,
    );
    expect(reports, hasLength(1));
    expect(
      (await snapshot()).messages.where(
        (m) => m.fromMemberId == member.id && m.body == '补充复核记录',
      ),
      hasLength(1),
    );
    expect(
      (await loadMessages(leadConv))
          .where((m) => m.isAgentNotice && m.content == report),
      isEmpty,
    );
    await service.pauseTeam(spaceId, team.id);
  });

  test('成员完整历史持久化，显式完成报告只投递一次，leader 不注册为子代理', () async {
    final gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final team = await createTeamWithMembers(createConfig: config);
    final initial = await snapshot();
    final member = initial.members.firstWhere((m) => m.name == 'A');
    final lead = initial.members.firstWhere((m) => m.isLead);
    final done = Completer<void>();
    gateway.handlers[leadConv] = (ctx) async {
      ctx.reply('收到报告');
    };
    gateway.drivers[member.conversationId] = (driver) async {
      driver.received();
      await driver.onMessage?.call(
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '开始检查',
          reasoning: '核对工具数据',
          toolCalls: <AssistantToolCall>[
            AssistantToolCall(
              id: 'c1',
              name: 'read_note',
              argumentsJson: '{"id":"n1"}',
            ),
          ],
        ),
      );
      await driver.onMessage?.call(
        const AssistantMessage(
          role: AssistantRole.tool,
          toolCallId: 'c1',
          toolName: 'read_note',
          content: '完整工具结果',
        ),
      );
      await service.sendTeamMessage(
        spaceId: spaceId,
        teamId: team.id,
        fromMemberId: member.id,
        toMemberId: lead.id,
        body: '只汇报一次',
        kind: AssistantTeamMessageKind.completion,
      );
      driver.done('最后的成员回复');
      done.complete();
    };
    await service.createTeamTask(
      spaceId: spaceId,
      teamId: team.id,
      title: '检查数据',
      description: '验证完整会话',
      assignedTo: member.id,
      notify: true,
    );
    await done.future;
    await awaitMemberNotBusy(member.id);
    final current = await snapshot();
    expect(
      current.messages.where(
        (m) =>
            m.fromMemberId == member.id &&
            m.kind == AssistantTeamMessageKind.completion,
      ),
      hasLength(1),
    );
    expect(service.subAgentRegistryFor(spaceId).contains(lead.id), isFalse);
    final history = service.subAgentRegistryFor(spaceId).history(member.id);
    expect(
      history.where((m) => m.role == AssistantRole.tool).single.content,
      '完整工具结果',
    );
    expect(
      history
          .where((m) => m.toolCalls.isNotEmpty)
          .single
          .toolCalls
          .single
          .arguments['id'],
      'n1',
    );
    await service.pauseTeam(spaceId, team.id);
    final restored = AssistantService(
      paths: paths,
      secureStorage: _MemoryStorage(),
    );
    addTearDown(restored.dispose);
    await restored.restoreSubAgents(spaceId, leadConv);
    expect(
      restored
          .subAgentRegistryFor(spaceId)
          .idsOfKind(AssistantSubAgentKind.team),
      contains(member.id),
    );
    expect(
      restored
          .subAgentRegistryFor(spaceId)
          .history(member.id)
          .map((m) => m.toJson()),
      history.map((m) => m.toJson()),
    );
    expect(restored.subAgentRegistryFor(spaceId).contains(lead.id), isFalse);
  });

  test('项目团队会话继承项目查询工具并在项目目录执行', () async {
    final Directory repo = Directory('${root.path}/team-repo')
      ..createSync(recursive: true);
    await service.saveProject(
      spaceId,
      ProjectDescriptor(id: 'p1', name: '演示', rootPath: repo.path),
    );
    final AiProviderConfig projectConfig = writeConfig.copyWith(
      workspaceDirectory: repo.path,
    );
    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: projectConfig,
    );
    await service.pauseTeam(spaceId, team.id);
    final global = Directory('${root.path}/global')..createSync();
    File('${repo.path}/input.txt').writeAsStringSync('项目文件');
    File('${global.path}/input.txt').writeAsStringSync('全局文件');
    await service.resumeTeam(
      spaceId,
      team.id,
      config: writeConfig.copyWith(workspaceDirectory: global.path),
    );
    final AssistantTeamSnapshot snap = await snapshot();
    final String memberId = memberIdOf(snap, 'A');
    final String leadId = leadMemberIdOf(snap);
    final String memberSession = snap.members
        .firstWhere((AssistantTeamMember member) => member.id == memberId)
        .conversationId;
    final Completer<void> handled = Completer<void>();
    gateway.handlers[memberSession] = (RunContext ctx) async {
      try {
        final Set<String> tools = <String>{
          for (final AssistantTool tool in ctx.request.tools) tool.name,
        };
        expect(
          tools,
          containsAll(<String>{
            'codebase_query_graph',
            'codebase_index_status',
          }),
        );
        expect(tools, isNot(contains('sub_agent')));
        expect(tools, contains('team.update_task'));
        expect(ctx.request.systemPrompt, contains('codebase_query_graph'));
        expect(
          ctx.request.systemPrompt,
          isNot(contains('codebase_detect_changes')),
        );
        expect(
          Directory(ctx.session!.cwd).resolveSymbolicLinksSync(),
          repo.resolveSymbolicLinksSync(),
        );
        await ctx.execute('manage_file', {
          'action': 'move',
          'from': 'input.txt',
          'to': 'output.txt',
        });
        expect(File('${repo.path}/output.txt').readAsStringSync(), '项目文件');
        expect(File('${global.path}/input.txt').readAsStringSync(), '全局文件');
        expect(ctx.session!.skillFiles.values, contains('codebase-memory'));
        final skill = await ctx.execute('skill', {'name': 'codebase-memory'});
        expect(skill, contains('codebase_query_graph'));
        final String result = await ctx.execute(
          'codebase_index_status',
          <String, dynamic>{},
        );
        expect(result, contains('ready'));
        ctx.reply('团队项目工具可用');
        if (!handled.isCompleted) handled.complete();
      } on Object catch (error, stackTrace) {
        if (!handled.isCompleted) {
          handled.completeError(error, stackTrace);
        }
      }
    };

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leadId,
      toMemberId: memberId,
      body: '读取项目状态',
      kind: AssistantTeamMessageKind.taskAssignment,
    );
    await handled.future.timeout(const Duration(seconds: 5));
    await awaitMemberNotBusy(memberId);
    await service.pauseTeam(spaceId, team.id);
  });

  test('team.snapshot 只给模型流转必需的信息，收件箱不进快照', () async {
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: config,
    );
    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: memberIdOf(await snapshot(), 'A'),
      toMemberId: memberIdOf(await snapshot(), 'B'),
      body: '内部消息',
    );
    final AssistantTeamSnapshot host = await snapshot();
    // 宿主侧完整快照仍带成员会话与消息，界面依赖它。
    expect(host.members.first.conversationId, isNotEmpty);
    expect(host.messages, isNotEmpty);

    // 工具侧投影：成员只留寻址与状态，不含会话 id；消息整段不出现。
    final Map<String, dynamic> projected = service.modelTeamSnapshot(
      team,
      host,
    );
    expect(projected.containsKey('messages'), isFalse);
    final Map<String, dynamic> member =
        (projected['members'] as List<dynamic>).first as Map<String, dynamic>;
    expect(member.keys.toSet(), <String>{
      'id',
      'name',
      'role',
      'status',
      'duties',
      'write_scopes',
    });
    expect((projected['team'] as Map<String, dynamic>).keys.toSet(), <String>{
      'id',
      'name',
      'status',
    });
  });

  test('成员状态取自运行记录：跑着就是运行中，不靠名册里的旧值', () async {
    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: config,
    );
    final AssistantTeamMember member = await service.addTeamMember(
      spaceId: spaceId,
      teamId: team.id,
      name: 'worker',
    );
    // 名册里存的是创建时的 status（idle）；运行记录才是真相来源。
    final Completer<void> running = Completer<void>();
    final Completer<void> release = Completer<void>();
    gateway.handlers[member.conversationId] = (RunContext ctx) async {
      running.complete();
      await release.future;
      ctx.reply('done');
    };
    unawaited(
      service.sendTeamMessage(
        spaceId: spaceId,
        teamId: team.id,
        fromMemberId: 'lead-$leadConv',
        toMemberId: member.id,
        body: '开始干活',
        kind: AssistantTeamMessageKind.taskAssignment,
      ),
    );
    await running.future.timeout(const Duration(seconds: 5));

    final AssistantTeamSnapshot during = await snapshot();
    final AssistantTeamMember busy = during.members.firstWhere(
      (AssistantTeamMember m) => m.id == member.id,
    );
    expect(
      busy.status,
      AssistantTeamMemberStatus.busy,
      reason: '成员正在跑，面板不能显示空闲',
    );

    release.complete();
    await awaitMemberNotBusy(member.id);
    final AssistantTeamSnapshot after = await snapshot();
    expect(
      after.members
          .firstWhere((AssistantTeamMember m) => m.id == member.id)
          .status,
      AssistantTeamMemberStatus.idle,
    );
  });

  test('给成员投消息即唤醒它，运行记录与名册同种', () async {
    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: config,
    );
    final Completer<void> memberRan = Completer<void>();
    gateway.defaultHandler = (RunContext ctx) async {
      if (!memberRan.isCompleted) memberRan.complete();
      ctx.reply('常驻成员已就绪');
    };

    final AssistantTeamMember member = await service.addTeamMember(
      spaceId: spaceId,
      teamId: team.id,
      name: 'holder',
    );
    // 成员是子代理：它靠收件箱里的消息被唤醒，没有“派发直跑”这条旁路。
    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: 'lead-$leadConv',
      toMemberId: member.id,
      body: '常驻待命',
      kind: AssistantTeamMessageKind.taskAssignment,
    );
    await memberRan.future.timeout(const Duration(seconds: 5));
    expect(
      service.subAgentRegistryFor(spaceId).kindOf(member.id),
      AssistantSubAgentKind.team,
      reason: '成员运行记录必须与名册同种，否则注册直接抛错',
    );
  });

  test('统一子代理接口跨轮列出团队成员并发送消息唤醒', () async {
    final gateway = ScriptedTeamGateway();
    service.gatewayFactory = (_) => gateway;
    final team = await createTeamWithMembers(createConfig: config);
    final initial = await snapshot();
    final member = initial.members.firstWhere((m) => m.name == 'A');
    final handled = Completer<void>();
    bool dispatched = false;
    gateway.handlers[member.conversationId] = (ctx) async {
      expect(ctx.input!.content, contains('统一入口补充任务'));
      ctx.reply('收到补充任务');
      handled.complete();
    };
    gateway.handlers[leadConv] = (ctx) async {
      if (!dispatched) {
        dispatched = true;
        // 读树走 list_agents，给成员发消息走 send_message：两者与 sub_agent 的
        // 启动职责分开，不再共用 action。
        final listed = jsonDecode(
          await ctx.execute('list_agents', <String, dynamic>{}),
        ) as Map<String, dynamic>;
        expect(
          (listed['agents'] as List<dynamic>).where(
            (dynamic run) => (run as Map<String, dynamic>)['name'] == 'A',
          ),
          hasLength(1),
        );
        final sent = jsonDecode(
          await ctx.execute('send_message', <String, dynamic>{
            'agent': 'A',
            'message': '统一入口补充任务',
          }),
        ) as Map<String, dynamic>;
        expect(sent['delivered'], isTrue);
      }
      ctx.reply('已交给成员');
    };
    await service
        .streamReply(
          spaceId: spaceId,
          conversationId: leadConv,
          config: config,
          history: const <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: '继续团队工作'),
          ],
          projectId: 'p1',
        )
        .toList();
    await handled.future.timeout(const Duration(seconds: 5));
    await awaitMemberNotBusy(member.id);
    final current = await snapshot();
    expect(
      current.messages.where(
        (message) =>
            message.toMemberId == member.id && message.body == '统一入口补充任务',
      ),
      hasLength(1),
    );
    await service.pauseTeam(spaceId, team.id);
  });

  test('lead 真实工具建团派工，A run 中回报 lead 与 B，唤醒 lead 并持久回复', () async {
    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    final Completer<void> aReported = Completer<void>();
    final Completer<void> bSawBody = Completer<void>();
    final Completer<void> leadDispatched = Completer<void>();
    final Completer<void> leadSawReportInSameRun = Completer<void>();
    final Completer<void> leadAckedReportInSameRun = Completer<void>();
    bool dispatched = false;

    // 等待 ack 落库用真实 teamChanges 事件（无 sleep）；lead 本轮结束后的自动
    // 唤醒与持久化仍由后续断言覆盖。
    final Completer<void> reportAcked = Completer<void>();
    final StreamSubscription<AssistantTeamChange> changeSub = service
        .teamChanges
        .listen((AssistantTeamChange change) {
          if (reportAcked.isCompleted) return;
          if (change.kind != AssistantTeamChangeKind.message) return;
          unawaited(() async {
            final AssistantTeamSnapshot current = await snapshot();
            final bool acked = current.messages.any(
              (AssistantTeamMessage m) =>
                  m.body.contains('报告已完成，请验收') && m.readAckMs > 0,
            );
            if (acked && !reportAcked.isCompleted) reportAcked.complete();
          }());
        });
    addTearDown(changeSub.cancel);

    Future<void> leadHandler(RunContext ctx) async {
      expect(ctx.sessionId, leadConv);
      if (dispatched) {
        // 原 turn 结束后被队友消息唤醒的 lead auto run：不是新用户任务。
        expect(
          ctx.input?.content == userTask,
          isFalse,
          reason: '唤醒不是新一轮用户请求，不得重放历史末条用户任务',
        );
        ctx.reply('已知的后续团队消息');
        return;
      }

      // lead 在真实用户 streamReply 中用团队工具建团、加成员并派工。
      final String rawTeam = await ctx.execute(
        'team.create_team',
        <String, dynamic>{'name': '验收团队', 'goal': '验证协作链路'},
      );
      final Map<String, dynamic> created =
          jsonDecode(rawTeam) as Map<String, dynamic>;
      expect(created['id'], isNotEmpty);
      for (final name in ['A', 'B']) {
        final added = jsonDecode(
          await ctx.execute('team.manage_member', {
            'action': 'add',
            'name': name,
            'role': '复核',
            'write_scopes': ['lib/$name'],
          }),
        );
        expect(added['status'], 'idle', reason: added.toString());
        expect(added['member_id'], isNotEmpty);
      }
      final Map<String, dynamic> snap = await snapshotViaTool(ctx);
      final List<dynamic> members = toolMembers(snap);
      final String aId = toolMemberId(members, 'A');
      final String bId = toolMemberId(members, 'B');
      final String leaderId =
          members
                  .map((dynamic m) => m as Map<String, dynamic>)
                  .firstWhere(
                    (Map<String, dynamic> m) => m['role'] == 'lead',
                  )['id']
              as String;

      // 用真实 conversationId 注册成员 handler，证明恢复的是同一会话。
      final String aSession = await memberConversationOf('A');
      final String bSession = await memberConversationOf('B');

      gateway.handlers[aSession] = (RunContext mctx) async {
        expect(mctx.sessionId, aSession);
        expect(
          mctx.messages.any(
            (AssistantMessage m) => m.content.contains('撰写验收报告'),
          ),
          isTrue,
          reason: '派工正文必须注入 A 的 run',
        );
        // run 尚未结束时先回报 lead 与 B（不是最终 report）。
        final String toLead = await mctx.execute(
          'send_message',
          <String, dynamic>{
            'agent': leaderId,
            'message': '报告已完成，请验收',
            'kind': 'completion',
          },
        );
        final String toB = await mctx.execute('send_message', <String, dynamic>{
          'agent': bId,
          'message': 'B 请复核这份报告',
          'kind': 'text',
        });
        // send_message 只回报投递结果，不回显正文：正文由收件方从收件箱读到。
        expect(toLead, isNot(contains('失败')));
        expect(
          (jsonDecode(toLead) as Map<String, dynamic>)['delivered'],
          isTrue,
          reason: toLead,
        );
        expect(toB, isNot(contains('失败')));
        expect(
          (jsonDecode(toB) as Map<String, dynamic>)['delivered'],
          isTrue,
          reason: toB,
        );
        if (!aReported.isCompleted) aReported.complete();
        mctx.reply('A 已完成');
      };

      gateway.handlers[bSession] = (RunContext bctx) async {
        expect(bctx.sessionId, bSession);
        expect(
          bctx.messages.any(
            (AssistantMessage m) =>
                m.content.contains('B 请复核这份报告') || m.content.contains('团队消息'),
          ),
          isTrue,
          reason: 'B 必须看到 A 在 run 中发出的正文',
        );
        if (!bSawBody.isCompleted) bSawBody.complete();
        bctx.reply('B 已收到');
      };

      final String rawTask = await ctx.execute(
        'team.create_task',
        <String, dynamic>{
          'title': '撰写验收报告',
          'description': 'A 完成后回报 lead 并同步 B',
          'assigned_to': aId,
          'notify': true,
        },
      );
      final Map<String, dynamic> task =
          jsonDecode(rawTask) as Map<String, dynamic>;
      expect(task['id'], isNotEmpty);
      expect(task['ownerMemberId'], aId);
      dispatched = true;
      if (!leadDispatched.isCompleted) leadDispatched.complete();

      // 高价值路径：lead 本轮还在跑（忙），A 在 run 中回报 lead。
      // 同一轮的下一次模型请求 prepareInject 必须把 A 的正文注入 lead。
      await aReported.future.timeout(const Duration(seconds: 5));
      final List<AssistantMessage> injected = await ctx.inject();
      expect(
        injected.any((AssistantMessage m) => m.content.contains('报告已完成，请验收')),
        isTrue,
        reason: '忙 lead 的下一模型请求必须收到 A 在 run 中发出的回报正文',
      );
      if (!leadSawReportInSameRun.isCompleted) {
        leadSawReportInSameRun.complete();
      }
      ctx.received();
      if (!leadAckedReportInSameRun.isCompleted) {
        leadAckedReportInSameRun.complete();
      }
      ctx.reply('已收到验收：报告已完成，请验收');
    }

    gateway.defaultHandler = leadHandler;
    gateway.handlers[leadConv] = leadHandler;

    await service
        .streamReply(
          spaceId: spaceId,
          conversationId: leadConv,
          config: config,
          history: <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: userTask),
          ],
          projectId: 'p1',
        )
        .toList();

    await leadDispatched.future.timeout(const Duration(seconds: 5));
    await leadSawReportInSameRun.future.timeout(const Duration(seconds: 5));
    await leadAckedReportInSameRun.future.timeout(const Duration(seconds: 5));
    await aReported.future.timeout(const Duration(seconds: 5));
    await bSawBody.future.timeout(const Duration(seconds: 5));
    await reportAcked.future.timeout(const Duration(seconds: 5));
    await changeSub.cancel();

    final AssistantTeamSnapshot snap = await snapshot();
    expect(snap.team, isNotNull);
    expect(snap.team!.name, '验收团队');
    expect(snap.goals.first.title, '验证协作链路');
    expect(
      gateway.runs.any(
        (RunRecord r) =>
            r.sessionId == leadConv &&
            r.messages.any(
              (AssistantMessage m) => m.content.contains('报告已完成，请验收'),
            ),
      ),
      isTrue,
      reason: '至少一次 lead run 必须真实看到 A 的回报正文',
    );
    expect(
      snap.messages.any(
        (AssistantTeamMessage m) =>
            m.fromMemberId == memberIdOf(snap, 'A') &&
            m.body.contains('报告已完成，请验收'),
      ),
      isTrue,
      reason: 'A 在 run 中发出的回报必须持久到团队收件箱',
    );
    expect(
      snap.messages.any(
        (AssistantTeamMessage m) =>
            m.toMemberId == memberIdOf(snap, 'B') &&
            m.body.contains('B 请复核这份报告'),
      ),
      isTrue,
    );
    expect(
      gateway.maxActiveFor(leadConv),
      1,
      reason: '同一 lead 会话不能同时跑两个自动 run',
    );

    final List<AssistantMessage> leadHistory = await loadMessages(leadConv);
    expect(
      leadHistory.any(
        (AssistantMessage m) =>
            m.role == AssistantRole.assistant && m.content.contains('已收到验收'),
      ),
      isTrue,
      reason: 'lead 被唤醒后应把处理结果持久为助手消息',
    );
  });

  test('成员 idle 后再次 send 复用同 session、不重放用户任务、不并发；pause 停止调度', () async {
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: config,
    );
    final AssistantTeamSnapshot snap = await snapshot();
    final String aId = memberIdOf(snap, 'A');
    final String leaderId = leadMemberIdOf(snap);
    final String aSession = snap.members
        .firstWhere((AssistantTeamMember m) => m.id == aId)
        .conversationId;

    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    final Completer<void> firstHandled = Completer<void>();
    final Completer<void> firstRunDone = Completer<void>();
    final Completer<void> secondHandled = Completer<void>();
    final Completer<void> secondRunDone = Completer<void>();
    int finishedRuns = 0;

    gateway.onRunDone = (String sessionId) {
      if (sessionId != aSession) return;
      finishedRuns += 1;
      // 第一次 run 完整结束（含 finally 状态回 idle）后才放行第二次 send。
      if (finishedRuns == 1 && !firstRunDone.isCompleted) {
        firstRunDone.complete();
      }
      if (finishedRuns == 2 && !secondRunDone.isCompleted) {
        secondRunDone.complete();
      }
    };

    gateway.handlers[aSession] = (RunContext ctx) async {
      expect(ctx.sessionId, aSession);
      expect(gateway.currentActive(aSession), 1);
      // 团队消息正文由宿主包在【团队事件】/【团队补充消息】里，按正文片段识别。
      if (ctx.messages.any(
        (AssistantMessage m) => m.content.contains('再次复核'),
      )) {
        expect(
          ctx.messages.any(
            (AssistantMessage m) => m.content.contains(userTask),
          ),
          isFalse,
          reason: '恢复成员时不得重放历史末条用户任务',
        );
        if (!secondHandled.isCompleted) secondHandled.complete();
        ctx.reply('A 已再次复核');
        return;
      }
      expect(
        ctx.messages.any((AssistantMessage m) => m.content.contains('首次复核')),
        isTrue,
      );
      if (!firstHandled.isCompleted) firstHandled.complete();
      ctx.reply('A 已首次复核');
    };
    gateway.defaultHandler = (RunContext ctx) async {
      ctx.reply('lead 默认回复');
    };

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: '首次复核',
      kind: AssistantTeamMessageKind.taskAssignment,
    );
    await firstHandled.future.timeout(const Duration(seconds: 5));
    await firstRunDone.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw TimeoutException(
        '第一次 run 未结束（成员可能未从 busy 回到 idle）',
        const Duration(seconds: 5),
      ),
    );

    // 后端在 run 的 finally 里把成员状态回 idle；等待状态离开 busy 再发第二条。
    final AssistantTeamMember afterFirst = await awaitMemberNotBusy(aId);
    expect(
      afterFirst.status,
      AssistantTeamMemberStatus.idle,
      reason: '第一次 run 结束后成员应回到 idle，才能触发下一次自动 run',
    );

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: '再次复核',
      kind: AssistantTeamMessageKind.text,
    );
    await secondHandled.future.timeout(const Duration(seconds: 5));
    await secondRunDone.future.timeout(const Duration(seconds: 5));

    final RunRecord resumed = gateway.runs
        .where((RunRecord r) => r.sessionId == aSession)
        .last;
    expect(resumed.sessionId, aSession);
    expect(
      resumed.messages.any(
        (AssistantMessage m) => m.content.contains(userTask),
      ),
      isFalse,
      reason: '恢复成员时不得把历史末条用户任务作为正文重放',
    );
    expect(
      resumed.messages.any((AssistantMessage m) => m.content.contains('再次复核')),
      isTrue,
    );
    expect(gateway.maxActiveFor(aSession), 1);
    expect(gateway.currentActive(aSession), 0);

    await service.pauseTeam(spaceId, team.id);
    final int beforePause = gateway.runs
        .where((RunRecord r) => r.sessionId == aSession)
        .length;
    // pause 后 send 仍持久化消息，但不应再触发成员自动 run。
    final Completer<void> pausedMessageStored = Completer<void>();
    final StreamSubscription<AssistantTeamChange> pauseSub = service.teamChanges
        .listen((AssistantTeamChange change) {
          if (change.kind == AssistantTeamChangeKind.message &&
              !pausedMessageStored.isCompleted) {
            pausedMessageStored.complete();
          }
        });
    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: '暂停后不应调度',
    );
    // 用真实事件确认 send 已处理完，再排空 microtask；不依赖固定毫秒 sleep。
    await pausedMessageStored.future.timeout(const Duration(seconds: 5));
    await pauseSub.cancel();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(
      gateway.runs.where((RunRecord r) => r.sessionId == aSession).length,
      beforePause,
      reason: 'pause 后不能再触发成员自动 run',
    );
    expect(gateway.currentActive(aSession), 0);
  });

  test('busy 成员下一次模型调用收到 peer 新消息，received 前未 ack、received 后 ack', () async {
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: config,
    );
    final AssistantTeamSnapshot snap = await snapshot();
    final String aId = memberIdOf(snap, 'A');
    final String leaderId = leadMemberIdOf(snap);
    final String aSession = snap.members
        .firstWhere((AssistantTeamMember m) => m.id == aId)
        .conversationId;

    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    // 驱动 A 的 busy run：第一轮收到派工后挂起，直到测试把 peer 消息送进来。
    final Completer<void> firstRoundReceived = Completer<void>();
    final Completer<void> peerMessageSent = Completer<void>();
    final Completer<void> secondRoundPrepared = Completer<void>();
    final Completer<void> secondRoundAcked = Completer<void>();
    final Completer<void> runDone = Completer<void>();
    ModelDriver? driver;

    gateway.drivers[aSession] = (ModelDriver d) async {
      driver = d;
      // 第一轮：模拟模型收到派工，但保持 busy（不结束 run）。
      expect(
        d.initialMessages.any(
          (AssistantMessage m) => m.content.contains('首轮任务'),
        ),
        isTrue,
        reason: '首轮 request.messages 必须包含派工正文',
      );
      await d.inject();
      d.received();
      if (!firstRoundReceived.isCompleted) firstRoundReceived.complete();

      // 等到测试把第二条 peer 消息送达并确认已持久化，再进入下一轮模型调用。
      await peerMessageSent.future;
      final List<AssistantMessage> second = await d.inject();
      expect(
        second.any((AssistantMessage m) => m.content.contains('peer 新消息')),
        isTrue,
        reason: '忙成员下一次 prepareInject 必须看到 peer 新消息正文',
      );
      if (!secondRoundPrepared.isCompleted) secondRoundPrepared.complete();

      // 关键点：received 之前第二条仍是未读（readAckMs=0）。
      final AssistantTeamMessage? beforeAck = await teamMessageByBody(
        team.id,
        'peer 新消息',
      );
      expect(beforeAck, isNotNull);
      expect(
        beforeAck!.readAckMs,
        0,
        reason: '模型收到（onModelReceived）之前不能 ack peer 消息',
      );
      // 先订阅再触发 received：ack 是 unawaited 落库，避免漏掉同步事件。
      final StreamSubscription<AssistantTeamChange> ackSub = service.teamChanges
          .listen((AssistantTeamChange change) {
            if (change.kind != AssistantTeamChangeKind.message) return;
            unawaited(() async {
              final AssistantTeamMessage? acked = await teamMessageByBody(
                team.id,
                'peer 新消息',
              );
              if (acked != null &&
                  acked.readAckMs > 0 &&
                  !secondRoundAcked.isCompleted) {
                secondRoundAcked.complete();
              }
            }());
          });
      d.received();
      await secondRoundAcked.future.timeout(const Duration(seconds: 5));
      await ackSub.cancel();
      d.done('A 已处理 peer 新消息');
      if (!runDone.isCompleted) runDone.complete();
    };
    gateway.defaultHandler = (RunContext ctx) async {
      ctx.reply('lead 默认回复');
    };

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: '首轮任务',
      kind: AssistantTeamMessageKind.taskAssignment,
    );
    await firstRoundReceived.future.timeout(const Duration(seconds: 5));

    // A 仍 busy：此时送达第二条，应该由下一次 prepareInject 注入而不是新开 run。
    final int runsBefore = gateway.runs
        .where((RunRecord r) => r.sessionId == aSession)
        .length;
    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: 'peer 新消息',
      kind: AssistantTeamMessageKind.text,
    );
    // send 返回即消息已落库；放行驱动的下一轮 inject。
    if (!peerMessageSent.isCompleted) peerMessageSent.complete();
    await secondRoundPrepared.future.timeout(const Duration(seconds: 5));
    await runDone.future.timeout(const Duration(seconds: 5));

    // received 之后第二条必须已 ack（readAckMs>0）。
    final AssistantTeamMessage? afterAck = await teamMessageByBody(
      team.id,
      'peer 新消息',
    );
    expect(afterAck, isNotNull);
    expect(afterAck!.readAckMs, greaterThan(0));
    // busy 期间的新消息不另起一个 run。
    expect(
      gateway.runs.where((RunRecord r) => r.sessionId == aSession).length,
      runsBefore,
      reason: 'busy 成员的 peer 消息应在同一 run 的下一轮注入，而不是新开 run',
    );
    expect(driver, isNotNull);
  });

  test('pause 中断正在运行的成员 run：fake 观察到 cancellation 并结束', () async {
    final AssistantTeam team = await createTeamWithMembers(
      createConfig: config,
    );
    final AssistantTeamSnapshot snap = await snapshot();
    final String aId = memberIdOf(snap, 'A');
    final String leaderId = leadMemberIdOf(snap);
    final String aSession = snap.members
        .firstWhere((AssistantTeamMember m) => m.id == aId)
        .conversationId;

    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    final Completer<void> runStarted = Completer<void>();
    final Completer<void> sawCancellation = Completer<void>();

    gateway.drivers[aSession] = (ModelDriver d) async {
      expect(
        d.initialMessages.any(
          (AssistantMessage m) => m.content.contains('长任务'),
        ),
        isTrue,
      );
      d.received();
      if (!runStarted.isCompleted) runStarted.complete();
      // 模拟模型长跑：等到 pause 取消信号，真实取消后结束且不产出成功报告。
      final AssistantRunCancellation? cancellation = d.cancellation;
      expect(cancellation, isNotNull);
      await cancellation!.whenCancelled.timeout(const Duration(seconds: 5));
      if (!sawCancellation.isCompleted) sawCancellation.complete();
      d.done('');
    };
    gateway.defaultHandler = (RunContext ctx) async {
      ctx.reply('lead 默认回复');
    };

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: team.id,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: '长任务',
      kind: AssistantTeamMessageKind.taskAssignment,
    );
    await runStarted.future.timeout(const Duration(seconds: 5));
    expect(gateway.currentActive(aSession), 1);

    await service.pauseTeam(spaceId, team.id);
    await sawCancellation.future.timeout(const Duration(seconds: 5));
    // 让 run 的 finally 与状态回 idle 完成。
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(gateway.cancelledSessions, contains(aSession));
    expect(gateway.currentActive(aSession), 0);
    expect(
      (await snapshot()).members
          .firstWhere((AssistantTeamMember m) => m.id == aId)
          .status,
      isNot(AssistantTeamMemberStatus.busy),
      reason: '取消后成员不应停留在 busy',
    );
  });

  test('权限：成员默认只读可协作但拒绝写笔记；授权受主 config 上限约束；普通子代理仍只读', () async {
    await createTeamWithMembers(createConfig: config);
    final AssistantTeamSnapshot snap = await snapshot();
    final String teamId = snap.team!.id;
    final String leaderId = leadMemberIdOf(snap);
    final String aId = memberIdOf(snap, 'A');
    final String aSession = snap.members
        .firstWhere((AssistantTeamMember m) => m.id == aId)
        .conversationId;
    final String goalId = snap.goals.single.id;

    final ScriptedTeamGateway gateway = ScriptedTeamGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    final Completer<void> checked = Completer<void>();

    gateway.handlers[aSession] = (RunContext ctx) async {
      final String collab = await ctx.execute('send_message', <String, dynamic>{
        'agent': 'all',
        'message': '协作消息允许',
      });
      expect(collab, isNot(contains('未授权')));
      final String taskResult = await ctx.execute(
        'team.create_task',
        <String, dynamic>{'title': '协作任务允许'},
      );
      expect(taskResult, isNot(contains('未授权')));
      final String note = await ctx.execute('create_note', <String, dynamic>{
        'title': '不应创建',
      });
      // 只读档不下发写类工具：成员的可用清单里没有 create_note，调用被白名单挡下。
      expect(note, contains('未获准调用工具'));
      expect(note, contains('create_note'));
      expect(
        (await notes()).any((ContentEntity item) => item.title == '不应创建'),
        isFalse,
        reason: '只读成员不能真的创建笔记',
      );
      if (!checked.isCompleted) checked.complete();
      ctx.reply('权限探针完成');
    };
    gateway.defaultHandler = (RunContext ctx) async {
      ctx.reply('lead 默认回复');
    };

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: teamId,
      fromMemberId: leaderId,
      toMemberId: aId,
      body: '权限探针',
    );
    await checked.future.timeout(const Duration(seconds: 5));

    // 成员统一继承主 config 的写权限：主 config.allowWrites=false 时成员写也被拒。
    final AssistantTeamMember writable = await service.addTeamMember(
      spaceId: spaceId,
      teamId: teamId,
      name: '可写成员',
    );
    final DesktopToolExecutor cappedExecutor = DesktopToolExecutor(
      paths: paths,
      spaceId: spaceId,
      conversationId: writable.conversationId,
      teamSpaceId: spaceId,
      teamId: teamId,
      teamMemberId: writable.id,
      teamConversationId: writable.conversationId,
      allowWrites: false,
      mode: AssistantPermissionMode.readonly,
    );
    final String capped = await cappedExecutor.execute(
      const AssistantToolCall(
        id: 'capped',
        name: 'create_note',
        argumentsJson: '{"title":"越权笔记"}',
      ),
    );
    expect(capped, contains('未授权'));

    // 普通子代理没有 team 上下文：发消息与内容写入都拒绝。
    final DesktopToolExecutor plainSub = DesktopToolExecutor(
      paths: paths,
      spaceId: spaceId,
      allowWrites: false,
      mode: AssistantPermissionMode.readonly,
    );
    final String teamDenied = await plainSub.execute(
      const AssistantToolCall(
        id: 'team-denied',
        name: 'send_message',
        argumentsJson: '{"agent":"all","message":"子代理不应发送"}',
      ),
    );
    expect(jsonDecode(teamDenied)['code'], 'permission_denied');
    final String noteDenied = await plainSub.execute(
      const AssistantToolCall(
        id: 'note-denied',
        name: 'create_note',
        argumentsJson: '{"title":"子代理不应创建"}',
      ),
    );
    expect(noteDenied, contains('未授权'));
    expect(goalId, isNotEmpty);

    // 正向：lead config 为 fullAccess+allowWrites 时，成员继承该写权限，
    // 真实成员 auto run 的 executor 能成功写笔记并持久化到 content repo。
    final AssistantTeam writableTeam = await service.createTeam(
      spaceId: spaceId,
      conversationId: 'write-lead',
      projectId: 'p1',
      name: '可写团队',
      goal: '验证授权成员写入',
      config: writeConfig,
    );
    final NotemarkDatabase writeDb = openSpace();
    try {
      await SqliteAssistantRepository(writeDb)
          .createConversation(id: 'write-lead', title: '可写 lead', nowMs: 2);
    } finally {
      writeDb.close();
    }
    final AssistantTeamMember writer = await service.addTeamMember(
      spaceId: spaceId,
      teamId: writableTeam.id,
      name: '写手',
    );
    final AssistantTeamSnapshot writeSnap = await service.teamSnapshot(
      spaceId,
      'write-lead',
    );
    final String writeLeadId = leadMemberIdOf(writeSnap);

    final ScriptedTeamGateway writeGateway = ScriptedTeamGateway();
    service.gatewayFactory = (AiProviderConfig _) => writeGateway;
    final Completer<void> writeProbeDone = Completer<void>();
    String? createdNoteId;
    writeGateway.handlers[writer.conversationId] = (RunContext ctx) async {
      // 走真实 _teamExecutor（宿主按成员+当前 team config 合成写权限）。
      final String created = await ctx.execute('create_note', <String, dynamic>{
        'title': '授权成员笔记',
        'body': '授权写入成功',
      });
      expect(created, isNot(contains('未授权')));
      final Map<String, dynamic> createdJson =
          jsonDecode(created) as Map<String, dynamic>;
      createdNoteId = createdJson['id'] as String;
      expect(createdNoteId, isNotEmpty);
      if (!writeProbeDone.isCompleted) writeProbeDone.complete();
      ctx.reply('授权成员已写笔记');
    };
    writeGateway.defaultHandler = (RunContext ctx) async {
      ctx.reply('可写 lead 默认回复');
    };

    await service.sendTeamMessage(
      spaceId: spaceId,
      teamId: writableTeam.id,
      fromMemberId: writeLeadId,
      toMemberId: writer.id,
      body: '请写一条笔记',
      kind: AssistantTeamMessageKind.taskAssignment,
    );
    await writeProbeDone.future.timeout(const Duration(seconds: 5));

    expect(createdNoteId, isNotNull);
    final ContentEntity? persisted = await noteById(createdNoteId!);
    expect(persisted, isNotNull);
    expect(persisted!.title, '授权成员笔记');
    final ContentBody? body = await noteBody(createdNoteId!);
    expect(body, isNotNull);
    expect(body!.body, '授权写入成功');
    expect(
      (await notes()).any((ContentEntity n) => n.id == createdNoteId),
      isTrue,
      reason: '授权成员写的笔记必须能在 content repo 中读到',
    );
  });
}

class _MemoryStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 一次 run 中模型可见的上下文，供 fake 断言与调用工具。
class RunContext {
  RunContext(
    this.request,
    this.session,
    this.executor,
    this.input,
    this.messages,
    this.cancellation, {
    this.prepareInject,
    this.onModelReceived,
    this._runRecord,
  });

  final ChatRequest request;
  final AssistantPiSessionRef? session;
  final AssistantToolExecutor executor;
  final AssistantMessage? input;
  final AssistantRunCancellation? cancellation;
  final Future<List<AssistantMessage>> Function()? prepareInject;
  final void Function()? onModelReceived;
  final RunRecord? _runRecord;

  /// 模拟同一 run 内的下一次模型请求：注入新增团队消息并通知宿主已接收。
  /// 注入内容追加到 [RunRecord]，让事后断言能看模型在本轮真正见到的全部正文。
  Future<List<AssistantMessage>> inject() async {
    final List<AssistantMessage> extra =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    _runRecord?.messages.addAll(extra);
    return extra;
  }

  void received() => onModelReceived?.call();

  /// 模型实际可见的消息：request.messages + prepareInject 注入内容。
  final List<AssistantMessage> messages;

  String get sessionId => session?.conversationId ?? '';

  String? _reply;

  void reply(String text) => _reply = text;

  Future<String> execute(String name, Map<String, dynamic> args) =>
      executor.execute(
        AssistantToolCall(
          id: 'call-$name-${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          argumentsJson: jsonEncode(args),
        ),
      );
}

/// 手动驱动模型循环的上下文：用于验证"忙成员下一轮注入 + ack 时机"。
///
/// 生产 Pi 网关会多次调用 prepareInject/onModelReceived；这里把这些回调暴露给
/// fake 模型，让测试能在精确点位断言 readAckMs，而不是靠 sleep 猜时序。
class ModelDriver {
  ModelDriver({
    required this.cancellation,
    required this.initialMessages,
    required this.prepareInject,
    required this.onModelReceived,
    required this.onMessage,
  });

  final AssistantRunCancellation? cancellation;

  /// 本轮 request.messages：包含触发本轮的团队消息（不是注入补充）。
  final List<AssistantMessage> initialMessages;
  final Future<List<AssistantMessage>> Function()? prepareInject;
  final void Function()? onModelReceived;
  final Future<void> Function(AssistantMessage message)? onMessage;

  Future<List<AssistantMessage>> inject() =>
      prepareInject?.call() ??
      Future<List<AssistantMessage>>.value(const <AssistantMessage>[]);

  void received() => onModelReceived?.call();

  Future<void> emit(String text) =>
      onMessage?.call(
        AssistantMessage(
          role: AssistantRole.assistant,
          content: text,
          createdMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ) ??
      Future<void>.value();

  String? reply;
  String? failure;
  String stopReason = '';

  void done(String text) => reply = text;

  void fail(String reason) => failure = reason;
}

class RunRecord {
  RunRecord({required this.sessionId, required this.messages});

  final String sessionId;
  final List<AssistantMessage> messages;
}

/// 只替换"模型"：真实 service 仍负责建上下文、执行工具、调度与持久化。
class ScriptedTeamGateway implements AssistantAgentGateway {
  final Map<String, Future<void> Function(RunContext)> handlers = {};
  Future<void> Function(RunContext)? defaultHandler;

  /// 手动驱动模式：由测试逐步调用 prepareInject / onModelReceived；
  /// run 一直挂起直到 handler 返回。
  final Map<String, Future<void> Function(ModelDriver)> drivers = {};
  Future<void> Function(ModelDriver, String)? driverFallback;
  void Function(String sessionId)? onRunDone;
  final List<RunRecord> runs = [];
  final Map<String, int> _active = {};
  final Map<String, int> _maxActive = {};
  final List<String> cancelledSessions = <String>[];

  int maxActiveFor(String sessionId) => _maxActive[sessionId] ?? 0;

  int currentActive(String sessionId) => _active[sessionId] ?? 0;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: '完成', done: true);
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
    Future<void> Function(AssistantMessage message)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    final List<AssistantMessage> injected =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    final List<AssistantMessage> messages = <AssistantMessage>[
      ...request.messages,
      ...injected,
    ];
    final String sid = session?.conversationId ?? '';
    final DriverRequest? driverReq =
        (drivers[sid] != null || driverFallback != null)
        ? DriverRequest(
            sid,
            cancellation,
            prepareInject,
            onModelReceived,
            onMessage,
          )
        : null;
    final RunRecord record = RunRecord(sessionId: sid, messages: messages);
    runs.add(record);
    final RunContext ctx = RunContext(
      request,
      session,
      executor,
      input,
      messages,
      cancellation,
      prepareInject: prepareInject,
      onModelReceived: onModelReceived,
      runRecord: record,
    );
    _active[sid] = (_active[sid] ?? 0) + 1;
    final int current = _active[sid]!;
    if ((_maxActive[sid] ?? 0) < current) _maxActive[sid] = current;
    try {
      if (driverReq != null) {
        // 手动驱动：注入/接收时机由测试控制，handler 挂在 cancellation 上以便 pause 中断。
        final ModelDriver driver = ModelDriver(
          cancellation: cancellation,
          initialMessages: request.messages,
          prepareInject: prepareInject,
          onModelReceived: onModelReceived,
          onMessage: onMessage,
        );
        final Future<void> Function(ModelDriver)? driverHandler =
            drivers[sid] ??
            (driverFallback == null
                ? null
                : (ModelDriver d) => driverFallback!(d, sid));
        if (driverHandler != null) {
          await driverHandler(driver);
        }
        if (cancellation?.isCancelled == true &&
            !cancelledSessions.contains(sid)) {
          cancelledSessions.add(sid);
        }
        final String reply = driver.reply ?? '';
        if (driver.failure != null) {
          yield AssistantRunEvent(error: driver.failure, done: true);
          return;
        }
        if (reply.isNotEmpty) {
          await onMessage?.call(
            AssistantMessage(
              role: AssistantRole.assistant,
              content: reply,
              createdMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }
        yield AssistantRunEvent(
          text: reply,
          stopReason: driver.stopReason,
          done: true,
          cancelled: cancellation?.isCancelled ?? false,
        );
        return;
      }
      // 与生产模型循环一致：收到请求/注入后先通知宿主，收件箱 ack 才按真实语义发生。
      onModelStarted?.call();
      onModelReceived?.call();
      final Future<void> Function(RunContext)? handler =
          handlers[sid] ?? defaultHandler;
      if (handler != null) {
        await handler(ctx);
      }
      final String reply = ctx._reply ?? '';
      // 真实返回正文：成员与 lead 都经过 onMessage，由 service 决定落库范围。
      // 不按 sessionId 形状裁剪内容，避免掩盖 backend 的持久化缺陷。
      if (reply.isNotEmpty) {
        final AssistantMessage message = AssistantMessage(
          role: AssistantRole.assistant,
          content: reply,
          createdMs: DateTime.now().millisecondsSinceEpoch,
        );
        await onMessage?.call(message);
      }
      yield AssistantRunEvent(
        text: reply,
        done: true,
        cancelled: cancellation?.isCancelled ?? false,
      );
    } finally {
      _active[sid] = (_active[sid] ?? 1) - 1;
      onRunDone?.call(sid);
    }
  }

  @override
  Future<void> close() async {}
}

class DriverRequest {
  const DriverRequest(
    this.sessionId,
    this.cancellation,
    this.prepareInject,
    this.onModelReceived,
    this.onMessage,
  );

  final String sessionId;
  final AssistantRunCancellation? cancellation;
  final Future<List<AssistantMessage>> Function()? prepareInject;
  final void Function()? onModelReceived;
  final Future<void> Function(AssistantMessage message)? onMessage;
}
