import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  const AssistantPermissionGate gate = AssistantPermissionGate();

  test('只读模式放行读取、拒绝写入', () {
    expect(
      gate.decide(
        toolName: 'read_document',
        mode: AssistantPermissionMode.readonly,
        allowWrites: true,
        isMutating: false,
      ),
      PermissionDecision.allow,
    );
    expect(
      gate.decide(
        toolName: 'write_note',
        mode: AssistantPermissionMode.readonly,
        allowWrites: true,
        isMutating: true,
      ),
      PermissionDecision.deny,
    );
  });

  test('自动编辑模式写入放行、命令类工具要求确认', () {
    for (final name in [
      'job_start',
      'job_kill',
      'terminal_send',
      'remote_file',
    ]) {
      expect(
        gate.decide(
          toolName: name,
          mode: AssistantPermissionMode.acceptEdits,
          allowWrites: true,
          isMutating: true,
        ),
        PermissionDecision.requireConfirmation,
      );
    }
    expect(
      gate.decide(
        toolName: 'write_note',
        mode: AssistantPermissionMode.acceptEdits,
        allowWrites: true,
        isMutating: true,
      ),
      PermissionDecision.allow,
    );
    expect(
      gate.decide(
        toolName: 'mcp.call_tool',
        mode: AssistantPermissionMode.acceptEdits,
        allowWrites: true,
        isMutating: true,
      ),
      PermissionDecision.requireConfirmation,
    );
  });

  test('跳过确认与完全访问模式放行写入与命令', () {
    for (final AssistantPermissionMode mode in <AssistantPermissionMode>[
      AssistantPermissionMode.bypassPermissions,
      AssistantPermissionMode.fullAccess,
    ]) {
      expect(
        gate.decide(
          toolName: 'write_note',
          mode: mode,
          allowWrites: true,
          isMutating: true,
        ),
        PermissionDecision.allow,
      );
      expect(
        gate.decide(
          toolName: 'mcp.call_tool',
          mode: mode,
          allowWrites: true,
          isMutating: true,
        ),
        PermissionDecision.allow,
      );
    }
  });

  test('未显式允许写入时所有模式都拒绝写入', () {
    for (final AssistantPermissionMode mode in AssistantPermissionMode.values) {
      expect(
        gate.decide(
          toolName: 'write_note',
          mode: mode,
          allowWrites: false,
          isMutating: true,
        ),
        PermissionDecision.deny,
      );
    }
  });

  test('只读工具在任意模式下都放行', () {
    for (final AssistantPermissionMode mode in AssistantPermissionMode.values) {
      expect(
        gate.decide(
          toolName: 'read_memory_graph',
          mode: mode,
          allowWrites: false,
          isMutating: false,
        ),
        PermissionDecision.allow,
      );
    }
  });

  test('remember_memory 只受窄闸门控制，不受文档写权限与模式影响', () {
    for (final AssistantPermissionMode mode in AssistantPermissionMode.values) {
      expect(
        gate.decide(
          toolName: 'remember_memory',
          mode: mode,
          allowWrites: false,
          isMutating: true,
          allowRuntimeMemory: true,
        ),
        PermissionDecision.allow,
      );
      expect(
        gate.decide(
          toolName: 'remember_memory',
          mode: mode,
          allowWrites: true,
          isMutating: true,
          allowRuntimeMemory: false,
        ),
        PermissionDecision.deny,
      );
    }
    // 窄闸门不影响其他工具的裁决。
    expect(
      gate.decide(
        toolName: 'write_note',
        mode: AssistantPermissionMode.readonly,
        allowWrites: true,
        isMutating: true,
        allowRuntimeMemory: true,
      ),
      PermissionDecision.deny,
    );
  });

  test('team.* 只受 allowTeam 窄闸门控制，不受文档写权限与模式影响', () {
    for (final AssistantPermissionMode mode in AssistantPermissionMode.values) {
      for (final String tool in <String>[
        'team.snapshot',
        'team.create_task',
        'team.update_goal',
      ]) {
        expect(
          gate.decide(
            toolName: tool,
            mode: mode,
            allowWrites: false,
            isMutating: true,
            allowTeam: true,
          ),
          PermissionDecision.allow,
          reason: '$tool under $mode with allowTeam',
        );
        // 即使完全访问 + allowWrites，关闭 allowTeam 也拒绝团队工具。
        expect(
          gate.decide(
            toolName: tool,
            mode: AssistantPermissionMode.fullAccess,
            allowWrites: true,
            isMutating: true,
            allowTeam: false,
          ),
          PermissionDecision.deny,
          reason: '$tool must be denied without allowTeam',
        );
      }
    }
    // readonly 主执行器：team 放行，但文档写入仍拒绝。
    expect(
      gate.decide(
        toolName: 'team.snapshot',
        mode: AssistantPermissionMode.readonly,
        allowWrites: false,
        isMutating: true,
        allowTeam: true,
      ),
      PermissionDecision.allow,
    );
    final PermissionDecision docDecision = gate.decide(
      toolName: 'create_note',
      mode: AssistantPermissionMode.readonly,
      allowWrites: false,
      isMutating: true,
      allowTeam: true,
    );
    expect(docDecision, isNot(PermissionDecision.allow));
  });

  test('命令类工具识别覆盖终端与 MCP 前缀', () {
    expect(gate.isCommandTool('terminal_open'), isTrue);
    expect(gate.isCommandTool('terminal_send'), isTrue);
    expect(gate.isCommandTool('ftp.transfer'), isTrue);
    expect(gate.isCommandTool('mcp.call_tool'), isTrue);
    expect(gate.isCommandTool('read_document'), isFalse);
    expect(gate.isCommandTool('job_start'), isTrue);
    expect(gate.isCommandTool('job_kill'), isTrue);
    expect(gate.isCommandTool('job_output'), isFalse);
  });

  test('数据域未授权时直接拒绝，优先级高于执行模式与窄闸门', () {
    const AssistantDataPermissions noNotesWrite = AssistantDataPermissions(
      write: <AssistantDataDomain>{
        AssistantDataDomain.knowledge,
        AssistantDataDomain.todos,
        AssistantDataDomain.memory,
      },
    );
    const AssistantDataAccess notesWrite = AssistantDataAccess(
      AssistantDataDomain.notes,
      write: true,
    );
    for (final AssistantPermissionMode mode in AssistantPermissionMode.values) {
      expect(
        gate.decide(
          toolName: 'write_note',
          mode: mode,
          allowWrites: true,
          isMutating: true,
          dataPermissions: noNotesWrite,
          dataAccess: notesWrite,
        ),
        PermissionDecision.deny,
        reason: '$mode 下数据域未授权必须拒绝',
      );
    }
    // 命令类工具即使已获准确认，数据域关闭仍然拒绝。
    expect(
      gate.decide(
        toolName: 'mcp.call_tool',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        isMutating: true,
        allowRuntimeMemory: true,
        allowTeam: true,
        dataPermissions: noNotesWrite,
        dataAccess: notesWrite,
      ),
      PermissionDecision.deny,
    );
  });

  test('数据域已授权时沿用原有执行模式裁决', () {
    const AssistantDataPermissions notesReadOnly = AssistantDataPermissions(
      write: <AssistantDataDomain>{},
    );
    const AssistantDataAccess notesWrite = AssistantDataAccess(
      AssistantDataDomain.notes,
      write: true,
    );
    const AssistantDataAccess notesRead = AssistantDataAccess(
      AssistantDataDomain.notes,
    );
    // 写入在只读模式下仍被执行模式拒绝。
    expect(
      gate.decide(
        toolName: 'write_note',
        mode: AssistantPermissionMode.readonly,
        allowWrites: true,
        isMutating: true,
        dataPermissions: notesReadOnly,
        dataAccess: notesWrite,
      ),
      PermissionDecision.deny,
    );
    // 读取照常放行。
    expect(
      gate.decide(
        toolName: 'read_note',
        mode: AssistantPermissionMode.readonly,
        allowWrites: false,
        isMutating: false,
        dataPermissions: notesReadOnly,
        dataAccess: notesRead,
      ),
      PermissionDecision.allow,
    );
    // 写入已授权且模式允许时同样照常放行。
    expect(
      gate.decide(
        toolName: 'write_note',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        isMutating: true,
        dataPermissions: AssistantDataPermissions.all,
        dataAccess: notesWrite,
      ),
      PermissionDecision.allow,
    );
  });

  test('数据域为 null 的工具完全不受应用数据权限限制', () {
    const AssistantDataPermissions allClosed = AssistantDataPermissions(
      read: <AssistantDataDomain>{},
      write: <AssistantDataDomain>{},
    );
    expect(
      gate.decide(
        toolName: 'read_conversation_history',
        mode: AssistantPermissionMode.readonly,
        allowWrites: false,
        isMutating: false,
        dataPermissions: allClosed,
      ),
      PermissionDecision.allow,
      reason: '会话工具不归四个数据域',
    );
    expect(
      gate.decide(
        toolName: 'write_instructions',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        isMutating: true,
        dataPermissions: allClosed,
      ),
      PermissionDecision.allow,
    );
  });

  test('remember_memory 受记忆库写入约束', () {
    const AssistantDataPermissions noMemoryWrite = AssistantDataPermissions(
      write: <AssistantDataDomain>{
        AssistantDataDomain.notes,
        AssistantDataDomain.knowledge,
        AssistantDataDomain.todos,
      },
    );
    const AssistantDataAccess memoryWrite = AssistantDataAccess(
      AssistantDataDomain.memory,
      write: true,
    );
    expect(
      gate.decide(
        toolName: 'remember_memory',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        isMutating: true,
        allowRuntimeMemory: true,
        dataPermissions: noMemoryWrite,
        dataAccess: memoryWrite,
      ),
      PermissionDecision.deny,
      reason: '运行时记忆开着也要过记忆库写入闸门',
    );
    expect(
      gate.decide(
        toolName: 'remember_memory',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        isMutating: true,
        allowRuntimeMemory: true,
        dataPermissions: AssistantDataPermissions.all,
        dataAccess: memoryWrite,
      ),
      PermissionDecision.allow,
    );
    // 记忆库写入已授权、但运行时记忆关闭时仍拒绝。
    expect(
      gate.decide(
        toolName: 'remember_memory',
        mode: AssistantPermissionMode.fullAccess,
        allowWrites: true,
        isMutating: true,
        allowRuntimeMemory: false,
        dataPermissions: AssistantDataPermissions.all,
        dataAccess: memoryWrite,
      ),
      PermissionDecision.deny,
    );
  });

  test('未知模式回退为只读', () {
    expect(
      AssistantPermissionMode.fromWire('default'),
      AssistantPermissionMode.readonly,
    );
    expect(
      AssistantPermissionMode.fromWire(null),
      AssistantPermissionMode.readonly,
    );
    expect(
      AssistantPermissionMode.fromWire('fullAccess'),
      AssistantPermissionMode.fullAccess,
    );
  });

  test('供应商配置 JSON 往返保留执行模式', () {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'm',
      allowWrites: true,
      mode: AssistantPermissionMode.bypassPermissions,
    );
    final AiProviderConfig restored = AiProviderConfig.fromJson(
      config.toJson(),
    );
    expect(restored.mode, AssistantPermissionMode.bypassPermissions);
    expect(restored.allowWrites, isTrue);
  });

  test('旧配置缺少模式时按写入开关回退', () {
    final AiProviderConfig writable = AiProviderConfig.fromJson(
      <String, dynamic>{
        'providerId': 'openai',
        'protocol': 'openai-compatible',
        'baseUrl': 'https://example.test',
        'model': 'm',
        'allowWrites': true,
      },
    );
    expect(writable.mode, AssistantPermissionMode.acceptEdits);

    final AiProviderConfig readOnly = AiProviderConfig.fromJson(
      <String, dynamic>{
        'providerId': 'openai',
        'protocol': 'openai-compatible',
        'baseUrl': 'https://example.test',
        'model': 'm',
      },
    );
    expect(readOnly.mode, AssistantPermissionMode.readonly);
  });
}
