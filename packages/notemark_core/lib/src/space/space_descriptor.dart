import 'package:meta/meta.dart';

/// 数据空间描述：一级隔离单元。每个空间拥有独立的 SQLite 数据库与文件目录。
@immutable
class SpaceDescriptor {
  const SpaceDescriptor({
    required this.id,
    required this.name,
    required this.rootPath,
    this.createdMs = 0,
    this.lastOpenedMs = 0,
  });

  final String id;
  final String name;
  final String rootPath;
  final int createdMs;
  final int lastOpenedMs;

  /// 路径规范化：统一分隔符、去尾斜杠、Windows 下转小写，用于唯一性校验。
  String get normalizedPath {
    String path = rootPath.replaceAll('\\', '/');
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path.toLowerCase();
  }

  SpaceDescriptor copyWith({
    String? name,
    String? rootPath,
    int? lastOpenedMs,
  }) {
    return SpaceDescriptor(
      id: id,
      name: name ?? this.name,
      rootPath: rootPath ?? this.rootPath,
      createdMs: createdMs,
      lastOpenedMs: lastOpenedMs ?? this.lastOpenedMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'rootPath': rootPath,
        'createdMs': createdMs,
        'lastOpenedMs': lastOpenedMs,
      };

  factory SpaceDescriptor.fromJson(Map<String, dynamic> json) => SpaceDescriptor(
        id: json['id'] as String,
        name: (json['name'] as String?) ?? '',
        rootPath: (json['rootPath'] as String?) ?? '',
        createdMs: json['createdMs'] is int ? json['createdMs'] as int : 0,
        lastOpenedMs: json['lastOpenedMs'] is int ? json['lastOpenedMs'] as int : 0,
      );
}