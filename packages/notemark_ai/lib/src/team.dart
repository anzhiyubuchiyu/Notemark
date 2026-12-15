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

/// 成员忙碌状态：忙时消息入队，等下一次模型请求注入。
enum AssistantTeamMemberStatus {
  idle('idle'),
  busy('busy'),
  failed('failed');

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
  inProgress('inProgress'),
  completed('completed'),
  blocked('blocked');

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
    this.status = AssistantTeamMemberStatus.idle,
    this.error,
  });

  final String id;
  final String teamId;
  final String name;
  final AssistantTeamRole role;
  final String conversationId;
  final AssistantTeamMemberStatus status;
  final int lastActiveMs;
  final int revision;
  final String? error;

  bool get isLead => role == AssistantTeamRole.lead;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'teamId': teamId,
    'name': name,
    'role': role.wireName,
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
        conversationId: (json['conversationId'] as String?) ?? '',
        status: AssistantTeamMemberStatus.fromWire(json['status'] as String?),
        lastActiveMs: (json['lastActiveMs'] as num?)?.toInt() ?? 0,
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        error: json['error'] as String?,
      );

  AssistantTeamMember copyWith({
    String? name,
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
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        writeScopes: <String>[
          for (final Object? item
              in (json['writeScopes'] as List<dynamic>?) ?? const <dynamic>[])
            if (item is String) item,
        ],
      );

  AssistantTeamTask copyWith({
    String? title,
    String? description,
    String? ownerMemberId,
    AssistantTeamTaskStatus? status,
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
