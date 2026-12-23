import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'activity.dart';
import 'agent_runtime.dart';
import 'attachment.dart';
import 'cancellation.dart';
import 'sub_agent.dart';
import 'models.dart';

part 'sub_agent_evidence.dart';

/// 常驻成员拥有固定身份，每次唤醒生成独立轮次。临时代理的标识即本次运行标识。
enum AssistantSubAgentKind {
  subAgent('subagent'),
  team('team');

  const AssistantSubAgentKind(this.wireName);

  final String wireName;
}

/// 子代理名称：1–32 位小写字母、数字与连字符，且必须字母开头。
final RegExp _agentNamePattern = RegExp(r'^[a-z][a-z0-9-]{0,31}$');

/// 子代理增量运行事件：供面板只读消费，不改动既有字段语义。
///
/// 工具相关字段与主对话的时间线条目同构：`toolCallId` 是工具卡的身份，
/// `toolArguments` / `toolResult` 让流式期的工具卡与落库后拿到同样的参数与结果，
/// `textReplacement` 表达自动重试对正文的整体回退。只读详情因此不必再从历史
/// 反查或按工具名估算，行为与主对话一致。
class AssistantSubAgentEvent {
  const AssistantSubAgentEvent({
    required this.sequence,
    required this.atMs,
    required this.kind,
    this.text = '',
    this.textReplacement,
    this.toolName = '',
    this.toolCallId = '',
    this.parentToolCallId = '',
    this.toolArguments = '',
    this.toolResult = '',
    this.toolStatus = '',
    this.elapsedMs = 0,
    this.error,
  });

  final int sequence;
  final int atMs;

  /// request / response / reasoning / replace / tool / tool_start / error /
  /// cancelled / completed / started / usage / assistant_committed
  final String kind;
  final String text;

  /// 正文被整体替换（自动重试回退）后的完整文本；其余事件为 null。
  final String? textReplacement;
  final String toolName;
  final String toolCallId;
  final String parentToolCallId;
  final String toolArguments;
  final String toolResult;
  final String toolStatus;

  /// 工具调用的耗时；未上报时为 0。
  final int elapsedMs;
  final String? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sequence': sequence,
    'atMs': atMs,
    'kind': kind,
    'text': text,
    if (textReplacement != null) 'textReplacement': textReplacement,
    'toolName': toolName,
    if (toolCallId.isNotEmpty) 'toolCallId': toolCallId,
    if (parentToolCallId.isNotEmpty) 'parentToolCallId': parentToolCallId,
    if (toolArguments.isNotEmpty) 'toolArguments': toolArguments,
    if (toolResult.isNotEmpty) 'toolResult': toolResult,
    'toolStatus': toolStatus,
    if (elapsedMs > 0) 'elapsedMs': elapsedMs,
    'error': error,
  };
}

/// 子代理运行状态与消息收件箱；已送达仅表示消息已进入模型请求。
class AssistantSubAgentRegistry {
  /// 单条运行最多保留的最近事件数；流式文本/推理事件可能非常密集，
  /// 超出后丢弃最旧事件，但 [AssistantSubAgentEvent.sequence] 与
  /// [eventSequence] 单调递增，面板按序号做增量拉取不会回退。
  static const int eventHistoryLimit = 500;

  /// [activity] 默认返回的正文上限（字符）：状态快照不必带回全文。
  ///
  /// 需要全文的调用方显式传 `textLimit: 0`。
  static const int activityTextLimit = 600;

  /// [activity] 里用 `taskPreview` 代替原任务全文时的截断长度。
  static const int activityTaskPreviewLength = 120;

  final Map<String, _SubAgentRun> _runs = <String, _SubAgentRun>{};
  final Map<String, String> _agentByRun = {};
  final Map<String, String> _spaces = {};

  /// 会话标识由空间内的数据库分配。拒绝把不同空间的同一标识挂在同一棵树上。
  bool bindSpace(String spaceId, String conversationId) =>
      _spaces.putIfAbsent(conversationId, () => spaceId) == spaceId;

  /// 只记录本轮已投递给负责人的交付信息，不把代理自报混入工具证据。
  void recordDelivery(
    String runId,
    List<String> attachments,
    List<String> issues,
  ) {
    final run = _runs[_agentByRun[runId]];
    if (run == null || run.runId != runId || run.result != null) return;
    run.deliverables.addAll(attachments);
    run.issues.addAll(issues);
  }

  /// 只登记过名册、尚未派发任务的成员没有运行标识。
  String? runIdOf(String agentId) => _runs[agentId]?.runId;

  String? agentForRun(String rootId, String runId) {
    final id = _agentByRun[runId];
    if (id == null || rootIdFor(_runs[id]!.conversationId) != rootId) {
      return null;
    }
    return id;
  }

  Map<String, dynamic>? runInfo(String runId) {
    final id = _agentByRun[runId];
    if (id == null) return null;
    final run = _runs[id]!;
    if (run.runId != runId) return run.archives[runId]!.info();
    return {
      'run_id': runId,
      'agent_id': id,
      'name': run.displayName.isEmpty ? id : run.displayName,
      'kind': run.kind.wireName,
      'status': run.status,
      'finished': run.result != null,
      'error': run.result?.error,
      'stop_reason': run.result?.stopReason ?? '',
      'tool_calls': run.toolCalls,
      'current_tool': run.currentTool?.toolName ?? '',
      'awaiting_parent': run.awaitingParent,
      'started_at_ms': run.startedAtMs,
      'finished_at_ms': run.finishedAtMs,
      'summary': _preview(run.result?.text.trim() ?? '', 240),
      'write_scopes': run.writeScopes.toList(),
      'attachments': run.deliverables.toList(),
      'remaining_issues': run.issues.toList(),
      ...run.evidence.info(),
    };
  }

  String? runText(String runId) {
    final run = _runs[_agentByRun[runId]];
    if (run == null) return null;
    return run.runId == runId ? run.result?.text : run.archives[runId]!.text;
  }

  /// 完整会话只持久化一份，归档保存每轮在会话历史中的半开区间。
  List<AssistantMessage> runHistory(String runId) {
    final run = _runs[_agentByRun[runId]];
    if (run == null) return const [];
    final archive = run.archives[runId];
    return List.unmodifiable(
      run.history.getRange(
        archive?.start ?? run.historyStart,
        archive?.end ?? run.history.length,
      ),
    );
  }

  /// 已占位但尚未落成的同级名称，按创建者分组。
  final Map<String, Set<String>> _claims = <String, Set<String>>{};
  List<String> get ids => _runs.keys.toList(growable: false);
  List<AssistantSubAgentResult> get results => <AssistantSubAgentResult>[
    for (final _SubAgentRun run in _runs.values)
      if (run.result != null) run.result!,
  ];

  List<String> idsFor({String? conversationId, String? turnId}) => <String>[
    for (final MapEntry<String, _SubAgentRun> entry in _runs.entries)
      if ((conversationId == null ||
              entry.value.conversationId == conversationId) &&
          (turnId == null ||
              entry.value.turnId.isEmpty ||
              entry.value.turnId == turnId))
        entry.key,
  ];

  /// 指定种类的运行标识；团队标识固定，因此同一团队只会有一条记录。
  List<String> idsOfKind(
    AssistantSubAgentKind kind, {
    String? conversationId,
  }) => <String>[
    for (final MapEntry<String, _SubAgentRun> entry in _runs.entries)
      if (entry.value.kind == kind &&
          (conversationId == null ||
              entry.value.conversationId == conversationId))
        entry.key,
  ];

  AssistantSubAgentKind kindOf(String id) =>
      _runs[id]?.kind ?? AssistantSubAgentKind.subAgent;

  /// 根代理固定名：子代理树的名字空间从根开始，根永远叫 `lead`。
  static const String rootAgentName = 'lead';

  /// 子代理树的默认并发上限；`running` 超过它时不再启动新子代理。
  static const int defaultConcurrencyLimit = 8;

  /// 会话的根代理标识。主会话本身不是子代理记录，只作名字空间的锚点。
  static String rootIdFor(String conversationId) => 'lead:$conversationId';

  static bool isAgentName(String value) =>
      value != rootAgentName &&
      value != 'all' &&
      value != 'none' &&
      _agentNamePattern.hasMatch(value);

  /// 为一个新子代理确定名字：省略时取同级第一个空闲的 `agent-N`。
  ///
  /// 名称只在创建者的子级之间唯一；启动前先占位，避免并发派发拿到同名。
  String claimAgentName({required String parentId, String? requested}) {
    final name = _nextAgentName(_takenNames(parentId), requested);
    _claims.putIfAbsent(parentId, () => <String>{}).add(name);
    return name;
  }

  /// 在同一份名称快照上按启动顺序试分配，批内错误不占用实际名称。
  void validateAgentNames(String parentId, Iterable<String?> requested) {
    final taken = _takenNames(parentId);
    for (final name in requested) {
      taken.add(_nextAgentName(taken, name));
    }
  }

  Set<String> _takenNames(String parentId) => {
    for (final entry in _runs.entries)
      if (parentOf(entry.key) == parentId) entry.value.displayName,
    ...?_claims[parentId],
  };

  String _nextAgentName(Set<String> takenNames, String? requested) {
    final String trimmed = requested?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      if (!isAgentName(trimmed)) {
        throw FormatException(
          '子代理名称「$trimmed」无效：只能用小写字母、数字与连字符，字母开头，'
          '最长 32 个字符，且不能是 lead、all 或 none。',
        );
      }
      if (takenNames.contains(trimmed)) {
        throw FormatException('子代理名称「$trimmed」已被同级子代理使用。');
      }
      return trimmed;
    }
    var ordinal = 1;
    while (takenNames.contains('agent-$ordinal')) {
      ordinal += 1;
    }
    return 'agent-$ordinal';
  }

  /// 占位未落成时的回退：启动失败时把名字还给同级。
  void releaseAgentName({required String parentId, required String name}) {
    _claims[parentId]?.remove(name);
  }

  /// 创建者标识：记录里为空时挂到会话根。
  String parentOf(String id) {
    final _SubAgentRun? run = _runs[id];
    if (run == null) return '';
    return run.parentId.isEmpty ? rootIdFor(run.conversationId) : run.parentId;
  }

  /// 从根起的斜杠路径；任一级没有名字时返回 null（该成员只能按标识引用）。
  ///
  /// 名字取 [name] 优先、[agentName] 兜底：团队成员的标识由宿主生成且不可读，
  /// 面向模型的名字只存在 [name] 里；普通子代理的名字在 [agentName]。
  String? pathOf(String id) {
    final origin = _runs[id];
    if (origin == null) return null;
    final List<String> names = <String>[];
    var current = id;
    for (var guard = 0; guard < 65; guard += 1) {
      final _SubAgentRun? run = _runs[current];
      if (run == null) {
        return current == rootIdFor(origin.conversationId) && names.isNotEmpty
            ? names.join('/')
            : null;
      }
      if (run.conversationId != origin.conversationId) return null;
      final String name = run.displayName;
      if (name.isEmpty) return null;
      names.insert(0, name);
      current = parentOf(current);
      if (current.isEmpty) return null;
    }
    return null;
  }

  /// 面向模型的地址：根是 `lead`，后代是完整路径，无名时退回自身标识。
  String addressOf(String id) {
    if (id.startsWith('lead:')) return rootAgentName;
    return pathOf(id) ?? id;
  }

  /// 成员自己的名与直接创建者的名；根的两个值分别是 `lead` 与 null。
  ({String self, String? parent}) namesOf(String id) {
    if (id.startsWith('lead:')) {
      return (self: rootAgentName, parent: null);
    }
    final String parent = parentOf(id);
    if (parent.isEmpty) return (self: id, parent: null);
    return (
      self: pathOf(id) ?? id,
      parent: parent.startsWith('lead:') ? rootAgentName : pathOf(parent),
    );
  }

  /// 把模型给的引用（`lead`、完整名或标识）解析成运行标识。
  ///
  /// 只接受当前会话根可达的已注册标识；未注册的单段文本与其他会话的标识
  /// 都返回 null，避免模型凭猜测向树外成员投递。
  String? resolveAgent({required String rootId, required String reference}) {
    final String text = reference.trim();
    if (text.isEmpty || !rootId.startsWith('lead:')) return null;
    if (text == rootAgentName) return rootId;
    String? match;
    for (final String id in _idsForRoot(rootId)) {
      if (id != text && pathOf(id) != text) continue;
      if (match != null) return null;
      match = id;
    }
    return match;
  }

  Iterable<String> _idsForRoot(String rootId) =>
      _runs.keys.where((id) => rootIdFor(_runs[id]!.conversationId) == rootId);

  /// 会话根可达的全部子代理，按创建层级稳定展开。
  List<Map<String, dynamic>> descendants(String rootId) {
    final scoped = _idsForRoot(rootId).toList();
    final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
    var frontier = <String>[rootId];
    for (var depth = 1; depth < 16 && frontier.isNotEmpty; depth += 1) {
      final List<String> next = <String>[];
      for (final String id in scoped) {
        final _SubAgentRun run = _runs[id]!;
        if (!frontier.contains(parentOf(id))) continue;
        next.add(id);
        rows.add(<String, dynamic>{
          'id': id,
          'name': addressOf(id),
          'description': run.task,
          'run_id': run.runId,
          'run_status': run.status,
          'status': run.result == null ? 'running' : 'inactive',
          'parentId': parentOf(id),
          'depth': depth,
        });
      }
      frontier = next;
    }
    return rows;
  }

  /// 树容量：`running` 是未结束的子级数量，不含根。
  ({int running, int limit}) capacity(String rootId) {
    final int running = _idsForRoot(rootId)
        .where((id) => _runs[id]!.result == null)
        .length;
    return (running: running, limit: defaultConcurrencyLimit);
  }

  /// 常驻成员的身份和收件箱跨轮保留，每轮的交付、历史区间和证据独立。
  void registerStart(
    String id, {
    String conversationId = '',
    String turnId = '',
    AssistantSubAgentKind kind = AssistantSubAgentKind.subAgent,
    AssistantRunCancellation? cancellation,
    String task = '',
    String? forkFrom,
    String name = '',
    String agentName = '',
    String parentId = '',
    int depth = 0,
    Set<String> allowedTools = const <String>{},
    List<String> attachmentIds = const <String>[],
    List<String> writeScopes = const <String>[],
  }) {
    final existing = _runs[id];
    if (existing != null && existing.kind != kind) {
      throw StateError('子代理 ID 已被其他种类占用。');
    }
    if (existing != null &&
        existing.conversationId != conversationId &&
        (existing.conversationId.isNotEmpty ||
            kind == AssistantSubAgentKind.team)) {
      throw StateError('子代理 ID 已被其他会话占用。');
    }
    final parent = parentId.isNotEmpty ? parentId : existing?.parentId ?? '';
    final owner = parent.isEmpty ? rootIdFor(conversationId) : parent;
    final display = name.isEmpty ? existing?.name ?? '' : name;
    final alias = agentName.isEmpty ? existing?.agentName ?? '' : agentName;
    final label = display.isEmpty ? alias : display;
    if (label.isNotEmpty &&
        _runs.entries.any(
          (entry) =>
              entry.key != id &&
              parentOf(entry.key) == owner &&
              entry.value.displayName == label,
        )) {
      throw FormatException('子代理名称「$label」已被同级子代理使用。');
    }
    final handle = cancellation ?? AssistantRunCancellation();
    final run = existing ?? _SubAgentRun(conversationId, turnId, handle, kind);
    final member = kind == AssistantSubAgentKind.team;
    final ordinal = run.archives.length + (run.runId == null ? 1 : 2);
    final runId = member ? '$id#$ordinal' : id;
    if (_agentByRun.containsKey(runId) && _agentByRun[runId] != id) {
      throw StateError('运行 ID 已被占用。');
    }
    if (member && run.runId != null) _archive(id, run);
    _claims[owner]?.remove(label);
    run
      ..runId = runId
      ..conversationId = conversationId
      ..turnId = turnId
      ..task = task
      ..forkFrom = forkFrom?.trim() ?? ''
      ..name = display
      ..agentName = alias
      ..parentId = parent
      ..depth = depth == 0 ? run.depth : depth
      ..allowedTools = {...allowedTools}
      ..attachmentIds = [...attachmentIds]
      ..writeScopes = _scopes(writeScopes)
      ..deliverables.clear()
      ..issues.clear()
      ..evidence = _RunEvidence()
      ..cancellation = handle
      ..result = null
      ..finishedAtMs = null
      ..startedAtMs = DateTime.now().millisecondsSinceEpoch
      ..historyStart = run.history.length
      ..currentTool = null
      ..toolCalls = 0
      ..conversations = 0
      ..countedToolCalls.clear()
      ..lastEvent = 'started'
      ..lastEventAtMs = run.startedAtMs
      ..interrupted = false
      ..awaitingParent = false
      ..read = false;
    _runs[id] = run;
    _agentByRun[runId] = id;
    _appendEvent(run, 'started');
    _notify(id);
    unawaited(
      handle.whenCancelled.then((_) {
        if (_runs[id]?.cancellation == handle && run.result == null) {
          _notify(id);
        }
      }),
    );
  }

  void _archive(String id, _SubAgentRun run) {
    final runId = run.runId!;
    if (run.result == null) {
      run.cancellation.cancel();
      run.interrupt(id);
    }
    run.archives[runId] = _ArchivedRun(
      runInfo(runId)!,
      run.result!.text,
      run.historyStart,
      run.history.length,
    );
  }

  static List<String> _scopes(List<String> scopes) =>
      scopes
          .map((scope) => scope.trim())
          .where((scope) => scope.isNotEmpty)
          .toSet()
          .toList()
        ..sort();

  bool contains(String id) => _runs.containsKey(id);

  /// 同一会话同一轮内，任务、上下文来源、工具授权与附件均相同的在途运行。
  ///
  /// 用于派发侧去重：模型在工具失败后会反复重试，若每次都新建子代理会话，
  /// 会话数会持续膨胀且永不收敛。已结束的运行不参与复用，避免模型拿到
  /// 过期结果；工具授权或附件不同也不复用，避免越权或丢图。
  String? findReusableRun({
    required String conversationId,
    required String turnId,
    required String task,
    String? forkFrom,
    required Set<String> allowedTools,
    List<String> attachmentIds = const <String>[],
    List<String> writeScopes = const <String>[],
  }) {
    final String normalized = task.trim();
    final scopeKey = jsonEncode(_scopes(writeScopes));
    if (normalized.isEmpty) return null;
    final String toolsKey = _toolsKey(allowedTools);
    final String attachmentsKey = _idsKey(attachmentIds);
    for (final MapEntry<String, _SubAgentRun> entry in _runs.entries) {
      final _SubAgentRun run = entry.value;
      if (run.kind != AssistantSubAgentKind.subAgent) continue;
      if (run.conversationId != conversationId) continue;
      if (run.turnId != turnId) continue;
      if (run.result != null || run.cancellation.isCancelled) continue;
      if (run.task.trim() != normalized) continue;
      if (run.forkFrom != (forkFrom?.trim() ?? '')) continue;
      if (_toolsKey(run.allowedTools) != toolsKey) continue;
      if (_idsKey(run.attachmentIds) != attachmentsKey) continue;
      if (jsonEncode(run.writeScopes) != scopeKey) continue;
      return entry.key;
    }
    return null;
  }

  static String _toolsKey(Set<String> tools) {
    final List<String> sorted = tools.toList()..sort();
    return sorted.join(',');
  }

  static String _idsKey(List<String> ids) =>
      (ids.where((String id) => id.trim().isNotEmpty).toList()..sort()).join(
        ',',
      );

  /// 同一会话同一轮内、任务文本相同的运行标识。
  ///
  /// 仅按任务文本匹配，不含工具授权与运行状态；派发去重请使用
  /// [findReusableRun]。
  String? findSameTaskRun({
    required String conversationId,
    required String turnId,
    required String task,
  }) {
    final String normalized = task.trim();
    if (normalized.isEmpty) return null;
    for (final MapEntry<String, _SubAgentRun> entry in _runs.entries) {
      if (entry.value.kind != AssistantSubAgentKind.subAgent) continue;
      if (entry.value.conversationId != conversationId) continue;
      if (entry.value.turnId != turnId) continue;
      if (entry.value.task.trim() != normalized) continue;
      return entry.key;
    }
    return null;
  }

  AssistantRunCancellation? cancellation(String id) => _runs[id]?.cancellation;
  AssistantSubAgentResult? result(String id) => _runs[id]?.result;

  /// 只读增量事件：按发生顺序返回；[afterSequence] 仅返回序号更大的事件，
  /// 供面板层级化展示与增量刷新，不改动既有字段语义。
  List<AssistantSubAgentEvent> events(String id, {int afterSequence = -1}) =>
      <AssistantSubAgentEvent>[
        for (final AssistantSubAgentEvent event
            in _runs[id]?.events ?? <AssistantSubAgentEvent>[])
          if (event.sequence > afterSequence) event,
      ];

  /// 详情页的增量读取。打开较晚或通知积压时，水位可能已落在事件窗口之外；
  /// 此时用当前未提交响应完整重建流尾，避免重复拼接已消费过的前缀。
  ({bool reset, List<AssistantSubAgentEvent> events}) liveEvents(
    String id, {
    required int afterSequence,
  }) {
    final run = _runs[id];
    if (run == null ||
        run.events.isEmpty ||
        run.events.first.sequence <= afterSequence + 1) {
      return (reset: false, events: events(id, afterSequence: afterSequence));
    }
    return (
      reset: true,
      events: [
        for (final part in run.livePrefix) part.snapshot(),
        for (final event in run.events)
          if (event.sequence > run.liveBoundary) event,
      ],
    );
  }

  /// 当前正在调用的工具（模型已发起、尚未收到完成事件）；无进行中调用时返回 null。
  AssistantSubAgentEvent? currentTool(String id) => _runs[id]?.currentTool;

  /// 事件序号水位：面板据此判断是否有新事件。
  int eventSequence(String id) => _runs[id]?.eventSequence ?? -1;

  void _appendEvent(
    _SubAgentRun run,
    String kind, {
    String text = '',
    String? textReplacement,
    String toolName = '',
    String toolCallId = '',
    String parentToolCallId = '',
    String toolArguments = '',
    String toolResult = '',
    String toolStatus = '',
    int elapsedMs = 0,
    String? error,
  }) {
    final int sequence = ++run.eventSequence;
    final int atMs = DateTime.now().millisecondsSinceEpoch;
    run.events.add(
      AssistantSubAgentEvent(
        sequence: sequence,
        atMs: atMs,
        kind: kind,
        text: text,
        textReplacement: textReplacement,
        toolName: toolName,
        toolCallId: toolCallId,
        parentToolCallId: parentToolCallId,
        toolArguments: toolArguments,
        toolResult: toolResult,
        toolStatus: toolStatus,
        elapsedMs: elapsedMs,
        error: error,
      ),
    );
    if (kind == 'started' ||
        kind == 'assistant_committed' ||
        run.result != null) {
      run.liveBoundary = sequence;
      run.livePrefix.clear();
    }
    // 原始事件和持久化快照仍只保留最近 N 条；未提交的展示前缀按段合并。
    while (run.events.length > eventHistoryLimit) {
      final evicted = run.events.removeFirst();
      if (evicted.sequence > run.liveBoundary) run.keepLivePart(evicted);
    }
  }

  void registerResult(AssistantSubAgentResult result) {
    final _SubAgentRun? run = _runs[result.id];
    if (run == null || run.result != null) return;
    final cancelled = result.cancelled || run.cancellation.isCancelled;
    run.currentTool = null;
    run.result = AssistantSubAgentResult(
      id: result.id,
      text: result.text,
      toolCalls: run.toolCalls,
      cancelled: cancelled,
      error: result.error,
      stopReason: result.stopReason,
      history: run.history.isEmpty
          ? result.history
          : List<AssistantMessage>.of(run.history),
    );
    run.finishedAtMs = DateTime.now().millisecondsSinceEpoch;
    run.awaitingParent = false;
    run.lastEventAtMs = run.finishedAtMs!;
    final String kind = cancelled
        ? 'cancelled'
        : result.error == null
        ? 'completed'
        : 'error';
    run.lastEvent = kind;
    _appendEvent(
      run,
      kind,
      error: result.error,
      text: result.text.isEmpty ? '' : result.text,
    );
    for (final _SubAgentMessage message in run.messages) {
      if (message.state == 'pending') message.state = 'undelivered';
    }
    _notify(result.id);
  }

  void recordEvent(String id, AssistantRunEvent event) {
    final _SubAgentRun? run = _runs[id];
    if (run == null || run.result != null) return;
    final bool hasToolCall =
        event.toolCallId.isNotEmpty && event.toolName.isNotEmpty;
    if (hasToolCall && run.countedToolCalls.add(event.toolCallId)) {
      run.toolCalls++;
    }
    final String kind = event.error != null
        ? 'error'
        : event.cancelled
        ? 'cancelled'
        : event.textReplacement != null
        ? 'replace'
        : event.toolStatus.isNotEmpty
        ? 'tool'
        : event.reasoning.isNotEmpty
        ? 'reasoning'
        : event.text.isNotEmpty
        ? 'response'
        : 'usage';
    final summaryChanged =
        hasToolCall ||
        run.lastEvent != kind ||
        (kind != 'response' && kind != 'reasoning' && kind != 'usage');
    run.lastEvent = kind;
    run.lastEventAtMs = DateTime.now().millisecondsSinceEpoch;
    final bool toolFinished =
        event.toolResult.isNotEmpty ||
        AssistantActivity.isTerminalStatus(event.toolStatus);
    if (hasToolCall) run.evidence.observe(event, finished: toolFinished);
    if (hasToolCall && !toolFinished) {
      // 一次工具的完整投影保留在事件里：面板据 toolCallId 稳定识别同一张卡，
      // 参数与结果和落库后的工具步骤完全一致。
      run.currentTool = AssistantSubAgentEvent(
        sequence: 0,
        atMs: run.lastEventAtMs,
        kind: 'tool_start',
        toolName: event.toolName,
        toolCallId: event.toolCallId,
        parentToolCallId: event.parentToolCallId,
        toolArguments: event.toolArguments,
        toolResult: event.toolResult,
        toolStatus: event.toolStatus,
        elapsedMs: event.elapsedMs,
      );
      _appendEvent(
        run,
        'tool_start',
        toolName: event.toolName,
        toolCallId: event.toolCallId,
        parentToolCallId: event.parentToolCallId,
        toolArguments: event.toolArguments,
        toolResult: event.toolResult,
        toolStatus: event.toolStatus,
        elapsedMs: event.elapsedMs,
      );
    } else if (hasToolCall &&
        toolFinished &&
        run.currentTool?.toolCallId == event.toolCallId) {
      run.currentTool = null;
    }
    _appendEvent(
      run,
      kind,
      text: event.reasoning.isNotEmpty ? event.reasoning : event.text,
      textReplacement: event.textReplacement,
      toolName: event.toolName,
      toolCallId: event.toolCallId,
      parentToolCallId: event.parentToolCallId,
      toolArguments: event.toolArguments,
      toolResult: event.toolResult,
      toolStatus: event.toolStatus,
      elapsedMs: event.elapsedMs,
      error: event.error,
    );
    _notify(id, summary: summaryChanged);
  }

  void recordMessage(String id, AssistantMessage message) {
    final _SubAgentRun? run = _runs[id];
    if (run == null || run.result != null) return;
    run.history.add(message);
    run.historySnapshot = null;
    if (message.role == AssistantRole.assistant) {
      _appendEvent(run, 'assistant_committed');
    }
    _notify(id);
  }

  /// 标记/清除「已向会话根发消息，等根表态」的状态。
  ///
  /// 根收到消息后，等待报告的调用方即可继续。
  void markAwaitingParent(String id, {bool value = true}) {
    final _SubAgentRun? run = _runs[id];
    if (run == null || run.result != null || run.awaitingParent == value) {
      return;
    }
    run.awaitingParent = value;
    _notify(id);
  }

  /// 同一段历史共用不可变快照，只有追加消息才需要重新复制。
  List<AssistantMessage> history(String id) {
    final _SubAgentRun? run = _runs[id];
    if (run == null) return const <AssistantMessage>[];
    return run.historySnapshot ??= List<AssistantMessage>.unmodifiable(
      run.history,
    );
  }

  Map<String, dynamic> snapshot(String id) {
    final _SubAgentRun run = _runs[id]!;
    return <String, dynamic>{
      ...activity(id),
      'task': run.task,
      'name': run.name,
      'allowedTools': run.allowedTools.toList(),
      'write_scopes': run.writeScopes.toList(),
      ...run.evidence.info(),
      'attachments': run.deliverables.toList(),
      'remaining_issues': run.issues.toList(),
      'archives': [for (final value in run.archives.values) value.toJson()],
      'history': run.history.map(_snapshotMessage).toList(),
      'historyStart': run.historyStart,
      'resultText': run.result?.text,
      'events': run.events.map(_snapshotEvent).toList(),
    };
  }

  void restore(String id, Map<String, dynamic> data) {
    if (_runs.containsKey(id)) return;
    final _SubAgentRun run =
        _SubAgentRun(
            data['conversationId'] as String? ?? '',
            data['turnId'] as String? ?? '',
            AssistantRunCancellation(),
            data['kind'] == 'team'
                ? AssistantSubAgentKind.team
                : AssistantSubAgentKind.subAgent,
          )
          ..runId = data['run_id'] as String?
          ..parentId = data['parentId'] as String? ?? ''
          ..depth = data['depth'] as int? ?? 0
          ..writeScopes = (data['write_scopes'] as List? ?? const [])
              .whereType<String>()
              .toList()
          ..deliverables.addAll(
            (data['attachments'] as List? ?? const []).cast<String>(),
          )
          ..issues.addAll(
            (data['remaining_issues'] as List? ?? const []).cast<String>(),
          )
          ..evidence = _RunEvidence.restore(data)
          ..name = data['name'] as String? ?? ''
          ..agentName = data['agentName'] as String? ?? ''
          ..task = data['task'] as String? ?? ''
          ..startedAtMs = (data['startedAtMs'] as num?)?.toInt() ?? 0
          ..finishedAtMs = (data['finishedAtMs'] as num?)?.toInt()
          ..toolCalls = (data['toolCalls'] as num?)?.toInt() ?? 0
          ..conversations = (data['conversations'] as num?)?.toInt() ?? 0
          ..allowedTools = (data['allowedTools'] as List? ?? const [])
              .whereType<String>()
              .toSet()
          ..lastEvent = data['lastEvent'] as String? ?? 'completed'
          ..lastEventAtMs = (data['lastEventAtMs'] as num?)?.toInt() ?? 0
          ..read = data['unread'] == false;
    run.finishedAtMs ??= run.lastEventAtMs > 0
        ? run.lastEventAtMs
        : run.startedAtMs;
    for (final dynamic message in data['history'] as List? ?? const []) {
      run.history.add(
        AssistantMessage.fromJson(Map<String, dynamic>.from(message as Map)),
      );
    }
    for (final dynamic raw in data['events'] as List? ?? const []) {
      final Map<dynamic, dynamic> event = raw as Map;
      run.events.add(
        AssistantSubAgentEvent(
          sequence: (event['sequence'] as num).toInt(),
          atMs: (event['atMs'] as num).toInt(),
          kind: event['kind'] as String,
          text: event['text'] as String? ?? '',
          textReplacement: event['textReplacement'] as String?,
          toolName: event['toolName'] as String? ?? '',
          toolCallId: event['toolCallId'] as String? ?? '',
          parentToolCallId: event['parentToolCallId'] as String? ?? '',
          toolArguments: event['toolArguments'] as String? ?? '',
          toolResult: event['toolResult'] as String? ?? '',
          toolStatus: event['toolStatus'] as String? ?? '',
          elapsedMs: (event['elapsedMs'] as num?)?.toInt() ?? 0,
          error: event['error'] as String?,
        ),
      );
    }
    run.eventSequence = run.events.isEmpty ? -1 : run.events.last.sequence;
    run.historyStart = (data['historyStart'] as int? ?? 0).clamp(
      0,
      run.history.length,
    );
    for (final raw in data['archives'] as List? ?? const []) {
      final archive = _ArchivedRun.fromJson(raw as Map<String, dynamic>);
      run.archives[archive.runId] = archive;
    }
    final runIds = [...run.archives.keys, ?run.runId];
    if (runIds.any(_agentByRun.containsKey)) throw StateError('运行 ID 已被占用。');
    if (data['finished'] == false || data['status'] == 'interrupted') {
      run.interrupt(id);
    } else {
      run.result = AssistantSubAgentResult(
        id: id,
        text: data['resultText'] as String? ?? data['text'] as String? ?? '',
        toolCalls: run.toolCalls,
        cancelled: data['cancelled'] == true,
        error: data['error'] as String?,
        stopReason: data['stopReason'] as String? ?? '',
        history: List<AssistantMessage>.of(run.history),
      );
    }
    _runs[id] = run;
    for (final runId in runIds) {
      _agentByRun[runId] = id;
    }
    _claims[parentOf(id)]?.remove(run.displayName);
    _notify(id);
  }

  void recordModelRequest(String id) {
    final _SubAgentRun? run = _runs[id];
    if (run == null || run.result != null) return;
    run.conversations++;
    run.lastEvent = 'request';
    run.lastEventAtMs = DateTime.now().millisecondsSinceEpoch;
    _appendEvent(run, 'request');
    _notify(id);
  }

  /// 追加一条消息；[images] 与文本同属一条 user 消息，用于跨代理传图。
  void sendMessage(
    String id,
    String message, {
    List<AssistantImage> images = const <AssistantImage>[],
  }) {
    final _SubAgentRun? run = _runs[id];
    if (run == null) throw StateError('子代理不存在。');
    run.messages.add(
      _SubAgentMessage(
        message,
        run.result == null ? 'pending' : 'undelivered',
        images,
      ),
    );
    _notify(id);
  }

  List<String> messages(String id) => <String>[
    for (final _SubAgentMessage message
        in _runs[id]?.messages ?? <_SubAgentMessage>[])
      message.text,
  ];
  List<int> pendingMessageIds(String id) {
    final List<_SubAgentMessage> messages =
        _runs[id]?.messages ?? <_SubAgentMessage>[];
    return <int>[
      for (var i = 0; i < messages.length; i++)
        if (messages[i].state == 'pending') i,
    ];
  }

  /// 追加消息的完整内容（文本 + 图片）；图片在注入时与文本合成一条 user 消息。
  AssistantMessage messageContentAt(String id, int index) {
    final _SubAgentMessage message = _runs[id]!.messages[index];
    return AssistantMessage(
      role: AssistantRole.user,
      content: message.text,
      images: message.images,
      createdMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  void markDelivered(String id, Iterable<int> indices) {
    final _SubAgentRun? run = _runs[id];
    if (run == null) return;
    for (final int index in indices) {
      if (index >= 0 &&
          index < run.messages.length &&
          run.messages[index].state == 'pending') {
        run.messages[index].state = 'delivered';
      }
    }
    _notify(id);
  }

  void cancel(String id) {
    final run = _runs[id];
    if (run != null && run.result == null) run.cancellation.cancel();
  }

  void markRead(String id) {
    final _SubAgentRun? run = _runs[id];
    if (run != null) run.read = true;
  }

  List<String> unread({String? conversationId, String? turnId}) =>
      idsFor(conversationId: conversationId, turnId: turnId)
          .where((String id) => _runs[id]!.result != null && !_runs[id]!.read)
          .toList();

  /// 移除某会话名下的全部运行记录（删除会话时调用）。
  ///
  /// 在途运行先取消再移除，避免删除会话后仍有后台任务在写记录。
  void removeConversation(String conversationId) {
    _spaces.remove(conversationId);
    _claims.remove(rootIdFor(conversationId));
    _agentByRun.removeWhere(
      (_, id) => _runs[id]?.conversationId == conversationId,
    );
    final List<String> removed = <String>[];
    for (final MapEntry<String, _SubAgentRun> entry in _runs.entries.toList()) {
      if (entry.value.conversationId != conversationId) continue;
      try {
        entry.value.cancellation.cancel();
      } on Object {
        // 运行已结束。
      }
      _claims.remove(entry.key);
      _runs.remove(entry.key);
      removed.add(entry.key);
    }
    for (final String id in removed) {
      _notify(id);
    }
  }

  /// 任意运行状态变化的广播流；面板据此刷新，避免周期轮询。
  ///
  /// 只发信号不带快照，消费者各自按需读取 activity()/events()；
  /// 事件推送很密集，订阅方需自行节流（例如仅在帧回调里 setState）。
  Stream<String> get changes => _changes.stream;

  final StreamController<String> _changes =
      StreamController<String>.broadcast();

  /// 任务树和状态栏只关注阶段、工具与收件状态，同一阶段的正文增量由详情消费。
  final _summaries = StreamController<String>.broadcast();
  Stream<String> get summaryChanges => _summaries.stream;

  String? conversationOf(String id) => _runs[id]?.conversationId;

  void dispose() {
    if (!_changes.isClosed) _changes.close();
    if (!_summaries.isClosed) _summaries.close();
  }

  void _notify(String id, {bool summary = true}) {
    if (!_changes.isClosed && _changes.hasListener) _changes.add(id);
    if (summary && !_summaries.isClosed && _summaries.hasListener) {
      _summaries.add(id);
    }
  }

  Map<String, dynamic> activity(
    String id, {
    int textLimit = activityTextLimit,
  }) {
    final _SubAgentRun? run = _runs[id];
    if (run == null) return <String, dynamic>{'id': id, 'exists': false};
    final Map<String, int> delivery = <String, int>{
      'pending': 0,
      'delivered': 0,
      'undelivered': 0,
    };
    for (final _SubAgentMessage message in run.messages) {
      delivery[message.state] = delivery[message.state]! + 1;
    }
    final text = run.result?.text ?? '';
    final length = text.runes.length;
    final truncated = textLimit > 0 && length > textLimit;
    return {
      ...status(id),
      'taskPreview': _preview(run.task, activityTaskPreviewLength),
      'message_delivery': delivery,
      'messageDelivery': delivery,
      'text': truncated
          ? String.fromCharCodes(text.runes.take(textLimit))
          : text,
      'textTruncated': truncated,
      'totalCharacters': length,
    };
  }

  /// 供列表、流式详情和等待条件读取，避免逐帧遍历完整任务、结果和消息队列。
  Map<String, dynamic> status(String id) {
    final run = _runs[id];
    if (run == null) return {'id': id, 'exists': false};
    return <String, dynamic>{
      'id': id,
      'kind': run.kind.wireName,
      'run_id': run.runId,
      'status': run.status,
      'name': run.displayName,
      'agentName': run.agentName,
      'path': pathOf(id),
      'parentId': parentOf(id),
      'depth': run.depth,
      'conversationId': run.conversationId,
      'turnId': run.turnId,
      'startedAtMs': run.startedAtMs,
      'finishedAtMs': run.finishedAtMs,
      'elapsedMs':
          (run.finishedAtMs ?? DateTime.now().millisecondsSinceEpoch) -
          run.startedAtMs,
      'finished': run.result != null,
      'toolCalls': run.toolCalls,
      'conversations': run.conversations,
      'lastEvent': run.lastEvent,
      'lastEventAtMs': run.lastEventAtMs,
      // 本轮运行在历史里的起点：面板据此把本轮已提交的步骤并回流式时间线。
      'historyStart': run.historyStart,
      'eventSequence': run.eventSequence,
      'currentTool': run.currentTool?.toolName ?? '',
      'cancelled': run.result?.cancelled ?? false,
      'error': run.result?.error,
      'stopReason': run.result?.stopReason ?? '',
      'unread': run.result != null && !run.read,
      // 本次运行是否送过消息给会话根：根代理据此知道它在等自己表态。
      'awaitingParent': run.awaitingParent,
    };
  }

  /// 按字符（rune）截断，超出时补省略号；[limit] 为 0 表示不截断。
  static String _preview(String text, int limit) {
    if (limit <= 0) return text;
    final List<int> runes = text.runes.take(limit + 1).toList();
    if (runes.length <= limit) return text;
    return '${String.fromCharCodes(runes.take(limit))}…';
  }
}

class _ArchivedRun {
  _ArchivedRun(this._info, this.text, this.start, this.end);

  factory _ArchivedRun.fromJson(Map<String, dynamic> data) => _ArchivedRun(
    data['info'] as Map<String, dynamic>,
    data['text'] as String,
    data['start'] as int,
    data['end'] as int,
  );

  final Map<String, dynamic> _info;
  final String text;
  final int start, end;
  String get runId => _info['run_id'] as String;

  Map<String, dynamic> info() => {
    ..._info,
    'write_scopes': List<String>.from(_info['write_scopes'] as List),
    'attachments': List<String>.from(_info['attachments'] as List),
    'remaining_issues': List<String>.from(_info['remaining_issues'] as List),
    'changed_files': List<String>.from(_info['changed_files'] as List),
    'verification': [
      for (final item in _info['verification'] as List)
        Map<String, dynamic>.from(item as Map),
    ],
  };

  Map<String, dynamic> toJson() => {
    'info': info(),
    'text': text,
    'start': start,
    'end': end,
  };
}

class _SubAgentRun {
  _SubAgentRun(this.conversationId, this.turnId, this.cancellation, this.kind);
  String conversationId, turnId;
  String? runId;
  final Map<String, _ArchivedRun> archives = {};
  List<String> writeScopes = const [];
  final deliverables = <String>{};
  final issues = <String>{};
  _RunEvidence evidence = _RunEvidence();
  bool interrupted = false;

  String get displayName => name.isEmpty ? agentName : name;

  String get status {
    if (runId == null) return 'idle';
    if (interrupted) return 'interrupted';
    if (result == null) {
      if (cancellation.isCancelled) return 'cancelling';
      return lastEvent == 'started' ? 'queued' : 'running';
    }
    if (result!.cancelled) return 'cancelled';
    return result!.error == null ? 'succeeded' : 'failed';
  }

  void interrupt(String id) {
    interrupted = true;
    awaitingParent = false;
    currentTool = null;
    lastEvent = 'interrupted';
    finishedAtMs ??= DateTime.now().millisecondsSinceEpoch;
    lastEventAtMs = finishedAtMs!;
    result = AssistantSubAgentResult(
      id: id,
      text: '',
      toolCalls: toolCalls,
      cancelled: false,
      error: '运行已中断。',
      history: List.of(history),
    );
    for (final message in messages) {
      if (message.state == 'pending') message.state = 'undelivered';
    }
  }

  /// 本次子任务的原始任务文本，用于派发侧去重。
  String task = '';
  String forkFrom = '';
  String name = '';

  /// 子代理树里的名字段；团队成员也可能用它，与显示名 [name] 互不影响。
  String agentName = '';

  /// 本次运行已向会话根发过消息：根需要就它表态，等待方可据此返回。
  bool awaitingParent = false;

  /// 创建者：会话根锚点或直接派发它的子代理。
  String parentId = '';

  /// 从根算起的委派深度，根为 0。
  int depth = 0;
  final List<AssistantMessage> history = <AssistantMessage>[];
  List<AssistantMessage>? historySnapshot;

  /// 本次运行开始时 [history] 已有的条数。
  ///
  /// 之后追加进去的消息属于本轮运行：只读运行详情把它们接回流式气泡的
  /// 同一条时间线，上一轮已提交的步骤仍作为历史条目展示。
  int historyStart = 0;

  /// 本次运行的可用工具集合，去重时与任务文本一起比较。
  Set<String> allowedTools = <String>{};
  List<String> attachmentIds = <String>[];
  AssistantRunCancellation cancellation;
  final AssistantSubAgentKind kind;
  int startedAtMs = DateTime.now().millisecondsSinceEpoch;
  final List<_SubAgentMessage> messages = <_SubAgentMessage>[];
  AssistantSubAgentResult? result;
  int? finishedAtMs;
  int lastEventAtMs = 0, toolCalls = 0, conversations = 0, eventSequence = -1;
  final events = ListQueue<AssistantSubAgentEvent>();
  AssistantSubAgentEvent? currentTool;
  final Set<String> countedToolCalls = <String>{};
  String lastEvent = 'started';
  bool read = false;

  int liveBoundary = -1;
  final List<_LivePart> livePrefix = [];

  void keepLivePart(AssistantSubAgentEvent event) {
    switch (event.kind) {
      case 'reasoning':
      case 'response':
        if (livePrefix.isNotEmpty && livePrefix.last.first.kind == event.kind) {
          livePrefix.last.text!.write(event.text);
        } else {
          livePrefix.add(_LivePart(event, StringBuffer(event.text)));
        }
      case 'replace':
      case 'tool_start':
      case 'tool':
        livePrefix.add(_LivePart(event, null));
    }
  }
}

/// 被挤出事件窗口的一个连续文本段或独立动作，仅在需要重放时拼接文本。
class _LivePart {
  _LivePart(this.first, this.text);
  final AssistantSubAgentEvent first;
  final StringBuffer? text;

  AssistantSubAgentEvent snapshot() => text == null
      ? first
      : AssistantSubAgentEvent(
          sequence: first.sequence,
          atMs: first.atMs,
          kind: first.kind,
          text: text.toString(),
        );
}

class _SubAgentMessage {
  _SubAgentMessage(
    this.text,
    this.state, [
    this.images = const <AssistantImage>[],
  ]);
  final String text;

  /// 追加消息附带的图片；与文本合成同一条 user 消息送达。
  final List<AssistantImage> images;
  String state;
}
