import 'package:meta/meta.dart';

/// 内容种类。与 `content_rows.kind` 列取值一致。
enum ContentKind {
  document('document'),
  note('note'),
  folder('folder'),
  todoProject('todoProject'),

  /// 待办附属笔记：由待办详情创建，只在该待办内维护，
  /// 不进入知识库索引、不参与双链与标签。
  todoNote('todoNote'),
  unknown('unknown');

  const ContentKind(this.wireName);

  final String wireName;

  static ContentKind fromWire(String? value) {
    for (final kind in ContentKind.values) {
      if (kind.wireName == value) {
        return kind;
      }
    }
    return ContentKind.unknown;
  }
}

/// 内容正文的序列化格式。
abstract final class ContentFormats {
  static const String markdown = 'markdown';
  static const String plainText = 'plainText';
  static const String richTextJson = 'richTextJson';
}

/// 内容主体（元信息）。正文单独存放于 `content_body_rows`，按需加载。
@immutable
class ContentEntity {
  const ContentEntity({
    required this.id,
    required this.kind,
    required this.title,
    this.parentId,
    this.orderIndex = 0,
    required this.createdMs,
    required this.updatedMs,
    this.deletedAtMs,
    this.icon,
    this.metadata = const <String, dynamic>{},
  });

  final String id;
  final ContentKind kind;
  final String title;
  final String? parentId;
  final int orderIndex;
  final int createdMs;
  final int updatedMs;
  final int? deletedAtMs;
  final String? icon;
  final Map<String, dynamic> metadata;

  bool get isDeleted => deletedAtMs != null;

  ContentEntity copyWith({
    String? title,
    ContentKind? kind,
    String? parentId,
    bool clearParent = false,
    int? orderIndex,
    int? updatedMs,
    int? deletedAtMs,
    bool clearDeleted = false,
    String? icon,
    Map<String, dynamic>? metadata,
  }) {
    return ContentEntity(
      id: id,
      kind: kind ?? this.kind,
      title: title ?? this.title,
      parentId: clearParent ? null : (parentId ?? this.parentId),
      orderIndex: orderIndex ?? this.orderIndex,
      createdMs: createdMs,
      updatedMs: updatedMs ?? this.updatedMs,
      deletedAtMs: clearDeleted ? null : (deletedAtMs ?? this.deletedAtMs),
      icon: icon ?? this.icon,
      metadata: metadata ?? this.metadata,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind.wireName,
    'title': title,
    'parentId': parentId,
    'orderIndex': orderIndex,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
    'deletedAtMs': deletedAtMs,
    'icon': icon,
    'metadata': metadata,
  };

  factory ContentEntity.fromJson(Map<String, dynamic> json) {
    return ContentEntity(
      id: json['id'] as String,
      kind: ContentKind.fromWire(json['kind'] as String?),
      title: (json['title'] as String?) ?? '',
      parentId: json['parentId'] as String?,
      orderIndex: _int(json['orderIndex']) ?? 0,
      createdMs: _int(json['createdMs']) ?? 0,
      updatedMs: _int(json['updatedMs']) ?? 0,
      deletedAtMs: _int(json['deletedAtMs']),
      icon: json['icon'] as String?,
      metadata: _map(json['metadata']),
    );
  }

  static int? _int(Object? value) =>
      value is int ? value : int.tryParse('$value');

  static Map<String, dynamic> _map(Object? value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map(
        (Object? key, Object? item) =>
            MapEntry<String, dynamic>(key.toString(), item),
      );
    }
    return const <String, dynamic>{};
  }
}

/// 内容正文。
@immutable
class ContentBody {
  const ContentBody({
    required this.contentId,
    required this.body,
    this.format = ContentFormats.markdown,
    required this.updatedMs,
  });

  final String contentId;
  final String body;
  final String format;
  final int updatedMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'contentId': contentId,
    'body': body,
    'format': format,
    'updatedMs': updatedMs,
  };

  factory ContentBody.fromJson(Map<String, dynamic> json) => ContentBody(
    contentId: json['contentId'] as String,
    body: (json['body'] as String?) ?? '',
    format: (json['format'] as String?) ?? ContentFormats.markdown,
    updatedMs: json['updatedMs'] is int ? json['updatedMs'] as int : 0,
  );
}

/// 搜索命中。
@immutable
class ContentSearchHit {
  const ContentSearchHit({
    required this.content,
    required this.snippet,
    required this.score,
  });

  final ContentEntity content;
  final String snippet;
  final double score;
}
