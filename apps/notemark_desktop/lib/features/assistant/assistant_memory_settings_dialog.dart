import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';

/// AI 记忆设置：运行时记忆开关。
class AssistantMemorySettingsDialog extends StatefulWidget {
  const AssistantMemorySettingsDialog({super.key, required this.config});
  final AiProviderConfig config;
  @override
  State<AssistantMemorySettingsDialog> createState() =>
      _AssistantMemorySettingsDialogState();
}

class _AssistantMemorySettingsDialogState
    extends State<AssistantMemorySettingsDialog> {
  late bool _save;
  @override
  void initState() {
    super.initState();
    _save = widget.config.runtimeMemoryEnabled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('AI 记忆设置'),
    content: SizedBox(
      width: 500,
      child: AssistantMemorySettingsView(
        enabled: _save,
        onChanged: (bool value) => setState(() => _save = value),
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(
          context,
        ).pop(widget.config.copyWith(runtimeMemoryEnabled: _save)),
        child: const Text('保存'),
      ),
    ],
  );
}

/// 运行时记忆开关的可嵌入视图，实际读写范围由应用数据权限决定。
class AssistantMemorySettingsView extends StatelessWidget {
  const AssistantMemorySettingsView({
    super.key,
    required this.enabled,
    required this.onChanged,
  });

  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('模型自主运行时记忆'),
      subtitle: const Text('自主保存长期偏好与已确认的决定，并检索相关历史。读写范围受记忆库权限限制。'),
      value: enabled,
      onChanged: onChanged,
    );
  }
}
