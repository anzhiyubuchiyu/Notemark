import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_activity_sidebar.dart';

JobView _job({
  required JobStatus status,
  int startedAt = 1000,
  int? finishedAt,
}) => JobView(
  id: 'powershell-0123456789abcdef',
  kind: 'powershell',
  label: 'dart test',
  owner: 'space\u0001conversation',
  status: status,
  startedAt: startedAt,
  finishedAt: finishedAt,
);

/// 侧栏「后台任务」行的状态文案：耗时在结算时刻冻结。
void main() {
  test('运行中的后台任务按当前时刻计时', () {
    expect(
      formatJobStatusLine(_job(status: JobStatus.running), nowMs: 61000),
      '运行中 · 01:00',
    );
  });

  test('已完成的后台任务停在结束时刻，不随当前时刻增长', () {
    final JobView job = _job(
      status: JobStatus.completed,
      startedAt: 1000,
      finishedAt: 40000,
    );
    expect(formatJobStatusLine(job, nowMs: 40000), '已完成 · 00:39');
    expect(
      formatJobStatusLine(job, nowMs: 999999),
      '已完成 · 00:39',
      reason: '结算后的耗时取结束时刻，与侧栏每秒重建无关',
    );
  });

  test('已停止的任务同样冻结在结束时刻', () {
    final JobView killed = _job(
      status: JobStatus.killed,
      startedAt: 1000,
      finishedAt: 5000,
    );
    expect(formatJobStatusLine(killed, nowMs: 999999), '已停止 · 00:04');
  });

  test('停止中尚无结束时刻，仍按当前时刻计时', () {
    expect(
      formatJobStatusLine(_job(status: JobStatus.stopping), nowMs: 31000),
      '停止中 · 00:30',
    );
  });

  test('耗时按两位分钟与两位秒显示，跨分钟不拆行', () {
    expect(
      formatJobStatusLine(_job(status: JobStatus.running), nowMs: 623000),
      '运行中 · 10:22',
    );
  });
}
