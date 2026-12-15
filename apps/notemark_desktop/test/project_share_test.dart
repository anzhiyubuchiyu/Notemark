import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 删除流程只用到网关的关闭与重置入口；测试里给空实现避开 worker 拉起。
class _NoopGateway implements AssistantChatGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      const Stream<ChatChunk>.empty();

  @override
  Future<void> close() async {}
}

/// 项目在 Agent 工作目录、记忆图谱与 AOCI 之间共用同一份清单。
void main() {
  NotemarkV2PathsImpl createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_project_share_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return NotemarkV2PathsImpl(root.path);
  }

  /// 服务缓存按空间的库连接；先于临时目录删除释放句柄。
  AssistantService createService(NotemarkV2PathsImpl paths) {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(service.dispose);
    return service;
  }

  test('存量会话按工作目录补出项目，已有会话也能在图谱里选中', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    // 直接写一个存量会话：只有工作目录，没有项目标识。
    await SqliteAssistantRepository(database).createConversation(
      id: 'c-old',
      title: '聊聊测试',
      nowMs: 1,
      workspaceDirectory: r'C:\work\聊聊测试',
    );
    database.close();

    final AssistantService service = createService(paths);
    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    expect(
      projects.any((ProjectDescriptor project) => project.name == '聊聊测试'),
      isTrue,
      reason: '存量会话的工作目录也要成为可筛选的项目',
    );
    expect(
      projects.map((ProjectDescriptor project) => project.id),
      contains(service.workspaceProjectId(r'C:\work\聊聊测试')),
    );
  });

  test('没有项目标识的记忆按所属会话落到项目下', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final AssistantService service = createService(paths);
    final AssistantConversation conversation = await service.createConversation(
      's1',
      id: 'c-1',
      nowMs: 1,
      workspaceDirectory: r'C:\work\alpha',
    );
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryStore(database).write(
      const AssistantMemoryRecord(
        id: 'm1',
        conversationId: 'c-1',
        kind: AssistantMemoryKind.fact,
        module: '',
        text: '无标识记忆',
        createdMs: 1,
      ),
    );
    database.close();

    final AssistantMemoryGraphSnapshot scoped = await service
        .memoryGraphSnapshot('s1', projectId: conversation.projectId);
    expect(
      scoped.nodes.map((AssistantMemoryGraphNode node) => node.id),
      containsAll(<String>[
        'project:${conversation.projectId}',
        'module:${conversation.projectId}/未分类',
        'memory:m1',
      ]),
      reason: '存量记忆按会话归属挂到该项目的未分类模块下',
    );

    final AssistantMemoryGraphSnapshot other = await service
        .memoryGraphSnapshot('s1', projectId: 'another-project');
    expect(other.nodes, isEmpty);
  });

  test('AOCI 项目与工作目录项目同源同名', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final AssistantService service = createService(paths);
    const String root = r'C:\repo\示例项目';
    // AOCI 绑定使用与工作目录相同的项目 id 与显示名规则。
    final String id = service.workspaceProjectId(root);
    await service.saveProject(
      's1',
      ProjectDescriptor(
        id: id,
        name: service.workspaceLabel(root),
        rootPath: root,
      ),
    );

    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    expect(
      projects.any((ProjectDescriptor project) => project.id == id),
      isTrue,
    );
    expect(
      projects.firstWhere((ProjectDescriptor project) => project.id == id).name,
      '示例项目',
    );
  });

  test('项目清单不含未分类项目', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final AssistantService service = createService(paths);
    await service.saveProject(
      's1',
      const ProjectDescriptor(id: 'p1', name: '真实项目'),
    );

    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    expect(
      projects.any(
        (ProjectDescriptor project) =>
            project.id == ProjectDescriptor.defaultId,
      ),
      isFalse,
      reason: '未分类项目只是无归属时的兜底标识，不作为项目出现',
    );
    expect(
      projects.map((ProjectDescriptor project) => project.name),
      isNot(contains('未分类项目')),
    );
  });

  test('工作目录项目 id 与显示名规则稳定', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final AssistantService service = createService(paths);
    expect(
      service.workspaceProjectId(r'C:\work\alpha'),
      service.workspaceProjectId(r'C:\work\alpha'),
    );
    expect(
      service.workspaceProjectId(r'C:\work\alpha'),
      isNot(service.workspaceProjectId(r'C:\work\beta')),
    );
    expect(service.workspaceLabel(r'C:\work\alpha'), 'alpha');
  });

  test('移除工作目录分组连同组内会话一起删除，目录项目随之清除', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final AssistantService service = createService(paths);
    // 跳过 Pi worker 拉起：删除流程里的 Pi 上下文重置是尽力而为的兜底清理。
    service.gatewayFactory = (AiProviderConfig _) => _NoopGateway();
    const String workspace = r'C:\work\alpha';
    final AssistantConversation scoped = await service.createConversation(
      's1',
      id: 'c-a',
      nowMs: 1,
      workspaceDirectory: workspace,
    );
    final AssistantConversation loose = await service.createConversation(
      's1',
      id: 'c-b',
      nowMs: 2,
    );
    expect(scoped.projectId, service.workspaceProjectId(workspace));
    expect(loose.projectId, ProjectDescriptor.defaultId);
    expect(await service.listProjects('s1'), hasLength(1));

    await service.removeWorkspaceGroup('s1', workspace);

    final List<AssistantConversation> all = await service.listConversations(
      's1',
      limit: -1,
    );
    expect(
      all.map((AssistantConversation item) => item.id),
      <String>['c-b'],
      reason: '移除分组即删除组内会话，不把它们挪进「未指定工作目录」',
    );
    expect(
      await service.listProjects('s1'),
      isEmpty,
      reason: '目录不再属于任何会话，派生项目登记一并删除',
    );
  });

  test('记忆里遗留的工作目录标识不再单独成项', () async {
    final NotemarkV2PathsImpl paths = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryStore(database).write(
      const AssistantMemoryRecord(
        id: 'm-ws',
        conversationId: 'c-gone',
        kind: AssistantMemoryKind.fact,
        module: '',
        text: '已移除目录的旧记忆',
        createdMs: 1,
        projectId: 'ws-0123456789abcdef',
      ),
    );
    await SqliteAssistantMemoryStore(database).write(
      const AssistantMemoryRecord(
        id: 'm-legacy',
        conversationId: 'c-gone',
        kind: AssistantMemoryKind.fact,
        module: '',
        text: '历史项目记忆',
        createdMs: 2,
        projectId: 'legacy-project',
      ),
    );
    database.close();

    final AssistantService service = createService(paths);
    final List<ProjectDescriptor> projects = await service.listProjects('s1');
    expect(
      projects.map((ProjectDescriptor project) => project.id),
      isNot(contains('ws-0123456789abcdef')),
      reason: '工作目录标识只由会话或目录登记产生，裸标识不应成项',
    );
    expect(
      projects.map((ProjectDescriptor project) => project.id),
      contains('legacy-project'),
      reason: '显式项目标识仍需保留，便于筛选历史记忆',
    );
  });
}
