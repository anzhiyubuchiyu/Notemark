import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import 'aoci_graph_source.dart';
import 'assistant_aoci_dialog.dart';
import 'assistant_aoci_runtime.dart';
import 'assistant_navigation_pane.dart';
import 'assistant_service.dart';

typedef AssistantAociScope = ({String spaceId, String projectId, String root});
typedef AssistantAociGraphData = ({AociGraphSnapshot? index, String status});

/// 官方治理事实：基线是否存在、治理是否对齐。
///
/// 目录索引直读的路径自己解析 `aoci.txt` 就能拿到条目，但拿不到治理结论；
/// 这里只向 AOCI 引擎问一次状态，索引仍由调用方从目录里读，避免重复解析。
typedef AssistantAociGovernance = ({bool baselineExists, bool aligned});

/// 官方治理事实的来源；没有可接入的 AOCI 仓库时返回 null。
final assistantAociGovernanceProvider = FutureProvider.autoDispose
    .family<AssistantAociGovernance?, String>((ref, root) async {
      final AssistantService service = ref.watch(assistantServiceProvider);
      final AssistantAociRuntime runtime = service.aoci;
      final subscription = runtime.changes.listen((_) => ref.invalidateSelf());
      ref.onDispose(subscription.cancel);
      final AssistantAociProject? binding = await runtime.matchWorkspace(root);
      if (binding == null) return null;
      final inspected = await runtime.inspect(binding);
      final Object? governance = inspected.status['governance'];
      return (
        baselineExists: inspected.status['baseline_exists'] == true,
        aligned: governance is Map && governance['aligned'] == true,
      );
    });

final assistantAociGraphProvider = FutureProvider.autoDispose
    .family<AssistantAociGraphData?, AssistantAociScope>((ref, scope) async {
      final AssistantService service = ref.watch(assistantServiceProvider);
      final AssistantAociRuntime runtime = service.aoci;
      final subscription = runtime.changes.listen((_) => ref.invalidateSelf());
      ref.onDispose(subscription.cancel);
      final AssistantAociProject? binding = await runtime.matchWorkspace(
        scope.root,
      );
      if (binding == null) return null;
      final inspected = await runtime.inspect(binding);
      final File manifest = File(inspected.indexPath);
      if (!await manifest.exists()) return (index: null, status: '等待初始化');
      if (!p.equals(
        await manifest.resolveSymbolicLinks(),
        inspected.indexPath,
      )) {
        throw const FormatException('索引路径不能经过链接。');
      }
      final AociGraphSnapshot index = await AociGraphSource.read(
        inspected.indexPath,
      );
      final Object? governance = inspected.status['governance'];
      final String status = aociGovernanceStatus(
        baselineExists: inspected.status['baseline_exists'] == true,
        aligned: governance is Map && governance['aligned'] == true,
        hasEntries: index.entries.isNotEmpty,
      );
      return (index: index, status: status);
    });

/// 把官方治理事实译成来源条上的状态文案。
///
/// 目录直读与托管扫描共用这一处判定，两条来源的状态口径不会再分叉。
String aociGovernanceStatus({
  required bool baselineExists,
  required bool aligned,
  required bool hasEntries,
}) {
  if (!baselineExists) return '待建立基线';
  if (aligned) return '治理对齐';
  return hasEntries ? '待维护' : '等待模型创作';
}

Future<({ProjectDescriptor project, AssistantConversation conversation})?>
openAociWorkflow({
  required BuildContext context,
  required WidgetRef ref,
  required String spaceId,
  required String? projectId,
  required ProjectDescriptor? project,
  required AssistantAociTask task,
}) async {
  bool isCurrent() =>
      context.mounted && ref.read(activeSpaceProvider)?.id == spaceId;
  final AssistantService service = ref.read(assistantServiceProvider);
  final AssistantAociRuntime runtime = service.aoci;
  final AssistantAociProject? binding =
      await showNotemarkDialog<AssistantAociProject>(
        context: context,
        builder: (context) => AssistantAociSetupDialog(
          project: project,
          binding: null,
          runtime: runtime,
          task: task,
        ),
      );
  if (binding == null || !isCurrent()) return null;
  final AppDependencies dependencies = ref.read(appDependenciesProvider);
  final int now = dependencies.clock.nowMs();
  // 未选中已有项目时，项目标识按仓库路径派生，与工作目录项目同一套规则：
  // 同一仓库在 Agent 与记忆图谱里是同一个项目，重复绑定也不会另建项目。
  final ProjectDescriptor selected =
      project?.copyWith(rootPath: binding.root) ??
      ProjectDescriptor(
        id: projectId ?? service.workspaceProjectId(binding.root),
        name: service.workspaceLabel(binding.root),
        spaceId: spaceId,
        rootPath: binding.root,
        createdMs: now,
      );
  await service.saveProject(spaceId, selected);
  final AssistantConversation conversation = await service.createConversation(
    spaceId,
    id: dependencies.ids.newId(),
    nowMs: now,
    workspaceDirectory: binding.root,
    title: 'AOCI · ${selected.name} · ${task.label}',
    projectId: selected.id,
    initialDraft: task.draft(binding),
  );
  if (!isCurrent()) return null;
  ref.invalidate(assistantNavigationConversationsProvider);
  return (project: selected, conversation: conversation);
}
