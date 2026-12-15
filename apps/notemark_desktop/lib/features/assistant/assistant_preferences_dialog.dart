import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// AI 偏好：最大工具轮次与「对话进行中，发送按钮」行为。
///
/// 执行模式与写入授权由输入区「应用权限」面板统一编辑，这里不再提供。
class AssistantPreferencesDialog extends StatefulWidget {
  const AssistantPreferencesDialog({super.key, required this.config});
  final AiProviderConfig config;
  @override
  State<AssistantPreferencesDialog> createState() =>
      _AssistantPreferencesDialogState();
}

class _AssistantPreferencesDialogState
    extends State<AssistantPreferencesDialog> {
  late final TextEditingController _turns;
  late AssistantSendWhileRunning _sendWhileRunning;
  String? _error;

  @override
  void initState() {
    super.initState();
    _turns = TextEditingController(text: '${widget.config.maxTurns}');
    _sendWhileRunning = widget.config.sendWhileRunning;
  }

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  void _save() {
    final int? turns = int.tryParse(_turns.text.trim());
    if (turns == null || turns < 1 || turns > 1024) {
      setState(() => _error = '最大工具轮次须为 1–1024 的整数。');
      return;
    }
    Navigator.of(context).pop(
      widget.config.copyWith(
        maxTurns: turns,
        sendWhileRunning: _sendWhileRunning,
      ),
    );
  }

  /// 繁忙时的发送行为：左侧标题与说明，右侧圆角下拉。
  ///
  /// Enter 与发送按钮按这里的设置执行；Cmd/Ctrl+Enter 使用另一种行为，
  /// 因此运行中可以临时反向选择「排队 / 插话」。
  Widget _buildSendBehaviorRow(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '繁忙时的发送行为',
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '智能体运行时 Enter 键和发送按钮的行为；Cmd/Ctrl+Enter 使用另一行为',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        PopupMenuButton<AssistantSendWhileRunning>(
          initialValue: _sendWhileRunning,
          tooltip: '繁忙时的发送行为',
          onSelected: (AssistantSendWhileRunning value) =>
              setState(() => _sendWhileRunning = value),
          itemBuilder: (BuildContext context) =>
              <PopupMenuEntry<AssistantSendWhileRunning>>[
                for (final AssistantSendWhileRunning mode
                    in AssistantSendWhileRunning.values)
                  PopupMenuItem<AssistantSendWhileRunning>(
                    value: mode,
                    child: Row(
                      children: <Widget>[
                        Expanded(child: Text(_sendWhileRunningLabel(mode))),
                        if (mode == _sendWhileRunning)
                          IconTheme(
                            data: IconThemeData(
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            child: const LucideIcon('check'),
                          ),
                      ],
                    ),
                  ),
              ],
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm + 1,
            ),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  _sendWhileRunningLabel(_sendWhileRunning),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(width: AppSpacing.xs),
                IconTheme(
                  data: IconThemeData(size: 16, color: scheme.onSurfaceVariant),
                  child: const LucideIcon('chevron-down'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _sendWhileRunningLabel(AssistantSendWhileRunning mode) =>
      switch (mode) {
        AssistantSendWhileRunning.queue => '排队发送',
        AssistantSendWhileRunning.steer => '插话发送',
      };

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: const Text('AI 偏好'),
      // 字段之间留出固定间距，标签、输入框与说明文字各自成组，避免相邻两组贴在一起。
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _turns,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '最大工具轮次',
                helperText: '默认 128，范围 1–1024',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: _buildSendBehaviorRow(theme),
            ),
            const Divider(height: 1),
            // 保存失败的提示按行展开收起，不会让按钮突然换位。
            NotemarkAnimatedExpand(
              expanded: _error != null,
              duration: AppDuration.fast,
              child: Padding(
                padding: const EdgeInsets.only(top: AppSpacing.md),
                child: Text(
                  _error ?? '',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
