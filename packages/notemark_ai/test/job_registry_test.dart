import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:notemark_ai/notemark_ai.dart';

/// 轮询等待任务离开运行态（避免广播流“订阅晚于结算”的竞态）。
Future<JobView> _waitSettled(JobRegistry reg, String id) async {
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 15));
  while (DateTime.now().isBefore(deadline)) {
    final JobView? view = reg.view(id);
    if (view != null && !view.running) return view;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('等待任务结算超时');
}

({String exe, List<String> args}) _echo(String text) => Platform.isWindows
    ? (exe: 'cmd', args: <String>['/c', 'echo $text'])
    : (exe: 'sh', args: <String>['-c', 'echo $text']);

void main() {
  late JobRegistry reg;
  setUp(() => reg = JobRegistry());
  tearDown(() => reg.dispose());

  test('命令作为 job 运行：进程退出即完成，输出可读', () async {
    final echo = _echo('hello-job');
    final JobView view = await reg.start(
      JobSpec(
        kind: 'bash',
        label: 'echo hello-job',
        executable: echo.exe,
        arguments: echo.args,
        owner: 's1',
      ),
    );
    expect(view.status, JobStatus.running);

    final JobView settled = await _waitSettled(reg, view.id);
    expect(settled.status, JobStatus.completed);
    expect(settled.exitCode, 0);

    final JobRead read = await reg.read(view.id);
    expect(read.text, contains('hello-job'));
    expect(read.nextOffset, greaterThan(0));
  });

  test('结算通过事件流广播一次', () async {
    final echo = _echo('done');
    final Future<JobSettled> settledFuture = reg.settled.first;
    final JobView view = await reg.start(
      JobSpec(
        kind: 'bash',
        label: 'echo done',
        executable: echo.exe,
        arguments: echo.args,
        owner: 's1',
      ),
    );
    final JobSettled settled = await settledFuture.timeout(
      const Duration(seconds: 15),
    );
    expect(settled.view.id, view.id);
    expect(settled.view.status, JobStatus.completed);
  });

  test('kill 长任务 → killed', () async {
    final JobView view = Platform.isWindows
        ? await reg.start(
            const JobSpec(
              kind: 'bash',
              label: 'ping',
              executable: 'ping',
              arguments: <String>['-n', '30', '127.0.0.1'],
              owner: 's1',
            ),
          )
        : await reg.start(
            const JobSpec(
              kind: 'bash',
              label: 'sleep',
              executable: 'sleep',
              arguments: <String>['30'],
              owner: 's1',
            ),
          );
    await reg.kill(view.id, reason: '用户停止');
    final JobView settled = await _waitSettled(reg, view.id);
    expect(settled.status, JobStatus.killed);
  });

  test('read(wait) 阻塞到有输出/结算', () async {
    final echo = _echo('x');
    final JobView view = await reg.start(
      JobSpec(kind: 'bash', label: 'x', executable: echo.exe, arguments: echo.args),
    );
    final JobRead read = await reg.read(
      view.id,
      wait: const Duration(seconds: 15),
    );
    expect(read.text, contains('x'));
    expect(read.view.status, JobStatus.completed);
  });

  test('进程无法启动：返回失败投影，但不登记任务、不广播结算事件', () async {
    final List<JobSettled> events = <JobSettled>[];
    final StreamSubscription<JobSettled> subscription = reg.settled.listen(
      events.add,
    );
    addTearDown(subscription.cancel);
    final JobView view = await reg.start(
      const JobSpec(
        kind: 'bash',
        label: 'missing',
        executable: 'notemark-no-such-executable-9f3c',
        owner: 's1',
      ),
    );
    expect(view.status, JobStatus.failed);
    expect(view.detail, contains('notemark-no-such-executable-9f3c'));
    expect(reg.list(), isEmpty, reason: '进程没起来就没有后台任务');
    expect(reg.view(view.id), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(events, isEmpty, reason: '启动失败已随结果同步返回，不再广播结算');
  });
}
