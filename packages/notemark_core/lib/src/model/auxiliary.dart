import 'package:meta/meta.dart';

/// 标签。
@immutable
class Tag {
  const Tag({
    required this.id,
    required this.name,
    required this.createdMs,
    this.color,
    this.metadata = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final int createdMs;
  final String? color;
  final Map<String, dynamic> metadata;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'createdMs': createdMs,
        'color': color,
        'metadata': metadata,
      };

  factory Tag.fromJson(Map<String, dynamic> json) => Tag(
        id: json['id'] as String,
        name: (json['name'] as String?) ?? '',
        createdMs: json['createdMs'] is int ? json['createdMs'] as int : 0,
        color: json['color'] as String?,
        metadata: _map(json['metadata']),
      );
}

/// 实体与标签的关联。
@immutable
class EntityTag {
  const EntityTag({required this.entityId, required this.tagId, required this.createdMs});

  final String entityId;
  final String tagId;
  final int createdMs;
}

/// 内容之间的双链。
@immutable
class ContentLink {
  const ContentLink({
    required this.sourceId,
    required this.targetId,
    required this.createdMs,
    this.kind = 'reference',
    this.label,
  });

  final String sourceId;
  final String targetId;
  final int createdMs;
  final String kind;
  final String? label;
}

/// 链接集合。
@immutable
class LinkSet {
  const LinkSet({required this.id, required this.name, required this.createdMs, this.description});

  final String id;
  final String name;
  final int createdMs;
  final String? description;
}

/// 文件对象（附件）。
@immutable
class FileObject {
  const FileObject({
    required this.id,
    required this.createdMs,
    this.localPath,

    this.mimeType,
    this.byteSize,
    this.sha256,
    this.deletedAtMs,
  });

  final String id;
  final int createdMs;
  final String? localPath;
  final String? mimeType;
  final int? byteSize;
  final String? sha256;
  final int? deletedAtMs;
}

/// 文件被业务实体引用。
@immutable
class FileUsage {
  const FileUsage({required this.fileId, required this.entityType, required this.entityId});

  final String fileId;
  final String entityType;
  final String entityId;
}

/// 待办项。`projectId` 对应一个待办项目，`parentId` 支持树形结构。
@immutable
class TodoItem {
  const TodoItem({
    required this.id,
    required this.projectId,
    this.parentId,
    required this.title,
    this.orderIndex = 0,
    this.completed = false,
    this.createdMs = 0,
    this.updatedMs = 0,
    this.deletedAtMs,
    this.metadata = const <String, dynamic>{},
  });

  final String id;
  final String projectId;
  final String? parentId;
  final String title;
  final int orderIndex;
  final bool completed;
  final int createdMs;
  final int updatedMs;
  final int? deletedAtMs;
  final Map<String, dynamic> metadata;

  bool get isDeleted => deletedAtMs != null;

  TodoItem copyWith({
    String? title,
    String? parentId,
    bool clearParent = false,
    int? orderIndex,
    bool? completed,
    int? updatedMs,
    int? deletedAtMs,
    bool clearDeleted = false,
    Map<String, dynamic>? metadata,
  }) {
    return TodoItem(
      id: id,
      projectId: projectId,
      parentId: clearParent ? null : (parentId ?? this.parentId),
      title: title ?? this.title,
      orderIndex: orderIndex ?? this.orderIndex,
      completed: completed ?? this.completed,
      createdMs: createdMs,
      updatedMs: updatedMs ?? this.updatedMs,
      deletedAtMs: clearDeleted ? null : (deletedAtMs ?? this.deletedAtMs),
      metadata: metadata ?? this.metadata,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'projectId': projectId,
        'parentId': parentId,
        'title': title,
        'orderIndex': orderIndex,
        'completed': completed,
        'createdMs': createdMs,
        'updatedMs': updatedMs,
        'deletedAtMs': deletedAtMs,
        'metadata': metadata,
      };

  factory TodoItem.fromJson(Map<String, dynamic> json) => TodoItem(
        id: json['id'] as String,
        projectId: (json['projectId'] as String?) ?? '',
        parentId: json['parentId'] as String?,
        title: (json['title'] as String?) ?? '',
        orderIndex: json['orderIndex'] is int ? json['orderIndex'] as int : 0,
        completed: json['completed'] == true,
        createdMs: json['createdMs'] is int ? json['createdMs'] as int : 0,
        updatedMs: json['updatedMs'] is int ? json['updatedMs'] as int : 0,
        deletedAtMs: json['deletedAtMs'] is int ? json['deletedAtMs'] as int : null,
        metadata: _map(json['metadata']),
      );
}

/// 待办项目的汇总信息。
@immutable
class TodoSummary {
  const TodoSummary({required this.projectId, required this.activeCount, required this.completedCount});

  final String projectId;
  final int activeCount;
  final int completedCount;
}

Map<String, dynamic> _map(Object? value) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry<String, dynamic>(key.toString(), item));
  }
  return const <String, dynamic>{};
}