import 'package:meta/meta.dart';

/// 项目：空间内的知识分区，也是记忆与待办的作用域。
///
/// 项目与待办、记忆共用同一个 `projectId`，保证同一次工作里的记忆与待办指向同一个项目范围；
/// 记忆记录保存在空间数据库中，[rootPath] 表示该项目可选的本地目录关联，为空时不影响记忆存储。
@immutable
class ProjectDescriptor {
  const ProjectDescriptor({
    required this.id,
    required this.name,
    this.spaceId = '',
    this.rootPath = '',
    this.createdMs = 0,
  });

  /// 未指定项目时使用的隐式项目标识。
  static const String defaultId = 'default';

  final String id;
  final String name;
  final String spaceId;

  /// 用户为该项目关联的本地目录；为空表示只有空间内的项目文件夹。
  final String rootPath;
  final int createdMs;

  ProjectDescriptor copyWith({String? name, String? rootPath}) =>
      ProjectDescriptor(
        id: id,
        name: name ?? this.name,
        spaceId: spaceId,
        rootPath: rootPath ?? this.rootPath,
        createdMs: createdMs,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'spaceId': spaceId,
    'rootPath': rootPath,
    'createdMs': createdMs,
  };

  factory ProjectDescriptor.fromJson(Map<String, dynamic> json) =>
      ProjectDescriptor(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        spaceId: (json['spaceId'] as String?) ?? '',
        rootPath: (json['rootPath'] as String?) ?? '',
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
      );
}
