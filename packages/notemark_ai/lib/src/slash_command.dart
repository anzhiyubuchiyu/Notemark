/// 输入框可用的斜杠命令候选。
///
/// 三个来源：桌面端直接执行的会话命令（例如 `/compact`），Pi 已加载的提示词模板
/// （文件名即命令名），以及宿主下发给 Pi 的技能（以 `/skill:<name>` 形式调用）。
/// 会话命令由界面声明并执行，模板与技能交给 Pi 展开。
library;

/// 一条斜杠命令候选。
class AssistantSlashCommand {
  const AssistantSlashCommand({
    required this.name,
    this.description = '',
    this.argumentHint = '',
    this.path = '',
    this.kind = AssistantSlashCommandKind.prompt,
  });

  /// 实际敲进输入框的文本，不含前导斜杠。
  ///
  /// 技能带 `skill:` 前缀，与 Pi 的 `/skill:name` 约定一致。
  final String name;
  final String description;

  /// 参数提示，例如 `<level>`；为空表示不接受参数。
  final String argumentHint;

  /// 来源文件路径；技能用于展示与排障，提示词模板留空即可。
  final String path;

  final AssistantSlashCommandKind kind;

  /// 输入框里显示的完整命令文本。
  String get invocation => '/$name';

  /// 菜单里展示的文本：技能去掉 `skill:` 前缀，来源靠行首图标区分即可；
  /// 选中后真正写入输入框的仍是 [invocation]，保持 Pi 的 `/skill:<名字>` 约定。
  String get displayInvocation => isSkill && name.startsWith('skill:')
      ? '/${name.substring('skill:'.length)}'
      : invocation;

  /// 是否为技能调用。
  bool get isSkill => kind == AssistantSlashCommandKind.skill;

  factory AssistantSlashCommand.fromJson(Map<String, dynamic> json) =>
      AssistantSlashCommand(
        name: (json['name'] as String?) ?? '',
        description: (json['description'] as String?) ?? '',
        argumentHint: (json['argumentHint'] as String?) ?? '',
        path: (json['path'] as String?) ?? '',
        kind: AssistantSlashCommandKind.fromWire(json['kind'] as String?),
      );

  /// Pi 的技能清单用一个前缀区分来源；这里把它翻译成显式的 [kind]。
  ///
  /// 技能调用支持在名字后补要求，菜单选中后先写入输入框而不是直接发送。
  factory AssistantSlashCommand.fromSkillJson(Map<String, dynamic> json) =>
      AssistantSlashCommand(
        name: 'skill:${(json['name'] as String?) ?? ''}',
        description: (json['description'] as String?) ?? '',
        argumentHint: '[补充要求]',
        path: (json['path'] as String?) ?? '',
        kind: AssistantSlashCommandKind.skill,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'description': description,
    'argumentHint': argumentHint,
    'path': path,
    'kind': kind.wireName,
  };
}

/// 斜杠命令来源。
enum AssistantSlashCommandKind {
  /// 桌面端直接执行的会话命令，不交给模型。
  session('session'),

  /// 提示词模板：`<目录>/<名字>.md`，Pi 负责参数替换。
  prompt('prompt'),

  /// 技能：`/skill:<name>` 展开为技能全文。
  skill('skill');

  const AssistantSlashCommandKind(this.wireName);

  /// 清单里传递的取值。
  ///
  /// 必须显式声明而不能取 [Enum.name]：启用 `--obfuscate` 后枚举名会被改写，
  /// [fromWire] 将无法再识别。
  final String wireName;

  static AssistantSlashCommandKind fromWire(String? value) => switch (value) {
    'skill' => AssistantSlashCommandKind.skill,
    'session' => AssistantSlashCommandKind.session,
    _ => AssistantSlashCommandKind.prompt,
  };
}
