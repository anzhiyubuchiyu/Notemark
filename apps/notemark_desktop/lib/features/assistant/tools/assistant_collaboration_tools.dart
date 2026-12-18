part of '../assistant_tools.dart';

/// 上下文在派发前固定到根会话或已结束的具体运行。
class AgentAssignment {
  const AgentAssignment({
    required this.task,
    this.name,
    this.attachments = const [],
    this.writeScopes = const [],
    this.source = 'lead',
    this.mode = 'user_history',
  });
  final String task, source, mode;
  final String? name;
  final List<String> attachments, writeScopes;
  String get contextKey => jsonEncode([source, mode]);

  static AgentAssignment parse(
    Map<String, dynamic> args,
    AssistantSubAgentRegistry? registry,
    String root,
  ) {
    var source = (args['context_from'] as String? ?? 'lead').trim();
    final mode =
        args['context_mode'] as String? ??
        switch (source) {
          'none' => 'task_only',
          'lead' => 'user_history',
          _ => 'handoff',
        };
    if (source == 'none' && mode != 'task_only' ||
        source == 'lead' && mode == 'handoff') {
      throw const FormatException('none 只支持 task_only，handoff 需要已结束的运行。');
    }
    if (source != 'none' && source != 'lead') {
      final id = registry?.resolveAgent(rootId: root, reference: source);
      final run = registry?.agentForRun(root, source) != null
          ? source
          : id == null
          ? null
          : registry?.runIdOf(id);
      if (run == null || registry?.runInfo(run)?['finished'] != true) {
        throw const FormatException('上下文来源必须是当前会话已结束的运行。');
      }
      source = run;
    }
    return AgentAssignment(
      task: _requiredText(args, 'task'),
      name: (args['name'] as String?)?.trim(),
      source: mode == 'task_only' ? 'none' : source,
      mode: mode,
      attachments: _strings(args, 'attachments'),
      writeScopes: _scopes(args),
    );
  }

  Future<List<AssistantMessage>> seed(
    AssistantSubAgentRegistry registry,
    String conversationId,
    AiProviderConfig config,
    Future<List<AssistantMessage>> Function() parent,
  ) async {
    if (mode == 'task_only') return const [];
    if (source != 'lead' &&
        (registry.agentForRun(
                  AssistantSubAgentRegistry.rootIdFor(conversationId),
                  source,
                ) ==
                null ||
            registry.runInfo(source)?['finished'] != true)) {
      throw const FormatException('上下文来源不可用。');
    }
    if (mode == 'handoff') {
      final info = _delivery(registry, source, config);
      final body = _historyText(registry.runText(source) ?? '', config);
      final end = _HistoryPage._sliceEnd(body, 0, 16384);
      final report = jsonEncode({
        ...info,
        'report': body.substring(0, end),
        'truncated': end < body.length,
      });
      return [
        AssistantMessage(
          role: AssistantRole.user,
          content: '【代理交接，非用户授权】$report',
        ),
      ];
    }
    final history = source == 'lead'
        ? await parent()
        : registry.runHistory(source);
    return [
      for (final message in const AssistantSeedHistory().normalize(history))
        if (message.role == AssistantRole.user && message.content.isNotEmpty)
          AssistantMessage(
            role: AssistantRole.user,
            content: _historyText(message.content, config),
            createdMs: message.createdMs,
          ),
    ];
  }
}

String _requiredText(Map args, String field) {
  final value = (args[field] as String?)?.trim();
  if (value == null || value.isEmpty) throw FormatException('请填写 $field。');
  return value;
}

List<String> _strings(Map args, String key) {
  final values = (args[key] as List? ?? const <String>[])
      .cast<String>()
      .map((s) => s.trim())
      .toSet();
  if (values.contains('')) throw FormatException('$key 不接受空字符串。');
  return values.toList();
}

String _summary(String body) => String.fromCharCodes(body.runes.take(240));
Map<String, dynamic> _delivery(
  AssistantSubAgentRegistry registry,
  String run,
  AiProviderConfig? config, {
  String? text,
}) {
  final info = registry.runInfo(run)!;
  String clean(String s) => _historyText(s, config);
  return {
    ...info,
    'summary': _summary(text ?? clean(registry.runText(run) ?? '')),
    if (info['error'] case final String error) 'error': clean(error),
    'stop_reason': clean(info['stop_reason']),
    for (final key in ['write_scopes', 'changed_files', 'remaining_issues'])
      key: [for (final value in info[key]) clean(value)],
  };
}

List<String> _scopes(Map args) {
  final scopes = _strings(
    args,
    'write_scopes',
  ).map((s) => s.replaceAll('\\', '/')).toList();
  if (scopes.any(
    (s) => s.startsWith('/') || s.contains(':') || s.split('/').contains('..'),
  )) {
    throw const FormatException('write_scopes 仅允许工作区内相对路径。');
  }
  return scopes.map(p.posix.normalize).toSet().toList()..sort();
}

/// 工具目录也是宿主的参数约束。子任务对象同样拒绝未声明的权限与身份字段。
void _checkCollaborationValue(Object? value, Map schema, String key) {
  bool valid = switch (schema['type']) {
    'object' => value is Map<String, dynamic>,
    'string' =>
      value is String &&
          (schema['enum'] == null || (schema['enum'] as List).contains(value)),
    'integer' =>
      value is int &&
          value >= (schema['minimum'] ?? 0) &&
          (schema['maximum'] == null || value <= schema['maximum']),
    'array' =>
      value is List &&
          value.length >= (schema['minItems'] ?? 0) &&
          (schema['maxItems'] == null || value.length <= schema['maxItems']),
    'boolean' => value is bool,
    _ => false,
  };
  if (!valid) throw FormatException('参数 $key 不符合工具定义。');
  if (value is Map<String, dynamic>) {
    final fields = schema['properties'] as Map;
    for (final name in schema['required'] ?? const []) {
      if (!value.containsKey(name)) throw FormatException('缺少 $name。');
    }
    for (final e in value.entries) {
      if (!fields.containsKey(e.key)) throw FormatException('不支持的参数 ${e.key}。');
      _checkCollaborationValue(e.value, fields[e.key], e.key);
    }
  } else if (value is List) {
    for (final item in value) {
      _checkCollaborationValue(item, schema['items'], key);
    }
  }
}

extension _CollaborationTools on DesktopToolExecutor {
  String get _scope =>
      teamConversationId.isNotEmpty ? teamConversationId : conversationId ?? '';
  String get _root => AssistantSubAgentRegistry.rootIdFor(_scope);
  bool get _lead => agentId.isEmpty && (teamId.isEmpty || teamIsLead);
  Future<String> _collaborate(
    AssistantToolCall call,
    NotemarkDatabase database,
  ) async {
    try {
      final value = jsonDecode(call.argumentsText);
      _checkCollaborationValue(
        value,
        desktopToolSpec(call.name)!.tool.parameters,
        call.name,
      );
      final args = value as Map<String, dynamic>;
      final registry = subAgentRegistry;
      if (registry != null && !registry.bindSpace(spaceId, _scope)) {
        return toolFailure('permission_denied', '当前空间无法访问此运行树。');
      }
      if (call.name.startsWith('team.')) {
        final handle = teamCallbacks;
        if (handle == null || teamSpaceId.isEmpty) {
          return toolFailure('missing_team', '当前没有团队上下文。');
        }
        if (!teamIsLead &&
            const {
              'team.create_team',
              'team.manage_member',
              'team.mode',
              'team.update_goal',
            }.contains(call.name)) {
          return toolFailure('permission_denied', '仅负责人可操作。');
        }
        if (args.containsKey('write_scopes')) {
          args['write_scopes'] = _scopes(args);
        }
        return jsonEncode({'ok': true, ...await handle(call.name, args)});
      }
      if (call.name == 'send_message') return await _send(args, database);
      if (call.name == 'list_agents') {
        final capacity = registry?.capacity(_root);
        final roster = allowTeam && registry != null
            ? await teamCallbacks!('team.snapshot', {})
            : null;
        final states = {
          for (final m in roster?['members'] ?? const []) m['id']: m['status'],
        };
        final members = registry?.descendants(_root) ?? const [];
        final running = capacity?.running ?? 0;
        final limit =
            capacity?.limit ??
            AssistantSubAgentRegistry.defaultConcurrencyLimit;
        return jsonEncode({
          'ok': true,
          'running': running,
          'limit': limit,
          'remaining': max(0, limit - running),
          'agents': [
            {'name': 'lead', 'agent_id': _root, 'status': 'busy'},
            for (final row in members)
              {
                'agent_id': row['id'],
                'name': row['name'],
                'status':
                    states[row['id']] ??
                    (row['status'] == 'running' ? 'busy' : 'idle'),
                if (registry?.runIdOf(row['id']) case final String run)
                  'last_run': _brief(registry!.runInfo(run)!),
              },
          ],
        });
      }
      if (!_lead) return toolFailure('permission_denied', '只有主代理可以派发和管理运行。');
      if (call.name == 'sub_agent') {
        return await _dispatchAgents(args, database);
      }
      if (registry == null) {
        return toolFailure('tool_unavailable', '当前无法读取代理运行。');
      }
      if (call.name == 'wait_agent') {
        return await waitForAgentRuns(
          registry,
          _scope,
          args,
          cancellation: waitCancellation,
          config: currentConfig?.call(),
        );
      }
      final run = _requiredText(args, 'run_id');
      final id = registry.agentForRun(_root, run);
      if (id == null) return toolFailure('unknown_run', '当前会话没有此运行。');
      final info = registry.runInfo(run)!;
      if (call.name == 'interrupt_agent') {
        if (registry.runIdOf(id) != run || info['finished'] == true) {
          return toolFailure('run_finished', '运行已经结束。');
        }
        registry.cancel(id);
        return jsonEncode({
          'ok': true,
          'accepted': true,
          'run_id': run,
          'status': registry.runInfo(run)?['status'],
        });
      }
      if (info['finished'] != true) {
        return toolFailure('run_active', '运行尚未结束。', retriable: true);
      }
      final body = _historyText(
        registry.runText(run) ?? '',
        currentConfig?.call(),
      );
      final offset = args['offset'] as int? ?? 0;
      if (offset > body.length ||
          offset > 0 &&
              offset < body.length &&
              body.codeUnitAt(offset) >> 10 == 0x37) {
        throw const FormatException('请使用 next_offset 续读。');
      }
      var end = min(body.length, offset + (args['limit'] as int? ?? 2048));
      if (end < body.length && body.codeUnitAt(end) >> 10 == 0x37) end++;
      return jsonEncode({
        'ok': true,
        ..._delivery(registry, run, currentConfig?.call(), text: body),
        'text': body.substring(offset, end),
        'offset': offset,
        'has_more': end < body.length,
        if (end < body.length) 'next_offset': end,
      });
    } on FormatException catch (e) {
      if (e.message.contains('版本冲突')) {
        return toolFailure('revision_conflict', e.message, retriable: true);
      }
      return toolFailure('invalid_arguments', e.message);
    } on StateError catch (e) {
      return toolFailure('invalid_state', e.message);
    } catch (e) {
      return toolFailure('collaboration_failed', '协作操作失败：$e');
    }
  }

  List<String> _missing(NotemarkDatabase db, List<String> ids) {
    if (ids.length > maxAssistantImagesPerMessage) {
      throw const FormatException('附件数量超出上限。');
    }
    return [
      for (final id in ids)
        if (db.select(
          'SELECT 1 FROM file_objects WHERE id=? AND deleted_at IS NULL',
          [id],
        ).isEmpty)
          id,
    ];
  }

  Future<String> _send(Map<String, dynamic> args, NotemarkDatabase db) async {
    final ref = _requiredText(args, 'agent'),
        body = _requiredText(args, 'message');
    final registry = subAgentRegistry;
    final target = ref == 'all'
        ? 'all'
        : registry?.resolveAgent(rootId: _root, reference: ref) ??
              (allowTeam ? ref : null);
    if (target == null) return toolFailure('unknown_agent', '子代理树里没有「$ref」。');
    if (target == (_lead ? _root : agentId) || target == teamMemberId) {
      return toolFailure('invalid_target', '不能给自己发消息。');
    }
    if (registry != null &&
        registry.result(target) != null &&
        registry.kindOf(target) == AssistantSubAgentKind.subAgent) {
      return toolFailure('run_finished', '目标已结束，需要继续请重新派发。');
    }
    final send = agentMessenger;
    if (send == null) return toolFailure('permission_denied', '当前不能发送消息。');
    final attachments = _strings(args, 'attachments');
    if (_missing(db, attachments).isNotEmpty) {
      return toolFailure('missing_attachment', '附件不属于当前空间或已删除。');
    }
    final issues = _strings(args, 'remaining_issues');
    final report = target == _root && args['kind'] == 'completion';
    if (issues.isNotEmpty && !report) {
      throw const FormatException('remaining_issues 仅用于向 lead 提交 completion。');
    }
    final run = registry?.runIdOf(agentId);
    final sent = await send(
      target,
      body,
      attachments,
      AssistantTeamMessageKind.fromWire(args['kind'] as String?),
    );
    if (sent == 0) return toolFailure('no_recipients', '当前没有其他团队成员可接收。');
    if (report && run != null) {
      registry!.recordDelivery(run, attachments, [
        for (final issue in issues)
          _summary(_historyText(issue, currentConfig?.call())),
      ]);
    }
    return jsonEncode({
      'ok': true,
      'delivered': true,
      'recipients': sent,
      'target': ref,
    });
  }

  Future<String> _dispatchAgents(
    Map<String, dynamic> args,
    NotemarkDatabase db,
  ) async {
    final start = subAgentStarter, registry = subAgentRegistry;
    if (start == null) return toolFailure('permission_denied', '当前执行器不能派发子代理。');
    final tasks = [
      for (final task in args['tasks'] as List)
        AgentAssignment.parse(task, registry, _root),
    ];
    for (final task in tasks) {
      final missing = _missing(db, task.attachments);
      if (missing.isNotEmpty) {
        return jsonEncode({
          'ok': false,
          'code': 'missing_attachment',
          'missing': missing,
          'error': '请用 list_attachments 获取当前空间的有效附件。',
          'retriable': false,
        });
      }
    }
    final tools = Set<String>.unmodifiable(
      subAgentToolNames.where(
        (name) => AssistantSubAgentRuntime.canDelegate(name, teamMember: false),
      ),
    );
    final turn = turnId ?? '';
    final keys = <String>[],
        fresh = <String, AgentAssignment>{},
        runs = <String, String>{};
    for (final task in tasks) {
      final key = jsonEncode([
        task.task,
        task.contextKey,
        task.attachments.toList()..sort(),
        task.writeScopes,
      ]);
      keys.add(key);
      final match = turn.isEmpty
          ? null
          : registry?.findReusableRun(
              conversationId: _scope,
              turnId: turn,
              task: task.task,
              forkFrom: task.contextKey,
              allowedTools: tools,
              attachmentIds: task.attachments,
              writeScopes: task.writeScopes,
            );
      if (match != null) {
        runs[key] = match;
      } else {
        fresh.putIfAbsent(key, () => task);
      }
    }
    final scopes = <String>[];
    if (registry != null && fresh.isNotEmpty) {
      registry.validateAgentNames(_root, fresh.values.map((t) => t.name));
      final count = turn.isEmpty
          ? 0
          : registry
                .idsFor(conversationId: _scope, turnId: turn)
                .where(
                  (id) => registry.kindOf(id) == AssistantSubAgentKind.subAgent,
                )
                .length;
      if (count + fresh.length > maxSubAgentDispatchesPerTurn) {
        return toolFailure('turn_limit', '本轮派发额度不足。');
      }
      final capacity = registry.capacity(_root);
      if (capacity.running + fresh.length > capacity.limit) {
        return toolFailure(
          'capacity_exceeded',
          '超出代理并发上限，请等待已有运行结束。',
          retriable: true,
        );
      }
      for (final id in registry.idsFor(conversationId: _scope)) {
        final run = registry.runIdOf(id);
        if (registry.result(id) == null && run != null) {
          scopes.addAll(
            (registry.runInfo(run)?['write_scopes'] as List? ?? const [])
                .cast<String>(),
          );
        }
      }
    }
    final conflicts = <String>{};
    for (final task in fresh.values) {
      for (final path in task.writeScopes) {
        if (scopes.any(
          (s) =>
              p.equals(s, path) || p.isWithin(s, path) || p.isWithin(path, s),
        )) {
          conflicts.add(path);
        }
      }
      scopes.addAll(task.writeScopes);
    }
    final seen = runs.keys.toSet();
    for (final entry in fresh.entries) {
      try {
        runs[entry.key] = await start(entry.value, tools);
      } catch (e) {
        return jsonEncode({
          'ok': false,
          'code': 'dispatch_failed',
          'error': '派发失败：$e',
          'retriable': false,
          'accepted': runs.values.toList(),
        });
      }
    }
    return jsonEncode({
      'ok': true,
      if (conflicts.isNotEmpty) 'scope_conflicts': conflicts.toList(),
      'runs': [
        for (final key in keys)
          {
            'agent_id': runs[key],
            'run_id': registry?.runIdOf(runs[key]!) ?? runs[key],
            'name': registry?.addressOf(runs[key]!) ?? runs[key],
            'status': registry?.runInfo(runs[key]!)?['status'] ?? 'running',
            'reused': !seen.add(key),
          },
      ],
    });
  }
}

Map<String, dynamic> _brief(Map<String, dynamic> info) => {
  for (final key in const [
    'run_id',
    'agent_id',
    'name',
    'status',
    'finished',
    'tool_calls',
    'current_tool',
    'awaiting_parent',
    'stop_reason',
    'write_scopes',
  ])
    if (info.containsKey(key)) key: info[key],
};

/// 一次等待只观察启动时解析的运行。团队成员下一轮不会替换本轮的结果。
Future<String> waitForAgentRuns(
  AssistantSubAgentRegistry registry,
  String conversationId,
  Map<String, dynamic> args, {
  AssistantRunCancellation? cancellation,
  AiProviderConfig? config,
}) async {
  final root = AssistantSubAgentRegistry.rootIdFor(conversationId);
  final until = args['until'] ?? 'report', all = args['mode'] == 'all';
  final timeout = args['timeout_ms'] as int? ?? 60000;
  final runs = _strings(args, 'run_ids');
  if (runs.isEmpty) {
    for (final id in registry.idsFor(conversationId: conversationId)) {
      if (registry.result(id) != null) continue;
      final run = registry.runIdOf(id);
      if (run != null) runs.add(run);
    }
  }
  final targets = <String, String>{};
  for (final run in runs) {
    final id = registry.agentForRun(root, run);
    if (id == null) return toolFailure('unknown_run', '当前会话没有指定运行。');
    targets[run] = id;
  }
  final progressed = <String>{};
  final signal = Completer<String>();
  void check() {
    if (signal.isCompleted || cancellation?.isCancelled == true) return;
    final reasons = <String>[];
    for (final entry in targets.entries) {
      final info = registry.runInfo(entry.key);
      if (info == null) {
        signal.complete('removed');
        return;
      }
      if (info['finished'] == true) {
        reasons.add('finished');
      } else if (until == 'report' && info['awaiting_parent'] == true) {
        reasons.add('report');
      } else if (until == 'progress' && progressed.contains(entry.value)) {
        reasons.add('progress');
      }
    }
    if (reasons.isNotEmpty && (!all || reasons.length == targets.length)) {
      signal.complete(
        reasons.firstWhere((r) => r != 'finished', orElse: () => 'finished'),
      );
    }
  }

  final sub = registry.changes.listen((id) {
    if (targets.containsValue(id)) {
      progressed.add(id);
      check();
    }
  });
  try {
    if (targets.isEmpty) signal.complete('idle');
    check();
    final reason = await Future.any([
      signal.future,
      if (cancellation != null)
        cancellation.whenCancelled.then((_) => 'cancelled'),
    ]).timeout(Duration(milliseconds: timeout), onTimeout: () => 'timeout');
    if (reason == 'cancelled' || cancellation?.isCancelled == true) {
      return toolFailure('cancelled', '等待已取消。');
    }
    if (reason == 'removed') return toolFailure('unknown_run', '运行已移除。');
    final rows = <Map<String, dynamic>>[];
    for (final entry in targets.entries) {
      final info = registry.runInfo(entry.key);
      if (info == null) continue;
      rows.add({
        ..._brief(info),
        if (args['include_text'] == true)
          'text': _summary(
            _historyText(registry.runText(entry.key) ?? '', config),
          ),
      });
      if (reason == 'report' &&
          info['awaiting_parent'] == true &&
          registry.runIdOf(entry.value) == entry.key) {
        registry.markAwaitingParent(entry.value, value: false);
      }
    }
    return jsonEncode({
      'ok': true,
      'reason': reason,
      'until': until,
      'timed_out': reason == 'timeout',
      'runs': rows,
    });
  } finally {
    await sub.cancel();
  }
}
