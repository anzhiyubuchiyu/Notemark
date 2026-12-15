import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../assistant/assistant_service.dart';
import '../assistant/assistant_settings_dialogs.dart';

/// 供应商编辑页：从 AI 配置列表进入，编辑档案名称与连接、模型参数。
///
/// 系统提示词不在本页：它是全局的，只在「项目指令」里编辑。
///
/// 编辑已有档案时底部左端是「删除配置」：二次确认后连同该档案的密钥一起删除并
/// 回到列表；列表里只剩一个档案时该入口禁用，保证始终有可用配置。
class AiProviderEditorPage extends StatefulWidget {
  const AiProviderEditorPage({
    super.key,
    required this.service,
    required this.onCancel,
    required this.onSaved,
    this.profile,
    this.suggestedName = '',
    this.canDelete = true,
    this.onDeleted,
  });

  final AssistantService service;

  final VoidCallback onCancel;

  /// 保存成功后的回调：回到 AI 配置列表并刷新。
  final VoidCallback onSaved;

  /// 删除成功后的回调：回到 AI 配置列表并刷新；省略时按 [onSaved] 处理。
  final VoidCallback? onDeleted;

  /// 要编辑的档案；null 表示新建。
  final AiProviderProfile? profile;

  /// 新建时的建议名称。
  final String suggestedName;

  /// 是否允许删除这个档案；false 时「删除配置」禁用并提示至少保留一个。
  final bool canDelete;

  @override
  State<AiProviderEditorPage> createState() => _AiProviderEditorPageState();
}

class _AiProviderEditorPageState extends State<AiProviderEditorPage> {
  bool _saving = false;
  bool _deleting = false;
  String? _error;

  Future<void> _save(String name, AiProviderConfig config) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final AiProviderProfile? profile = widget.profile;
      if (profile == null) {
        await widget.service.createProviderProfile(
          name: name,
          config: config,
          makeActive: true,
        );
      } else {
        await widget.service.saveProviderProfile(
          profile.copyWith(name: name, config: config),
        );
      }
      if (!mounted) return;
      setState(() => _saving = false);
      widget.onSaved();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存失败：$error';
      });
    }
  }

  /// 删除当前档案：二次确认后删配置与密钥，并回到 AI 配置列表。
  Future<void> _delete() async {
    final AiProviderProfile? profile = widget.profile;
    if (profile == null || _saving || _deleting) return;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除这个供应商配置？'),
        content: Text('将删除「${profile.effectiveName}」的配置与保存的密钥；删除后密钥无法恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _deleting = true;
      _error = null;
    });
    try {
      await widget.service.deleteProviderProfile(profile.id);
      if (!mounted) return;
      setState(() => _deleting = false);
      (widget.onDeleted ?? widget.onSaved)();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _deleting = false;
        _error = '删除失败：$error';
      });
    }
  }

  /// 底部动作行左端的「删除配置」；只剩一个档案时禁用并给出原因。
  Widget? _deleteAction(BuildContext context) {
    if (widget.profile == null) return null;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool enabled = widget.canDelete && !_deleting;
    final Widget button = OutlinedButton.icon(
      key: const ValueKey<String>('ai-provider-delete'),
      onPressed: enabled ? () => unawaited(_delete()) : null,
      icon: LucideIcon(
        'trash-2',
        size: 15,
        color: enabled ? scheme.error : null,
      ),
      label: Text(
        _deleting ? '删除中…' : '删除配置',
        style: enabled ? TextStyle(color: scheme.error) : null,
      ),
    );
    if (widget.canDelete) return button;
    return Tooltip(message: '至少保留一个供应商配置', child: button);
  }

  @override
  Widget build(BuildContext context) {
    final AiProviderProfile? profile = widget.profile;
    final bool creating = profile == null;
    final String name = creating ? widget.suggestedName : profile.effectiveName;
    final AiProviderConfig config =
        profile?.config ?? widget.service.defaultConfig();
    return Column(
      key: const ValueKey<String>('ai-provider-editor'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _header(
          context,
          title: creating ? '新建供应商' : name,
          backTooltip: '返回 AI 配置',
          onBack: widget.onCancel,
        ),
        // 保存进度条与错误提示按状态纵向展开，出现与消失都不跳行。
        NotemarkAnimatedExpand(
          expanded: _saving,
          duration: AppDuration.fast,
          fade: false,
          child: const LinearProgressIndicator(minHeight: 2),
        ),
        NotemarkAnimatedExpand(
          expanded: _error != null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              0,
              AppSpacing.xl,
              AppSpacing.sm,
            ),
            child: NotemarkBanner(
              tone: NotemarkTone.danger,
              message: _error ?? '',
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              0,
              AppSpacing.xl,
              AppSpacing.xl,
            ),
            child: IgnorePointer(
              ignoring: _saving || _deleting,
              child: AssistantProviderSettingsForm(
                name: name,
                config: config,
                service: widget.service,
                leadingAction: _deleteAction(context),
                onSaved:
                    (String name, AiProviderConfig config, String _) =>
                        unawaited(_save(name, config)),
                onCancel: widget.onCancel,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _header(
    BuildContext context, {
    required String title,
    required String backTooltip,
    required VoidCallback onBack,
  }) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.md,
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: backTooltip,
            onPressed: onBack,
            icon: const LucideIcon('arrow-left', size: 17),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontSize: AppTextSize.cardTitle,
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
