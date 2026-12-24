import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_prompt.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:notemark_desktop/features/assistant/codebase_runtime.dart';

void main() {
  const config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: '',
    model: 'fixture',
    allowWrites: true,
    mode: AssistantPermissionMode.acceptEdits,
  );

  test('内置函数目录无重复，旧操作不单独下发，八项授权分别裁剪', () {
    final names = availableDesktopTools(config)
        .map((tool) => tool.name)
        .toSet();
    expect(names, hasLength(67));
    expect(names, hasLength(desktopToolSpecs.length));
    for (final spec in desktopToolSpecs) {
      expect(spec.aliases.intersection(names), isEmpty, reason: spec.name);
      final parameters = spec.tool.parameters;
      expect(parameters['type'], 'object');
      expect(
        (parameters['properties'] as Map).keys,
        containsAll(parameters['required'] as List? ?? []),
      );
      if (spec.dataAccess != null) {
        expect(spec.mutating, spec.dataAccess!.write);
      }
    }
    for (final domain in AssistantDataDomain.values) {
      for (final write in [false, true]) {
        final access = AssistantDataAccess(domain, write: write);
        final next = config.copyWith(
          dataPermissions: config.dataPermissions.withAccess(access, false),
        );
        final visible = availableDesktopTools(next)
            .map((tool) => tool.name)
            .toSet();
        final hidden = names.difference(visible);
        expect(hidden, isNotEmpty);
        expect(hidden, {
          for (final spec in desktopToolSpecs)
            if (spec.dataAccess == access) spec.name,
          if (domain == AssistantDataDomain.memory && !write)
            'write_memory_graph',
        }, reason: access.label);
      }
    }
  });

  test('禁用偏好迁移到合并后的工具组，保留外部工具名', () {
    final disabled = canonicalDisabledTools({
      'replace_text',
      'create_todo',
      'read_todo',
      'codebase_query_graph',
    });
    expect(disabled, {
      'edit_note',
      'edit_library_item',
      'todo_update',
      'read_todos',
      'codebase_query_graph',
    });
    expect(canonicalDisabledTools(disabled), disabled);
    final tools = availableDesktopTools(
      config.copyWith(disabledToolNames: disabled),
    );
    expect(
      tools.map((tool) => tool.name).toSet().intersection(disabled),
      isEmpty,
    );
    expect(desktopToolSpecsByName, isNot(contains('codebase_query_graph')));
  });

  test('关闭远程后本机终端保留，SSH 参数与主机名从 schema 移除', () {
    final tools = availableDesktopTools(
      config.copyWith(
        dataPermissions: const AssistantDataPermissions(remote: false),
      ),
    );
    final terminal = tools.singleWhere((tool) => tool.name == 'terminal_open');
    expect(jsonEncode(terminal.parameters), contains('powershell'));
    expect(jsonEncode(terminal.parameters), isNot(contains('ssh')));
    expect(terminal.parameters['properties'], isNot(contains('host')));
    expect(tools.map((tool) => tool.name), isNot(contains('remote_file')));
    expect(
      tools.singleWhere((t) => t.name == 'terminal_read').description,
      isNot(contains('saved_hosts')),
    );
  });

  test('远程文件按真实写入权限裁剪传输动作，保留列目录入口', () {
    for (final next in [
      config.copyWith(allowWrites: false),
      config.copyWith(mode: AssistantPermissionMode.readonly),
    ]) {
      final tool = availableDesktopTools(next)
          .singleWhere((t) => t.name == 'remote_file');
      final properties = tool.parameters['properties'] as Map;
      expect(properties['action']['enum'], ['list']);
      expect(properties, isNot(contains('localPath')));
      expect(tool.description, isNot(contains('上传')));
    }
    expect(canonicalDisabledTools({'terminal_download'}), {'remote_file'});
    expect(desktopToolSpec('terminal_download'), isNull);
    final open = availableDesktopTools(config);
    expect(
      open.singleWhere((t) => t.name == 'terminal_read').description,
      contains('saved_hosts'),
    );
    expect(
      open
          .singleWhere((t) => t.name == 'remote_file')
          .parameters['properties']['action']['enum'],
      ['list', 'upload', 'download'],
    );
  });

  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_permission_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return (root: root, paths: paths);
  }

  test('项目查询撤权同步收回提示与执行权限，本轮不重新放开', () async {
    final prompt = AssistantLivePrompt(config, {
      'codebase_query_graph',
      'codebase_search_graph',
    }, (_, names) => CodebaseProject.guidance(names, hasSkill: false));
    final executor = DesktopToolExecutor(
      paths: createSpace().paths,
      spaceId: 's1',
      currentConfig: () => prompt.config,
      mcpCaller: (_) async => '已查询',
    );
    const call = AssistantToolCall(
      id: 'query',
      name: 'codebase_search_graph',
      argumentsJson: '{}',
    );
    expect(await executor.execute(call), '已查询');
    expect(prompt.text, contains('codebase_search_graph'));
    final restricted = prompt.restrict(
      config.copyWith(disabledToolNames: {'codebase_search_graph'}),
    );
    expect(restricted, contains('codebase_query_graph'));
    expect(restricted, isNot(contains('codebase_search_graph')));
    expect(prompt.restrict(config), restricted);
    expect(await executor.execute(call), contains('禁用'));
    expect(
      prompt.restrict(
        config.copyWith(disabledToolNames: {'codebase_query_graph'}),
      ),
      isEmpty,
    );
  });

  test('默认确认模式在本轮降为只读后保持只读', () {
    final current = config.copyWith(mode: AssistantPermissionMode.defaultMode);
    final restricted = restrictAssistantPermissions(
      current,
      config.copyWith(mode: AssistantPermissionMode.readonly),
    );
    expect(restricted.mode, AssistantPermissionMode.readonly);
    expect(
      restrictAssistantPermissions(restricted, current).mode,
      AssistantPermissionMode.readonly,
    );
  });

  test('合并动作定位正文和待办，知识库操作不能越过笔记读写授权', () async {
    final space = createSpace();
    var current = config;
    final executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      currentConfig: () => current,
    );
    Future<String> call(String name, Map<String, dynamic> args) =>
        executor.execute(
          AssistantToolCall(
            id: 'call',
            name: name,
            argumentsJson: jsonEncode(args),
          ),
        );
    final id = jsonDecode(
      await call('create_note', {'title': '原题', 'body': '甲乙甲'}),
    )['id'];
    expect(
      await call('edit_note', {
        'id': id,
        'action': 'replace',
        'oldText': '甲',
        'newText': '丙',
        'all': true,
      }),
      contains('changed'),
    );
    expect(
      await call('read_note', {'id': id, 'action': 'editor'}),
      contains('丙乙丙'),
    );
    expect(
      await call('note_block', {'id': id, 'action': 'delete'}),
      contains('缺少必填参数'),
    );
    expect(
      await call('manage_note', {'id': id, 'action': 'rename', 'title': '新题'}),
      contains('新题'),
    );
    expect(
      await call('read_notes', {'action': 'search', 'query': '新题'}),
      contains(id),
    );
    final todo = jsonDecode(
      await call('todo_update', {'action': 'create', 'title': '待办'}),
    )['id'];
    expect(
      await call('read_todos', {'action': 'get', 'id': todo}),
      contains('待办'),
    );
    current = config.copyWith(
      dataPermissions: const AssistantDataPermissions(
        read: {AssistantDataDomain.knowledge, AssistantDataDomain.todos},
        write: {AssistantDataDomain.knowledge},
      ),
    );
    expect(
      await call('todo_update', {'id': todo, 'completed': true}),
      contains('待办任务写入'),
    );
    expect(await call('read_library_item', {'id': id}), contains('笔记读取'));
    expect(
      await call('manage_library_item', {'id': id, 'action': 'trash'}),
      contains('笔记写入'),
    );
    expect(
      await call('edit_library_item', {
        'id': id,
        'action': 'append',
        'text': '越权',
      }),
      contains('笔记写入'),
    );
    current = config;
    expect(jsonDecode(await call('read_note', {'id': id}))['body'], '丙乙丙');
  });

  test('确认框打开期间撤权，旧执行器不能继续写入', () async {
    final space = createSpace();
    var current = config;
    final executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.defaultMode,
      currentConfig: () => current,
      confirmationPrompter: (_) async {
        current = config.copyWith(
          dataPermissions: AssistantDataPermissions.readsOnly,
        );
        return true;
      },
    );
    final result = await executor.execute(
      const AssistantToolCall(
        id: 'test',
        name: 'create_note',
        argumentsJson: '{"title":"未授权内容"}',
      ),
    );
    expect(result, contains('permission_denied'));
    expect(
      await executor.execute(
        const AssistantToolCall(
          id: 'list',
          name: 'read_notes',
          argumentsJson: '{}',
        ),
      ),
      isNot(contains('未授权内容')),
    );
  });

  test('只读档在解析动作前拦截所有工作区写入入口和旧操作名', () async {
    final executor = DesktopToolExecutor(
      paths: createSpace().paths,
      spaceId: 's1',
      mode: AssistantPermissionMode.readonly,
    );
    for (final spec in desktopToolSpecs) {
      if (!spec.mutating ||
          spec.name.startsWith('team.') ||
          spec.name == 'remember_memory') {
        continue;
      }
      for (final name in {spec.name, ...spec.aliases}) {
        final result = await executor.execute(
          AssistantToolCall(id: name, name: name, argumentsJson: '{}'),
        );
        expect(result, contains('readonly'), reason: name);
      }
    }
  });

  test('只读模式拒绝写入但允许读取', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.readonly,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    final String denied = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'create_note',
        argumentsJson: '{"title":"不应创建"}',
      ),
    );
    expect(denied, contains('未授权'));
    expect(denied, contains('readonly'));

    final String listed = await executor.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'read_library_items',
        argumentsJson: '{}',
      ),
    );
    // 列表工具统一返回 {ok, scope, count, items} 结构，空结果为 count=0。
    final Map<String, dynamic> listedJson =
        jsonDecode(listed) as Map<String, dynamic>;
    expect(listedJson['ok'], isTrue);
    expect(listedJson['count'], 0);
    expect(listedJson['items'], isEmpty);
  });

  test('自动编辑模式在允许写入时落盘', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    final String created = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'create_note',
        argumentsJson: '{"title":"可写笔记"}',
      ),
    );
    expect(created, contains('可写笔记'));
    // create_note 创建的是笔记，应通过 read_notes 校验
    // （read_documents 现在只返回 document 类型）。
    final String listed = await executor.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'read_notes',
        argumentsJson: '{}',
      ),
    );
    expect(listed, contains('可写笔记'));
  });

  test('自动编辑模式在未授权写入时拒绝', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: false,
      mode: AssistantPermissionMode.acceptEdits,
    );
    final String denied = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'create_note',
        argumentsJson: '{"title":"不应创建"}',
      ),
    );
    expect(denied, contains('未授权'));
  });

  test('命令类工具在自动编辑模式下等待用户授权', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      confirmationPrompter: (AssistantToolCall call) async => false,
    );
    final String waiting = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'mcp.call_tool',
        argumentsJson: '{"name":"demo"}',
      ),
    );
    final failure = jsonDecode(waiting);
    expect(failure['ok'], isFalse);
    expect(failure['code'], 'confirmation_denied');
    expect(failure['retriable'], isFalse);
  });

  test('命令类工具在确认后进入执行分支', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      confirmationPrompter: (AssistantToolCall call) async => true,
    );
    final String result = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'mcp.call_tool',
        argumentsJson: '{"name":"demo"}',
      ),
    );
    expect(result, contains('MCP'));
  });

  test('完全访问模式直接执行命令工具', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.fullAccess,
    );
    final String result = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'mcp.call_tool',
        argumentsJson: '{"name":"demo"}',
      ),
    );
    expect(result, contains('MCP'));
  });

  test('工具按四域归类：笔记、知识库、待办任务、记忆库', () {
    AssistantDataAccess? access(String tool) => assistantToolDataAccess(tool);

    // 笔记：读取与写入分开。
    expect(access('read_notes')?.domain, AssistantDataDomain.notes);
    expect(access('read_notes')?.write, isFalse);
    expect(access('search_notes')?.write, isFalse);
    expect(access('read_richtext_editor')?.write, isFalse);
    expect(access('write_note')?.domain, AssistantDataDomain.notes);
    expect(access('write_note')?.write, isTrue);
    expect(access('apply_patch')?.write, isTrue);

    // 知识库：条目、标签与双链都归知识库域。
    expect(access('read_library_items')?.domain, AssistantDataDomain.knowledge);
    expect(access('search_library')?.write, isFalse);
    expect(access('read_backlinks')?.domain, AssistantDataDomain.knowledge);
    expect(access('create_tag')?.write, isTrue);
    expect(access('delete_link')?.write, isTrue);
    expect(access('rename_content')?.write, isTrue);

    // 待办任务；待办关联笔记的读取也归这个域，不挂在笔记域上。
    expect(access('read_todos')?.domain, AssistantDataDomain.todos);
    expect(access('read_todos')?.write, isFalse);
    expect(access('read_todo_notes')?.domain, AssistantDataDomain.todos);
    expect(access('read_todo_notes')?.write, isFalse);
    expect(access('read_todo_note')?.write, isFalse);
    expect(access('create_todo')?.write, isTrue);
    expect(access('restore_todo')?.write, isTrue);
    expect(access('todo_update')?.write, isTrue);

    // 记忆库只含记忆与记忆模块。
    for (final String tool in <String>[
      'read_memory_graph',
      'search_memory_graph',
      'list_memory_modules',
    ]) {
      expect(access(tool)?.domain, AssistantDataDomain.memory, reason: tool);
      expect(access(tool)?.write, isFalse, reason: tool);
    }
    for (final String tool in <String>[
      'remember_memory',
      'write_memory_graph',
      'initialize_memory_modules',
    ]) {
      expect(access(tool)?.domain, AssistantDataDomain.memory, reason: tool);
      expect(access(tool)?.write, isTrue, reason: tool);
    }
  });

  test('远程权限默认开启，关闭后计入已关闭条目并随配置往返', () {
    expect(AssistantDataPermissions.all.remote, isTrue);
    final AssistantDataPermissions closed = AssistantDataPermissions.all
        .copyWith(remote: false);
    expect(closed.closedCount, 1);
    expect(closed.isAllGranted, isFalse);
    expect(AssistantDataPermissions.fromJson(closed.toJson()).remote, isFalse);
    expect(
      AssistantDataPermissions.fromJson(<String, dynamic>{
        'read': <String>['notes', 'knowledge', 'todos', 'memory'],
        'write': <String>['notes', 'knowledge', 'todos', 'memory'],
      }).remote,
      isTrue,
    );
    // 远程不参与四域的读取/写入条目数：全部数据域读写打开时只差远程一项。
    expect(const AssistantDataPermissions(remote: false).closedCount, 1);
  });

  test('项目认知、文件、会话、技能、团队等工具不归四个数据域', () {
    for (final String tool in <String>[
      'codebase_search_graph',
      'codebase_query_graph',
      'mcp.call_tool',
      'move_file',
      'delete_file',
      'list_conversations',
      'search_conversation_history',
      'read_conversation_history',
      'skill',
      'list_attachments',
      'read_attachment',
      'web_fetch',
      'current_time',
      'sub_agent',
      'show_result_card',
      'create_goal',
      'update_goal',
      'worklist_write',
      'write_instructions',
      'team.snapshot',
      'team.create_task',
      'read_theme',
      'create_theme',
    ]) {
      expect(assistantToolDataAccess(tool), isNull, reason: tool);
    }
  });

  test('笔记写入关闭时拒绝写入并说明缺少的权限，读取照常', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      dataPermissions: const AssistantDataPermissions(
        write: <AssistantDataDomain>{
          AssistantDataDomain.knowledge,
          AssistantDataDomain.todos,
          AssistantDataDomain.memory,
        },
      ),
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    final String denied = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'create_note',
        argumentsJson: '{"title":"不应创建"}',
      ),
    );
    expect(denied, contains('该操作需要「笔记写入」权限'));
    expect(denied, contains('应用数据权限中关闭'));

    final String listed = await executor.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'read_notes',
        argumentsJson: '{}',
      ),
    );
    expect(jsonDecode(listed), isA<Map<String, dynamic>>());
  });

  test('记忆库写入关闭时 remember_memory 被拒绝', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.fullAccess,
      allowRuntimeMemory: true,
      dataPermissions: const AssistantDataPermissions(
        write: <AssistantDataDomain>{
          AssistantDataDomain.notes,
          AssistantDataDomain.knowledge,
          AssistantDataDomain.todos,
        },
      ),
    );
    final String denied = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'remember_memory',
        argumentsJson: '{"text":"不应写入的记忆"}',
      ),
    );
    expect(denied, contains('该操作需要「记忆库写入」权限'));
    expect(denied, contains('应用数据权限中关闭'));
  });

  test('待办任务写入关闭时拒绝待办写入，放行其它域写入', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      dataPermissions: const AssistantDataPermissions(
        write: <AssistantDataDomain>{
          AssistantDataDomain.notes,
          AssistantDataDomain.knowledge,
          AssistantDataDomain.memory,
        },
      ),
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    final String denied = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'create_todo',
        argumentsJson: '{"title":"不应创建"}',
      ),
    );
    expect(denied, contains('该操作需要「待办任务写入」权限'));

    final String created = await executor.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'create_note',
        argumentsJson: '{"title":"可写笔记"}',
      ),
    );
    expect(created, isNot(contains('应用数据权限中关闭')));
    expect(created, contains('可写笔记'));
  });

  test('不归四个数据域的工具在数据权限全部关闭时照常可用', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      dataPermissions: const AssistantDataPermissions(
        read: <AssistantDataDomain>{},
        write: <AssistantDataDomain>{},
      ),
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final String result = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'current_time',
        argumentsJson: '{}',
      ),
    );
    expect(result, isNot(contains('应用数据权限')));
    expect(result, contains('1970'));
  });
}
