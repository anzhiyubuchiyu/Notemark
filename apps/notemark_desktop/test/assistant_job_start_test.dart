import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_ui_tools.dart';
import 'package:path/path.dart' as p;

/// 后台任务桌面桥：cwd 解析、启动失败的同步返回与任务登记。
void main() {
  final Provider<DesktopAssistantUiToolBridge> bridgeProvider =
      Provider<DesktopAssistantUiToolBridge>(
        (Ref ref) => DesktopAssistantUiToolBridge(ref),
      );

  ProviderContainer container() {
    final ProviderContainer container = ProviderContainer();
    addTearDown(container.dispose);
    return container;
  }

  String printCwdCommand() => Platform.isWindows ? 'cd' : 'pwd';

  String shell() => Platform.isWindows ? 'cmd' : 'bash';

  Future<JobView> waitSettled(JobRegistry registry, String id) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 15));
    while (DateTime.now().isBefore(deadline)) {
      final JobView? view = registry.view(id);
      if (view != null && !view.running) return view;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('等待后台任务结算超时');
  }

  late Directory workspace;
  setUp(() {
    workspace = Directory.systemTemp.createTempSync('notemark_job_start_');
    Directory(
      p.join(workspace.path, 'packages', 'notemark_ai'),
    ).createSync(recursive: true);
  });
  tearDown(() {
    if (workspace.existsSync()) workspace.deleteSync(recursive: true);
  });

  test('相对 cwd 按会话工作目录解析，任务在该目录启动', () async {
    final ProviderContainer c = container();
    final DesktopAssistantUiToolBridge bridge = c.read(bridgeProvider);
    final Map<String, dynamic> result = await bridge.startJob(
      <String, dynamic>{
        'command': printCwdCommand(),
        'shell': shell(),
        'cwd': 'packages/notemark_ai',
      },
      spaceId: 's',
      conversationId: 'conv-1',
      workspaceDirectory: workspace.path,
    );
    expect(result['ok'], isTrue, reason: '${result['error']}');

    final JobRegistry registry = c.read(jobRegistryProvider);
    final String id = result['job_id'] as String;
    final JobView settled = await waitSettled(registry, id);
    expect(settled.status, JobStatus.completed);
    expect(settled.exitCode, 0);
    final JobRead read = await registry.read(id);
    expect(
      read.text,
      contains(p.join(workspace.path, 'packages', 'notemark_ai')),
      reason: '相对路径不能落到应用进程的当前目录',
    );
  });

  test('省略 cwd 时在会话工作目录启动', () async {
    final ProviderContainer c = container();
    final DesktopAssistantUiToolBridge bridge = c.read(bridgeProvider);
    final Map<String, dynamic> result = await bridge.startJob(
      <String, dynamic>{'command': printCwdCommand(), 'shell': shell()},
      spaceId: 's',
      conversationId: 'conv-1',
      workspaceDirectory: workspace.path,
    );
    expect(result['ok'], isTrue, reason: '${result['error']}');
    final JobRegistry registry = c.read(jobRegistryProvider);
    final JobView settled = await waitSettled(
      registry,
      result['job_id'] as String,
    );
    final JobRead read = await registry.read(settled.id);
    expect(read.text, contains(workspace.path));
  });

  test('起始目录不存在时同步回答错误，不登记任何任务', () async {
    final ProviderContainer c = container();
    final DesktopAssistantUiToolBridge bridge = c.read(bridgeProvider);
    final Map<String, dynamic> result = await bridge.startJob(
      <String, dynamic>{
        'command': 'echo hi',
        'shell': shell(),
        'cwd': 'missing/sub',
      },
      spaceId: 's',
      conversationId: 'conv-1',
      workspaceDirectory: workspace.path,
    );
    expect(result['ok'], isFalse);
    expect('${result['error']}', contains('起始目录不存在'));
    expect(
      '${result['error']}',
      contains(p.join(workspace.path, 'missing', 'sub')),
    );
    expect(c.read(jobRegistryProvider).list(), isEmpty);
  });
}
