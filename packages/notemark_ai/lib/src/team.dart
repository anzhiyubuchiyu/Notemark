import 'goal.dart';

/// 团队协作状态。
enum AssistantTeamStatus {
  active('active'),
  paused('paused'),
  completed('completed');

  const AssistantTeamStatus(this.wireName);
  final String wireName;

  static AssistantTeamStatus fromWire(String? value) {
    for (final AssistantTeamStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantTeamStatus.active;
  }
}

/// 团队中的角色。
enum AssistantTeamRole {
  lead('lead'),
  member('member');

  const AssistantTeamRole(this.wireName);
  final String wireName;

  static AssistantTeamRole fromWire(String? value) =>
      value == 'lead' ? AssistantTeamRole.lead : AssistantTeamRole.member;
}

/// 忙碌时消息排队，停用时不接收新消息。
enum AssistantTeamMemberStatus {
  idle('idle'),
  busy('busy'),
  disabled('disabled');

  const AssistantTeamMemberStatus(this.wireName);
  final String wireName;

  static AssistantTeamMemberStatus fromWire(String? value) {
    for (final AssistantTeamMemberStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantTeamMemberStatus.idle;
  }
}

/// 共享任务板状态。
enum AssistantTeamTaskStatus {
  pending('pending'),
  claimed('claimed'),
  inProgress('in_progress'),
  blocked('blocked'),
  submitted('submitted'),
  completed('completed');

  const AssistantTeamTaskStatus(this.wireName);
  final String wireName;

  static AssistantTeamTaskStatus fromWire(String? value) {
    for (final AssistantTeamTaskStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantTeamTaskStatus.pending;
  }
}

/// 团队消息类型。
enum AssistantTeamMessageKind {
  text('text'),
  taskAssignment('taskAssignment'),
  completion('completion'),
  goalUpdate('goalUpdate');

  const AssistantTeamMessageKind(this.wireName);
  final String wireName;

  static AssistantTeamMessageKind fromWire(String? value) {
    for (final AssistantTeamMessageKind kind in values) {
      if (kind.wireName == value) return kind;
    }
    return AssistantTeamMessageKind.text;
  }
}

/// 团队变更通知类型。
enum AssistantTeamChangeKind {
  team('team'),
  member('member'),
  task('task'),
  goal('goal'),
  message('message'),
  status('status');

  const AssistantTeamChangeKind(this.wireName);
  final String wireName;

  static AssistantTeamChangeKind fromWire(String? value) {
    for (final AssistantTeamChangeKind kind in values) {
      if (kind.wireName == value) return kind;
    }
    return AssistantTeamChangeKind.team;
  }
}

/// 一个团队：绑定到空间、项目与 lead 会话。
class AssistantTeam {
  const AssistantTeam({
    required this.id,
    required this.spaceId,
    required this.projectId,
    required this.leadConversationId,
    required this.name,
    required this.createdMs,
    required this.updatedMs,
    required this.revision,
    this.status = AssistantTeamStatus.active,
  });

  final String id;
  final String spaceId;
  final String projectId;
  final String leadConversationId;
  final String name;
  final AssistantTeamStatus status;
  final int createdMs;
  final int updatedMs;
  final int revision;

  bool get isActive => status == AssistantTeamStatus.active;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'spaceId': spaceId,
    'projectId': projectId,
    'leadConversationId': leadConversationId,
    'name': name,
    'status': status.wireName,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
    'revision': revision,
  };

  factory AssistantTeam.fromJson(Map<String, dynamic> json) => AssistantTeam(
    id: (json['id'] as String?) ?? '',
    spaceId: (json['spaceId'] as String?) ?? '',
    projectId: (json['projectId'] as String?) ?? '',
    leadConversationId: (json['leadConversationId'] as String?) ?? '',
    name: (json['name'] as String?) ?? '',
    status: AssistantTeamStatus.fromWire(json['status'] as String?),
    createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
    updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
    revision: (json['revision'] as num?)?.toInt() ?? 0,
  );

  AssistantTeam copyWith({
    String? name,
    AssistantTeamStatus? status,
    int? updatedMs,
    int? revision,
  }) => AssistantTeam(
    id: id,
    spaceId: spaceId,
    projectId: projectId,
    leadConversationId: leadConversationId,
    name: name ?? this.name,
    status: status ?? this.status,
    createdMs: createdMs,
    updatedMs: updatedMs ?? this.updatedMs,
    revision: revision ?? this.revision,
  );
}

/// 团队成员：身份由宿主注入，模型不能冒充。
class AssistantTeamMember {
  const AssistantTeamMember({
    required this.id,
    required this.teamId,
    required this.name,
    required this.role,
    required this.conversationId,
    required this.lastActiveMs,
    required this.revision,
    this.duties = '',
    this.writeScopes = const <String>[],
    this.status = AssistantTeamMemberStatus.idle,
    this.error,
  });

  final String id;
  final String teamId;
  final String name;
  final AssistantTeamRole role;
  final String conversationId;
  final String duties;
  final List<String> writeScopes;
  final AssistantTeamMemberStatus status;
  final int lastActiveMs;
  final int revision;
  final String? error;

  bool get isLead => role == AssistantTeamRole.lead;
  bool get isEnabled => status != AssistantTeamMemberStatus.disabled;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'teamId': teamId,
    'name': name,
    'role': role.wireName,
    'duties': duties,
    'writeScopes': writeScopes,
    'conversationId': conversationId,
    'status': status.wireName,
    'lastActiveMs': lastActiveMs,
    'revision': revision,
    'error': error,
  };

  factory AssistantTeamMember.fromJson(Map<String, dynamic> json) =>
      AssistantTeamMember(
        id: (json['id'] as String?) ?? '',
        teamId: (json['teamId'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        role: AssistantTeamRole.fromWire(json['role'] as String?),
        duties: (json['duties'] as String?) ?? '',
        writeScopes: List<String>.from(
          json['writeScopes'] as List? ?? const [],
        ),
        conversationId: (json['conversationId'] as String?) ?? '',
        status: AssistantTeamMemberStatus.fromWire(json['status'] as String?),
        lastActiveMs: (json['lastActiveMs'] as num?)?.toInt() ?? 0,
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        error: json['error'] as String?,
      );

  AssistantTeamMember copyWith({
    String? name,
    String? duties,
    List<String>? writeScopes,
    AssistantTeamMemberStatus? status,
    int? lastActiveMs,
    int? revision,
    String? error,
    bool clearError = false,
  }) => AssistantTeamMember(
    id: id,
    teamId: teamId,
    name: name ?? this.name,
    role: role,
    duties: duties ?? this.duties,
    writeScopes: writeScopes ?? this.writeScopes,
    conversationId: conversationId,
    status: status ?? this.status,
    lastActiveMs: lastActiveMs ?? this.lastActiveMs,
    revision: revision ?? this.revision,
    error: clearError ? null : (error ?? this.error),
  );
}

/// 共享任务板条目。ownerMemberId 为空表示未认领。
class AssistantTeamTask {
  const AssistantTeamTask({
    required this.id,
    required this.teamId,
    required this.title,
    required this.description,
    required this.ownerMemberId,
    required this.createdBy,
    required this.dependsOn,
    required this.createdMs,
    required this.updatedMs,
    required this.revision,
    this.writeScopes = const <String>[],
    this.status = AssistantTeamTaskStatus.pending,
    this.notification = 'none',
  });

  final String id;
  final String teamId;
  final String title;
  final String description;
  final String ownerMemberId;
  final String createdBy;
  final List<String> dependsOn;

  /// 预期改写的文件或目录前缀（相对工作区根）：只作协作提示，不是锁。
  ///
  /// 两个进行中的任务范围重叠时由 UI/工具提示冲突，不阻止执行。
  final List<String> writeScopes;
  final AssistantTeamTaskStatus status;

  /// 当前派工通知状态。none 未请求，waiting 待投递，queued 已进入持久收件箱。
  final String notification;
  final int createdMs;
  final int updatedMs;
  final int revision;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'teamId': teamId,
    'title': title,
    'description': description,
    'ownerMemberId': ownerMemberId,
    'createdBy': createdBy,
    'dependsOn': dependsOn,
    'writeScopes': writeScopes,
    'notification': notification,
    'status': status.wireName,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
    'revision': revision,
  };

  factory AssistantTeamTask.fromJson(Map<String, dynamic> json) =>
      AssistantTeamTask(
        id: (json['id'] as String?) ?? '',
        teamId: (json['teamId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        description: (json['description'] as String?) ?? '',
        ownerMemberId: (json['ownerMemberId'] as String?) ?? '',
        createdBy: (json['createdBy'] as String?) ?? '',
        dependsOn: <String>[
          for (final Object? item
              in (json['dependsOn'] as List<dynamic>?) ?? const <dynamic>[])
            if (item is String) item,
        ],
        status: AssistantTeamTaskStatus.fromWire(json['status'] as String?),
        notification: (json['notification'] as String?) ?? 'none',
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        writeScopes: <String>[
          for (final Object? item
              in (json['writeScopes'] as List<dynamic>?) ?? const <dynamic>[])
            if (item is String) item,
        ],
      );

  /// 计算任务状态和归属。团队成员与依赖的当前值由存储层在写事务中提供。
  AssistantTeamTask revise({
    required AssistantTeamMember actor,
    required int nowMs,
    String? ownerMemberId,
    AssistantTeamTaskStatus? status,
    String? title,
    String? description,
    List<String>? dependsOn,
    List<String>? writeScopes,
    bool? notify,
  }) {
    if (actor.teamId != teamId || !actor.isEnabled) {
      throw FormatException('操作成员不属于该团队或已停用。');
    }
    final String owner =
        ownerMemberId ??
        (status == AssistantTeamTaskStatus.claimed && this.ownerMemberId.isEmpty
            ? actor.id
            : this.ownerMemberId);
    final bool reassigned = owner != this.ownerMemberId;
    final bool claim = this.ownerMemberId.isEmpty && owner == actor.id;
    final bool release = reassigned && owner.isEmpty;
    if (!actor.isLead) {
      if (this.ownerMemberId != actor.id && !claim) {
        throw FormatException('只能操作自己的任务或认领无主任务。');
      }
      if (reassigned && !claim && !release) {
        throw FormatException('只有团队负责人可以改派任务。');
      }
      if (dependsOn != null) throw FormatException('只有团队负责人可以修改前置任务。');
    }
    final AssistantTeamTaskStatus next =
        status ??
        (claim
            ? AssistantTeamTaskStatus.claimed
            : reassigned
            ? AssistantTeamTaskStatus.pending
            : this.status);
    final bool closed =
        this.status == AssistantTeamTaskStatus.completed ||
        this.status == AssistantTeamTaskStatus.submitted;
    if (closed &&
        (!actor.isLead ||
            (next != AssistantTeamTaskStatus.pending &&
                !(this.status == AssistantTeamTaskStatus.submitted &&
                    next == AssistantTeamTaskStatus.completed)))) {
      throw FormatException('已提交或已完成的任务只能由负责人验收或重开。');
    }
    if (reassigned && !claim && next != AssistantTeamTaskStatus.pending) {
      throw FormatException('释放或改派任务时必须回到待处理状态。');
    }
    switch (next) {
      case AssistantTeamTaskStatus.pending:
        break;
      case AssistantTeamTaskStatus.claimed:
        if ((owner != actor.id && status != null) ||
            (this.status != AssistantTeamTaskStatus.pending &&
                this.status != AssistantTeamTaskStatus.claimed)) {
          throw FormatException('只能认领待处理且未分配给他人的任务。');
        }
      case AssistantTeamTaskStatus.inProgress:
        if (owner.isEmpty) throw FormatException('请先认领任务。');
      case AssistantTeamTaskStatus.blocked:
        break;
      case AssistantTeamTaskStatus.submitted:
        if (owner != actor.id || actor.isLead) {
          throw FormatException('只能由负责该任务的成员提交验收。');
        }
        if (this.status == AssistantTeamTaskStatus.blocked) {
          throw FormatException('请先解除阻塞再提交任务。');
        }
      case AssistantTeamTaskStatus.completed:
        if (!actor.isLead) throw FormatException('请提交任务，由团队负责人验收。');
        if (owner.isNotEmpty &&
            owner != actor.id &&
            this.status != AssistantTeamTaskStatus.submitted) {
          throw FormatException('成员任务须先提交才能验收。');
        }
    }
    if (title != null && title.trim().isEmpty) {
      throw FormatException('任务标题不能为空。');
    }
    final bool reset =
        reassigned || closed && next == AssistantTeamTaskStatus.pending;
    if (notify == true && owner.isEmpty) {
      throw FormatException('派工通知需要指定成员。');
    }
    String delivery = reset ? 'none' : notification;
    if (delivery != 'queued') {
      if (notify == true && owner != actor.id) delivery = 'waiting';
      if (notify == false ||
          owner.isEmpty ||
          next == AssistantTeamTaskStatus.completed ||
          next == AssistantTeamTaskStatus.submitted ||
          next == AssistantTeamTaskStatus.inProgress) {
        delivery = 'none';
      }
    }
    return copyWith(
      ownerMemberId: owner,
      status: next,
      title: title,
      description: description,
      dependsOn: dependsOn,
      writeScopes: writeScopes,
      notification: delivery,
      updatedMs: nowMs,
      revision: revision + 1,
    );
  }

  AssistantTeamTask copyWith({
    String? title,
    String? description,
    String? ownerMemberId,
    AssistantTeamTaskStatus? status,
    String? notification,
    List<String>? dependsOn,
    List<String>? writeScopes,
    int? updatedMs,
    int? revision,
  }) => AssistantTeamTask(
    id: id,
    teamId: teamId,
    title: title ?? this.title,
    description: description ?? this.description,
    ownerMemberId: ownerMemberId ?? this.ownerMemberId,
    createdBy: createdBy,
    dependsOn: dependsOn ?? this.dependsOn,
    notification: notification ?? this.notification,
    writeScopes: writeScopes ?? this.writeScopes,
    status: status ?? this.status,
    createdMs: createdMs,
    updatedMs: updatedMs ?? this.updatedMs,
    revision: revision ?? this.revision,
  );
}

/// 团队消息：持久收件箱条目，readAckMs 为 0 表示尚未确认收到。
class AssistantTeamMessage {
  const AssistantTeamMessage({
    required this.id,
    required this.teamId,
    required this.fromMemberId,
    required this.toMemberId,
    required this.body,
    required this.kind,
    required this.createdMs,
    this.attachmentIds = const <String>[],
    this.readAckMs = 0,
  });

  final String id;
  final String teamId;
  final String fromMemberId;
  final String toMemberId;
  final String body;

  /// 消息附带的图片：只存附件 id，由宿主在成员侧注入前解析成图片。
  final List<String> attachmentIds;
  final AssistantTeamMessageKind kind;
  final int createdMs;
  final int readAckMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'teamId': teamId,
    'fromMemberId': fromMemberId,
    'toMemberId': toMemberId,
    'body': body,
    'attachmentIds': attachmentIds,
    'kind': kind.wireName,
    'createdMs': createdMs,
    'readAckMs': readAckMs,
  };

  factory AssistantTeamMessage.fromJson(Map<String, dynamic> json) =>
      AssistantTeamMessage(
        id: (json['id'] as String?) ?? '',
        teamId: (json['teamId'] as String?) ?? '',
        fromMemberId: (json['fromMemberId'] as String?) ?? '',
        toMemberId: (json['toMemberId'] as String?) ?? '',
        body: (json['body'] as String?) ?? '',
        attachmentIds: <String>[
          for (final Object? item
              in json['attachmentIds'] as List? ?? const <dynamic>[])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ],
        kind: AssistantTeamMessageKind.fromWire(json['kind'] as String?),
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        readAckMs: (json['readAckMs'] as num?)?.toInt() ?? 0,
      );

  AssistantTeamMessage copyWith({int? readAckMs}) => AssistantTeamMessage(
    id: id,
    teamId: teamId,
    fromMemberId: fromMemberId,
    toMemberId: toMemberId,
    body: body,
    attachmentIds: attachmentIds,
    kind: kind,
    createdMs: createdMs,
    readAckMs: readAckMs ?? this.readAckMs,
  );
}

/// 团队共享目标；与成员个人目标分开存，所有成员可更新（CAS）。
class AssistantTeamGoal {
  const AssistantTeamGoal({
    required this.id,
    required this.teamId,
    required this.title,
    required this.description,
    required this.status,
    required this.revision,
    required this.updatedMs,
  });

  final String id;
  final String teamId;
  final String title;
  final String description;
  final AssistantGoalStatus status;
  final int revision;
  final int updatedMs;

  bool get isActive => status == AssistantGoalStatus.active;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'teamId': teamId,
    'title': title,
    'description': description,
    'status': status.wireName,
    'revision': revision,
    'updatedMs': updatedMs,
  };

  factory AssistantTeamGoal.fromJson(Map<String, dynamic> json) =>
      AssistantTeamGoal(
        id: (json['id'] as String?) ?? '',
        teamId: (json['teamId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        description: (json['description'] as String?) ?? '',
        status: AssistantGoalStatus.fromWire(json['status'] as String?),
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
      );

  AssistantTeamGoal copyWith({
    String? title,
    String? description,
    AssistantGoalStatus? status,
    int? revision,
    int? updatedMs,
  }) => AssistantTeamGoal(
    id: id,
    teamId: teamId,
    title: title ?? this.title,
    description: description ?? this.description,
    status: status ?? this.status,
    revision: revision ?? this.revision,
    updatedMs: updatedMs ?? this.updatedMs,
  );
}

/// 某会话当前团队状态的完整快照，供 UI 一次读取。
class AssistantTeamSnapshot {
  const AssistantTeamSnapshot({
    this.team,
    this.members = const <AssistantTeamMember>[],
    this.tasks = const <AssistantTeamTask>[],
    this.goals = const <AssistantTeamGoal>[],
    this.messages = const <AssistantTeamMessage>[],
  });

  final AssistantTeam? team;
  final List<AssistantTeamMember> members;
  final List<AssistantTeamTask> tasks;
  final List<AssistantTeamGoal> goals;
  final List<AssistantTeamMessage> messages;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'team': team?.toJson(),
    'members': <Map<String, dynamic>>[
      for (final AssistantTeamMember member in members) member.toJson(),
    ],
    'tasks': <Map<String, dynamic>>[
      for (final AssistantTeamTask task in tasks) task.toJson(),
    ],
    'goals': <Map<String, dynamic>>[
      for (final AssistantTeamGoal goal in goals) goal.toJson(),
    ],
    'messages': <Map<String, dynamic>>[
      for (final AssistantTeamMessage message in messages) message.toJson(),
    ],
  };
}

/// 团队变更事件；chat conversationId 可为空表示团队级事件。
class AssistantTeamChange {
  const AssistantTeamChange({
    required this.spaceId,
    required this.teamId,
    required this.kind,
    this.conversationId,
  });

  final String spaceId;
  final String teamId;
  final String? conversationId;
  final AssistantTeamChangeKind kind;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'teamId': teamId,
    'conversationId': conversationId,
    'kind': kind.wireName,
  };
}
