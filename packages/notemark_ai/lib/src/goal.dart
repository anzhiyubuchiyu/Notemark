/// 目标状态。
///
/// `blocked` 与 `abandoned` 是不同终态：前者可恢复，后者不再推进。
enum AssistantGoalStatus {
  active('active'),
  paused('paused'),
  blocked('blocked'),
  completed('completed'),
  abandoned('abandoned');

  const AssistantGoalStatus(this.wireName);

  final String wireName;

  static AssistantGoalStatus fromWire(String? value) {
    for (final AssistantGoalStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantGoalStatus.active;
  }
}

/// 目标自动续轮的授权状态。
///
/// [AssistantGoal.status] 表达目标是否仍在进行，本枚举表达是否允许自动开
/// 下一轮；两者是独立事实。暂停自动续轮不会把目标当作完成或放弃。
enum AssistantGoalActivation {
  armed('armed'),
  disarmed('disarmed');

  const AssistantGoalActivation(this.wireName);

  final String wireName;

  static AssistantGoalActivation fromWire(String? value) {
    for (final AssistantGoalActivation activation in values) {
      if (activation.wireName == value) return activation;
    }
    return AssistantGoalActivation.armed;
  }
}

/// 目标。
class AssistantGoal {
  const AssistantGoal({
    required this.id,
    required this.title,
    required this.description,
    required this.createdMs,
    required this.updatedMs,
    this.status = AssistantGoalStatus.active,
    this.activation = AssistantGoalActivation.armed,
    this.revision = 1,
    this.roundsStarted = 0,
    this.maxGoalRounds = 8,
    this.blockedReason = '',
  });

  final String id;
  final String title;
  final String description;
  final int createdMs;
  final int updatedMs;
  final AssistantGoalStatus status;

  /// 是否允许自动开出下一轮；与 [status] 相互独立。
  final AssistantGoalActivation activation;

  /// 目标的乐观并发版本号：`update_goal` 用它做 CAS 前置条件。
  ///
  /// 每次成功写入加一；缺失时按 1 处理，让迁移前写入的旧记录也能被读到。
  final int revision;

  /// 已投入的自动续跑轮次；达到上限后停止推进，等用户决定。
  final int roundsStarted;

  /// 允许的自动续跑轮次上限。
  final int maxGoalRounds;

  /// 阻塞原因；仅在 [status] 为 blocked 时非空。
  final String blockedReason;

  bool get isActive => status == AssistantGoalStatus.active;

  bool get isArmed => activation == AssistantGoalActivation.armed;

  bool get isTerminal =>
      status == AssistantGoalStatus.completed ||
      status == AssistantGoalStatus.abandoned;

  /// 面向模型的完成目标描述。
  ///
  /// 目标只有一个 objective 字段；历史记录可能把它落在 title 或 description，
  /// 这里按「title 优先、description 兜底」归一。
  String get objective => title.isNotEmpty ? title : description;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'description': description,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
    'status': status.wireName,
    'activation': activation.wireName,
    'revision': revision,
    'roundsStarted': roundsStarted,
    'maxGoalRounds': maxGoalRounds,
    if (blockedReason.isNotEmpty) 'blockedReason': blockedReason,
  };

  factory AssistantGoal.fromJson(Map<String, dynamic> json) => AssistantGoal(
    id: (json['id'] as String?) ?? '',
    title: (json['title'] as String?) ?? '',
    description: (json['description'] as String?) ?? '',
    createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
    updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
    status: AssistantGoalStatus.fromWire(json['status'] as String?),
    activation: AssistantGoalActivation.fromWire(json['activation'] as String?),
    revision: (json['revision'] as num?)?.toInt() ?? 1,
    roundsStarted: (json['roundsStarted'] as num?)?.toInt() ?? 0,
    maxGoalRounds: (json['maxGoalRounds'] as num?)?.toInt() ?? 8,
    blockedReason: (json['blockedReason'] as String?) ?? '',
  );

  AssistantGoal copyWith({
    String? title,
    String? description,
    int? updatedMs,
    AssistantGoalStatus? status,
    AssistantGoalActivation? activation,
    int? revision,
    int? roundsStarted,
    int? maxGoalRounds,
    String? blockedReason,
  }) => AssistantGoal(
    id: id,
    title: title ?? this.title,
    description: description ?? this.description,
    createdMs: createdMs,
    updatedMs: updatedMs ?? this.updatedMs,
    status: status ?? this.status,
    activation: activation ?? this.activation,
    revision: revision ?? this.revision,
    roundsStarted: roundsStarted ?? this.roundsStarted,
    maxGoalRounds: maxGoalRounds ?? this.maxGoalRounds,
    blockedReason: blockedReason ?? this.blockedReason,
  );
}

/// 工作清单条目的状态。
///
/// 线上的取值与 `worklist_write` 一致（`pending`/`in_progress`/`completed`）；
/// 内存里的 [wireName] 保持驼峰，方便界面与测试继续用枚举成员判断。
enum AssistantWorkStatus {
  pending('pending', 'pending'),
  inProgress('inProgress', 'in_progress'),
  completed('completed', 'completed');

  const AssistantWorkStatus(this.wireName, this.toolWireName);

  final String wireName;

  /// `worklist_write` 参数里的状态取值。
  final String toolWireName;

  static AssistantWorkStatus fromWire(String? value) {
    for (final AssistantWorkStatus status in values) {
      if (status.wireName == value || status.toolWireName == value) {
        return status;
      }
    }
    return AssistantWorkStatus.pending;
  }
}

/// 工作清单条目。
class AssistantWorkItem {
  const AssistantWorkItem({
    required this.title,
    this.status = AssistantWorkStatus.pending,
    this.id = '',
  });

  final String id;
  final String title;
  final AssistantWorkStatus status;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (id.isNotEmpty) 'id': id,
    'title': title,
    'status': status.wireName,
  };

  /// 解析一条工作清单：同时接受内部字段 `title`/`status` 与
  /// `worklist_write` 的 `content`/`status`（`in_progress`）两种形状。
  factory AssistantWorkItem.fromJson(Map<String, dynamic> json) =>
      AssistantWorkItem(
        id: (json['id'] as String?) ?? '',
        title: (json['title'] as String?) ?? (json['content'] as String?) ?? '',
        status: AssistantWorkStatus.fromWire(json['status'] as String?),
      );
}

/// 工作清单：agent 当前轮次的工作步骤。
///
/// 它不是目标，也不驱动目标续跑：`goalId` 只是可空弱引用，用于归档与展示。
class AssistantWorklist {
  const AssistantWorklist({
    required this.goalId,
    this.items = const <AssistantWorkItem>[],
    required this.updatedMs,
    this.revision = 1,
  });

  final String goalId;
  final List<AssistantWorkItem> items;
  final int updatedMs;

  /// 乐观并发版本号；缺失时按 1 处理。
  final int revision;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (goalId.isNotEmpty) 'goalId': goalId,
    'items': items.map((AssistantWorkItem item) => item.toJson()).toList(),
    'updatedMs': updatedMs,
    'revision': revision,
  };

  factory AssistantWorklist.fromJson(Map<String, dynamic> json) =>
      AssistantWorklist(
        goalId: (json['goalId'] as String?) ?? '',
        items: <AssistantWorkItem>[
          for (final Object? item
              in json['items'] as List<dynamic>? ?? <dynamic>[])
            if (item is Map<String, dynamic>) AssistantWorkItem.fromJson(item),
        ],
        updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
        revision: (json['revision'] as num?)?.toInt() ?? 1,
      );
}

/// 目标与工作清单守卫：防目标膨胀、清单超限与死循环。
class AssistantGoalGuard {
  const AssistantGoalGuard({
    this.maxActiveGoals = 1,
    this.maxSteps = 20,
    this.maxContinuations = 8,
  });

  final int maxActiveGoals;
  final int maxSteps;
  final int maxContinuations;

  bool canCreateGoal(int activeGoals) => activeGoals < maxActiveGoals;

  bool canContinueGoal(int continuations) => continuations < maxContinuations;

  /// 校验工作清单；返回 null 表示通过。
  String? validateWorklist(List<AssistantWorkItem> items) {
    if (items.isEmpty) return '工作清单至少需要一个步骤。';
    if (items.length > maxSteps) return '工作清单步骤不能超过 $maxSteps 步。';
    if (items.any((AssistantWorkItem item) => item.title.trim().isEmpty)) {
      return '工作清单步骤标题不能为空。';
    }
    final int inProgress = items
        .where(
          (AssistantWorkItem item) =>
              item.status == AssistantWorkStatus.inProgress,
        )
        .length;
    if (inProgress > 1) return '同一时间只能有一个进行中的步骤。';
    return null;
  }
}
