import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';
import 'assistant_tools.dart';

Future<bool> confirmAssistantFullAccess(BuildContext context) async =>
    await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('启用完全访问？'),
        content: const Text(
          '完全访问将允许 AI 免确认执行命令、不受沙箱限制，并可访问工作区外的文件和网络。\n\n'
          '可能造成数据丢失或敏感信息泄露，仅用于可信任务。应用数据与 MCP 权限仍独立生效。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('启用完全访问'),
          ),
        ],
      ),
    ) ??
    false;

/// 工具与技能的可嵌入设置体：工具设置与技能设置共用。
///
/// 内置函数与 Skill 配置标签页直接嵌入本视图；标签页内不提供取消。
class AssistantCapabilitySettingsView extends StatefulWidget {
  const AssistantCapabilitySettingsView({
    super.key,
    required this.config,
    required this.service,
    this.skills = false,
    required this.onSaved,
    this.onCancel,
  });

  final AiProviderConfig config;
  final AssistantService service;
  final bool skills;
  final ValueChanged<AiProviderConfig> onSaved;
  final VoidCallback? onCancel;

  @override
  State<AssistantCapabilitySettingsView> createState() =>
      _AssistantCapabilitySettingsViewState();
}

class _AssistantCapabilitySettingsViewState
    extends State<AssistantCapabilitySettingsView> {
  late final Set<String> _disabled;
  late List<String> _customRoots;
  final TextEditingController _search = TextEditingController();
  AssistantSkillDiscoveryResult? _catalog;
  String? _error;
  bool _addingRoot = false;

  @override
  void initState() {
    super.initState();
    _disabled = Set<String>.of(
      widget.skills
          ? widget.config.disabledSkillPaths
          : canonicalDisabledTools(widget.config.disabledToolNames),
    );
    _customRoots = <String>[...widget.config.skillRoots];
    if (widget.skills) _load();
  }

  @override
  void didUpdateWidget(AssistantCapabilitySettingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.skills &&
        !setEquals(
          oldWidget.config.disabledToolNames,
          widget.config.disabledToolNames,
        )) {
      _disabled
        ..clear()
        ..addAll(canonicalDisabledTools(widget.config.disabledToolNames));
    }
    // Pi 兼容页改了总开关后技能根集合会变，重新发现才看得到 Pi 全局技能。
    if (widget.skills &&
        oldWidget.config.piGlobalCompatEnabled !=
            widget.config.piGlobalCompatEnabled) {
      _load();
    }
  }

  List<String> get _effectiveRoots => <String>{
    ...widget.service.defaultSkillRoots,
    ..._customRoots,
    if (widget.config.piGlobalCompatEnabled)
      ...widget.service.piGlobalSkillRoots,
  }.where((String root) => root.trim().isNotEmpty).toList();

  /// 技能来源：全局 / 自定义 / Pi 全局 / 工作区。
  ///
  /// 设置页只列全局与自定义根；工作区技能由会话按当前目录自动发现，不在
  /// 这里配置，但清单里仍标出它来自工作区，避免「自动」变成看不见。
  String _sourceOf(AssistantSkill skill) {
    if (skill.builtIn) return '内置';
    final String path = _pathKeyForSource(skill.path);
    for (final String root in widget.service.defaultSkillRoots) {
      final String key = _pathKeyForSource(root);
      if (key.isNotEmpty && path.startsWith('$key/')) return '全局';
    }
    for (final String root in _customRoots) {
      final String key = _pathKeyForSource(root);
      if (key.isNotEmpty && path.startsWith('$key/')) return '自定义';
    }
    for (final String root in widget.service.piGlobalSkillRoots) {
      final String key = _pathKeyForSource(root);
      if (key.isNotEmpty && path.startsWith('$key/')) return 'Pi 全局';
    }
    return '工作区';
  }

  static String _pathKeyForSource(String path) =>
      path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();

  Future<void> _addRoot() async {
    if (_addingRoot) return;
    setState(() {
      _addingRoot = true;
      _error = null;
    });
    try {
      final String? directory = await getDirectoryPath();
      if (directory == null || directory.isEmpty) return;
      final String normalized = Directory(directory).absolute.path;
      if (!Directory(normalized).existsSync()) {
        if (mounted) setState(() => _error = '文件夹不存在：$normalized');
        return;
      }
      if (_customRoots.any(
        (String root) => root.toLowerCase() == normalized.toLowerCase(),
      )) {
        if (mounted) setState(() => _error = '该文件夹已添加。');
        return;
      }
      if (!mounted) return;
      setState(() => _customRoots = <String>[..._customRoots, normalized]);
      await _load();
    } finally {
      if (mounted) setState(() => _addingRoot = false);
    }
  }

  Future<void> _removeRoot(String root) async {
    setState(
      () => _customRoots = _customRoots
          .where((String item) => item != root)
          .toList(),
    );
    await _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final catalog = await widget.service.skillCatalog.discover(
        _effectiveRoots,
      );
      if (mounted) {
        setState(() {
          for (final skill in catalog.skills.where((item) => item.builtIn)) {
            _disabled.removeWhere(
              (path) =>
                  _pathKeyForSource(path) == _pathKeyForSource(skill.path),
            );
          }
          _catalog = catalog;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _read(AssistantSkill skill) async {
    try {
      final String text = await widget.service.skillCatalog.read(
        skill.path,
        roots: _effectiveRoots,
      );
      if (!mounted) return;
      await showNotemarkDialog<void>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(skill.name),
          content: SizedBox(
            width: 620,
            height: 500,
            child: NotemarkScrollbar(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(right: AppScrollbar.gap),
                child: AppSelectableText(text),
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  void _toggle(String key, bool? enabled) => setState(() {
    if (enabled == true) {
      _disabled.remove(key);
    } else {
      _disabled.add(key);
    }
  });

  void _save() {
    widget.onSaved(
      widget.skills
          ? widget.config.copyWith(
              disabledSkillPaths: Set<String>.of(_disabled),
              skillRoots: List<String>.of(_customRoots),
            )
          : widget.config.copyWith(
              disabledToolNames: Set<String>.of(_disabled),
            ),
    );
  }

  /// 额外技能文件夹：全局约定目录不可移除，这里只列用户添加的根。
  Widget _buildSkillRoots(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    if (_customRoots.isEmpty) {
      return NotemarkPanel(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            child: Text(
              '还没有额外技能文件夹。全局技能来自 Notemark 数据目录的 skills 文件夹；'
              '工作区里的技能目录随会话自动生效，不需要在这里配置。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.55,
              ),
            ),
          ),
        ],
      );
    }
    return NotemarkPanel(
      children: <Widget>[
        for (final String root in _customRoots) _skillRootRow(context, root),
      ],
    );
  }

  Widget _skillRootRow(BuildContext context, String root) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      key: ValueKey<String>('skill-root-$root'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: <Widget>[
          const NotemarkIconTile(
            icon: LucideIcon('folder'),
            tone: AppTone.orange,
            size: 24,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              root,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _pathStyle(theme),
            ),
          ),
          IconButton(
            tooltip: '移除文件夹',
            visualDensity: VisualDensity.compact,
            onPressed: () => _removeRoot(root),
            icon: const LucideIcon('x', size: 14),
          ),
        ],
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

  static AppTone _toneOfSource(String source) => switch (source) {
    '全局' => AppTone.blue,
    '自定义' => AppTone.purple,
    'Pi 全局' => AppTone.teal,
    _ => AppTone.green,
  };

  /// 清单主体：加载骨架、空态与技能/工具行，全部落在同一个滚动区内。
  Widget _buildCapabilityList(
    BuildContext context, {
    required bool loading,
    required List<AssistantSkill> skills,
    required List<AssistantTool> tools,
    required String query,
  }) {
    if (loading) {
      return const NotemarkPanel(
        divider: false,
        children: <Widget>[NotemarkSkeletonList(rows: 4)],
      );
    }
    if (widget.skills) {
      if (skills.isEmpty) {
        return NotemarkEmptyState(
          compact: true,
          icon: const LucideIcon('sparkles'),
          tone: AppTone.purple,
          title: query.isEmpty ? '未发现技能' : '没有匹配的技能',
          message: query.isEmpty
              ? '请确认技能文件夹中包含 SKILL.md。'
              : '换个关键词试试：搜索同时匹配名称、说明与路径。',
        );
      }
      return NotemarkPanel(
        children: <Widget>[
          for (final AssistantSkill skill in skills) _skillRow(context, skill),
        ],
      );
    }
    if (tools.isEmpty) {
      return NotemarkEmptyState(
        compact: true,
        icon: const LucideIcon('wrench'),
        tone: AppTone.blue,
        title: '没有匹配的工具',
        message: '换个关键词试试：搜索同时匹配名称与说明。',
      );
    }
    return NotemarkPanel(
      children: <Widget>[
        for (final AssistantTool tool in tools) _toolRow(context, tool),
      ],
    );
  }

  Widget _skillRow(BuildContext context, AssistantSkill skill) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool enabled = skill.builtIn || !_disabled.contains(skill.path);
    final String source = _sourceOf(skill);
    final AppTone tone = _toneOfSource(source);
    final String description = skill.description.trim();
    final Duration fade = AppMotion.of(context, AppDuration.fast);
    return Padding(
      key: ValueKey<String>('skill-${skill.path}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AnimatedOpacity(
            duration: fade,
            opacity: enabled ? 1 : 0.45,
            child: NotemarkIconTile(
              icon: const LucideIcon('sparkles'),
              tone: tone,
              size: 28,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: AnimatedOpacity(
              duration: fade,
              opacity: enabled ? 1 : 0.45,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          skill.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      NotemarkPill(
                        label: source,
                        toned: true,
                        tone: AppToneColor.of(tone, theme.brightness),
                      ),
                    ],
                  ),
                  if (description.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    skill.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _pathStyle(theme),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          IconButton(
            tooltip: '查看技能原文',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            onPressed: () => _read(skill),
            icon: const LucideIcon('file-text', size: 16),
          ),
          if (skill.builtIn)
            const Tooltip(
              message: '随应用提供，始终启用',
              child: Padding(
                padding: EdgeInsets.all(AppSpacing.sm),
                child: LucideIcon('lock', size: 16),
              ),
            )
          else
            Checkbox(
              value: enabled,
              onChanged: (bool? value) => _toggle(skill.path, value),
            ),
        ],
      ),
    );
  }

  AiProviderConfig get _toolConfig =>
      widget.config.copyWith(disabledToolNames: _disabled);

  Widget _toolRow(BuildContext context, AssistantTool tool) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool enabled = !_disabled.contains(tool.name);
    final spec = desktopToolSpecsByName[tool.name]!;
    final reason = spec.unavailableReason(_toolConfig);
    final access = spec.dataAccess?.label;
    final status = [
      if (access != null && reason != '$access已关闭') access,
      reason ?? '可用',
    ].join(' · ');
    final Duration fade = AppMotion.of(context, AppDuration.fast);
    return Padding(
      key: ValueKey<String>('tool-${tool.name}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        children: <Widget>[
          AnimatedOpacity(
            duration: fade,
            opacity: reason == null ? 1 : 0.45,
            child: const NotemarkIconTile(
              icon: LucideIcon('wrench'),
              tone: AppTone.blue,
              size: 28,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: AnimatedOpacity(
              duration: fade,
              opacity: enabled ? 1 : 0.45,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    tool.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    (spec.visibleTool(_toolConfig) ?? tool).description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    key: ValueKey('tool-status-${tool.name}'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: reason == null
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Checkbox(
            value: enabled,
            onChanged: (bool? value) => _toggle(tool.name, value),
          ),
        ],
      ),
    );
  }

  /// 底部操作栏：改动在保存后写回配置，因此常驻在滚动区之外。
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
              widget.skills ? '开关与文件夹改动在保存后生效。' : '开关改动在保存后生效。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (widget.onCancel != null) ...<Widget>[
            TextButton(
              key: const ValueKey<String>('capability-cancel'),
              onPressed: widget.onCancel,
              child: const Text('取消'),
            ),
            const SizedBox(width: AppSpacing.sm),
          ],
          FilledButton(
            key: const ValueKey<String>('capability-save'),
            onPressed: _save,
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String query = _search.text.trim().toLowerCase();
    final List<AssistantTool> tools = desktopAssistantTools
        .where(
          (AssistantTool tool) =>
              '${tool.name} ${tool.description} ${desktopToolSpecsByName[tool.name]?.dataAccess?.label ?? ''} ${desktopToolSpecsByName[tool.name]!.aliases.join(' ')}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    final List<AssistantSkill> knownSkills =
        _catalog?.skills ?? const <AssistantSkill>[];
    final List<AssistantSkill> skills = knownSkills
        .where(
          (AssistantSkill skill) =>
              '${_sourceOf(skill)} ${skill.name} ${skill.description} ${skill.path}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    final int enabledSkills = knownSkills
        .where(
          (AssistantSkill skill) =>
              skill.builtIn || !_disabled.contains(skill.path),
        )
        .length;
    final preview = _toolConfig;
    final int enabledTools = desktopToolSpecs
        .where((spec) => spec.unavailableReason(preview) == null)
        .length;
    final bool loading = widget.skills && _catalog == null && _error == null;
    // 工具页说明、技能文件夹、搜索与清单共用一个滚动区：整页一起滚动，
    // 清单不再被上方内容挤成一条窄缝；保存动作固定在底部栏。
    String listState;
    if (loading) {
      listState = 'loading';
    } else if (widget.skills) {
      listState = skills.isEmpty ? 'empty' : 'list';
    } else {
      listState = tools.isEmpty ? 'empty' : 'list';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: NotemarkScrollbar(
            child: ListView(
              key: ValueKey<String>(
                'capability-scroll-${widget.skills ? 'skills' : 'tools'}',
              ),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                AppSpacing.lg,
                AppSpacing.xl,
                AppSpacing.xxl,
              ),
              children: <Widget>[
                if (!widget.skills) ...<Widget>[
                  NotemarkSectionHeader(title: '内置函数'),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Text(
                      '关闭的工具不会发送给模型。勾选保留个人偏好，实际可用性取决于应用权限。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.6,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ],
                if (widget.skills) ...<Widget>[
                  NotemarkSectionHeader(
                    compact: true,
                    title: '技能文件夹',
                    trailing: TextButton.icon(
                      key: const ValueKey<String>('skill-add-root'),
                      onPressed: _addingRoot ? null : _addRoot,
                      icon: _addingRoot
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const LucideIcon('folder-plus', size: 15),
                      label: const Text('添加文件夹'),
                    ),
                  ),
                  _buildSkillRoots(context),
                ],
                const SizedBox(height: AppSpacing.xl),
                NotemarkSectionHeader(
                  compact: true,
                  title: widget.skills ? '技能清单' : '工具清单',
                  subtitle: widget.skills
                      ? loading
                            ? '正在发现技能…'
                            : '已发现 ${knownSkills.length} 个，启用 $enabledSkills 个'
                                  '${_catalog?.truncated == true ? '（只列出前 64 个）' : ''}'
                      : '可用 $enabledTools / ${desktopToolSpecs.length} 个${query.isEmpty ? '' : ' · 匹配 ${tools.length} 个'}',
                  trailing: widget.skills
                      ? TextButton.icon(
                          key: const ValueKey<String>('skill-rediscover'),
                          onPressed: _load,
                          icon: const LucideIcon('refresh-cw', size: 15),
                          label: const Text('重新发现'),
                        )
                      : null,
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: TextField(
                    controller: _search,
                    decoration: const InputDecoration(
                      prefixIcon: LucideIcon('search', size: 16),
                      prefixIconConstraints: BoxConstraints(
                        minWidth: 34,
                        minHeight: 34,
                      ),
                      hintText: '搜索名称、说明或路径',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                // 错误提示按行展开收起：出现与消失都带高度过渡，清单不因提示瞬跳。
                NotemarkAnimatedExpand(
                  expanded: _error != null,
                  duration: AppDuration.fast,
                  child: Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.sm),
                    child: NotemarkBanner(
                      message: _error ?? '',
                      tone: NotemarkTone.danger,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                NotemarkFadeSwitcher(
                  alignment: Alignment.topCenter,
                  child: KeyedSubtree(
                    key: ValueKey<String>('capability-$listState'),
                    child: _buildCapabilityList(
                      context,
                      loading: loading,
                      skills: skills,
                      tools: tools,
                      query: query,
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
}
