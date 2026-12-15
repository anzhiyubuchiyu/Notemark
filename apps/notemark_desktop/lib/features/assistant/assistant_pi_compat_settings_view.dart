import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

/// Pi 兼容的可嵌入设置体，与 MCP、Skill 标签页同级。
///
/// 只读探测 Pi 全局目录并列出其中的技能、MCP 服务、全局规则与扩展：总开关
/// 决定这些资源是否参与本应用的会话；扩展加载即执行文件里的代码，必须逐项授权。
class AssistantPiCompatSettingsView extends StatefulWidget {
  const AssistantPiCompatSettingsView({
    super.key,
    required this.config,
    required this.service,
    required this.onSaved,
    this.onCancel,
  });

  final AiProviderConfig config;
  final AssistantService service;
  final ValueChanged<AiProviderConfig> onSaved;
  final VoidCallback? onCancel;

  @override
  State<AssistantPiCompatSettingsView> createState() =>
      _AssistantPiCompatSettingsViewState();
}

class _AssistantPiCompatSettingsViewState
    extends State<AssistantPiCompatSettingsView> {
  late bool _compat;
  late Set<String> _enabledExtensions;
  PiGlobalCatalog? _catalog;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _compat = widget.config.piGlobalCompatEnabled;
    _enabledExtensions = Set<String>.of(
      widget.config.enabledPiGlobalExtensionPaths,
    );
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final PiGlobalCatalog catalog = await widget.service
          .readPiGlobalCatalog();
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取 Pi 全局目录失败：$error';
      });
    }
  }

  void _save() {
    widget.onSaved(
      widget.config.copyWith(
        piGlobalCompatEnabled: _compat,
        enabledPiGlobalExtensionPaths: Set<String>.of(_enabledExtensions),
      ),
    );
  }

  /// 路径小字：等宽字体并压低明度，行内元数据不与名称争层级。
  TextStyle? _pathStyle(ThemeData theme) => theme.textTheme.bodySmall?.copyWith(
    color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.85),
    fontFamily: NotemarkTheme.monoFont,
    fontFamilyFallback: NotemarkTheme.monoFallback,
    fontSize: AppTextSize.footnote,
    height: 1.45,
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final PiGlobalCatalog? catalog = _catalog;
    final String directory = catalog?.agentDirectory.isNotEmpty == true
        ? catalog!.agentDirectory
        : widget.service.piGlobalAgentDirectory;
    final List<PiGlobalEntry> extensions =
        catalog?.ofKind(PiGlobalResourceKind.extension) ??
        const <PiGlobalEntry>[];
    final int skillCount =
        catalog?.ofKind(PiGlobalResourceKind.skill).length ?? 0;
    final int mcpCount = catalog?.ofKind(PiGlobalResourceKind.mcp).length ?? 0;
    final bool hasRules =
        (catalog?.ofKind(PiGlobalResourceKind.rules) ?? const <PiGlobalEntry>[])
            .isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: NotemarkScrollbar(
            child: ListView(
              key: const ValueKey<String>('pi-compat-scroll'),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                AppSpacing.lg,
                AppSpacing.xl,
                AppSpacing.xxl,
              ),
              children: <Widget>[
                NotemarkSectionHeader(
                  title: 'Pi 兼容',
                  subtitle:
                      '与 Pi 本身共用同一份全局配置：技能、MCP 服务与全局规则都在这里参与；'
                      '关闭时只使用本应用自己的目录。',
                  trailing: OutlinedButton.icon(
                    key: const ValueKey<String>('pi-compat-reload'),
                    onPressed: _loading ? null : _load,
                    icon: const LucideIcon('refresh-cw', size: 15),
                    label: const Text('重新读取'),
                  ),
                ),
                NotemarkPanel(
                  children: <Widget>[
                    NotemarkSettingRow(
                      icon: const LucideIcon('package'),
                      tone: AppTone.purple,
                      title: '兼容 Pi 全局目录',
                      description: _compat
                          ? '打开后由本应用参与运行的是下列技能、MCP 服务与全局规则；'
                                '扩展还需逐项授权。'
                          : '关闭时这些技能、MCP 服务与规则都不参与本应用的会话。',
                      trailing: Switch.adaptive(
                        key: const ValueKey<String>('pi-compat-switch'),
                        value: _compat,
                        onChanged: (bool value) =>
                            setState(() => _compat = value),
                      ),
                    ),
                    if (_compat) ...<Widget>[
                      if (_loading)
                        const Padding(
                          padding: EdgeInsets.only(
                            left: AppSpacing.lg,
                            right: AppSpacing.lg,
                            bottom: AppSpacing.md,
                          ),
                          child: NotemarkSkeletonList(rows: 3),
                        )
                      else ...<Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.lg,
                            AppSpacing.md,
                            AppSpacing.lg,
                            AppSpacing.xs,
                          ),
                          child: Wrap(
                            spacing: AppSpacing.xs,
                            runSpacing: AppSpacing.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              NotemarkPill(
                                label: '技能 $skillCount',
                                toned: true,
                                tone: scheme.primary,
                              ),
                              NotemarkPill(
                                label: 'MCP $mcpCount',
                                toned: true,
                                tone: AppToneColor.of(
                                  AppTone.teal,
                                  theme.brightness,
                                ),
                              ),
                              if (hasRules)
                                NotemarkPill(
                                  label: '全局规则',
                                  toned: true,
                                  tone: AppToneColor.of(
                                    AppTone.orange,
                                    theme.brightness,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (extensions.isNotEmpty) ...<Widget>[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.lg,
                              AppSpacing.sm,
                              AppSpacing.lg,
                              AppSpacing.xs,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                const NotemarkIconTile(
                                  icon: LucideIcon('puzzle'),
                                  tone: AppTone.orange,
                                  size: 24,
                                ),
                                const SizedBox(width: AppSpacing.md),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        'Pi 全局扩展 · 已授权 '
                                        '${_enabledExtensions.length} / '
                                        '${extensions.length}',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              color: scheme.onSurface,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '扩展在加载时会执行文件里的代码。'
                                        '默认全部不加载，只为确认可信的扩展打开开关。',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                              height: 1.5,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          for (final PiGlobalEntry extension in extensions)
                            _extensionRow(context, extension),
                        ] else
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.lg,
                              AppSpacing.sm,
                              AppSpacing.lg,
                              AppSpacing.md,
                            ),
                            child: Text(
                              '未发现 Pi 全局扩展。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        if (catalog != null && catalog.warnings.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.all(AppSpacing.md),
                            child: NotemarkBanner(
                              message: catalog.warnings.join('\n'),
                              tone: NotemarkTone.warning,
                            ),
                          ),
                      ],
                    ],
                    NotemarkKeyValueRow(label: '目录', value: directory),
                  ],
                ),
                if (_error != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  NotemarkBanner(message: _error!, tone: NotemarkTone.danger),
                ],
                const SizedBox(height: AppSpacing.lg),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Text(
                    '技能与全局规则在开关打开后按优先级合并；扩展在加载时会执行文件里的代码，'
                    '默认全部不加载。所有改动点「保存」后生效。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.6,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        _buildActionBar(context),
      ],
    );
  }

  /// 单个 Pi 全局扩展的授权行：勾选即加载并执行其中的代码。
  Widget _extensionRow(BuildContext context, PiGlobalEntry extension) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool enabled = _enabledExtensions.contains(extension.path);
    return Padding(
      key: ValueKey<String>('pi-extension-${extension.path}'),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          Checkbox(
            value: enabled,
            onChanged: (bool? value) {
              setState(() {
                if (value == true) {
                  _enabledExtensions.add(extension.path);
                } else {
                  _enabledExtensions.remove(extension.path);
                }
              });
            },
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  extension.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
                Text(
                  extension.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _pathStyle(theme),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionBar(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.md,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '开关与扩展授权在保存后生效。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (widget.onCancel != null) ...<Widget>[
            TextButton(onPressed: widget.onCancel, child: const Text('取消')),
            const SizedBox(width: AppSpacing.sm),
          ],
          FilledButton(
            key: const ValueKey<String>('pi-compat-save'),
            onPressed: _save,
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}
