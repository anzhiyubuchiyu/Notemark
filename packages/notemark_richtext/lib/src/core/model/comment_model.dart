import 'package:meta/meta.dart';

/// 批注：绑定到块内的一段文本，偏移为块内 UTF-16 下标。
@immutable
class CommentModel {
  const CommentModel({
    required this.id,
    required this.blockId,
    required this.startOffset,
    required this.endOffset,
    required this.author,
    required this.body,
    required this.createdMs,
    this.resolved = false,
  });

  factory CommentModel.fromJson(Map<String, dynamic> json) {
    final Object? start = json['start'];
    final Object? end = json['end'];
    final Object? created = json['createdMs'];
    return CommentModel(
      id: json['id'] is String ? json['id']! as String : '',
      blockId: json['blockId'] is String ? json['blockId']! as String : '',
      startOffset: start is int && start >= 0 ? start : 0,
      endOffset: end is int && end >= 0 ? end : 0,
      author: json['author'] is String ? json['author']! as String : '',
      body: json['body'] is String ? json['body']! as String : '',
      createdMs: created is int ? created : 0,
      resolved: json['resolved'] == true,
    );
  }

  final String id;
  final String blockId;
  final int startOffset;
  final int endOffset;
  final String author;
  final String body;
  final int createdMs;
  final bool resolved;

  int get length => endOffset - startOffset;

  bool get isCollapsed => endOffset <= startOffset;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'blockId': blockId,
    'start': startOffset,
    'end': endOffset,
    'author': author,
    'body': body,
    'createdMs': createdMs,
    'resolved': resolved,
  };

  /// 返回一对已排序的偏移，保证 `start <= end`。
  (int, int) get orderedRange => startOffset <= endOffset
      ? (startOffset, endOffset)
      : (endOffset, startOffset);

  CommentModel copyWith({
    String? blockId,
    int? startOffset,
    int? endOffset,
    String? author,
    String? body,
    int? createdMs,
    bool? resolved,
  }) => CommentModel(
    id: id,
    blockId: blockId ?? this.blockId,
    startOffset: startOffset ?? this.startOffset,
    endOffset: endOffset ?? this.endOffset,
    author: author ?? this.author,
    body: body ?? this.body,
    createdMs: createdMs ?? this.createdMs,
    resolved: resolved ?? this.resolved,
  );

  @override
  String toString() =>
      'CommentModel($id, $blockId:$startOffset-$endOffset, resolved=$resolved)';
}
