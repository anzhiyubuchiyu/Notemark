import 'data_permission.dart';

/// AI 工具执行的权限模式。
enum AssistantPermissionMode {
  defaultMode('DEFAULT'),
  readonly('readonly'),
  acceptEdits('acceptEdits'),
  bypassPermissions('bypassPermissions'),
  fullAccess('fullAccess');

  const AssistantPermissionMode(this.wireName);

  final String wireName;

  static AssistantPermissionMode fromWire(String? value) {
    for (final AssistantPermissionMode mode in values) {
      if (mode.wireName == value) {
        return mode;
      }
    }
    return AssistantPermissionMode.readonly;
  }

  /// 只读模式禁用写入；默认模式对写入逐次确认。
  bool get isReadOnly => this == AssistantPermissionMode.readonly;
}

/// 权限裁决结果。
enum PermissionDecision { allow, deny, requireConfirmation }

/// 无状态工具授权裁决。所有工具调用都必须先经过本类。
class AssistantPermissionGate {
  const AssistantPermissionGate();

  /// 判定一次工具调用是否获准。
  ///
  /// [isMutating] 为 false 时任何模式都放行；写入类工具还要求
  /// [allowWrites] 显式授权，避免绕过用户设置。
  ///
  /// [allowRuntimeMemory] 只为 remember_memory 分支放行运行时记忆写入：
  /// 它不受文档写权限与执行模式约束，但由宿主显式注入，默认 false。
  ///
  /// [dataAccess] 是该工具所属的应用数据域与读/写性质；数据域未授权时直接
  /// 拒绝，优先级高于 [allowRuntimeMemory]、[allowTeam]、命令确认与执行模式。
  /// 为空表示该工具不归四个数据域，不受应用数据权限限制。
  PermissionDecision decide({
    required String toolName,
    required AssistantPermissionMode mode,
    required bool allowWrites,
    required bool isMutating,
    bool allowRuntimeMemory = false,
    bool allowTeam = false,
    AssistantDataPermissions dataPermissions = AssistantDataPermissions.all,
    AssistantDataAccess? dataAccess,
  }) {
    if (dataAccess != null && !dataPermissions.canAccess(dataAccess)) {
      return PermissionDecision.deny;
    }
    if (toolName == 'remember_memory') {
      return allowRuntimeMemory
          ? PermissionDecision.allow
          : PermissionDecision.deny;
    }
    if (toolName.startsWith('team.')) {
      return allowTeam ? PermissionDecision.allow : PermissionDecision.deny;
    }
    if (!isMutating) {
      return PermissionDecision.allow;
    }
    final bool command = isCommandTool(toolName);
    return switch (mode) {
      AssistantPermissionMode.readonly => PermissionDecision.deny,
      AssistantPermissionMode.defaultMode =>
        allowWrites
            ? PermissionDecision.requireConfirmation
            : PermissionDecision.deny,
      AssistantPermissionMode.acceptEdits =>
        allowWrites
            ? (command
                  ? PermissionDecision.requireConfirmation
                  : PermissionDecision.allow)
            : PermissionDecision.deny,
      AssistantPermissionMode.bypassPermissions ||
      AssistantPermissionMode.fullAccess =>
        allowWrites ? PermissionDecision.allow : PermissionDecision.deny,
    };
  }

  /// 编辑档的终端、后台命令与外部调用逐次确认。
  bool isCommandTool(String toolName) =>
      toolName.startsWith('terminal_') ||
      toolName == 'remote_file' ||
      toolName == 'job_start' ||
      toolName == 'job_kill' ||
      toolName.startsWith('ftp.') ||
      toolName.startsWith('mcp.');
}
