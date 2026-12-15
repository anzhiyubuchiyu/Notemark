import 'schema_space_content.dart';
import 'schema_space_services.dart';

/// 空间库完整 Schema：家族 A（内容）+ 家族 B（服务）。
final List<String> spaceSchema = <String>[
  ...spaceContentSchema,
  ...spaceServicesSchema,
];

/// 空间 AI 库 Schema：家族 B（AI 会话、记忆、项目、团队与目标）。
///
/// AI 数据与内容数据分开建库（见 NotemarkAiPaths）；内容库不建这些表。
final List<String> aiSpaceSchema = <String>[...spaceServicesSchema];
