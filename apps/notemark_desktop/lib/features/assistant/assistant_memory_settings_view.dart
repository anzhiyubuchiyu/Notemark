import 'package:material_ui/material_ui.dart';

/// 运行时记忆开关的可嵌入视图，实际读写范围由应用数据权限决定。
///
/// 记忆图谱设置页复用此视图，避免同一开关在不同入口各写一遍。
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
