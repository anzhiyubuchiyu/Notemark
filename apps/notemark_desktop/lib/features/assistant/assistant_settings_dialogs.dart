import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

/// 模型供应商与模型参数；保存返回配置与系统提示词。
///
/// 执行模式与写入授权由「应用权限」面板统一编辑，这里处理供应商、
/// 协议、模型参数与系统提示词。[AssistantProviderSettingsForm] 是同一个表单，
/// 供应商编辑页直接复用。
class AssistantProviderSettingsDialog extends StatefulWidget {
  const AssistantProviderSettingsDialog({
    super.key,
    required this.config,
    required this.instructions,
    required this.service,
  });

  final AiProviderConfig config;
  final String instructions;
  final AssistantService service;

  @override
  State<AssistantProviderSettingsDialog> createState() =>
      _AssistantProviderSettingsDialogState();
}

class _AssistantProviderSettingsDialogState
    extends State<AssistantProviderSettingsDialog> {
  late String _instructions = widget.instructions;

  Future<void> _openInstructions() async {
    final String? next = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) =>
          AssistantInstructionsDialog(instructions: _instructions),
    );
    if (next == null || !mounted) return;
    setState(() => _instructions = next);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('模型供应商'),
      content: SizedBox(
        width: 560,
        height: math.min(680, MediaQuery.sizeOf(context).height * 0.72),
        child: AssistantProviderSettingsForm(
          config: widget.config,
          instructions: _instructions,
          service: widget.service,
          onOpenInstructions: _openInstructions,
          onSaved:
              (String name, AiProviderConfig config, String instructions) =>
                  Navigator.of(
                    context,
                  ).pop((config: config, instructions: instructions)),
          onCancel: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }
}

/// 供应商表单：字段、分组与校验与旧对话框一致，系统提示词收敛为一行入口。
///
/// [name] 为 null 时不显示「名称」字段（对话框编辑当前供应商时沿用档案名）；
/// 供应商编辑页会传入档案名，保存时随配置一起回写。
/// [onOpenInstructions] 打开系统提示词编辑页；新的提示词经 [instructions] 回填，
/// 这样除提示词外的其它字段编辑不会被二次进入打断。
/// [leadingAction] 显示在底部动作行最左侧（供应商编辑页的「删除配置」）。
class AssistantProviderSettingsForm extends StatefulWidget {
  const AssistantProviderSettingsForm({
    super.key,
    required this.config,
    required this.service,
    required this.onSaved,
    required this.onCancel,
    this.instructions = '',
    this.onOpenInstructions,
    this.name,
    this.leadingAction,
  });

  final AiProviderConfig config;
  final String instructions;
  final AssistantService service;

  /// 打开系统提示词编辑页；为 null 时不显示系统提示词分区
  /// （系统提示词已从供应商编辑页移除，只在项目指令里编辑）。
  final VoidCallback? onOpenInstructions;
  final void Function(String name, AiProviderConfig config, String instructions)
  onSaved;
  final VoidCallback onCancel;
  final String? name;
  final Widget? leadingAction;

  @override
  State<AssistantProviderSettingsForm> createState() =>
      _AssistantProviderSettingsFormState();
}

class _AssistantProviderSettingsFormState
    extends State<AssistantProviderSettingsForm> {
  late AiProviderPreset _preset;
  late final TextEditingController _name;
  late final TextEditingController _base;
  late final TextEditingController _model;
  late final TextEditingController _key;
  late AiProtocol _protocol;
  late String _instructions;

  late bool _reasoningEnabled;
  late bool _textInput;
  late bool _imageInput;
  late final TextEditingController _turns;
  late final TextEditingController _contextBudget;
  late final TextEditingController _outputTokens;
  final List<_ReasoningLevelDraft> _levels = <_ReasoningLevelDraft>[];
  final ScrollController _scroll = ScrollController();
  String? _validationError;
  final Map<String, String> _providerKeys = <String, String>{};
  bool _loadingProviderKey = false;

  /// API Key 是否以密文显示；右侧眼睛按钮切换。
  bool _obscureKey = true;
  bool _testing = false;
  String? _testMessage;
  String? _testError;

  /// 正在请求供应商的模型列表。
  bool _loadingModels = false;

  /// 模型列表请求失败的原因；成功后清空。
  String? _modelsError;

  Future<void> _selectProvider(AiProviderPreset? preset) async {
    if (preset == null || preset.id == _preset.id) return;
    if (!_loadingProviderKey || _key.text.isNotEmpty) {
      _providerKeys[_preset.id] = _key.text;
    }
    setState(() {
      _preset = preset;
      _protocol = preset.protocol;
      _base.text = preset.baseUrl;
      _model.text = preset.defaultModel;
      _key.text = _providerKeys[preset.id] ?? '';
      _loadingProviderKey = !_providerKeys.containsKey(preset.id);
      // 切换供应商后，上一次的连接测试与模型列表结果不再适用。
      _testMessage = null;
      _testError = null;
      _modelsError = null;
    });
    if (_providerKeys.containsKey(preset.id)) return;
    try {
      final String key = await widget.service.loadProviderApiKey(preset.id);
      _providerKeys.putIfAbsent(preset.id, () => key);
      if (mounted && _preset.id == preset.id) {
        setState(() {
          if (_key.text.isEmpty) _key.text = _providerKeys[preset.id]!;
          _loadingProviderKey = false;
        });
      }
    } catch (error) {
      if (mounted && _preset.id == preset.id) {
        setState(() {
          _validationError = error.toString();
          _loadingProviderKey = false;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _preset = aiProviderPresets.firstWhere(
      (AiProviderPreset preset) => preset.id == widget.config.providerId,
      orElse: () => aiProviderPresets.first,
    );
    _name = TextEditingController(text: widget.name ?? '');
    _base = TextEditingController(text: widget.config.baseUrl);
    _model = TextEditingController(text: widget.config.model);
    _key = TextEditingController(text: widget.config.apiKey);
    // 当前档案的密钥归属该档案，切换预设再切回来时不能丢失。
    _providerKeys[_preset.id] = widget.config.apiKey;
    _instructions = widget.instructions;
    _protocol = widget.config.protocol;

    _reasoningEnabled = widget.config.reasoningEnabled;
    _textInput = widget.config.supportsTextInput;
    _imageInput = widget.config.supportsImageInput;
    _turns = TextEditingController(text: '${widget.config.maxTurns}');
    _contextBudget = TextEditingController(
      text: formatTokenCount(widget.config.contextBudget),
    );
    _outputTokens = TextEditingController(
      text: formatTokenCount(widget.config.maxTokens),
    );
    for (final AiReasoningLevel level in widget.config.reasoningLevels) {
      _levels.add(
        _ReasoningLevelDraft(level: level.level, apiValue: level.apiValue),
      );
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _base.dispose();
    _model.dispose();
    _key.dispose();
    _turns.dispose();
    _contextBudget.dispose();
    _outputTokens.dispose();
    _scroll.dispose();
    for (final _ReasoningLevelDraft draft in _levels) {
      draft.dispose();
    }
    super.dispose();
  }

  void _addReasoningLevel() {
    setState(() {
      _levels.add(_ReasoningLevelDraft(level: 'low', apiValue: 'low'));
    });
  }

  void _removeReasoningLevel(int index) {
    setState(() {
      final _ReasoningLevelDraft removed = _levels.removeAt(index);
      removed.dispose();
    });
  }

  @override
  void didUpdateWidget(covariant AssistantProviderSettingsForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 系统提示词由宿主页/对话框回填，其它字段仍以本表单的编辑状态为准。
    if (oldWidget.instructions != widget.instructions) {
      _instructions = widget.instructions;
    }
  }

  void _editInstructions() => widget.onOpenInstructions?.call();

  /// 用当前表单里（可能尚未保存）的地址、协议与密钥取一次模型列表，
  /// 选中后写回模型输入框。
  Future<void> _fetchModels() async {
    final String baseUrl = _base.text.trim();
    if (baseUrl.isEmpty) {
      setState(() {
        _modelsError = '请先填写服务地址。';
      });
      return;
    }
    setState(() {
      _loadingModels = true;
      _modelsError = null;
    });
    try {
      final AiProviderConfig config = widget.config.copyWith(
        providerId: _preset.id,
        protocol: _protocol,
        baseUrl: baseUrl,
        // 登录型供应商的令牌由登录流程管理，用档案里已保存的令牌查询。
        apiKey: _preset.isLogin ? widget.config.apiKey : _key.text.trim(),
      );
      final List<String> models = await widget.service.listProviderModels(
        config,
      );
      if (!mounted) return;
      setState(() => _loadingModels = false);
      final String? selected = await showNotemarkDialog<String>(
        context: context,
        builder: (BuildContext context) =>
            AssistantModelPickerDialog(models: models, current: _model.text),
      );
      if (selected == null || !mounted) return;
      setState(() => _model.text = selected);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingModels = false;
        _modelsError = '$error';
      });
    }
  }

  /// 用当前表单里（可能尚未保存）的配置发起一次最小请求，验证连接是否可用。
  Future<void> _testConnection() async {
    final String baseUrl = _base.text.trim();
    final String model = _model.text.trim();
    if (baseUrl.isEmpty || model.isEmpty) {
      setState(() {
        _testMessage = null;
        _testError = '请先填写服务地址和模型。';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
      _testError = null;
    });
    try {
      final AiProviderConfig testConfig = widget.config.copyWith(
        providerId: _preset.id,
        protocol: _protocol,
        baseUrl: baseUrl,
        model: model,
        // 登录型供应商的令牌由登录流程管理，直接用档案里已保存的令牌测试。
        apiKey: _preset.isLogin ? widget.config.apiKey : _key.text.trim(),
      );
      final String reply = await widget.service.testProviderConnection(
        testConfig,
      );
      if (!mounted) return;
      setState(() => _testMessage = '连接成功：$reply');
    } on Object catch (error) {
      if (mounted) setState(() => _testError = '连接失败：$error');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _save() {
    final int? turns = int.tryParse(_turns.text.trim());
    final int? budget = parseTokenCount(_contextBudget.text);
    final int? output = parseTokenCount(_outputTokens.text);
    String? error;
    if (budget == null) {
      error = '上下文窗口须为 Token 数量，可带 K 或 M 单位，如 1M、128K 或 200000。';
    } else if (output == null) {
      error = '最大输出 token 数须为 Token 数量，可带 K 或 M 单位，如 128K 或 200000。';
    } else if (_base.text.trim().isEmpty || _model.text.trim().isEmpty) {
      error = '服务地址和模型不能为空。';
    } else if (turns == null || turns < 1 || turns > 1024) {
      error = '运行轮次须为 1–1024 的整数。';
    } else if (_levels.any(
      (_ReasoningLevelDraft draft) => draft.level.isEmpty,
    )) {
      error = '推理档位名称不能为空。';
    }
    if (error != null) {
      setState(() => _validationError = error);
      return;
    }
    final List<AiReasoningLevel> levels = <AiReasoningLevel>[
      for (final _ReasoningLevelDraft draft in _levels)
        AiReasoningLevel(
          level: draft.level,
          apiValue: draft.level == 'off' ? '' : draft.controller.text.trim(),
        ),
    ];
    widget.onSaved(
      _name.text.trim(),
      widget.config.copyWith(
        providerId: _preset.id,
        protocol: _protocol,
        baseUrl: _base.text.trim(),
        model: _model.text.trim(),
        // 登录型供应商的密钥由登录流程管理：保存不改写、也不清空已登录的令牌。
        apiKey: _preset.isLogin ? widget.config.apiKey : _key.text.trim(),
        reasoningEnabled: _reasoningEnabled,
        reasoningLevels: levels,
        inputTypes: <String>{
          if (_textInput) aiInputTypeText,
          if (_imageInput) aiInputTypeImage,
        },
        maxTurns: turns,
        contextBudget: budget,
        maxTokens: output,
      ),
      _instructions,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: NotemarkScrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scroll,
              // 内容与滚动区外缘留出滚动条间距，拇指贴在外缘绘制。
              padding: const EdgeInsets.only(right: AppScrollbar.gap),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (widget.name != null) ...<Widget>[
                    TextField(
                      key: const ValueKey<String>('provider-name'),
                      controller: _name,
                      decoration: const InputDecoration(labelText: '名称'),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  DropdownButtonFormField<AiProviderPreset>(
                    key: const ValueKey<String>('provider-preset'),
                    initialValue: _preset,
                    decoration: const InputDecoration(labelText: '供应商'),
                    items: <DropdownMenuItem<AiProviderPreset>>[
                      for (final AiProviderPreset preset in aiProviderPresets)
                        DropdownMenuItem<AiProviderPreset>(
                          value: preset,
                          child: Text(preset.name),
                        ),
                    ],
                    onChanged: _selectProvider,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextField(
                    key: const ValueKey<String>('provider-base-url'),
                    controller: _base,
                    decoration: const InputDecoration(labelText: '服务地址'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextField(
                    key: const ValueKey<String>('provider-model'),
                    controller: _model,
                    decoration: InputDecoration(
                      labelText: '模型',
                      suffixIcon: IconButton(
                        key: const ValueKey<String>('provider-fetch-models'),
                        tooltip: '获取模型列表',
                        onPressed: _loadingModels
                            ? null
                            : () => unawaited(_fetchModels()),
                        icon: _loadingModels
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const LucideIcon('list', size: 16),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextField(
                    key: const ValueKey<String>('provider-api-key'),
                    controller: _key,
                    obscureText: _obscureKey,
                    readOnly: _preset.isLogin,
                    // 中文字体会把密文圆点渲染成全角，间距被拉得过宽；
                    // 用等宽西文字体渲染，密文与显文都更紧凑。
                    style: const TextStyle(
                      fontFamily: NotemarkTheme.monoFont,
                      fontFamilyFallback: NotemarkTheme.monoFallback,
                      fontSize: AppTextSize.callout,
                    ),
                    decoration: InputDecoration(
                      labelText: _preset.requiresKey
                          ? 'API Key'
                          : 'API Key（可选）',
                      helperText: _preset.isLogin ? '由登录管理，登录后自动写入' : null,
                      suffixIcon: IconButton(
                        key: const ValueKey<String>(
                          'provider-api-key-visibility',
                        ),
                        tooltip: _obscureKey ? '显示' : '隐藏',
                        onPressed: () =>
                            setState(() => _obscureKey = !_obscureKey),
                        icon: LucideIcon(
                          _obscureKey ? 'eye' : 'eye-off',
                          size: 16,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  DropdownButtonFormField<AiProtocol>(
                    key: ValueKey<AiProtocol>(_protocol),
                    initialValue: _protocol,
                    decoration: InputDecoration(
                      labelText: '接口协议',
                      helperText: _preset.isLogin ? '由登录方式固定为 Responses' : null,
                    ),
                    items: <DropdownMenuItem<AiProtocol>>[
                      for (final AiProtocol protocol in AiProtocol.values)
                        DropdownMenuItem(
                          value: protocol,
                          child: Text(protocol.label),
                        ),
                    ],
                    onChanged: _preset.isLogin
                        ? null
                        : (AiProtocol? value) {
                            if (value != null) {
                              setState(() => _protocol = value);
                            }
                          },
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: theme.colorScheme.onSurface.withValues(
                      alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: _tokenCountField(
                          fieldKey: const ValueKey<String>(
                            'provider-context-budget',
                          ),
                          title: '上下文窗口',
                          hint: '1M',
                          controller: _contextBudget,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: _tokenCountField(
                          fieldKey: const ValueKey<String>(
                            'provider-max-output',
                          ),
                          title: '最大输出 token 数',
                          hint: '128K',
                          controller: _outputTokens,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  _groupTitle('输入类型'),
                  _inputTypeRow(),
                  const SizedBox(height: AppSpacing.lg),
                  _reasoningSection(theme),
                  const SizedBox(height: AppSpacing.lg),
                  _advancedSection(theme),
                  if (widget.onOpenInstructions != null) ...<Widget>[
                    const SizedBox(height: AppSpacing.lg),
                    _groupTitle('系统提示词'),
                    _instructionsEntry(theme),
                  ],
                ],
              ),
            ),
          ),
        ),
        // 校验失败提示按行展开：出现时把动作行下推，按钮位置保持可预测。
        NotemarkAnimatedExpand(
          expanded: _validationError != null,
          duration: AppDuration.fast,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              _validationError ?? '',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ),
        NotemarkAnimatedExpand(
          expanded: _modelsError != null,
          duration: AppDuration.fast,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              _modelsError ?? '',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ),
        NotemarkAnimatedExpand(
          expanded: _testMessage != null,
          duration: AppDuration.fast,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              _testMessage ?? '',
              style: TextStyle(color: theme.colorScheme.primary),
            ),
          ),
        ),
        NotemarkAnimatedExpand(
          expanded: _testError != null,
          duration: AppDuration.fast,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              _testError ?? '',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: <Widget>[
            if (widget.leadingAction != null) widget.leadingAction!,
            const Spacer(),
            TextButton(
              key: const ValueKey<String>('provider-test-connection'),
              onPressed: _testing ? null : () => unawaited(_testConnection()),
              child: _testing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('测试连接'),
            ),
            const SizedBox(width: AppSpacing.sm),
            TextButton(onPressed: widget.onCancel, child: const Text('取消')),
            const SizedBox(width: AppSpacing.sm),
            FilledButton(
              onPressed: _loadingProviderKey ? null : _save,
              child: Text(_loadingProviderKey ? '读取凭据…' : '保存'),
            ),
          ],
        ),
      ],
    );
  }

  /// 系统提示词一行入口：显示当前提示词摘要，空值表示使用默认。
  Widget _instructionsEntry(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    final String trimmed = _instructions.trim();
    final bool usingDefault =
        trimmed.isEmpty ||
        trimmed == AssistantService.defaultSystemPrompt.trim();
    final String summary = usingDefault
        ? '使用默认'
        : trimmed.replaceAll(RegExp(r'\s+'), ' ');
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: scheme.onSurface.withValues(
            alpha: Theme.of(context).brightness == Brightness.light
                ? 0.07
                : 0.08,
          ),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey<String>('provider-instructions-entry'),
          onTap: _editInstructions,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm + 2,
            ),
            child: Row(
              children: <Widget>[
                LucideIcon(
                  'file-text',
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                LucideIcon(
                  'chevron-right',
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _groupTitle(String title) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
  }

  Widget _tokenCountField({
    required Key fieldKey,
    required String title,
    required String hint,
    required TextEditingController controller,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _groupTitle(title),
        TextField(
          key: fieldKey,
          controller: controller,
          decoration: InputDecoration(hintText: hint),
        ),
      ],
    );
  }

  Widget _inputTypeRow() {
    return Row(
      children: <Widget>[
        _InputTypeCheckbox(
          key: const ValueKey<String>('provider-input-text'),
          label: '文本',
          value: _textInput,
          onChanged: (bool value) => setState(() => _textInput = value),
        ),
        const SizedBox(width: AppSpacing.xl),
        _InputTypeCheckbox(
          key: const ValueKey<String>('provider-input-image'),
          label: '图片',
          value: _imageInput,
          onChanged: (bool value) => setState(() => _imageInput = value),
        ),
      ],
    );
  }

  Widget _reasoningSection(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '推理等级',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            Switch(
              key: const ValueKey<String>('provider-reasoning-enabled'),
              value: _reasoningEnabled,
              onChanged: (bool value) =>
                  setState(() => _reasoningEnabled = value),
            ),
          ],
        ),
        if (_reasoningEnabled) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          _reasoningTable(theme),
        ],
      ],
    );
  }

  Widget _reasoningTable(ThemeData theme) {
    final TextStyle? headerStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(
            left: AppSpacing.sm,
            right: AppSpacing.xs,
            bottom: AppSpacing.xs,
          ),
          child: Row(
            children: <Widget>[
              Expanded(flex: 2, child: Text('档位', style: headerStyle)),
              const SizedBox(width: AppSpacing.sm),
              Expanded(flex: 3, child: Text('API 参数值', style: headerStyle)),
              const SizedBox(width: _reasoningActionWidth),
            ],
          ),
        ),
        for (int index = 0; index < _levels.length; index++)
          _reasoningRow(index),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey<String>('provider-add-reasoning-level'),
            onPressed: _addReasoningLevel,
            icon: const LucideIcon('plus', size: 15),
            label: const Text('添加档位'),
          ),
        ),
      ],
    );
  }

  Widget _reasoningRow(int index) {
    final _ReasoningLevelDraft draft = _levels[index];
    final bool off = draft.level == 'off';
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: <Widget>[
          Expanded(
            flex: 2,
            child: Autocomplete<String>(
              key: ValueKey<String>('provider-reasoning-level-$index'),
              textEditingController: draft.levelController,
              focusNode: draft.levelFocus,
              // 预设档位作为建议；输入不在列表里的自定义名称同样生效。
              optionsBuilder: (TextEditingValue value) {
                final String query = value.text.trim().toLowerCase();
                if (query.isEmpty) return aiReasoningLevelOptions;
                return aiReasoningLevelOptions.where(
                  (String option) => option.toLowerCase().contains(query),
                );
              },
              onSelected: (String value) {
                setState(() {
                  draft.levelController.text = value;
                  if (value == 'off') draft.controller.clear();
                });
              },
              fieldViewBuilder:
                  (
                    BuildContext fieldContext,
                    TextEditingController textController,
                    FocusNode focusNode,
                    VoidCallback onFieldSubmitted,
                  ) {
                    return TextField(
                      key: ValueKey<String>(
                        'provider-reasoning-level-field-$index',
                      ),
                      controller: textController,
                      focusNode: focusNode,
                      onChanged: (String value) {
                        setState(() {
                          if (value.trim() == 'off') draft.controller.clear();
                        });
                      },
                      decoration: const InputDecoration(hintText: '档位'),
                    );
                  },
              optionsViewBuilder:
                  (
                    BuildContext optionsContext,
                    AutocompleteOnSelected<String> onSelected,
                    Iterable<String> options,
                  ) {
                    final ThemeData optionsTheme = Theme.of(optionsContext);
                    return Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 4,
                        color: optionsTheme.colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        clipBehavior: Clip.antiAlias,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxHeight: 220,
                            minWidth: 120,
                          ),
                          child: ListView(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            children: <Widget>[
                              for (final String option in options)
                                InkWell(
                                  onTap: () => onSelected(option),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.md,
                                      vertical: AppSpacing.sm,
                                    ),
                                    child: Text(option),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            flex: 3,
            child: TextField(
              key: ValueKey<String>('provider-reasoning-value-$index'),
              controller: draft.controller,
              enabled: !off,
              decoration: const InputDecoration(hintText: '关闭思考'),
            ),
          ),
          SizedBox(
            width: _reasoningActionWidth,
            child: IconButton(
              key: ValueKey<String>('provider-delete-reasoning-$index'),
              tooltip: '删除档位',
              onPressed: () => _removeReasoningLevel(index),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(
                width: _reasoningActionWidth,
                height: _reasoningActionWidth,
              ),
              icon: const LucideIcon('trash-2', size: 16),
            ),
          ),
        ],
      ),
    );
  }

  Widget _advancedSection(ThemeData theme) {
    return ExpansionTile(
      key: const ValueKey<String>('provider-advanced'),
      initiallyExpanded: false,
      tilePadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      childrenPadding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
        0,
      ),
      shape: const Border(),
      collapsedShape: const Border(),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(
        '更多参数',
        style: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurface,
        ),
      ),
      subtitle: Text(
        '运行轮次',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      children: <Widget>[
        TextField(
          key: const ValueKey<String>('provider-turns'),
          controller: _turns,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: '运行轮次',
            helperText: '默认 128，范围 1–1024',
          ),
        ),
      ],
    );
  }
}

/// 档位表里一行正在编辑的档位。
class _ReasoningLevelDraft {
  _ReasoningLevelDraft({required String level, required String apiValue})
    : levelController = TextEditingController(text: level),
      controller = TextEditingController(text: apiValue);

  /// 档位名输入框；可从预设档位挑选，也可直接填写自定义名称。
  final TextEditingController levelController;

  /// 档位输入框的焦点；与 [levelController] 一并交给 Autocomplete。
  final FocusNode levelFocus = FocusNode();

  /// API 参数值输入框。
  final TextEditingController controller;

  String get level => levelController.text.trim();

  void dispose() {
    levelController.dispose();
    levelFocus.dispose();
    controller.dispose();
  }
}

/// 输入类型复选框：文字与勾选框同行，整行可点击。
class _InputTypeCheckbox extends StatelessWidget {
  const _InputTypeCheckbox({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.only(right: AppSpacing.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: value,
                onChanged: (bool? next) => onChanged(next ?? !value),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(label, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

const double _reasoningActionWidth = 32;

/// 系统提示词编辑体：文本域 + 恢复默认/取消/保存。
///
/// 项目指令标签页与供应商编辑页的系统提示词二级页使用同一个 widget。
class AssistantInstructionsEditor extends StatefulWidget {
  const AssistantInstructionsEditor({
    super.key,
    required this.instructions,
    required this.onSave,
    this.onCancel,
  });

  final String instructions;
  final ValueChanged<String> onSave;

  /// 省略时只显示保存（标签页内即时生效），否则同时显示取消。
  final VoidCallback? onCancel;

  @override
  State<AssistantInstructionsEditor> createState() =>
      _AssistantInstructionsEditorState();
}

class _AssistantInstructionsEditorState
    extends State<AssistantInstructionsEditor> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.instructions,
  );
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '内容读写 Pi 全局规则文件（~/.pi/agent 下的 AGENTS.md），与 Pi 本身共用一份；'
          '每轮对话开始时生效，留空保存即删掉该文件并恢复默认。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Expanded(
          child: NotemarkTextArea(
            controller: _controller,
            scrollController: _scroll,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            // 内容四边留出滚动条间距，拇指贴在输入框外缘。
            contentPadding: const EdgeInsets.all(AppScrollbar.gap),
            decoration: const InputDecoration(
              hintText: '系统提示词',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: <Widget>[
            TextButton(
              onPressed: () =>
                  _controller.text = AssistantService.defaultSystemPrompt,
              child: const Text('恢复默认'),
            ),
            const Spacer(),
            if (widget.onCancel != null) ...<Widget>[
              TextButton(onPressed: widget.onCancel, child: const Text('取消')),
              const SizedBox(width: AppSpacing.sm),
            ],
            FilledButton(
              onPressed: () => widget.onSave(_controller.text),
              child: const Text('保存'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 编辑系统提示词；保存返回新提示词，空串表示恢复默认。
class AssistantInstructionsDialog extends StatelessWidget {
  const AssistantInstructionsDialog({super.key, required this.instructions});

  final String instructions;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('系统指令'),
    content: SizedBox(
      width: 640,
      height: math.min(520, MediaQuery.sizeOf(context).height * 0.62),
      child: AssistantInstructionsEditor(
        instructions: instructions,
        onSave: (String value) => Navigator.of(context).pop(value),
        onCancel: () => Navigator.of(context).pop(),
      ),
    ),
  );
}

/// 选择供应商返回的模型；确认返回模型标识，取消返回 null。
///
/// 列表只做筛选与选择，不修改配置；当前已填写的模型在命中时打勾高亮。
class AssistantModelPickerDialog extends StatefulWidget {
  const AssistantModelPickerDialog({
    super.key,
    required this.models,
    this.current = '',
  });

  /// 供应商返回的模型标识，按服务端顺序排列。
  final List<String> models;

  /// 当前已填写的模型。
  final String current;

  @override
  State<AssistantModelPickerDialog> createState() =>
      _AssistantModelPickerDialogState();
}

class _AssistantModelPickerDialogState
    extends State<AssistantModelPickerDialog> {
  final TextEditingController _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  String get _keyword => _query.text.trim().toLowerCase();

  List<String> get _visible => <String>[
    for (final String model in widget.models)
      if (_keyword.isEmpty || model.toLowerCase().contains(_keyword)) model,
  ];

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<String> visible = _visible;
    return AlertDialog(
      title: const Text('选择模型'),
      content: SizedBox(
        width: 420,
        height: math.min(460, MediaQuery.sizeOf(context).height * 0.6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              key: const ValueKey<String>('provider-model-search'),
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: LucideIcon('search', size: 16),
                hintText: '搜索模型',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.sm),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配的模型。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : NotemarkScrollbar(
                      child: ListView(
                        padding: const EdgeInsets.only(right: AppScrollbar.gap),
                        children: <Widget>[
                          for (final String model in visible)
                            _modelRow(context, model),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '共 ${widget.models.length} 个模型。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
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
      ],
    );
  }

  Widget _modelRow(BuildContext context, String model) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool selected = model == widget.current.trim();
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.10)
          : Colors.transparent,
      child: InkWell(
        key: ValueKey<String>('provider-model-option-$model'),
        onTap: () => Navigator.of(context).pop(model),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  model,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (selected)
                IconTheme(
                  data: IconThemeData(size: 15, color: scheme.primary),
                  child: const LucideIcon('check'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// ChatGPT 订阅账号设备码授权。
class AssistantChatGptLoginDialog extends StatefulWidget {
  const AssistantChatGptLoginDialog({super.key, required this.service});

  final AssistantService service;

  @override
  State<AssistantChatGptLoginDialog> createState() =>
      _AssistantChatGptLoginDialogState();
}

class _AssistantChatGptLoginDialogState
    extends State<AssistantChatGptLoginDialog> {
  ChatGptDeviceCode? _code;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_start);
  }

  Future<void> _start() async {
    try {
      final ChatGptDeviceCode code = await widget.service
          .requestChatGptDeviceCode();
      if (!mounted) {
        return;
      }
      setState(() {
        _code = code;
        _loading = false;
      });
      final ChatGptAuthResult result = await widget.service.pollChatGptToken(
        code,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(result);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ChatGptDeviceCode? code = _code;
    return AlertDialog(
      title: const Text('ChatGPT 登录'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (_error != null)
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              )
            else if (_loading && code == null) ...<Widget>[
              const NotemarkLoading(),
              const SizedBox(height: AppSpacing.md),
              const Text('正在请求设备码…'),
            ] else if (code != null) ...<Widget>[
              const Text('在浏览器打开以下地址，并输入下方代码：'),
              const SizedBox(height: AppSpacing.sm),
              AppSelectableText(code.verificationUri),
              const SizedBox(height: AppSpacing.md),
              AppSelectableText(
                code.userCode,
                style: theme.textTheme.headlineSmall?.copyWith(
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              const Text('等待授权…'),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
