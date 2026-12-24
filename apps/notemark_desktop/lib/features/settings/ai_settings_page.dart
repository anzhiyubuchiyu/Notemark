import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../assistant/assistant_capability_settings_dialog.dart';
import '../assistant/assistant_mcp_settings_dialog.dart';
import '../assistant/assistant_memory_settings_view.dart';
import '../assistant/assistant_permission_panel.dart';
import '../assistant/assistant_pi_compat_settings_view.dart';
import '../assistant/assistant_preferences_dialog.dart';
import '../assistant/assistant_service.dart';
import '../assistant/assistant_settings_dialogs.dart';
import '../assistant/assistant_token_usage_view.dart';
import 'ai_provider_editor_page.dart';

/// AI 设置的标签页。
enum AiSettingsTab {
  models('模型配置'),
  usage('用量统计'),
  memory('记忆图谱'),
  mcp('MCP 配置'),
  skills('Skill 配置'),
  piCompat('Pi 兼容'),
  instructions('项目指令'),
  tools('内置函数');

  const AiSettingsTab(this.label);

  final String label;
}

/// AI 设置整页：模型配置 / 用量统计 / 记忆图谱 / MCP 配置 / Skill 配置 /
/// Pi 兼容 / 项目指令 / 内置函数。
///
/// 模型配置列出全部供应商档案并可切换当前使用，点击行进入
/// [AiProviderEditorPage]；其余标签页复用原对话框的可嵌入视图，不再有重复入口。
class AiSettingsPage extends ConsumerStatefulWidget {
  const AiSettingsPage({super.key, this.initialTab = AiSettingsTab.models});

  /// 首帧停留的标签页：从侧栏「记忆图谱设置」等入口进入时直接定位。
  final AiSettingsTab initialTab;

  @override
  ConsumerState<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends ConsumerState<AiSettingsPage> {
  List<AiProviderProfile> _profiles = <AiProviderProfile>[];
  String _activeId = '';
  bool _profilesLoading = true;
  String? _profilesError;
  AiProviderConfig? _config;
  String _instructions = '';
  AiProviderProfile? _editing;
  bool _creating = false;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    // 进程内已有档案快照时直接用它渲染首帧，列表不必先出现一次加载态。
    final List<AiProviderProfile>? cached = _service.cachedProviderProfiles;
    if (cached != null && cached.isNotEmpty) {
      _profiles = cached;
      _activeId = _service.cachedActiveProviderId ?? '';
      _profilesLoading = false;
    }
    // 同样用缓存的当前配置与提示词填好首帧：预热后进入时偏好按钮等控件
    // 首帧即可用，不会先禁用/转圈再变成可用。
    _config = _service.cachedActiveConfig;
    _instructions = _service.cachedInstructions ?? '';
    unawaited(_reloadProfiles());
  }

  AssistantService get _service => ref.read(assistantServiceProvider);

  Future<void> _reloadProfiles() async {
    final int token = ++_loadToken;
    try {
      final List<AiProviderProfile> profiles = await _service
          .loadProviderProfiles();
      final String activeId = await _service.activeProviderId();
      if (!mounted || token != _loadToken) return;
      setState(() {
        _profiles = profiles;
        _activeId = activeId;
        _profilesLoading = false;
        _profilesError = null;
      });
    } on Object catch (error) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _profilesLoading = false;
        _profilesError = '读取供应商配置失败：$error';
      });
    }
  }

  Future<void> _switchProvider(String id) async {
    try {
      await _service.setActiveProvider(id);
      await _reloadProfiles();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _profilesError = '设为新会话默认失败：$error');
    }
  }

  Future<void> _saveConfig(AiProviderConfig updated) async {
    try {
      await _service.saveConfig(updated);
      if (!mounted) return;
      NotemarkToast.show(context, '已保存', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '保存失败：$error', tone: NotemarkTone.danger);
    }
  }

  Future<void> _saveInstructions(String value) async {
    try {
      await _service.saveInstructions(value);
      if (!mounted) return;
      NotemarkToast.show(context, '项目指令已保存', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '保存失败：$error', tone: NotemarkTone.danger);
    }
  }

  /// 导入供应商配置：按档案 id、其次按显示名合并，本机密钥保留。
  Future<void> _importProfiles() async {
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: 'AI 配置 JSON', extensions: <String>['json']),
      ],
    );
    if (file == null) return;
    try {
      final String raw = await file.readAsString();
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        if (!mounted) return;
        setState(() => _profilesError = '配置文件格式不正确：需要一个 JSON 对象。');
        return;
      }
      final AiProviderProfilesImportResult result = await _service
          .importProfilesJson(decoded);
      await _reloadProfiles();
      if (!mounted) return;
      NotemarkToast.show(
        context,
        '导入完成：新增 ${result.addedCount} 个，合并 ${result.mergedCount} 个',
        tone: NotemarkTone.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _profilesError = '导入失败：$error');
    }
  }

  /// 导出供应商配置：JSON 默认不含密钥，用 `apiKeysOmitted` 标注省略。
  Future<void> _exportProfiles() async {
    final Map<String, dynamic> data = await _service.exportProfilesJson();
    final FileSaveLocation? location = await getSaveLocation(
      suggestedName: 'notemark-ai-profiles.json',
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: 'AI 配置 JSON', extensions: <String>['json']),
      ],
    );
    if (location == null) return;
    await XFile.fromData(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
      mimeType: 'application/json',
    ).saveTo(location.path);
    if (!mounted) return;
    NotemarkToast.show(context, '已导出配置（不含密钥）', tone: NotemarkTone.success);
  }

  /// ChatGPT 登录成功后写入独立的 ChatGPT 供应商档案并切换为当前使用。
  Future<void> _loginChatGpt() async {
    final ChatGptAuthResult? result =
        await showNotemarkDialog<ChatGptAuthResult>(
          context: context,
          builder: (BuildContext context) =>
              AssistantChatGptLoginDialog(service: _service),
        );
    if (result == null || !mounted) return;
    final AiProviderPreset preset = aiProviderPresets.firstWhere(
      (AiProviderPreset item) => item.id == 'chatgpt',
      orElse: () => aiProviderPresets.first,
    );
    final AiProviderConfig base = await _service.loadConfig();
    final AiProviderConfig config = base.copyWith(
      providerId: 'chatgpt',
      protocol: preset.protocol,
      baseUrl: preset.baseUrl,
      model: preset.defaultModel,
      apiKey: result.accessToken,
    );
    final List<AiProviderProfile> profiles = await _service
        .loadProviderProfiles();
    AiProviderProfile? existing;
    for (final AiProviderProfile profile in profiles) {
      if (profile.config.providerId == preset.id) {
        existing = profile;
        break;
      }
    }
    if (existing == null) {
      await _service.createProviderProfile(
        name: preset.name,
        config: config,
        makeActive: true,
      );
    } else {
      await _service.saveProviderProfile(existing.copyWith(config: config));
      await _service.setActiveProvider(existing.id);
    }
    await _reloadProfiles();
    if (!mounted) return;
    NotemarkToast.show(
      context,
      'ChatGPT 登录成功，已切换当前使用',
      tone: NotemarkTone.success,
    );
  }

  void _closeEditor() {
    setState(() {
      _editing = null;
      _creating = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<AssistantSettingsSnapshot>>(
      assistantSettingsProvider,
      (_, AsyncValue<AssistantSettingsSnapshot> next) {
        final AssistantSettingsSnapshot? settings = next.asData?.value;
        if (settings != null) {
          _config = settings.config;
          _instructions = settings.instructions;
        }
        if (next.hasValue) unawaited(_reloadProfiles());
      },
    );
    final AssistantSettingsSnapshot? snapshot = ref
        .watch(assistantSettingsProvider)
        .asData
        ?.value;
    // 首帧优先用已读缓存（预热后的当前配置/提示词），设置流尚未就绪时也不空白，
    // 待 provider 发值后自然切到最新快照。
    final String instructions =
        snapshot?.instructions ?? _service.cachedInstructions ?? _instructions;
    final AiProviderConfig? config =
        snapshot?.config ?? _config ?? _service.cachedActiveConfig;
    final bool editing = _editing != null || _creating;
    final Widget content = editing
        ? AiProviderEditorPage(
            key: ValueKey<String>(
              'ai-provider-editor-${_creating ? 'new' : _editing?.id ?? ''}',
            ),
            service: _service,
            profile: _creating ? null : _editing,
            suggestedName: '供应商 ${_profiles.length + 1}',
            canDelete: _profiles.length > 1,
            onCancel: _closeEditor,
            onDeleted: () {
              _closeEditor();
              unawaited(_reloadProfiles());
              NotemarkToast.show(
                context,
                'AI 配置已删除',
                tone: NotemarkTone.success,
              );
            },
            onSaved: () {
              _closeEditor();
              unawaited(_reloadProfiles());
              NotemarkToast.show(
                context,
                'AI 配置已保存',
                tone: NotemarkTone.success,
              );
            },
          )
        : DefaultTabController(
            length: AiSettingsTab.values.length,
            initialIndex: widget.initialTab.index,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _tabBar(context),
                Expanded(
                  child: TabBarView(
                    children: <Widget>[
                      _modelsTab(context, config),
                      const _AiTokenUsageTab(),
                      _memoryTab(context, config),
                      _mcpTab(context, config),
                      _capabilityTab(context, config, skills: true),
                      _piCompatTab(context, config),
                      _instructionsTab(context, instructions),
                      _capabilityTab(context, config, skills: false),
                    ],
                  ),
                ),
              ],
            ),
          );
    // 列表与供应商编辑页之间交叉淡入，进出编辑不瞬切整页内容。
    return NotemarkFadeSwitcher(child: content);
  }

  Widget _tabBar(BuildContext context) {
    return NotemarkTabBar(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      tabs: <Widget>[
        for (final AiSettingsTab tab in AiSettingsTab.values)
          Tab(height: 40, text: tab.label),
      ],
    );
  }

  Widget _modelsTab(BuildContext context, AiProviderConfig? config) {
    final ThemeData theme = Theme.of(context);
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        children: <Widget>[
          _modelsHeader(context),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '导出 JSON 默认不含密钥；导入按供应商合并，同名覆盖、其余新增。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '「新会话默认」标记的供应商作为新建会话的默认模型；已有会话各自记住自己的选择，不随此处更改。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          if (_profilesError != null) ...<Widget>[
            NotemarkBanner(tone: NotemarkTone.danger, message: _profilesError!),
            const SizedBox(height: AppSpacing.md),
          ],
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            child: KeyedSubtree(
              key: ValueKey<String>(
                'ai-profiles-${_profilesLoading && _profiles.isEmpty
                    ? 'loading'
                    : _profiles.isEmpty
                    ? 'empty'
                    : 'list'}',
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (_profilesLoading && _profiles.isEmpty)
                    for (int index = 0; index < 3; index += 1)
                      const _ProviderCardSkeleton()
                  else if (_profiles.isEmpty)
                    NotemarkEmptyState(
                      icon: const LucideIcon('sliders-horizontal'),
                      title: '还没有 AI 配置',
                      message: '新建一个供应商配置后即可开始对话。',
                      compact: true,
                      action: FilledButton.icon(
                        onPressed: () => setState(() => _creating = true),
                        icon: const LucideIcon('plus', size: 15),
                        label: const Text('新建配置'),
                      ),
                    )
                  else
                    for (final AiProviderProfile profile in _profiles)
                      _providerCard(context, profile, profile.id == _activeId),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          _chatGptPanel(context),
          const SizedBox(height: AppSpacing.lg),
          _preferencesPanel(context, config),
        ],
      ),
    );
  }

  /// AI 偏好入口：发送行为、运行轮次等非模型参数，改动直接落当前供应商配置。
  Widget _preferencesPanel(BuildContext context, AiProviderConfig? config) {
    return NotemarkPanel(
      children: <Widget>[
        NotemarkSettingRow(
          icon: const LucideIcon('sliders-horizontal'),
          tone: AppTone.blue,
          title: 'AI 偏好',
          description: '繁忙时的发送行为与运行轮次',
          trailing: OutlinedButton(
            key: const ValueKey<String>('ai-preferences-open'),
            onPressed: config == null
                ? null
                : () => unawaited(_openPreferences(config)),
            child: const Text('打开'),
          ),
        ),
        NotemarkSettingRow(
          icon: const LucideIcon('shield'),
          tone: AppTone.orange,
          title: '应用权限',
          description: '工作区权限三档与应用数据权限八项',
          trailing: OutlinedButton(
            key: const ValueKey<String>('ai-permissions-open'),
            onPressed: config == null
                ? null
                : () => unawaited(_openPermissions(config)),
            child: const Text('打开'),
          ),
        ),
      ],
    );
  }

  Future<void> _openPreferences(AiProviderConfig config) async {
    final AiProviderConfig? updated =
        await showNotemarkDialog<AiProviderConfig>(
          context: context,
          builder: (BuildContext context) =>
              AssistantPreferencesDialog(config: config),
        );
    if (updated == null) return;
    await _saveConfig(updated);
  }

  Future<void> _openPermissions(AiProviderConfig config) async {
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) =>
          AssistantPermissionPanel(config: config, onSave: _service.saveConfig),
    );
  }

  /// 以现有供应商为模板新建一条配置：名称加「副本」，密钥随新档案另存一份。
  Future<void> _duplicateProfile(AiProviderProfile profile) async {
    try {
      await _service.createProviderProfile(
        name: _duplicatedName(profile.effectiveName, _profiles),
        config: profile.config,
      );
      if (!mounted) return;
      await _reloadProfiles();
      if (!mounted) return;
      NotemarkToast.show(context, '已复制为新配置', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '复制失败：$error', tone: NotemarkTone.danger);
    }
  }

  String _duplicatedName(String base, List<AiProviderProfile> profiles) {
    final Set<String> names = <String>{
      for (final AiProviderProfile profile in profiles) profile.effectiveName,
    };
    String candidate = '$base 副本';
    int index = 2;
    while (names.contains(candidate)) {
      candidate = '$base 副本 $index';
      index += 1;
    }
    return candidate;
  }

  Widget _modelsHeader(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<Widget> buttons = <Widget>[
      OutlinedButton.icon(
        key: const ValueKey<String>('ai-profiles-import'),
        onPressed: () => unawaited(_importProfiles()),
        icon: const LucideIcon('folder-input', size: 15),
        label: const Text('导入配置'),
      ),
      OutlinedButton.icon(
        key: const ValueKey<String>('ai-profiles-export'),
        onPressed: () => unawaited(_exportProfiles()),
        icon: const LucideIcon('download', size: 15),
        label: const Text('导出配置'),
      ),
      FilledButton.icon(
        key: const ValueKey<String>('ai-profiles-new'),
        onPressed: () => setState(() => _creating = true),
        icon: const LucideIcon('plus', size: 15),
        label: const Text('新建配置'),
      ),
    ];
    final Widget title = Text(
      'AI 配置',
      style: theme.textTheme.titleMedium?.copyWith(
        fontSize: AppTextSize.sectionTitle,
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurface,
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth < 620) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              title,
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: buttons,
              ),
            ],
          );
        }
        return Row(
          children: <Widget>[
            Expanded(child: title),
            for (final Widget button in buttons) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              button,
            ],
          ],
        );
      },
    );
  }

  /// 供应商卡片：名称大字、协议与模型小字、当前使用胶囊与行尾箭头。
  Widget _providerCard(
    BuildContext context,
    AiProviderProfile profile,
    bool active,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AiProviderConfig config = profile.config;
    final bool chatgpt = config.providerId == 'chatgpt';
    final String model = config.model.trim().isEmpty
        ? '未选择模型'
        : config.model.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: NotemarkCard(
        key: ValueKey<String>('ai-provider-${profile.id}'),
        onTap: () => setState(() => _editing = profile),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: Row(
          children: <Widget>[
            NotemarkIconTile(
              icon: LucideIcon(chatgpt ? 'bot' : 'sliders-horizontal'),
              tone: chatgpt ? AppTone.green : AppTone.purple,
              size: 32,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    profile.effectiveName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: AppTextSize.cardTitle,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${config.protocol.label} · $model',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            IconButton(
              key: ValueKey<String>('ai-provider-duplicate-${profile.id}'),
              tooltip: '复制为新配置',
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              onPressed: () => unawaited(_duplicateProfile(profile)),
              icon: const LucideIcon('copy'),
            ),
            const SizedBox(width: AppSpacing.xs),
            if (active)
              NotemarkPill(
                key: const ValueKey<String>('ai-provider-active-pill'),
                label: '新会话默认',
                solid: true,
                tone: scheme.primary,
              )
            else
              TextButton(
                key: ValueKey<String>('ai-provider-switch-${profile.id}'),
                onPressed: () => unawaited(_switchProvider(profile.id)),
                child: const Text('设为默认'),
              ),
            const SizedBox(width: AppSpacing.xs),
            LucideIcon(
              'chevron-right',
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _chatGptPanel(BuildContext context) {
    return NotemarkPanel(
      children: <Widget>[
        NotemarkSettingRow(
          icon: const LucideIcon('bot'),
          tone: AppTone.green,
          title: 'ChatGPT 登录',
          description: '订阅账号设备授权，登录后作为独立供应商加入列表',
          trailing: OutlinedButton(
            key: const ValueKey<String>('ai-chatgpt-login'),
            onPressed: () => unawaited(_loginChatGpt()),
            child: const Text('登录'),
          ),
        ),
      ],
    );
  }

  Widget _memoryTab(BuildContext context, AiProviderConfig? config) {
    if (config == null) return _configPending(context);
    final ThemeData theme = Theme.of(context);
    // 记忆图谱只能按数据空间查看：没有激活空间时就地说明并禁用入口。
    final bool hasSpace = ref.watch(activeSpaceProvider) != null;
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        children: <Widget>[
          NotemarkPanel(
            children: <Widget>[
              // 开关行是 ListTile：面板本身带背景色，需要它的 Material 祖先
              // 更近一层，否则开关的点击涟漪画在面板底色下面不可见。
              Material(
                color: Colors.transparent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.sm,
                  ),
                  child: AssistantMemorySettingsView(
                    enabled: config.runtimeMemoryEnabled,
                    onChanged: (bool value) => unawaited(
                      _saveConfig(config.copyWith(runtimeMemoryEnabled: value)),
                    ),
                  ),
                ),
              ),
              NotemarkSettingRow(
                icon: const LucideIcon('workflow'),
                tone: AppTone.purple,
                title: 'AI 记忆图谱',
                description: hasSpace
                    ? '在独立页面查看与整理记忆节点、模块与项目认知关系'
                    : '当前没有可用的数据空间，打开数据空间后可进入记忆图谱',
                trailing: OutlinedButton(
                  key: const ValueKey<String>('ai-memory-graph-open'),
                  onPressed: hasSpace ? _openMemoryGraph : null,
                  child: const Text('打开 AI 记忆图谱'),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            '记忆内容在 AI 记忆图谱页查看与管理；关闭后模型不再保存或检索运行时记忆。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  /// 打开 AI 记忆图谱整页：不带项目上下文时图谱停在「未关联项目」。
  void _openMemoryGraph() => context.go(AppRoutes.assistantMemoryGraph);

  Widget _mcpTab(BuildContext context, AiProviderConfig? config) {
    // 扩展工具开关与 MCP 服务清单在同一个滚动区：开关随页面滚动，不固定占位。
    return AssistantMcpSettingsView(
      service: _service,
      header: config == null ? null : _extensionToolsPanel(context, config),
    );
  }

  /// Pi 扩展工具：codemode 与 tool_search。
  ///
  /// MCP 服务独立选择工具调用方式。Pi 按全局开关和各服务的需要加载扩展。
  Widget _extensionToolsPanel(BuildContext context, AiProviderConfig config) {
    return NotemarkPanel(
      children: <Widget>[
        NotemarkSettingRow(
          icon: const LucideIcon('braces'),
          tone: AppTone.blue,
          title: '脚本调用（codemode）',
          description: '模型可在隔离的脚本中批量调用工具，只将脚本输出带回对话。选择“脚本调用”的 MCP 服务会自动启用此功能',
          trailing: Switch.adaptive(
            key: const ValueKey<String>('ai-codemode-switch'),
            value: config.codemodeEnabled,
            onChanged: (bool value) =>
                unawaited(_saveConfig(config.copyWith(codemodeEnabled: value))),
          ),
        ),
        NotemarkSettingRow(
          icon: const LucideIcon('search'),
          tone: AppTone.teal,
          title: '工具按需检索（tool_search）',
          description: '笔记、知识库、待办等工具可按操作检索或按组加载。MCP 服务的“检索后调用”独立生效',
          trailing: Switch.adaptive(
            key: const ValueKey<String>('ai-tool-search-switch'),
            value: config.toolSearchEnabled,
            onChanged: (bool value) => unawaited(
              _saveConfig(config.copyWith(toolSearchEnabled: value)),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.xs,
            AppSpacing.md,
            AppSpacing.sm,
          ),
          child: Text(
            '开关改动在下一轮对话生效；会话会在新设置下重建并沿用已有上下文。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _capabilityTab(
    BuildContext context,
    AiProviderConfig? config, {
    required bool skills,
  }) {
    if (config == null) return _configPending(context);
    // 内边距由视图自己给到：滚动区贴到标签页边缘，滚动条不被外层再缩进一层。
    return AssistantCapabilitySettingsView(
      key: ValueKey<String>('ai-capability-${skills ? 'skills' : 'tools'}'),
      config: config,
      service: _service,
      skills: skills,
      onSaved: (AiProviderConfig updated) => unawaited(_saveConfig(updated)),
    );
  }

  Widget _piCompatTab(BuildContext context, AiProviderConfig? config) {
    if (config == null) return _configPending(context);
    return AssistantPiCompatSettingsView(
      key: const ValueKey<String>('ai-pi-compat'),
      config: config,
      service: _service,
      onSaved: (AiProviderConfig updated) => unawaited(_saveConfig(updated)),
    );
  }

  Widget _instructionsTab(BuildContext context, String instructions) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.xl,
      ),
      child: AssistantInstructionsEditor(
        key: ValueKey<String>('ai-instructions-$instructions'),
        instructions: instructions,
        onSave: (String value) => unawaited(_saveInstructions(value)),
      ),
    );
  }

  Widget _configPending(BuildContext context) {
    return const Center(
      child: SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    );
  }
}

/// 供应商卡片骨架：与真实卡片同一套版式（图标块 + 两行文字 + 行尾动作）。
///
/// 行高、内边距与描边都取真实卡片用的令牌，读档期间的占位与读档后的内容位置、
/// 高度一致，列表和它下方的面板不会因为加载态而位移。
class _ProviderCardSkeleton extends StatelessWidget {
  const _ProviderCardSkeleton();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final NotemarkSurfaces surfaces = context.surfaces;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Container(
        decoration: BoxDecoration(
          color: surfaces.raised,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: surfaces.line),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: NotemarkSkeletonGroup(
          child: Row(
            children: <Widget>[
              const NotemarkSkeleton(
                width: 32,
                height: 32,
                radius: AppRadius.sm,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _TextLineSkeleton(
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: AppTextSize.cardTitle,
                        fontWeight: FontWeight.w600,
                      ),
                      width: 116,
                      barHeight: 11,
                    ),
                    const SizedBox(height: 2),
                    _TextLineSkeleton(
                      style: theme.textTheme.bodySmall,
                      width: 168,
                      barHeight: 9,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              const NotemarkSkeleton(
                width: 22,
                height: 22,
                radius: AppRadius.sm,
              ),
              const SizedBox(width: AppSpacing.xs),
              const NotemarkSkeleton(
                width: 50,
                height: 18,
                radius: AppRadius.pill,
              ),
              const SizedBox(width: AppSpacing.xs),
              const NotemarkSkeleton(
                width: 16,
                height: 16,
                radius: AppRadius.xs,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单行文字占位：透明文字保留真实行高（含文字缩放），上面盖一条骨架。
///
/// 行高由 [TextStyle] 与当前 `textScaler` 决定，与真实卡片里的文字一致；
/// 固定高度的色块做不到这点，字号一调就会错位。
class _TextLineSkeleton extends StatelessWidget {
  const _TextLineSkeleton({
    required this.style,
    required this.width,
    required this.barHeight,
  });

  final TextStyle? style;
  final double width;
  final double barHeight;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.centerLeft,
      children: <Widget>[
        Opacity(opacity: 0, child: Text('供应商名称', maxLines: 1, style: style)),
        NotemarkSkeleton(width: width, height: barHeight, radius: AppRadius.xs),
      ],
    );
  }
}

/// 用量统计标签页：当前数据空间的 Token 消耗与按模型明细。
class _AiTokenUsageTab extends ConsumerStatefulWidget {
  const _AiTokenUsageTab();

  @override
  ConsumerState<_AiTokenUsageTab> createState() => _AiTokenUsageTabState();
}

class _AiTokenUsageTabState extends ConsumerState<_AiTokenUsageTab> {
  AssistantTokenUsageReport _report = const AssistantTokenUsageReport();
  bool _loading = true;
  bool _inFlight = false;
  String? _error;
  String _spaceId = '';

  @override
  void initState() {
    super.initState();
    // 只在进入这一页时读一次：不订阅会话变更，也不随消息落库刷新，
    // 需要最新数字时点「刷新」。
    // 读库放到首帧之后：消息正文可能有数兆字节，在构建这一帧里读会让页面出现
    // 之前先卡一下。
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) unawaited(_load());
    });
  }

  /// 读取当前数据空间的用量；已有一次在读时忽略重复触发。
  Future<void> _load() async {
    if (_inFlight || !mounted) return;
    _inFlight = true;
    final String spaceId =
        ref.read(spaceManagerProvider).asData?.value.active?.id ?? '';
    setState(() {
      _spaceId = spaceId;
      _loading = true;
      _error = null;
    });
    try {
      if (spaceId.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      final AssistantService service = ref.read(assistantServiceProvider);
      final AssistantTokenUsageReport report = await service.tokenUsageReport(
        spaceId,
      );
      if (!mounted) return;
      setState(() {
        _report = report;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取用量失败：$error';
      });
    } finally {
      _inFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      'Token 用量',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: AppTextSize.sectionTitle,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '统计当前数据空间仍然存在的会话；删除会话后，对应用量同步移除。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              OutlinedButton.icon(
                key: const ValueKey<String>('ai-usage-refresh'),
                onPressed: () => unawaited(_load()),
                icon: const LucideIcon('refresh-cw', size: 15),
                label: const Text('刷新'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          // 加载进度、错误、空态与用量明细之间交叉淡入。
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            child: KeyedSubtree(
              key: ValueKey<String>(
                'ai-usage-${_loading
                    ? 'loading'
                    : _error != null
                    ? 'error'
                    : _spaceId.isEmpty
                    ? 'empty'
                    : 'data'}',
              ),
              child: _loading
                  ? const LinearProgressIndicator(minHeight: 2)
                  : _error != null
                  ? NotemarkBanner(tone: NotemarkTone.danger, message: _error!)
                  : _spaceId.isEmpty
                  ? Text(
                      '当前数据空间未就绪，暂无用量数据。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    )
                  : AssistantTokenUsageView(report: _report),
            ),
          ),
        ],
      ),
    );
  }
}
