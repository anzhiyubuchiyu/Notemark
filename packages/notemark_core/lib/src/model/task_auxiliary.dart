import 'package:meta/meta.dart';

/// 任务节点问题（执行期发现的错误）。
@immutable
class TaskNodeIssue {
  const TaskNodeIssue({
    required this.id,
    required this.taskNodeId,
    required this.message,
    required this.createdMs,
    this.updatedMs = 0,
    this.deletedAtMs,
    this.severity = 'error',
  });

  final String id;
  final String taskNodeId;
  final String message;
  final int createdMs;
  final int updatedMs;
  final int? deletedAtMs;
  final String severity;
}