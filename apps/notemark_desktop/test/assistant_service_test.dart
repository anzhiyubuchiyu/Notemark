import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:notemark_desktop/features/assistant/codebase_runtime.dart';
import 'package:path/path.dart' as p;

import 'codebase_fixture.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_service_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return (root: root, paths: NotemarkV2PathsImpl(root.path));
  }

  /// 每个服务都注入独立的 Pi 全局目录：提示词读写的是那里的规则文件，
  /// 不能落到运行测试的真实用户主目录上。
  Directory createPiAgentDir() {
    final Directory directory = Directory.systemTemp.createTempSync(
      'notemark_pi_agent_',
    );
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    return directory;
  }

  AssistantService createService(
    ({Directory root, NotemarkV2PathsImpl paths}) space, {
    Directory? piAgentDir,
    CodebaseRuntime? runtime,
  }) {
    final AssistantService service = AssistantService(
      paths: space.paths,
      codebaseRuntime: runtime,
      secureStorage: _MemorySecureStorage(),
      piGlobalAgentDir: (piAgentDir ?? createPiAgentDir()).path,
    );
    // 服务会复用 SQLite 连接；临时目录删除前必须先释放句柄。
    addTearDown(service.dispose);
    return service;
  }

  test('系统提示词读写 Pi 全局规则文件，留空保存恢复默认', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Directory piAgentDir = createPiAgentDir();
    final AssistantService service = createService(
      space,
      piAgentDir: piAgentDir,
    );
    final File ruleFile = File(p.join(piAgentDir.path, 'AGENTS.md'));

    expect(
      await service.loadInstructions(),
      AssistantService.defaultSystemPrompt,
    );
    expect(ruleFile.existsSync(), isFalse, reason: '未编辑时不在用户目录里创文件');

    await service.saveInstructions('自定义提示词');
    expect(await service.loadInstructions(), '自定义提示词');
    expect(
      ruleFile.readAsStringSync(),
      contains('自定义提示词'),
      reason: '内容以 Pi 全局规则文件为唯一来源',
    );

    // 另一个服务读同一个 Pi 全局目录，看到的是同一份内容。
    final AssistantService another = createService(
      space,
      piAgentDir: piAgentDir,
    );
    expect(await another.loadInstructions(), '自定义提示词');

    await service.saveInstructions('   ');
    expect(
      await service.loadInstructions(),
      AssistantService.defaultSystemPrompt,
    );
  });

  test('恢复默认会删掉 Pi 全局规则文件', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Directory piAgentDir = createPiAgentDir();
    final AssistantService service = createService(
      space,
      piAgentDir: piAgentDir,
    );
    final File ruleFile = File(p.join(piAgentDir.path, 'AGENTS.md'));

    await service.saveInstructions('临时内容');
    expect(ruleFile.existsSync(), isTrue);

    await service.resetInstructions();
    expect(ruleFile.existsSync(), isFalse);
    expect(
      await service.loadInstructions(),
      AssistantService.defaultSystemPrompt,
    );
  });

  test('会话记录工作目录并可修改，列表按目录区分', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);

    final AssistantConversation a = await service.createConversation(
      's1',
      id: 'c-a',
      nowMs: 1,
      workspaceDirectory: r'C:\work\alpha',
    );
    expect(a.workspaceDirectory, r'C:\work\alpha');
    final AssistantConversation b = await service.createConversation(
      's1',
      id: 'c-b',
      nowMs: 2,
    );
    expect(b.workspaceDirectory, isEmpty, reason: '未指定目录时为空，表示沿用空间工作空间');

    List<AssistantConversation> listed = await service.listConversations('s1');
    expect(
      listed.map((AssistantConversation c) => c.workspaceDirectory).toSet(),
      <String>{r'C:\work\alpha', ''},
    );

    // 修改目录后重新读取仍然生效。
    await service.setConversationWorkspace(
      's1',
      'c-b',
      r'C:\work\beta',
      nowMs: 3,
    );
    listed = await service.listConversations('s1');
    expect(
      listed
          .firstWhere((AssistantConversation c) => c.id == 'c-b')
          .workspaceDirectory,
      r'C:\work\beta',
    );
  });

  test('会话导出 JSONL 与 Markdown 写入空间目录', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final SqliteAssistantRepository repository = SqliteAssistantRepository(
      database,
    );
    await repository.createConversation(id: 'c1', title: '导出会话', nowMs: 1);
    await repository.appendMessage(
      'c1',
      const AssistantMessage(role: AssistantRole.user, content: '你好'),
      nowMs: 2,
    );
    database.close();

    final AssistantService service = createService(space);

    final String jsonlPath = await service.exportConversation(
      's1',
      'c1',
      markdown: false,
    );
    expect(File(jsonlPath).existsSync(), isTrue);
    final String jsonl = File(jsonlPath).readAsStringSync();
    expect(jsonl, contains('"type":"conversation"'));
    expect(jsonl, contains(assistantExportPrivacyNotice));
    expect(
      AssistantConversationJsonlCodec.decode(jsonl).messages,
      hasLength(1),
    );

    final String markdownPath = await service.exportConversation(
      's1',
      'c1',
      markdown: true,
    );
    expect(markdownPath.endsWith('.md'), isTrue);
    expect(File(markdownPath).readAsStringSync(), contains('# 导出会话'));
  });

  test('导出不存在的会话抛出中文异常', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    database.close();
    final AssistantService service = createService(space);
    await expectLater(
      service.exportConversation('s1', 'missing', markdown: false),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          '未找到要导出的会话。',
        ),
      ),
    );
  });

  test('导入附件写入附件目录与 file_objects', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final File source = File('${space.root.path}/sample.png')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final AssistantService service = createService(space);
    final AssistantAttachmentReference reference = await service
        .importAttachment('s1', source.path);
    expect(reference.name, 'sample.png');
    expect(reference.mimeType, 'image/png');
    expect(reference.byteSize, 3);
    expect(reference.sha256, isNotEmpty);

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final rows = database.select(
      'SELECT local_path, sha256 FROM file_objects WHERE id=?',
      <Object?>[reference.id],
    );
    database.close();
    expect(rows, hasLength(1));
    expect(File(rows.first['local_path'] as String).existsSync(), isTrue);
    expect(rows.first['sha256'], reference.sha256);
  });

  test('会话工作目录登记为项目，与记忆图谱项目清单共用同一份', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);

    final AssistantConversation a = await service.createConversation(
      's1',
      id: 'c-a',
      nowMs: 1,
      workspaceDirectory: r'C:\work\alpha',
    );
    final AssistantConversation b = await service.createConversation(
      's1',
      id: 'c-b',
      nowMs: 2,
      workspaceDirectory: r'C:\work\beta',
    );

    // 会话带上项目标识，记忆写入与图谱筛选才能按工作目录区分。
    expect(a.projectId, isNotEmpty);
    expect(b.projectId, isNotEmpty);
    expect(a.projectId, isNot(b.projectId));

    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    final Map<String, ProjectDescriptor> byId = <String, ProjectDescriptor>{
      for (final ProjectDescriptor project in projects) project.id: project,
    };
    expect(byId.containsKey(a.projectId), isTrue);
    expect(byId.containsKey(b.projectId), isTrue);
    // 显示名与 Agent 左侧工作目录分组一致。
    expect(byId[a.projectId]!.name, 'alpha');
    expect(byId[b.projectId]!.name, 'beta');
    expect(byId[a.projectId]!.rootPath, r'C:\work\alpha');
  });

  test('同一工作目录复用同一项目，未指定目录归入未分类项目', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);

    final AssistantConversation first = await service.createConversation(
      's1',
      id: 'c-1',
      nowMs: 1,
      workspaceDirectory: r'C:\work\alpha',
    );
    final AssistantConversation second = await service.createConversation(
      's1',
      id: 'c-2',
      nowMs: 2,
      workspaceDirectory: r'C:\work\alpha',
    );
    final AssistantConversation plain = await service.createConversation(
      's1',
      id: 'c-3',
      nowMs: 3,
    );

    expect(second.projectId, first.projectId);
    expect(plain.projectId, ProjectDescriptor.defaultId);

    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    expect(
      projects.where((ProjectDescriptor p) => p.id == first.projectId).length,
      1,
      reason: '同一工作目录只登记一个项目',
    );
    expect(
      projects.any(
        (ProjectDescriptor p) => p.id == ProjectDescriptor.defaultId,
      ),
      isFalse,
      reason: '默认项目只是兜底标识，不作为真实项目出现在清单里',
    );
  });

  test('修改会话工作目录时同步更新工作目录型项目归属', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);

    final AssistantConversation conversation = await service.createConversation(
      's1',
      id: 'c-1',
      nowMs: 1,
      workspaceDirectory: r'C:\work\alpha',
    );
    expect(
      conversation.projectId,
      service.workspaceProjectId(r'C:\work\alpha'),
    );

    await service.setConversationWorkspace(
      's1',
      'c-1',
      r'C:\work\beta',
      nowMs: 2,
    );
    final AssistantConversation updated = (await service.findConversation(
      's1',
      'c-1',
    ))!;
    expect(updated.workspaceDirectory, r'C:\work\beta');
    expect(updated.projectId, service.workspaceProjectId(r'C:\work\beta'));

    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    expect(
      projects.any((ProjectDescriptor p) => p.name == 'beta'),
      isTrue,
      reason: '新目录也应登记为图谱项目',
    );
  });

  test('显式传入项目标识的会话不被工作目录覆盖', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);

    final AssistantConversation conversation = await service.createConversation(
      's1',
      id: 'c-project',
      nowMs: 1,
      workspaceDirectory: r'C:\repo',
      projectId: 'explicit-project',
    );
    expect(conversation.projectId, 'explicit-project');
  });

  test('项目登记与删除都发出项目清单变更通知，清单同步到最新', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    final List<String> notified = <String>[];
    final StreamSubscription<String> subscription = service.memoryChanges
        .listen(notified.add);
    addTearDown(subscription.cancel);

    await service.saveProject(
      's1',
      const ProjectDescriptor(id: 'p-shared', name: '共享项目'),
    );
    await pumpEventQueue();
    expect(notified, <String>['s1'], reason: '项目登记后沿记忆变更流通知本空间');
    expect(
      (await service.listProjects('s1'))
          .map((ProjectDescriptor project) => project.id),
      contains('p-shared'),
    );

    notified.clear();
    await service.deleteProject('s1', 'p-shared');
    await pumpEventQueue();
    expect(notified, <String>['s1'], reason: '项目删除后同样通知');
    expect(await service.listProjects('s1'), isEmpty);
  });

  test('工作目录登记为项目只通知一次，已登记的项目复用不重复通知', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    final List<String> notified = <String>[];
    final StreamSubscription<String> subscription = service.memoryChanges
        .listen(notified.add);
    addTearDown(subscription.cancel);

    final String id = await service.ensureWorkspaceProject(
      's1',
      r'C:\work\gamma',
    );
    await pumpEventQueue();
    expect(id, service.workspaceProjectId(r'C:\work\gamma'));
    expect(notified, <String>['s1'], reason: '登记经 saveProject 写入，通知只发一次');
    expect(
      (await service.listProjects('s1'))
          .map((ProjectDescriptor project) => project.name),
      <String>['gamma'],
    );

    notified.clear();
    expect(
      await service.ensureWorkspaceProject('s1', r'C:\work\gamma'),
      id,
      reason: '同一目录复用同一项目',
    );
    await pumpEventQueue();
    expect(notified, isEmpty, reason: '清单没有变化时不重复通知');
  });

  test('复用网关时配置跟随最新值，不回落到旧地址', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    const AiProviderConfig stale = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'http://127.0.0.1:7864',
      model: 'fixture',
    );
    const AiProviderConfig fixed = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'http://127.0.0.1:7864/v1',
      model: 'fixture',
    );
    final PiWorkerGateway first = service.piGatewayForTest('s1', stale);
    expect(first.config.baseUrl, 'http://127.0.0.1:7864');
    // 同一空间复用同一网关，但默认配置必须更新为最新值。
    final PiWorkerGateway again = service.piGatewayForTest('s1', fixed);
    expect(again, same(first));
    expect(again.config.baseUrl, 'http://127.0.0.1:7864/v1');
  });

  test('复用网关只更新缓存预热，不清空已加载的 MCP 服务', () {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'http://127.0.0.1:7864/v1',
      model: 'fixture',
    );
    final PiWorkerGateway first = service.piGatewayForTest('s1', config);
    // 模拟每轮刷新已把用户配置的 MCP 装进网关。
    const AssistantPiRuntimeOptions withMcp = AssistantPiRuntimeOptions(
      mcpServers: <AssistantMcpServerConfig>[
        AssistantMcpServerConfig(name: 'exa', url: 'https://mcp.exa.ai/mcp'),
      ],
      cacheWarming: AssistantCacheWarming.idle,
    );
    first.applyRuntimeOptions(withMcp);

    // 后续路径（steer / 子代理 / 压缩）再次解析同一网关时不得把 MCP 清空：
    // 旧会话能否看到新配置的 MCP 正取决于这里是否保留。
    service.piGatewayForTest(
      's1',
      config.copyWith(cacheWarming: AssistantCacheWarming.streaming),
    );
    expect(
      first.runtimeOptions.mcpServers.map(
        (AssistantMcpServerConfig s) => s.name,
      ),
      contains('exa'),
      reason: '换配置复用网关时不能把已经加载的 MCP 服务清空',
    );
    expect(first.runtimeOptions.cacheWarming, AssistantCacheWarming.streaming);
  });

  test('Agent 工作目录跟随会话所属项目根，而不是全局设置的目录', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Directory projectRoot = Directory(p.join(space.root.path, 'project'))
      ..createSync();
    final Directory globalRoot = Directory(p.join(space.root.path, 'global'))
      ..createSync();
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    final AssistantConversation conversation = await service.createConversation(
      's1',
      id: 'c1',
      nowMs: 1,
      title: '项目会话',
      workspaceDirectory: projectRoot.path,
    );
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      workspaceDirectory: globalRoot.path,
    );

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(
              role: AssistantRole.user,
              content: '读一下项目里的文件',
            ),
          ],
          projectId: conversation.projectId,
        )
        .toList();

    expect(
      gateway.requestConfig?.workspaceDirectory,
      p.normalize(p.absolute(projectRoot.path)),
      reason: '本轮工具与 Pi 会话的根目录应是会话所属项目根',
    );
    expect(
      gateway.executor,
      isA<DesktopToolExecutor>(),
      reason: '主模型使用宿主工具执行器',
    );
    expect(
      (gateway.executor! as DesktopToolExecutor).workspaceDirectory,
      p.normalize(p.absolute(projectRoot.path)),
      reason: '文件工具的根目录同样跟随项目根',
    );
  });

  test('会话没有项目目录时仍回退全局设置的工作目录', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Directory globalRoot = Directory(p.join(space.root.path, 'global'))
      ..createSync();
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    await service.createConversation('s1', id: 'c2', nowMs: 1, title: '空目录会话');
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      workspaceDirectory: globalRoot.path,
    );

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c2',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '你好'),
          ],
        )
        .toList();

    expect(
      gateway.requestConfig?.workspaceDirectory,
      p.normalize(p.absolute(globalRoot.path)),
    );
  });

  test('项目规则随系统提示词每轮下发', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Directory workspace = Directory(p.join(space.root.path, 'rules'))
      ..createSync();
    File(p.join(workspace.path, 'AGENTS.md'))
        .writeAsStringSync('# 项目规则\n提交前运行 flutter test。\n');
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    await service.createConversation(
      's1',
      id: 'c3',
      nowMs: 1,
      title: '规则会话',
      workspaceDirectory: workspace.path,
    );
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      workspaceDirectory: workspace.path,
    );

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c3',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '继续'),
          ],
        )
        .toList();

    final String prompt = gateway.request?.systemPrompt ?? '';
    expect(prompt, contains('提交前运行 flutter test。'));
    expect(prompt, contains('AGENTS.md'));
  });

  test('同会话保存权限后重建实际工具和提示词，旧配置不能恢复权限', () async {
    final service = createService(createSpace());
    final gateway = _WorkspaceGateway();
    service.gatewayFactory = (_) => gateway;
    await service.createConversation(
      's1',
      id: 'gated',
      nowMs: 1,
      title: '权限联动',
    );
    final original = (await service.loadConfig()).copyWith(
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );
    Future<ChatRequest> send() async {
      await service
          .streamReply(
            spaceId: 's1',
            conversationId: 'gated',
            config: original,
            history: const [
              AssistantMessage(role: AssistantRole.user, content: '查看工具'),
            ],
          )
          .toList();
      return gateway.request!;
    }

    await service.saveConfig(original);
    final before = await send();
    expect(before.tools.map((tool) => tool.name), contains('create_note'));
    expect(before.systemPrompt, contains('Writable app data: notes'));
    await service.saveConfig(
      original.copyWith(
        dataPermissions: original.dataPermissions.withAccess(
          const AssistantDataAccess(AssistantDataDomain.notes, write: true),
          false,
        ),
      ),
    );
    final after = await send();
    final names = after.tools.map((tool) => tool.name).toSet();
    expect(names, containsAll(['read_note', 'write_library_item']));
    expect(names, isNot(contains('create_note')));
    expect(after.systemPrompt, isNot(contains('Writable app data: notes')));
    expect(after.systemPrompt, contains('Readable app data: notes'));
    await service.saveConfig(original);
    expect(
      (await send()).tools.map((tool) => tool.name),
      contains('create_note'),
    );
  });

  test('只读档仍下发团队协作工具，写类工具不下发', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    await service.createConversation('s1', id: 'c4', nowMs: 1, title: '只读会话');
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      mode: AssistantPermissionMode.readonly,
    );

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c4',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '组建团队'),
          ],
        )
        .toList();

    final Set<String> tools = <String>{
      for (final AssistantTool tool
          in gateway.request?.tools ?? const <AssistantTool>[])
        tool.name,
    };
    expect(
      tools,
      containsAll(<String>['team.snapshot', 'team.create_task']),
      reason: '团队协作工具只受 allowTeam 授权，不随文档写权限下线',
    );
    expect(tools, isNot(contains('create_note')), reason: '只读档不下发写类工具');
  });

  test('主会话和子代理共享已登记的项目，全局工作目录不触发索引', () async {
    final space = createSpace();
    final roots = <String>[];
    final service = createService(
      space,
      runtime: CodebaseRuntime(
        bundleDirectory: p.absolute('assets'),
        transport: (root) {
          roots.add(root);
          return CodebaseFixture(root);
        },
      ),
    );
    final repo = Directory(p.join(space.root.path, 'repo'))..createSync();
    final shadow = Directory(
      p.join(repo.path, '.agents', 'skills', 'codebase-memory'),
    )..createSync(recursive: true);
    File(p.join(shadow.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: codebase-memory\ndescription: 工作区同名技能\n---\n替代内容',
    );
    final skillPath = File(service.codebase.skillFile)
        .resolveSymbolicLinksSync();
    final config = service.defaultConfig().copyWith(
      workspaceDirectory: space.root.path,
      disabledSkillPaths: {skillPath},
    );
    final gateway = _WorkspaceGateway();
    service.gatewayFactory = (_) => gateway;
    Future<void> ask(String id) async {
      await service
          .streamReply(
            spaceId: 's1',
            conversationId: id,
            config: config,
            history: const [
              AssistantMessage(role: AssistantRole.user, content: '查找定义'),
            ],
          )
          .toList();
    }

    await service.createConversation('s1', id: 'unattached', nowMs: 1);
    await ask('unattached');
    expect(roots, isEmpty);
    expect(
      gateway.request!.systemPrompt,
      isNot(contains('codebase_search_graph')),
    );
    expect(
      gateway.request!.tools.map((tool) => tool.name),
      isNot(contains('codebase_query_graph')),
    );
    final conversation = await service.createConversation(
      's1',
      id: 'project',
      nowMs: 2,
      workspaceDirectory: repo.path,
    );
    await ask('project');
    expect(
      gateway.request!.tools.map((tool) => tool.name),
      contains('codebase_query_graph'),
    );
    expect(gateway.request!.systemPrompt, contains('codebase_search_graph'));
    expect(gateway.request!.systemPrompt, contains('codebase-memory'));
    expect(
      gateway.request!.systemPrompt,
      isNot(contains('codebase_detect_changes')),
    );
    expect(gateway.session!.skillFiles, {skillPath: 'codebase-memory'});
    final commands = await service.slashCommands('s1', workspace: repo.path);
    final command = commands.singleWhere(
      (c) => c.name == 'skill:codebase-memory',
    );
    expect(command.description, startsWith('内置 · '));
    expect(command.path, skillPath);
    const readSkill = AssistantToolCall(
      id: 'skill-1',
      name: 'skill',
      argumentsJson: '{"name":"codebase-memory"}',
    );
    expect(
      await gateway.executor!.execute(readSkill),
      contains('codebase_trace_path'),
    );
    gateway.probe = readSkill;
    final result = await service.runSubAgent(
      spaceId: 's1',
      conversationId: 'project',
      projectId: conversation.projectId,
      config: config,
      task: '查询项目',
      allowedTools: const {'codebase_query_graph', 'skill'},
    );
    expect(result.error, isNull);
    expect(gateway.session!.cwd, repo.path);
    expect(gateway.requestConfig!.workspaceDirectory, repo.path);
    expect(gateway.session!.skillFiles, {skillPath: 'codebase-memory'});
    expect(gateway.probeResult, contains('codebase_trace_path'));
    await expectLater(
      gateway.executor!.execute(readSkill),
      throwsA(
        isA<AssistantChatException>().having(
          (error) => error.message,
          'message',
          '运行已结束。',
        ),
      ),
    );
    expect(
      gateway.request!.tools.map((tool) => tool.name),
      unorderedEquals(['codebase_query_graph', 'skill']),
    );
    expect(gateway.request!.systemPrompt, contains('codebase_query_graph'));
    expect(
      gateway.request!.systemPrompt,
      isNot(contains('codebase_search_graph')),
    );
    expect(roots, [repo.resolveSymbolicLinksSync()]);
  });

  test('项目引擎启动失败时普通 MCP 和会话仍然可用', () async {
    final space = createSpace();
    final service = createService(
      space,
      runtime: CodebaseRuntime(transport: (_) => throw StateError('不可用')),
    );
    await service.saveMcpServers(const [
      AssistantMcpServer(
        id: 'external',
        name: '文档',
        command: 'docs',
        transport: AssistantMcpTransportKind.stdio,
        fullAccess: true,
      ),
    ]);
    final config = service.defaultConfig();
    final gateway = _PromptGateway(config: config);
    service.gatewayFactory = (_) => gateway;
    await service.createConversation(
      's1',
      id: 'fallback',
      nowMs: 3,
      workspaceDirectory: space.root.path,
    );
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'fallback',
          config: config,
          history: const [
            AssistantMessage(role: AssistantRole.user, content: '查看文档'),
          ],
        )
        .toList();
    expect(gateway.prompt, contains('Codebase index is unavailable'));
    expect(gateway.prompt, isNot(contains('codebase_search_graph')));
    expect(gateway.servers.map((s) => s.name), contains('external'));
  });

  test('同轮技能目录与 MCP 显示名随自定义规则下发，服务说明独立保留', () async {
    final space = createSpace();
    final pi = createPiAgentDir();
    final service = createService(space, piAgentDir: pi);
    final skill = Directory(p.join(pi.path, 'skills', 'review'))
      ..createSync(recursive: true);
    File(p.join(skill.path, 'SKILL.md'))
        .writeAsStringSync('---\nname: review\ndescription: 审阅记录\n---\n核对引用。');
    File(p.join(pi.path, 'mcp.json')).writeAsStringSync(
      jsonEncode({
        'mcpServers': {
          'docs': {'command': 'docs', 'description': '按标题检索'},
          'private': {'command': 'local', 'exposure': 'hidden'},
        },
      }),
    );
    final imported = await service.loadPiGlobalMcpServers();
    final hidden = imported.singleWhere((server) => server.id == 'private');
    expect(hidden.exposure, AssistantMcpExposure.hidden);
    expect(hidden.editable, isFalse);
    expect(hidden.enabledForModel, isFalse);
    await service.saveInstructions('我的规则');
    await service.saveMcpServers(const [
      AssistantMcpServer(
        id: 'mcp-123',
        name: '索引',
        command: 'lookup',
        transport: AssistantMcpTransportKind.stdio,
        exposure: AssistantMcpExposure.deferred,
        fullAccess: true,
      ),
    ]);
    const config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      piGlobalCompatEnabled: true,
    );
    final gateway = _PromptGateway(config: config);
    service.gatewayFactory = (_) => gateway;
    await service.createConversation('s1', id: 'audit', nowMs: 1);
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'audit',
          config: config,
          history: const [
            AssistantMessage(role: AssistantRole.user, content: '审阅记录'),
          ],
        )
        .toList();
    expect(gateway.prompt, startsWith('我的规则'));
    expect(gateway.prompt, contains('clearly matches a skill description'));
    expect(gateway.prompt, contains('mcp__mcp_123=索引'));
    expect(
      gateway.servers.singleWhere((s) => s.name == 'mcp-123').description,
      isEmpty,
    );
    expect(
      gateway.servers.singleWhere((s) => s.name == 'docs').description,
      '按标题检索',
    );
    expect(gateway.servers.map((s) => s.name), isNot(contains('private')));
    expect(gateway.body, contains('核对引用。'));
  });

  test('子代理与团队成员独立启动时使用当前 MCP 和仓库技能清单', () async {
    final space = createSpace();
    final service = createService(space);
    final root = Directory(p.join(space.root.path, 'repo'))..createSync();
    Directory(p.join(root.path, '.git')).createSync();
    final work = Directory(p.join(root.path, 'nested'))..createSync();
    final skill = Directory(p.join(root.path, '.agents', 'skills', 'review'))
      ..createSync(recursive: true);
    File(p.join(skill.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: review\ndescription: 审阅记录\n---\n核对上级仓库的引用。',
    );
    final config = service.defaultConfig().copyWith(
      workspaceDirectory: work.path,
    );
    final gateways = <_PromptGateway>[];
    service.gatewayFactory = (_) {
      final gateway = _PromptGateway(config: config);
      gateways.add(gateway);
      return gateway;
    };
    await service.createConversation('s1', id: 'lead', nowMs: 1);
    for (final kind in [
      AssistantSubAgentKind.subAgent,
      AssistantSubAgentKind.team,
    ]) {
      await service.saveMcpServers([
        AssistantMcpServer(
          id: kind.name,
          name: '索引',
          command: 'lookup',
          transport: AssistantMcpTransportKind.stdio,
          exposure: AssistantMcpExposure.deferred,
          fullAccess: true,
        ),
      ]);
      final start = gateways.length;
      final result = await service.runSubAgent(
        spaceId: 's1',
        conversationId: 'lead',
        config: config,
        task: '审阅记录',
        allowedTools: const {'skill'},
        kind: kind,
      );
      expect(result.error, isNull);
      final gateway = gateways[start];
      expect(gateway.servers.single.name, kind.name);
      expect(gateway.prompt, contains('tool_search'));
      expect(gateway.prompt, contains('read the corresponding SKILL.md completely'));
      expect(gateway.body, contains('核对上级仓库的引用。'));
    }
  });

  test('常驻成员首次派发使用团队规则，普通子代理保留独立任务规则', () async {
    final service = createService(createSpace());
    final gateway = _WorkspaceGateway();
    service.gatewayFactory = (_) => gateway;
    await service.createConversation('s1', id: 'lead', nowMs: 1);
    for (final kind in [
      AssistantSubAgentKind.team,
      AssistantSubAgentKind.subAgent,
    ]) {
      final result = await service.runSubAgent(
        spaceId: 's1',
        conversationId: 'lead',
        config: service.defaultConfig(),
        task: '核对分工',
        allowedTools: const {'team.snapshot', 'team.update_task'},
        kind: kind,
      );
      expect(result.error, isNull);
      final team = kind == AssistantSubAgentKind.team;
      final prompt = gateway.request!.systemPrompt;
      expect(prompt.contains(teamMemberInstruction), team);
      expect(prompt.contains(AssistantSubAgentSpec.defaultSystemPrompt), !team);
      expect(prompt, isNot(contains(teamLeadInstruction)));
    }
  });

  test('文件规则随权限档位下发，只读档不出现写与命令约定', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    await service.createConversation('s1', id: 'c5', nowMs: 1, title: '只读规则');
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      mode: AssistantPermissionMode.readonly,
    );

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c5',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '看看文件'),
          ],
        )
        .toList();

    final String prompt = gateway.request?.systemPrompt ?? '';
    expect(prompt, contains('Use read to read files'));
    expect(prompt, contains('Use grep to search files by content'));
    expect(prompt, contains('Use find to locate files by path'));
    expect(prompt, contains('The worklist tracks progress for completing the current task'));
    expect(prompt, isNot(contains('Read an existing file before overwriting')));
    expect(prompt, isNot(contains('Read a file before editing')));
    expect(prompt, isNot(contains('A non-zero exit code does not necessarily mean a command failed')));
    expect(prompt, isNot(contains(backgroundExecutionInstruction)));
    expect(prompt, contains('Dispatch subagent only for independent, parallelizable work'));
    final remote = gateway.request!.tools.singleWhere((t) => t.name == 'remote_file');
    expect(remote.parameters['properties']['action']['enum'], ['list']);
  });

  test('完全访问档下发写文件、命令、后台任务与终端约定，运行时上下文不含绝对路径', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Directory workspace = Directory(p.join(space.root.path, 'rw'))
      ..createSync();
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    await service.createConversation(
      's1',
      id: 'c6',
      nowMs: 1,
      title: '完整规则',
      workspaceDirectory: workspace.path,
    );
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
      workspaceDirectory: workspace.path,
    );

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c6',
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '改文件'),
          ],
        )
        .toList();

    final String prompt = gateway.request?.systemPrompt ?? '';
    expect(prompt, contains('Read an existing file before overwriting'));
    expect(prompt, contains('Read a file before editing'));
    expect(prompt, contains('The worklist tracks progress for completing the current task'));
    expect(prompt, contains('A non-zero exit code does not necessarily mean a command failed'));
    expect(prompt, contains('Use grep to search files by content'));
    expect(prompt, contains('Use find to locate files by path'));
    expect(prompt, contains(backgroundExecutionInstruction));
    final remote = gateway.request!.tools.singleWhere((t) => t.name == 'remote_file');
    expect(remote.parameters['properties']['action']['enum'], ['list', 'upload', 'download']);
    expect(prompt, isNot(contains('terminal_download')));
    expect(prompt, contains('Environment: Windows'));
    expect(prompt, contains('Date: '));
    expect(prompt, contains('Working directory: rw'));
    expect(prompt, isNot(contains(workspace.path)));
  });

  test('后台任务已被模型观测过终态时不再重复唤醒', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final Set<String> observed = <String>{'job-1'};
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      jobObserved: (String id) => observed.contains(id),
    );
    addTearDown(service.dispose);
    service.gatewayFactory = (AiProviderConfig config) => _WorkspaceGateway();
    await service.createConversation('s1', id: 'c1', nowMs: 1);

    // 已观测：结算后的唤醒应被跳过，不落任何新的代理通知。
    await service.postAgentNotice(
      spaceId: 's1',
      conversationId: 'c1',
      agentName: '后台任务',
      text: '后台任务「已观测」已完成（退出码 1）。',
      wake: true,
      jobId: 'job-1',
    );
    expect(
      await service.messages('s1', 'c1'),
      isEmpty,
      reason: '已观测的 job 不再唤醒',
    );

    // 未观测：照常唤醒/留痕，模型能收到完成通知。
    await service.postAgentNotice(
      spaceId: 's1',
      conversationId: 'c1',
      agentName: '后台任务',
      text: '后台任务「未观测」已完成（退出码 1）。',
      wake: true,
      jobId: 'job-2',
    );
    final List<AssistantMessage> after = await service.messages('s1', 'c1');
    expect(after, isNotEmpty, reason: '未观测的 job 仍会通知模型');
    expect(
      after.any(
        (AssistantMessage m) => m.isAgentNotice && m.agentName == '后台任务',
      ),
      isTrue,
      reason: '来源标签保留为后台任务，不被误标为后台终端',
    );
  });

  test('已有 Pi 会话文件时本轮不再下发历史种子', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = createService(space);
    final _WorkspaceGateway gateway = _WorkspaceGateway();
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    await service.createConversation(
      's1',
      id: 'c8',
      nowMs: 1,
      title: '种子会话',
      workspaceDirectory: space.root.path,
    );
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      workspaceDirectory: space.root.path,
    );
    final List<AssistantMessage> history = <AssistantMessage>[
      const AssistantMessage(role: AssistantRole.user, content: '旧问题'),
      const AssistantMessage(role: AssistantRole.assistant, content: '旧回答'),
      const AssistantMessage(role: AssistantRole.user, content: '新问题'),
    ];

    // 还没有 Pi 会话文件：历史必须作为种子下发，冷启动才有上下文。
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c8',
          config: config,
          history: history,
        )
        .toList();
    expect(gateway.request!.messages, isNotEmpty);

    // 落下 Pi 会话文件后：worker 从会话文件恢复，种子不再进入 start 帧。
    final Directory sessions = Directory(
      p.join(
        NotemarkAiPathsImpl(space.root.path).agentDir('s1'),
        'sessions',
        'notemark',
      ),
    )..createSync(recursive: true);
    final digest = sha256.convert(utf8.encode('c8'));
    File(p.join(sessions.path, '$digest.jsonl')).writeAsStringSync('{}\n');

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c8',
          config: config,
          history: history,
        )
        .toList();
    expect(gateway.request!.messages, isEmpty);
  });
}

/// 记录本轮运行配置与工具执行器的假网关，可在运行中执行一个工具调用。
class _WorkspaceGateway implements AssistantAgentGateway {
  AssistantToolExecutor? executor;
  AssistantToolCall? probe;
  String? probeResult;
  AiProviderConfig? requestConfig;
  AssistantPiSessionRef? session;
  ChatRequest? request;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: '好的', done: true);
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
    this.executor = executor;
    this.requestConfig = requestConfig;
    this.session = session;
    this.request = request;
    if (probe case final call?) {
      probeResult = await executor.execute(call);
    }
    yield const AssistantRunEvent(text: '好的', done: true);
  }

  @override
  Future<void> close() async {}
}

/// 捕获宿主发送给 Pi 的实际配置，不启动 worker 或连接外部服务。
class _PromptGateway extends PiWorkerGateway {
  _PromptGateway({required super.config});

  late final String prompt;
  late final String body;
  late final List<AssistantMcpServerConfig> servers;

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
    prompt = request.systemPrompt;
    servers = session!.runtimeOptions!.activeMcpServers;
    body = await executor.execute(
      const AssistantToolCall(
        id: 'load',
        name: 'skill',
        argumentsJson: '{"name":"review"}',
      ),
    );
    yield const AssistantRunEvent(text: '好的', done: true);
  }
}
