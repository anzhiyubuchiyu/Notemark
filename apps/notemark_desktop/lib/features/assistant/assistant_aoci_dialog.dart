import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_aoci_runtime.dart';

class AssistantAociSetupDialog extends StatefulWidget {
  const AssistantAociSetupDialog({
    super.key,
    required this.project,
    required this.binding,
    required this.runtime,
    required this.task,
  });

  final ProjectDescriptor? project;
  final AssistantAociProject? binding;
  final AssistantAociRuntime runtime;
  final AssistantAociTask task;

  @override
  State<AssistantAociSetupDialog> createState() =>
      _AssistantAociSetupDialogState();
}

class _AssistantAociSetupDialogState extends State<AssistantAociSetupDialog> {
  late String _root = widget.binding?.root ?? widget.project?.rootPath ?? '';
  late String _executable = widget.binding?.executable ?? '';
  bool _checking = false;
  bool _locating = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_locateBundled);
  }

  /// 优先使用随应用发布的引擎，用户无需另装。
  Future<void> _locateBundled() async {
    if (_executable.isNotEmpty && await File(_executable).exists()) {
      if (mounted) setState(() => _locating = false);
      return;
    }
    final String? bundled = await AssistantAociProject.locateBundled();
    if (!mounted) return;
    setState(() {
      if (bundled != null && bundled.isNotEmpty) _executable = bundled;
      _locating = false;
    });
  }

  Future<void> _chooseRoot() async {
    final String? path = await getDirectoryPath(
      initialDirectory: _root.isEmpty ? null : _root,
      confirmButtonText: '使用仓库根目录',
    );
    if (path != null && mounted) setState(() => _root = path);
  }

  Future<void> _openAgent() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final AssistantAociProject binding = await AssistantAociProject.resolve(
        _root,
        _executable,
      );
      await widget.runtime.validateProject(binding);
      // 空仓库没有可自动探测的索引，只授权这次显式初始化会话。
      widget.runtime.authorizeBootstrap(binding);
      if (mounted) Navigator.of(context).pop(binding);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is FormatException ? error.message : '$error';
        _checking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: Text('AOCI · ${widget.task.label}'),
      content: SizedBox(
        width: 520,
        child: NotemarkScrollbar(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: AppScrollbar.gap),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.project?.name ?? '从仓库创建 NoteMark 项目',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: AppSpacing.md),
                _pathRow('仓库根目录', _root, _chooseRoot),
                const Divider(height: AppSpacing.lg),
                Row(
                  children: <Widget>[
                    const Expanded(child: Text('AOCI 认知引擎 · 内置')),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                const Text(
                  '发送预填任务后，Agent 按 AOCI 指引读取项目并写入索引。需要写入时，在输入区的「应用权限」里选择「编辑」或「全部权限」。',
                ),
                // 查找状态与错误提示随引擎探测结果切换：文案交叉淡入，出现时不撑开布局。
                // 状态行按检测进度交叉淡入，错误提示按行展开。
                NotemarkFadeSwitcher(
                  alignment: Alignment.topLeft,
                  child: KeyedSubtree(
                    key: ValueKey<String>(
                      _locating
                          ? 'aoci-locating'
                          : (_executable.isEmpty
                                ? 'aoci-missing'
                                : 'aoci-ready'),
                    ),
                    child: !_locating && _executable.isEmpty
                        ? Text(
                            '未找到内置引擎，请检查安装是否完整。',
                            style: TextStyle(color: theme.colorScheme.error),
                          )
                        : _locating
                        ? Text(
                            '正在查找内置引擎…',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                NotemarkAnimatedExpand(
                  expanded: _error != null,
                  duration: AppDuration.fast,
                  child: Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.sm),
                    child: Text(
                      _error ?? '',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed:
              _checking || _locating || _root.isEmpty || _executable.isEmpty
              ? null
              : _openAgent,
          child: Text(_checking ? '正在检查引擎…' : '打开项目 Agent'),
        ),
      ],
    );
  }

  Widget _pathRow(String label, String path, VoidCallback pick) => Row(
    children: <Widget>[
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: AppSpacing.xs),
            AppSelectableText(path.isEmpty ? '尚未选择' : path),
          ],
        ),
      ),
      TextButton(onPressed: _checking ? null : pick, child: Text('选择$label')),
    ],
  );
}

/// AOCI 的保护性事务由当前会话的人类用户裁决。
Future<Map<String, dynamic>> showAociApproval(
  BuildContext context,
  Map<String, dynamic> params,
) async {
  const Map<String, dynamic> cancelled = <String, dynamic>{'action': 'cancel'};
  if (params['mode'] != null && params['mode'] != 'form') return cancelled;
  if (params case {
    'message': final String message,
    'requestedSchema': {
      'type': 'object',
      'required': ['decision'],
      'properties': {
        'decision': {'type': 'string', 'enum': ['approve', 'reject']},
        'note': {'type': 'string'},
      },
    },
  }) {
    final String? decision = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('AOCI 请求批准变更'),
        content: SizedBox(
          width: 520,
          child: NotemarkScrollbar(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(right: AppScrollbar.gap),
              child: AppSelectableText(message),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('暂不决定'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop('reject'),
            child: const Text('拒绝变更'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop('approve'),
            child: const Text('批准变更'),
          ),
        ],
      ),
    );
    if (decision == null) return cancelled;
    return <String, dynamic>{
      'action': 'accept',
      'content': <String, String>{'decision': decision},
    };
  }
  return cancelled;
}
