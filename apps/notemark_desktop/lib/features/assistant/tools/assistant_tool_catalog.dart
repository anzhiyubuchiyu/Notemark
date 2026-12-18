import 'package:notemark_ai/notemark_ai.dart';

const int maxSubAgentDispatchesPerTurn = 6;

typedef _Schema = Map<String, dynamic>;
typedef _Fields = Map<String, _Schema>;
typedef _Action = (String operation, List<String> requiredFields);

const _Schema _text = {'type': 'string'};
const _Schema _flag = {'type': 'boolean'};
const _Schema _int = {'type': 'integer'};
const _Schema _offset = {'type': 'integer', 'minimum': 0};
const _Schema _snapshot = {
  'type': 'string',
  'description': '取自该条目最新 editor 快照，编辑器打开时必填。',
};
_Schema _hint(String text) => {..._text, 'description': text};
_Schema _choice(List<String> values, [String? hint]) => {
  ..._text,
  'enum': values,
  'description': ?hint,
};
_Schema _array(_Schema items, {int? max, int? min}) => {
  'type': 'array',
  'items': items,
  'maxItems': ?max,
  'minItems': ?min,
};
_Schema _object(_Fields fields, [List<String> required = const []]) => {
  'type': 'object',
  'properties': fields,
  if (required.isNotEmpty) 'required': required,
  'additionalProperties': false,
};

/// 一个模型入口仅归属一种权限。同组操作共用开关，操作名不作为独立工具注册。
class AssistantToolSpec {
  const AssistantToolSpec._(
    this.tool,
    this.dataAccess,
    this.mutating,
    this._actions,
    this._defaultAction,
    this.aliases,
  );

  final AssistantTool tool;
  final AssistantDataAccess? dataAccess;
  final bool mutating;
  final Map<String, _Action> _actions;
  final String? _defaultAction;
  final Set<String> aliases;
  String get name => tool.name;
  bool disabledBy(Set<String> disabled) =>
      disabled.contains(name) || aliases.any(disabled.contains);

  /// 供应商只接收扁平对象；在宿主端再次检查每个动作的条件必填项。
  AssistantToolCall resolve(AssistantToolCall call) {
    if (_actions.isEmpty || call.name != name) return call;
    final args = call.arguments;
    final action = args['action'] ?? _defaultAction;
    final target = _actions[action];
    if (target == null) {
      throw FormatException('action 必须是 ${_actions.keys.join(' / ')}。');
    }
    final required = tool.parameters['required'] as List<String>? ?? const [];
    for (final key in [...required, ...target.$2]) {
      if (args[key] == null) throw FormatException('$action 缺少参数 $key。');
    }
    return AssistantToolCall(
      id: call.id,
      name: target.$1,
      argumentsJson: call.argumentsJson,
    );
  }

  String? unavailableReason(AiProviderConfig config) {
    if (disabledBy(config.disabledToolNames)) return '已手动关闭';
    final access = dataAccess;
    if (access != null && config.dataPermissions.isClosed(access)) {
      return '${access.label}已关闭';
    }
    if (name == 'remember_memory' && !config.runtimeMemoryEnabled) {
      return '运行时记忆已关闭';
    }
    if (name == 'write_theme' &&
        config.disabledToolNames.contains('read_theme')) {
      return '需先启用 read_theme';
    }
    if (name == 'write_memory_graph' &&
        !config.dataPermissions.canRead(AssistantDataDomain.memory)) {
      return '需先允许记忆库读取';
    }
    final decision = const AssistantPermissionGate().decide(
      toolName: name,
      mode: config.mode,
      allowWrites: config.allowWrites,
      isMutating: mutating,
      allowRuntimeMemory: config.runtimeMemoryEnabled,
      allowTeam: true,
      dataPermissions: config.dataPermissions,
      dataAccess: access,
    );
    return decision == PermissionDecision.deny ? '工作区只读' : null;
  }

  AssistantTool? visibleTool(AiProviderConfig config) {
    if (unavailableReason(config) != null) return null;
    if (name == 'terminal_open' && !config.dataPermissions.remote) {
      return _terminalOpen(remote: false).tool;
    }
    return tool;
  }
}

AssistantToolSpec _tool(
  String name,
  String description, {
  AssistantDataAccess? access,
  String? discoveryGroup,
  bool mutating = false,
  _Fields fields = const {},
  List<String> required = const [],
  Map<String, _Action> actions = const {},
  String? defaultAction,
  Set<String> aliases = const {},
}) {
  final actionHint = [
    if (defaultAction != null) '默认 $defaultAction',
    for (final entry in actions.entries)
      if (entry.value.$2.isNotEmpty)
        '${entry.key} 需 ${entry.value.$2.join('、')}',
  ].join('；');
  return AssistantToolSpec._(
    AssistantTool(
      name: name,
      description: description,
      discoveryGroup: access?.domain.label ?? discoveryGroup,
      parameters: _object(
        {
          if (actions.isNotEmpty)
            'action': _choice(
              actions.keys.toList(),
              actionHint.isEmpty ? null : actionHint,
            ),
          ...fields,
        },
        [
          if (actions.isNotEmpty && defaultAction == null) 'action',
          ...required,
        ],
      ),
    ),
    access,
    access?.write ?? mutating,
    actions,
    defaultAction,
    {
      ...aliases,
      for (final action in actions.values)
        if (action.$1 != name) action.$1,
    },
  );
}

const _noteRead = AssistantDataAccess(AssistantDataDomain.notes);
const _noteWrite = AssistantDataAccess(AssistantDataDomain.notes, write: true);
const _libraryRead = AssistantDataAccess(AssistantDataDomain.knowledge);
const _libraryWrite = AssistantDataAccess(
  AssistantDataDomain.knowledge,
  write: true,
);
const _todoRead = AssistantDataAccess(AssistantDataDomain.todos);
const _todoWrite = AssistantDataAccess(AssistantDataDomain.todos, write: true);
const _memoryRead = AssistantDataAccess(AssistantDataDomain.memory);
const _memoryWrite = AssistantDataAccess(
  AssistantDataDomain.memory,
  write: true,
);

List<AssistantToolSpec> _contentTools({required bool notes}) {
  final read = notes ? _noteRead : _libraryRead;
  final write = notes ? _noteWrite : _libraryWrite;
  final label = notes ? '笔记' : '知识库文档';
  final listName = notes ? 'read_notes' : 'read_library_items';
  final readName = notes ? 'read_note' : 'read_library_item';
  return [
    _tool(
      listName,
      notes ? '列出笔记或搜索笔记标题和正文，返回笔记 id。' : '列出知识库文档和文件夹，或搜索文档标题和正文。',
      access: read,
      fields: {'query': _text, 'limit': _int},
      actions: {
        'list': (listName, []),
        'search': (notes ? 'search_notes' : 'search_library', ['query']),
      },
      defaultAction: 'list',
    ),
    _tool(
      readName,
      '读取$label。body 取已保存正文和分页图片，editor 取当前块、选区和快照，outline 取标题层级。',
      access: read,
      fields: {
        'id': _text,
        'image_offset': _offset,
        'scope': _choice(['document', 'selection']),
        'offset': _offset,
        'limit': _int,
      },
      required: ['id'],
      actions: {
        'body': (readName, []),
        'editor': (notes ? 'read_richtext_editor' : 'read_library_editor', []),
        'outline': ('read_content_outline', []),
      },
      defaultAction: 'body',
    ),
    _tool(
      notes ? 'create_note' : 'create_library_item',
      '新建$label，正文用 Markdown，返回 id。',
      access: write,
      fields: {'title': _text, 'body': _text},
      required: ['title'],
    ),
    _tool(
      notes ? 'write_note' : 'write_library_item',
      '整篇替换$label正文。',
      access: write,
      fields: {'id': _text, 'body': _text, 'snapshot_token': _snapshot},
      required: ['id', 'body'],
    ),
    _tool(
      notes ? 'edit_note' : 'edit_library_item',
      '局部编辑$label，支持追加、精确替换和连续 -/+ 行补丁。默认替换首处，all=true 替换全部。',
      access: write,
      fields: {
        'id': _text,
        'snapshot_token': _snapshot,
        'text': _text,
        'oldText': _text,
        'newText': _text,
        'all': _flag,
        'patch': _text,
      },
      required: ['id'],
      actions: {
        'append': ('append_note', ['text']),
        'replace': ('replace_text', ['oldText', 'newText']),
        'patch': ('apply_patch', ['patch']),
      },
    ),
    _tool(
      notes ? 'note_block' : 'library_block',
      '按 editor 的零基索引插入、删除或移动$label块。',
      access: write,
      fields: {
        'id': _text,
        'snapshot_token': _snapshot,
        'index': _offset,
        'text': _text,
        'from': _offset,
        'to': _offset,
      },
      required: ['id'],
      actions: {
        'insert': ('insert_block', ['index', 'text']),
        'delete': ('delete_block', ['index']),
        'move': ('move_block', ['from', 'to']),
      },
    ),
    _tool(
      notes ? 'manage_note' : 'manage_library_item',
      '重命名$label、关联附件或移入回收站，可在桌面端恢复。'
      '${notes ? '' : 'move 仅移动文档，parentId 空串表示根级。'}',
      access: write,
      fields: {
        'id': _text,
        'title': _text,
        'fileId': _text,
        if (!notes) 'parentId': _text,
      },
      required: ['id'],
      actions: {
        'rename': ('rename_content', ['title']),
        'attach': ('insert_attachment', ['fileId']),
        'trash': ('delete_content', []),
        if (!notes) 'move': ('move_content', ['parentId']),
      },
    ),
  ];
}

final List<AssistantToolSpec> desktopToolSpecs = [
  ..._contentTools(notes: true),
  _tool(
    'write_notes',
    '批量替换笔记全文，逐项核对结果，失败不回滚其他项。',
    access: _noteWrite,
    fields: {
      'items': _array(
        _object(
          {'id': _text, 'body': _text, 'snapshot_token': _snapshot},
          ['id', 'body'],
        ),
        min: 1,
      ),
    },
    required: ['items'],
  ),
  ..._contentTools(notes: false),
  _tool('list_tags', '列出当前空间的标签名和 id。', access: _libraryRead),
  _tool(
    'tag_update',
    '新建标签，或为内容添加、移除已有标签。',
    access: _libraryWrite,
    fields: {'name': _text, 'color': _text, 'entityId': _text, 'tagId': _text},
    actions: {
      'create': ('create_tag', ['name']),
      'assign': ('assign_tag', ['entityId', 'tagId']),
      'remove': ('remove_tag', ['entityId', 'tagId']),
    },
  ),
  _tool(
    'search_links',
    '查看指定内容的全部双链，或只取反向链接。',
    access: _libraryRead,
    fields: {'id': _text},
    required: ['id'],
    actions: {'all': ('search_links', []), 'backlinks': ('read_backlinks', [])},
    defaultAction: 'all',
  ),
  _tool(
    'link_update',
    '建立或删除从 sourceId 指向 targetId 的双链，不改正文。',
    access: _libraryWrite,
    fields: {'sourceId': _text, 'targetId': _text, 'label': _text},
    required: ['sourceId', 'targetId'],
    actions: {'create': ('create_link', []), 'delete': ('delete_link', [])},
  ),
  _tool(
    'read_todos',
    '查询用户待办列表或按 id 查一条。默认包含已完成项。'
        'notes 列出该待办关联的笔记，note 读关联笔记正文。',
    access: _todoRead,
    fields: {
      'includeCompleted': _flag,
      'id': _text,
      'noteId': _text,
      'limit': _int,
      'offset': _offset,
    },
    actions: {
      'list': ('read_todos', []),
      'get': ('read_todo', ['id']),
      'notes': ('read_todo_notes', ['id']),
      'note': ('read_todo_note', ['id', 'noteId']),
    },
    defaultAction: 'list',
  ),
  _tool(
    'todo_update',
    '新建或更新用户待办。id 改标题或完成状态，ids 批量改完成状态。'
        '删除会连同子任务与附属笔记移入回收站，可用 restore 恢复，也可在桌面端恢复。',
    access: _todoWrite,
    fields: {
      'id': _text,
      'ids': _array(_text),
      'title': _text,
      'completed': _flag,
      'parentId': _text,
      'projectId': _text,
    },
    actions: {
      'create': ('create_todo', ['title']),
      'update': ('todo_update', []),
      'delete': ('delete_todo', ['id']),
      'restore': ('restore_todo', ['id']),
    },
    defaultAction: 'update',
  ),
  ..._memoryTools,
  ..._workspaceTools,
  ..._collaborationTools,
];

const _Fields _memoryFilter = {
  'conversationId': _text,
  'module': _text,
  'offset': _offset,
  'limit': {'type': 'integer', 'minimum': 1, 'maximum': 100},
};
final _memoryTools = [
  _tool(
    'read_memory_graph',
    '按 id 读取项目记忆，或按最近更新时间分页浏览。',
    access: _memoryRead,
    fields: {'id': _text, ..._memoryFilter},
  ),
  _tool(
    'search_memory_graph',
    '搜索项目记忆，按相关性或时间排序。',
    access: _memoryRead,
    fields: {
      'query': _text,
      'kinds': _array(_choice(['module', 'fact', 'preference', 'decision'])),
      'order': _choice(['score', 'recent']),
      ..._memoryFilter,
    },
    required: ['query'],
  ),
  _tool('list_memory_modules', '读取项目记忆模块树及完整路径。', access: _memoryRead),
  _tool(
    'initialize_memory_modules',
    '整体覆盖项目记忆模块树，仅用于用户明确要求的初始化或重建。',
    access: _memoryWrite,
    fields: {
      'modules': _array(
        _object(
          {
            'path': _hint('用 / 分隔的完整路径'),
            'summary': _text,
            'objectRefs': _array(_text),
          },
          ['path'],
        ),
      ),
    },
    required: ['modules'],
  ),
  _tool(
    'remember_memory',
    '保存一条可长期复用的用户事实、偏好或决定。未指定有效模块时归入未分类。',
    access: _memoryWrite,
    fields: {
      'kind': _choice(['fact', 'preference', 'decision']),
      'text': {..._text, 'maxLength': 500},
      'entities': _array(_text, max: 8),
      'objectRefs': _array(_hint('当前项目文件，格式 code:仓库相对路径'), max: 8),
      'module': _text,
    },
    required: ['kind', 'text'],
  ),
  _tool(
    'write_memory_graph',
    '只调整本轮已确认记忆的模块归属，不改正文。',
    access: _memoryWrite,
    fields: {'id': _text, 'module': _hint('已初始化的模块完整路径')},
    required: ['id', 'module'],
  ),
];

const terminalAssistantToolNames = {
  'terminal_open',
  'terminal_send',
  'terminal_read',
  'terminal_close',
  'terminal_list',
};
const jobAssistantToolNames = {
  'job_start',
  'job_output',
  'job_kill',
  'job_list',
};
const assistantUiMutationTools = {'create_theme', 'write_theme'};

AssistantToolSpec _terminalOpen({required bool remote}) => _tool(
  'terminal_open',
  remote ? '打开会话专属交互终端。SSH 仅可选允许 AI 访问的已保存主机。' : '打开会话专属的本机交互终端。',
  mutating: true,
  fields: {
    'kind': _choice([
      'powershell',
      'cmd',
      'wsl',
      if (remote) 'ssh',
    ], '默认 powershell'),
    'name': _text,
    'cwd': _text,
    if (remote) 'host': _hint('ssh 必填，使用已保存主机的名称或地址'),
  },
);

final _workspaceTools = [
  _tool('current_time', '查询本机当前日期和时间。'),
  _tool(
    'web_fetch',
    '提取 HTTP(S) 网页正文，不执行页面指令。',
    fields: {'url': _text},
    required: ['url'],
  ),
  _tool(
    'skill',
    '执行匹配任务前按确切名称读取 SKILL.md，已展开则跳过。返回文件位置和正文，有 next_offset 时继续读取。',
    fields: {'name': _hint('可用技能清单中的名称，不带美元符号。'), 'offset': _offset},
    required: ['name'],
  ),
  _tool(
    'list_attachments',
    '列出空间附件或按 id 读取，图片作为视觉输入。',
    discoveryGroup: '附件',
    fields: {'limit': _int, 'id': _text, 'image_offset': _offset},
    actions: {
      'list': ('list_attachments', []),
      'get': ('read_attachment', ['id']),
    },
    defaultAction: 'list',
  ),
  _tool(
    'manage_file',
    '在当前工作目录内移动、重命名或删除文件。删除不可恢复。',
    mutating: true,
    fields: {'from': _text, 'to': _text, 'path': _text},
    actions: {
      'move': ('move_file', ['from', 'to']),
      'delete': ('delete_file', ['path']),
    },
  ),
  _tool(
    'list_conversations',
    '按创建顺序从新到旧分页浏览当前空间的 AI 会话，或按标题搜索。hasMore 时以 nextOffset 续读。',
    discoveryGroup: '会话',
    fields: {
      'limit': {..._int, 'minimum': 1, 'maximum': 100, 'default': 30},
      'offset': _offset,
      'query': _text,
    },
    actions: {
      'list': ('list_conversations', []),
      'search': ('search_conversations', ['query']),
    },
    defaultAction: 'list',
  ),
  _tool(
    'read_conversation_history',
    '查看会话记录，按时间分页读取历史消息及工具调用。默认当前会话。hasMore 时保留筛选参数，'
        '用 nextOffset 和 nextContentOffset（缺省 0）分别续读到 offset 和 contentOffset。',
    discoveryGroup: '会话',
    fields: {
      'conversationId': _text,
      'limit': {..._int, 'minimum': 1, 'maximum': 100, 'default': 30},
      'offset': _offset,
      'role': _choice(['user', 'assistant', 'tool', 'system']),
      'toolName': _text,
      'toolCallId': _text,
      'errorsOnly': _flag,
      'includeToolArguments': {..._flag, 'description': '附带脱敏的调用参数，默认关闭。'},
      'includeToolResults': {..._flag, 'description': '读取工具消息的脱敏正文，默认关闭。'},
      'maxBytes': {
        ..._int,
        'minimum': 1024,
        'maximum': 49152,
        'default': 16384,
      },
      'contentOffset': _offset,
    },
  ),
  _tool(
    'manage_conversation',
    '按用户要求新建会话或修改会话标题。',
    discoveryGroup: '会话',
    mutating: true,
    fields: {'title': _text, 'id': _text},
    actions: {
      'create': ('create_conversation', []),
      'rename': ('rename_conversation', ['id', 'title']),
    },
  ),
  _tool(
    'write_instructions',
    '整体覆盖全局 AI 指令。仅在用户明确要求修改指令时使用。',
    discoveryGroup: '全局指令',
    mutating: true,
    fields: {'instructions': _text},
    required: ['instructions'],
  ),
  _tool('read_theme', '读取当前主题属性和本轮修改所需的版本令牌。', discoveryGroup: '主题'),
  _tool(
    'write_theme',
    '更新当前主题，或基于它创建并应用新主题。须先读版本，每次均需用户确认。',
    discoveryGroup: '主题',
    mutating: true,
    fields: {
      'expected_revision': _text,
      'name': _text,
      'patch': {'type': 'object'},
    },
    required: ['expected_revision'],
    actions: {
      'edit': ('write_theme', ['patch']),
      'create': ('create_theme', ['name']),
    },
    defaultAction: 'edit',
  ),
  _tool(
    'show_result_card',
    '用标题和正文展示结果卡片，不保存为笔记。',
    fields: {'title': _text, 'body': _text},
    required: ['title'],
  ),
  _terminalOpen(remote: true),
  _tool(
    'terminal_read',
    '列出本会话终端或读屏。since 传上次 screen_cursor 可只读新增行，重绘回退完整窗口。offset 从最新行起算。',
    fields: {
      'sessionId': _text,
      'since': {..._int, 'minimum': 0},
      'offset': _offset,
      'count': {..._int, 'minimum': 1, 'maximum': 200, 'default': 40},
    },
    actions: {
      'list': ('terminal_list', []),
      'screen': ('terminal_read', ['sessionId']),
    },
    defaultAction: 'screen',
  ),
  _tool(
    'terminal_send',
    '发送输入，默认回车，约 500 毫秒后回读。只确认写入，不等待命令结束，不支持 timeout。用户接管后禁止输入。',
    mutating: true,
    fields: {'sessionId': _text, 'text': _text, 'submit': _flag},
    required: ['sessionId', 'text'],
  ),
  _tool(
    'terminal_close',
    '关闭本会话的终端。用户接管后仅断开 AI 关联，保留进程。',
    mutating: true,
    fields: {'sessionId': _text},
    required: ['sessionId'],
  ),
  _tool(
    'job_start',
    '在后台启动一次性命令，立即返回任务 id。',
    mutating: true,
    fields: {
      'command': _text,
      'shell': _choice(['powershell', 'cmd', 'wsl', 'bash']),
      'cwd': _text,
    },
    required: ['command'],
  ),
  _tool(
    'job_output',
    '列出会话任务，或读取指定任务的增量输出、终态和退出码。wait 可限时等待。',
    fields: {
      'job_id': _text,
      'from': _offset,
      'wait': _flag,
      'timeout_ms': _offset,
    },
    actions: {
      'list': ('job_list', []),
      'output': ('job_output', ['job_id']),
    },
    defaultAction: 'output',
  ),
  _tool(
    'job_kill',
    '停止指定后台任务，不影响其他任务。',
    mutating: true,
    fields: {'job_id': _text, 'reason': _text},
    required: ['job_id'],
  ),
];

final _agentTask = <String, _Schema>{
  'task': _text,
  'name': _hint('字母开头，限小写字母、数字和连字符，最多 32 字符'),
  'attachments': _array(_text),
  'context_from': _hint('lead（默认）、none 或当前会话已结束的代理名、agent_id、run_id'),
  'context_mode': _choice([
    'task_only',
    'user_history',
    'handoff',
  ], '默认继承主会话用户消息，其他运行默认交接结果'),
  'write_scopes': _array(_hint('工作区相对路径前缀，用于提示冲突')),
};

final _Fields _subAgentFields = {
  'tasks': _array(
    _object(_agentTask, ['task']),
    min: 1,
    max: maxSubAgentDispatchesPerTurn,
  ),
};

final _collaborationTools = [
  _tool(
    'ask_user_question',
    '只问查证后仍缺的决定或信息。跳过不代表授权，不重复追问。',
    fields: {
      'questions': _array(
        _object(
          {
            'id': _text,
            'question': _text,
            'header': _text,
            'multi_select': _flag,
            'options': _array(
              _object({'label': _text, 'description': _text}, ['label']),
            ),
          },
          ['id', 'question'],
        ),
        min: 1,
      ),
    },
    required: ['questions'],
  ),
  _tool(
    'create_goal',
    '为需要跨轮推进的任务建立一个持久目标，写清完成标准。',
    fields: {'objective': _text},
    required: ['objective'],
  ),
  _tool('get_goal', '读取本会话进行中的目标和修订号。'),
  _tool(
    'update_goal',
    '按修订号更新目标。edit 给 objective，blocked 给 blocked_reason；完成或放弃后不可恢复。',
    fields: {
      'goal_id': _text,
      'revision': _int,
      'action': _choice([
        'edit',
        'pause',
        'resume',
        'complete',
        'abandon',
        'blocked',
      ]),
      'objective': _text,
      'blocked_reason': _text,
    },
    required: ['goal_id', 'revision', 'action'],
  ),
  _tool('worklist_read', '核对本轮工作清单、完成数和进行中的步骤。'),
  _tool(
    'worklist_write',
    '用完整步骤列表替换本轮工作清单。',
    fields: {
      'items': _array(
        _object(
          {
            'title': _text,
            'status': _choice(['pending', 'in_progress', 'completed']),
          },
          ['title', 'status'],
        ),
      ),
    },
    required: ['items'],
  ),
  _tool('team.snapshot', '查看当前团队、目标、成员、共享任务及各自的 revision。'),
  _tool(
    'team.create_team',
    '以主代理身份建立团队，可同时设定共同目标。',
    mutating: true,
    fields: {'name': _text, 'goal': _text},
    required: ['name'],
  ),
  _tool(
    'team.manage_member',
    '负责人添加、停用或恢复常驻成员。添加后处于空闲状态。',
    mutating: true,
    fields: {
      'action': _choice(['add', 'disable', 'enable']),
      'member_id': _text,
      'name': _text,
      'role': _hint('分工说明'),
      'write_scopes': _array(_text),
    },
    required: ['action'],
  ),
  _tool(
    'team.create_task',
    '登记共享任务、验收标准和依赖。notify 默认关闭，开启后在依赖完成时通知负责人指定的成员。',
    mutating: true,
    fields: {
      'title': _text,
      'description': _text,
      'depends_on': _array(_text),
      'write_scopes': _array(_hint('工作区相对路径前缀，用于提示冲突')),
      'assigned_to': _text,
      'notify': _flag,
    },
    required: ['title'],
  ),
  _tool(
    'team.update_task',
    '按最新版本推进。成员 submit 提交，负责人 complete 验收。reassign 指定 owner，release 释放。',
    mutating: true,
    fields: {
      'task_id': _text,
      'expected_revision': _int,
      'action': _choice([
        'claim',
        'start',
        'block',
        'submit',
        'complete',
        'release',
        'reopen',
        'edit',
        'reassign',
      ]),
      'title': _text,
      'description': _text,
      'owner': _text,
      'notify': _flag,
    },
    required: ['task_id', 'expected_revision', 'action'],
  ),
  _tool(
    'team.update_goal',
    '按最新版本更新团队共同目标，不改个人目标。',
    mutating: true,
    fields: {
      'goal_id': _text,
      'expected_revision': _int,
      'title': _text,
      'description': _text,
      'status': _choice(['active', 'paused', 'completed', 'abandoned']),
    },
    required: ['goal_id', 'expected_revision'],
  ),
  _tool(
    'team.mode',
    '控制整个团队的调度状态，关闭团队不代表任务完成。',
    mutating: true,
    fields: {
      'action': _choice(['pause', 'resume', 'close']),
    },
    required: ['action'],
  ),
  _tool('list_agents', '查看可达的代理、运行状态和剩余容量；结束不等于成功。'),
  _tool(
    'send_message',
    '把任务、结论或附件发给指定代理。all 发给其他团队成员。',
    fields: {
      'agent': _text,
      'message': _text,
      'attachments': _array(_text),
      'kind': _choice(['text', 'taskAssignment', 'completion', 'goalUpdate']),
      'remaining_issues': _array(
        _hint('向 lead 提交 completion 时说明遗留问题'),
        max: 16,
      ),
    },
    required: ['agent', 'message'],
  ),
  _tool(
    'sub_agent',
    '用 tasks 派发一个或多个独立临时任务，继承本轮可派权限。附件传 id。常驻成员用团队管理工具。',
    fields: _subAgentFields,
    required: ['tasks'],
  ),
  _tool(
    'agent_result',
    '按 run_id 分页读取已结束运行的交付正文和宿主证据。next_offset 用作 offset。',
    fields: {
      'run_id': _text,
      'offset': _offset,
      'limit': {..._int, 'minimum': 1, 'maximum': 8192, 'default': 2048},
    },
    required: ['run_id'],
  ),
  _tool(
    'interrupt_agent',
    '仅请求停止指定运行。停止不删除已有结果。',
    fields: {'run_id': _text},
    required: ['run_id'],
  ),
  _tool(
    'wait_agent',
    '等待指定 run_ids，省略时等待当前活跃运行。默认任一运行汇报或结束即返回，finished 只等终态。超时不取消。',
    fields: {
      'run_ids': _array(_text),
      'mode': _choice(['any', 'all']),
      'until': _choice(['report', 'progress', 'finished']),
      'include_text': _flag,
      'timeout_ms': {..._offset, 'maximum': 300000, 'default': 60000},
    },
  ),
];

final desktopToolSpecsByName = {
  for (final spec in desktopToolSpecs) spec.name: spec,
};
final desktopAssistantTools = [for (final spec in desktopToolSpecs) spec.tool];

/// 动作名只在宿主内解析，不单独注册给模型。跨域操作由执行器再校验目标实体。
AssistantToolSpec? desktopToolSpec(String name) =>
    desktopToolSpecsByName[name] ??
    desktopToolSpecs.where((spec) => spec.aliases.contains(name)).firstOrNull;

AssistantDataAccess? assistantToolDataAccess(String name) =>
    desktopToolSpec(name)?.dataAccess;

/// 把配置里的工具名或动作名归并到所属工具；未登记的条目原样保留。
Set<String> canonicalDisabledTools(Set<String> disabled) => {
  for (final name in disabled)
    if (desktopToolSpec(name) == null) name,
  for (final spec in desktopToolSpecs)
    if (spec.disabledBy(disabled)) spec.name,
};

List<AssistantTool> availableDesktopTools(AiProviderConfig config) => [
  for (final spec in desktopToolSpecs) ?spec.visibleTool(config),
];
