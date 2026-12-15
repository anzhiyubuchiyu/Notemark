import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

AssistantService _service(Directory root) => AssistantService(
  paths: NotemarkV2PathsImpl(root.path),
  secureStorage: _MemorySecureStorage(),
);

void main() {
  test('后台命令模型往返保留残留进程与状态', () {
    const AssistantBackgroundCommand command = AssistantBackgroundCommand(
      id: 'call-1',
      conversationId: 'conv-1',
      toolName: 'bash',
      command: 'npm run dev\n--port 5173',
      cwd: 'C:\\repo',
      startedAtMs: 1000,
      endedAtMs: 4000,
      status: AssistantCommandStatus.done,
      shellPid: 200,
      leftovers: <AssistantCommandProcess>[
        AssistantCommandProcess(pid: 201, name: 'node.exe'),
      ],
    );
    final AssistantBackgroundCommand restored =
        AssistantBackgroundCommand.fromJson(command.toJson());
    expect(restored.id, 'call-1');
    expect(restored.status, AssistantCommandStatus.done);
    expect(restored.shellPid, 200);
    expect(restored.leftovers.single.pid, 201);
    expect(restored.summary, 'npm run dev', reason: '摘要取命令行首行');
    expect(restored.elapsedMs, 3000);
    expect(restored.isActive, isTrue, reason: '仍有残留进程时还需要用户处理');
  });

  test('命令状态映射到运行中与是否仍需处理', () {
    expect(AssistantCommandStatus.fromWire('running').isRunning, isTrue);
    expect(AssistantCommandStatus.fromWire('done').isRunning, isFalse);
    expect(
      AssistantCommandStatus.fromWire('killed'),
      AssistantCommandStatus.killed,
    );
    expect(AssistantCommandStatus.fromWire('未知').name, 'done');
    const AssistantBackgroundCommand running = AssistantBackgroundCommand(
      id: 'a',
      status: AssistantCommandStatus.running,
      startedAtMs: 1000,
    );
    expect(running.isActive, isTrue);
    const AssistantBackgroundCommand finished = AssistantBackgroundCommand(
      id: 'b',
      status: AssistantCommandStatus.done,
      startedAtMs: 1000,
      endedAtMs: 2000,
    );
    expect(finished.isActive, isFalse, reason: '结束且无残留进程的命令不需要留在列表里');
  });

  test('worker 未启动时后台命令查询不拉起进程且返回空列表', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_bg_cmd_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final AssistantService service = _service(root);
    addTearDown(service.dispose);
    final List<AssistantBackgroundCommand> commands = await service
        .backgroundCommands('s1', 'c1');
    expect(commands, isEmpty);
    expect(
      await service.backgroundCommands('s1', 'c1'),
      isEmpty,
      reason: '重复查询同样不应启动 worker',
    );
  });

  test('worker 快照里不再有的命令从面板消失', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_bg_sync_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final AssistantService service = _service(root);
    addTearDown(service.dispose);
    const AssistantBackgroundCommand command = AssistantBackgroundCommand(
      id: 'call-1',
      conversationId: 'c1',
      toolName: 'bash',
      command: 'npm run dev',
      startedAtMs: 1000,
      endedAtMs: 4000,
      status: AssistantCommandStatus.done,
      leftovers: <AssistantCommandProcess>[
        AssistantCommandProcess(pid: 201, name: 'node.exe'),
      ],
    );
    service.syncBackgroundCommandsForTest(
      's1',
      'c1',
      <AssistantBackgroundCommand>[command],
    );
    expect(
      await service.backgroundCommands('s1', 'c1'),
      hasLength(1),
      reason: '快照里的记录进入进程内缓存',
    );

    // 残留进程退出后 worker 不再上报这条记录，宿主不能继续挂着旧条目。
    service.syncBackgroundCommandsForTest(
      's1',
      'c1',
      const <AssistantBackgroundCommand>[],
    );
    expect(await service.backgroundCommands('s1', 'c1'), isEmpty);
  });

  test('命令变化流只在该空间有记录变化时通知', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_bg_flow_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final AssistantService service = _service(root);
    addTearDown(service.dispose);
    final List<AssistantBackgroundCommandChange> changes =
        <AssistantBackgroundCommandChange>[];
    final subscription = service.backgroundCommandChanges.listen(changes.add);
    addTearDown(subscription.cancel);
    // 无 worker 时停止未知命令只清理进程内记录，不抛异常。
    await service.stopBackgroundCommand('s1', 'c1', commandId: 'missing');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(changes.length, 1);
    expect(changes.single.spaceId, 's1');
    expect(changes.single.conversationId, 'c1', reason: '事件带会话维度，侧栏才能只刷新自己的会话');
  });
}
