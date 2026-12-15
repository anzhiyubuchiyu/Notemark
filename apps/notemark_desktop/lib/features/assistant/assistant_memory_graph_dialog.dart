import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_memory_graph_view.dart';
import 'assistant_service.dart';

/// 记忆图谱：三维投影 + 模块操作。
class AssistantMemoryGraphDialog extends StatefulWidget {
  const AssistantMemoryGraphDialog({
    super.key,
    required this.service,
    required this.spaceId,
  });

  final AssistantService service;
  final String spaceId;

  @override
  State<AssistantMemoryGraphDialog> createState() =>
      AssistantMemoryGraphDialogState();
}

class AssistantMemoryGraphDialogState
    extends State<AssistantMemoryGraphDialog> {
  final TextEditingController _newName = TextEditingController();
  List<AssistantMemoryModule> _modules = <AssistantMemoryModule>[];
  Map<String, int> _counts = <String, int>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  @override
  void dispose() {
    _newName.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final List<AssistantMemoryModule> modules = await widget.service
          .loadMemoryModules(widget.spaceId);
      final Map<String, int> counts = await widget.service.memoryModuleCounts(
        widget.spaceId,
        <String>[
          for (final AssistantMemoryModule module in modules) module.name,
        ],
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _modules = modules;
        _counts = counts;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _loading = false;
        });
      }
    }
  }

  Future<void> _create() async {
    final String name = _newName.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '模块名称不能为空。');
      return;
    }
    await widget.service.createMemoryModule(widget.spaceId, name);
    _newName.clear();
    await _load();
  }

  Future<void> _rename(AssistantMemoryModule module) async {
    final TextEditingController controller = TextEditingController(
      text: module.name,
    );
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名模块'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: '模块名称',
            border: OutlineInputBorder(),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || name == module.name) {
      return;
    }
    await widget.service.renameMemoryModule(
      widget.spaceId,
      module.id,
      module.name,
      name,
    );
    await _load();
  }

  Future<void> _delete(AssistantMemoryModule module) async {
    await widget.service.deleteMemoryModule(
      widget.spaceId,
      module.id,
      module.name,
    );
    await _load();
  }

  Future<void> _flatten(AssistantMemoryModule module) async {
    await widget.service.flattenMemoryModule(widget.spaceId, module.name);
    await _load();
  }

  Future<void> _merge(AssistantMemoryModule source) async {
    final List<AssistantMemoryModule> others = _modules
        .where((AssistantMemoryModule module) => module.id != source.id)
        .toList();
    if (others.isEmpty) {
      setState(() => _error = '没有可合并的目标模块。');
      return;
    }
    final AssistantMemoryModule? target =
        await showNotemarkDialog<AssistantMemoryModule>(
          context: context,
          builder: (BuildContext context) => SimpleDialog(
            title: const Text('合并到'),
            children: <Widget>[
              for (final AssistantMemoryModule module in others)
                SimpleDialogOption(
                  onPressed: () => Navigator.of(context).pop(module),
                  child: Text(module.name),
                ),
            ],
          ),
        );
    if (target == null) {
      return;
    }
    await widget.service.mergeMemoryModules(
      widget.spaceId,
      source.id,
      source.name,
      target.name,
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: const Text('管理记忆模块'),
      content: SizedBox(
        width: 760,
        height: 640,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(
                    height: 280,
                    child: _modules.isEmpty
                        ? const Center(child: Text('暂无记忆模块'))
                        : AssistantMemoryGraph3D(modules: _modules),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _newName,
                          decoration: const InputDecoration(
                            labelText: '新模块名称',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      FilledButton(onPressed: _create, child: const Text('创建')),
                    ],
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.sm),
                      child: Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  const SizedBox(height: AppSpacing.sm),
                  Expanded(
                    child: NotemarkScrollbar(
                      child: ListView.builder(
                        // 内容右侧留出滚动条间距，拇指不压住行尾操作。
                        padding: const EdgeInsets.only(right: AppScrollbar.gap),
                        itemCount: _modules.length,
                        itemBuilder: (BuildContext context, int index) {
                          final AssistantMemoryModule module = _modules[index];
                          return ListTile(
                            dense: true,
                            title: Text(module.name),
                            subtitle: Text('${_counts[module.name] ?? 0} 条消息'),
                            trailing: PopupMenuButton<String>(
                              onSelected: (String action) {
                                switch (action) {
                                  case 'rename':
                                    _rename(module);
                                  case 'merge':
                                    _merge(module);
                                  case 'flatten':
                                    _flatten(module);
                                  case 'delete':
                                    _delete(module);
                                }
                              },
                              itemBuilder: (BuildContext context) =>
                                  const <PopupMenuEntry<String>>[
                                    PopupMenuItem<String>(
                                      value: 'rename',
                                      child: Text('重命名'),
                                    ),
                                    PopupMenuItem<String>(
                                      value: 'merge',
                                      child: Text('合并'),
                                    ),
                                    PopupMenuItem<String>(
                                      value: 'flatten',
                                      child: Text('扁平化'),
                                    ),
                                    PopupMenuItem<String>(
                                      value: 'delete',
                                      child: Text('删除'),
                                    ),
                                  ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
