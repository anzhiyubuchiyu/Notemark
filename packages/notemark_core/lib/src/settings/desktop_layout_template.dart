import 'package:meta/meta.dart';

/// 桌面分栏布局模板。最多保存 30 个。
@immutable
class DesktopLayoutTemplate {
  const DesktopLayoutTemplate({
    required this.id,
    required this.name,
    required this.payload,
    required this.createdMs,
    required this.updatedMs,
  });

  static const int maxTemplates = 30;

  final String id;
  final String name;
  final String payload;
  final int createdMs;
  final int updatedMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'payload': payload,
        'createdMs': createdMs,
        'updatedMs': updatedMs,
      };

  factory DesktopLayoutTemplate.fromJson(Map<String, dynamic> json) => DesktopLayoutTemplate(
        id: json['id'] as String,
        name: (json['name'] as String?) ?? '',
        payload: (json['payload'] as String?) ?? '{}',
        createdMs: json['createdMs'] is int ? json['createdMs'] as int : 0,
        updatedMs: json['updatedMs'] is int ? json['updatedMs'] as int : 0,
      );
}