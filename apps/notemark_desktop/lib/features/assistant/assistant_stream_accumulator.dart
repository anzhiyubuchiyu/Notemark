import 'package:notemark_ai/notemark_ai.dart';

import 'assistant_message_view.dart';

/// 运行中时间线的聚合器：把增量事件按发生顺序并成时间线条目。
///
/// 主对话的 [AssistantTurnRunner] 与子代理只读详情共用这一份实现：前者喂网关
/// 增量（正文、思考、工具活动）与运行中到达的会话消息，后者喂子代理注册表的
/// 运行事件。两条路径因此得到同一套合并规则——思考与正文各自并入相邻同类
/// 片段、工具卡按身份更新、重试回退保留分析步骤、插入消息按身份去重。
class AssistantTimelineAccumulator {
  final List<AssistantTimelineEntry> _entries = <AssistantTimelineEntry>[];
  final Map<String, int> _toolIndex = {};

  /// 工具增量定位最近一次调用。只有删除条目导致下标移动时才重建索引。
  void _reindexTools() {
    _toolIndex.clear();
    for (int i = 0; i < _entries.length; i++) {
      final activity = _entries[i].activity;
      if (activity != null) _toolIndex[activity.toolCallId] = i;
    }
  }

  // 同类增量先合并，在读取快照或切换条目时才复制已有的长文本。
  final StringBuffer _pending = StringBuffer();
  Set<String>? _insertedIdentities = const <String>{};

  /// 已由历史接手的工具调用标识：这些卡在历史里渲染，流尾不再重复画。
  ///
  /// 主对话与子代理详情都通过 [markCommittedTools] 写入同一份扣减集合，取值来自
  /// 同一个 [assistantCommittedToolIds]，同一张工具卡在两条路径上取舍一致。
  Set<String> _committedToolIds = const <String>{};

  /// 当前时间线条目，按发生顺序排列。
  List<AssistantTimelineEntry> get entries {
    _flushPending();
    return List<AssistantTimelineEntry>.of(_entries);
  }

  bool get isEmpty => _entries.isEmpty;

  /// 清空当前流：新一轮开始或上一条助手消息已提交时调用。
  void clear() {
    _pending.clear();
    _entries.clear();
    _toolIndex.clear();
    _insertedIdentities = const <String>{};
  }

  void _flushPending() {
    if (_pending.isEmpty) return;
    final AssistantTimelineEntry last = _entries.last;
    _entries.last = last.isThinking
        ? AssistantTimelineEntry.thinking('${last.reasoning}$_pending')
        : AssistantTimelineEntry.text('${last.text}$_pending');
    _pending.clear();
  }

  /// 追加思考增量：并入最后一段思考，保持正文与工具的先后位置。
  void appendThinking(String delta) {
    if (delta.isEmpty) return;
    if (_entries.isNotEmpty && _entries.last.isThinking) {
      _pending.write(delta);
      return;
    }
    _flushPending();
    _entries.add(AssistantTimelineEntry.thinking(delta));
  }

  /// 追加正文增量：并入最后一段正文，保持工具卡之间的时间位置。
  ///
  /// 只有最后一条本身就是正文时才并入：跟在思考、工具或插入消息后面的正文必须
  /// 另起一段，否则会把前一条覆盖掉。
  void appendText(String delta) {
    if (delta.isEmpty) return;
    if (_entries.isNotEmpty &&
        _entries.last.kind == AssistantTimelineEntryKind.text) {
      _pending.write(delta);
      return;
    }
    _flushPending();
    _entries.add(AssistantTimelineEntry.text(delta));
  }

  /// Pi 重试传入本轮已提交的正文前缀。只从尾部扣掉失败尝试的正文，
  /// 不能把前缀拼到末尾，否则中间的工具卡和分析分界都会丢失。
  void replaceText(String text) {
    _flushPending();
    final String current = _entries.map((entry) => entry.text).join();
    if (!current.startsWith(text)) {
      // 非前缀是整体改写，不沿用原正文及其工具布局。
      _entries.removeWhere((entry) => !entry.isThinking && !entry.isInsert);
      _toolIndex.clear();
      appendText(text);
      return;
    }
    int drop = current.length - text.length;
    final before = _entries.length;
    for (int i = _entries.length - 1; i >= 0 && drop > 0; i--) {
      final String part = _entries[i].text;
      if (part.isEmpty) continue;
      if (drop < part.length) {
        _entries[i] = AssistantTimelineEntry.text(
          part.substring(0, part.length - drop),
        );
        break;
      }
      drop -= part.length;
      _entries.removeAt(i);
    }
    if (_entries.length != before) _reindexTools();
  }

  /// 按工具调用标识更新一张工具卡：首次出现时追加到当前时间点。
  void upsertTool(
    AssistantActivity activity, {
    required bool running,
    List<AssistantImage> images = const [],
  }) {
    _flushPending();
    final AssistantTimelineEntry entry = AssistantTimelineEntry.tool(
      activity,
      running: running,
      images: images,
    );
    final int index = _toolIndex[activity.toolCallId] ?? -1;
    if (index >= 0 && (!running || _entries[index].running)) {
      _entries[index] = entry;
      return;
    }
    _toolIndex[activity.toolCallId] = _entries.length;
    _entries.add(entry);
  }

  /// 追加一张正在调用的工具卡。
  ///
  /// 只带工具名的来源（子代理注册表事件不带调用标识）走这里：卡片身份由
  /// [toolCallId] 给出，缺省时按当前条目序号生成，仍能在同一次调用内更新。
  void startTool(String name, {String status = '', String toolCallId = ''}) {
    if (name.isEmpty) return;
    _flushPending();
    final id = toolCallId.isEmpty ? 'tool-${_entries.length}' : toolCallId;
    _toolIndex[id] = _entries.length;
    _entries.add(
      AssistantTimelineEntry.tool(
        AssistantActivity(
          toolName: name,
          toolCallId: id,
          status: status.isEmpty ? '正在调用工具' : status,
        ),
        running: true,
      ),
    );
  }

  /// 标记仍在调用的工具卡已完成；同名调用优先，找不到时回退到最近一张。
  void finishTool(String status, {String name = '', String toolCallId = ''}) {
    int target = -1;
    for (int index = _entries.length - 1; index >= 0; index--) {
      final AssistantTimelineEntry entry = _entries[index];
      final AssistantActivity? activity = entry.activity;
      if (activity == null || !entry.running) continue;
      final bool matched = toolCallId.isNotEmpty
          ? activity.toolCallId == toolCallId
          : name.isEmpty || activity.toolName == name;
      if (matched) {
        target = index;
        break;
      }
      if (target < 0) target = index;
    }
    if (target < 0) return;
    final AssistantTimelineEntry entry = _entries[target];
    _entries[target] = AssistantTimelineEntry.tool(
      entry.activity!.copyWith(status: status.isEmpty ? '工具完成' : status),
      running: false,
    );
  }

  /// 记下一条本轮运行中到达的会话消息：引导、代理消息与提问回答都走这里。
  ///
  /// 它作为时间线里的一个真实条目插在当前时刻，把前后两段输出分开，位置就是
  /// 消息到达的时刻。同一条消息重复到达（回显重放、恢复后重喂）按身份去重；
  /// 带 `steerPendingId` 的引导回显替换掉同一条待发送占位。
  void recordInsert(AssistantMessage message) {
    _flushPending();
    _insertedIdentities = null;
    final Object? pendingId = message.providerMetadata['steerPendingId'];
    if (pendingId is String && pendingId.isNotEmpty) {
      final before = _entries.length;
      _entries.removeWhere(
        (AssistantTimelineEntry entry) =>
            entry.isInsert &&
            entry.message?.providerMetadata['steerPendingId'] == pendingId,
      );
      if (_entries.length != before) _reindexTools();
    }
    // 同一条消息重复到达时原地更新：位置仍是它第一次到达的时刻，不会被挪到末尾。
    final String identity = assistantMessageIdentity(message);
    final int existing = _entries.indexWhere(
      (AssistantTimelineEntry entry) =>
          entry.isInsert &&
          entry.message != null &&
          assistantMessageIdentity(entry.message!) == identity,
    );
    final AssistantTimelineEntry entry = AssistantTimelineEntry.insert(message);
    if (existing >= 0) {
      _entries[existing] = entry;
      return;
    }
    _entries.add(entry);
  }

  /// 丢弃时间线里的插入消息条目；返回是否真的移除了条目。
  ///
  /// 宿主重新接管一轮运行时会先从会话历史重建消息区：历史里已经有同一条消息，
  /// 流式气泡再画一次就重复了。
  bool clearInserts() {
    final int before = _entries.length;
    _entries.removeWhere((AssistantTimelineEntry entry) => entry.isInsert);
    if (_entries.length != before) _reindexTools();
    _insertedIdentities = const <String>{};
    return _entries.length != before;
  }

  /// 时间线里已插入消息的身份集合：装配层据此跳过历史里的同一条消息。
  Set<String> get insertedIdentities =>
      _insertedIdentities ??= Set<String>.unmodifiable(
        _entries
            .where((entry) => entry.isInsert)
            .map((entry) => assistantMessageIdentity(entry.message!)),
      );

  /// 写入已由历史接手的工具调用标识，后续快照据此扣减流尾工具卡。
  void markCommittedTools(Set<String> toolIds) {
    _committedToolIds = toolIds;
  }

  /// 生成界面快照。
  ///
  /// [committedTools] 是按工具名计数的扣减集，只给不带调用标识的事件源使用；
  /// 带调用标识的来源统一走 [markCommittedTools]，两条路径的扣减口径因此同源。
  AssistantStreamSnapshot snapshot({
    String status = '',
    bool retrying = false,
    Map<String, int> committedTools = const <String, int>{},
  }) {
    _flushPending();
    final Map<String, int> remaining = <String, int>{...committedTools};
    final List<AssistantTimelineEntry> entries = <AssistantTimelineEntry>[];
    for (final AssistantTimelineEntry entry in _entries) {
      // 插入条目按到达时刻原样保留：它的正文在 message 里，text 字段为空。
      if (entry.isInsert) {
        entries.add(entry);
        continue;
      }
      if (entry.isThinking) {
        if (entry.reasoning.trim().isNotEmpty) entries.add(entry);
        continue;
      }
      if (!entry.isTool) {
        if (entry.text.trim().isNotEmpty) entries.add(entry);
        continue;
      }
      final String id = entry.activity?.toolCallId ?? '';
      if (id.isNotEmpty && _committedToolIds.contains(id)) continue;
      final String name = entry.activity?.toolName ?? '';
      final int covered = remaining[name] ?? 0;
      if (covered > 0) {
        remaining[name] = covered - 1;
        continue;
      }
      entries.add(entry);
    }
    return AssistantStreamSnapshot(
      entries: entries,
      insertedIdentities: insertedIdentities,
      status: status,
      retrying: retrying,
    );
  }
}

/// 指定轮次范围内最近一条已提交助手消息携带的工具调用标识。
///
/// 仅抵扣本轮已有的工具卡，不能用上次唤醒的历史抵扣本次调用。
Set<String> assistantCommittedToolIds(
  List<AssistantMessage> history, {
  int roundStart = 0,
}) {
  for (int index = history.length - 1; index >= roundStart; index--) {
    final AssistantMessage message = history[index];
    if (message.role != AssistantRole.assistant) continue;
    return <String>{
      for (final AssistantToolCall call in message.toolCalls) call.id,
    };
  }
  return const <String>{};
}
