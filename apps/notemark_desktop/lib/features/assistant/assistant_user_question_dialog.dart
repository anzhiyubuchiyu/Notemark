import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../../infrastructure/rich_clipboard_reader.dart';
import 'markdown_link_actions.dart';

/// 模型提出的一个问题：短标题（可选）、正文与候选选项。
class AssistantQuestionPrompt {
  const AssistantQuestionPrompt({
    required this.question,
    this.id = '',
    this.header = '',
    this.options = const <String>[],
    this.optionDescriptions = const <String>[],
    this.multiSelect = false,
  });

  /// 问题的稳定标识，来自模型入参；回答时原样回传。
  final String id;

  /// 问题正文，按 Markdown 渲染。
  final String question;

  /// 可选的短标题，用于在一屏多问时快速定位。
  final String header;

  /// 候选选项；为空时只有自定义填写。
  final List<String> options;

  /// 与 [options] 一一对应的选项说明；缺失或空串表示该选项没有说明。
  final List<String> optionDescriptions;

  /// 是否允许多选。多选时用户可同时勾选多个候选，答案以换行分隔。
  final bool multiSelect;

  bool get isValid => question.trim().isNotEmpty;
  String get cleanHeader => header.trim();

  /// 可用选项：剔除空标签，并保持与说明的一一对应。
  List<AssistantQuestionOption> get usableOptionDetails {
    final List<AssistantQuestionOption> details = <AssistantQuestionOption>[];
    for (int index = 0; index < options.length; index++) {
      final String label = options[index].trim();
      if (label.isEmpty) continue;
      details.add(
        AssistantQuestionOption(
          label: label,
          description: index < optionDescriptions.length
              ? optionDescriptions[index].trim()
              : '',
        ),
      );
    }
    return details;
  }

  List<String> get usableOptions => <String>[
    for (final AssistantQuestionOption option in usableOptionDetails)
      option.label,
  ];

  /// 第 [index] 个可用选项（按 [usableOptions] 的序号）的说明；没有则返回空串。
  String descriptionAt(int index) {
    final List<AssistantQuestionOption> details = usableOptionDetails;
    return index >= 0 && index < details.length
        ? details[index].description
        : '';
  }
}

/// 一个候选选项：标签与一句话说明。
class AssistantQuestionOption {
  const AssistantQuestionOption({required this.label, this.description = ''});

  final String label;
  final String description;
}

/// 提问面板里单个问题的提交内容：自定义填写的文本与粘贴导入的图片附件。
class AssistantQuestionAnswer {
  const AssistantQuestionAnswer({
    required this.text,
    this.attachments = const <AssistantAttachmentReference>[],
    this.selectedOptions = const <String>[],
  });

  /// 空回答：跳过、关闭或提问被放弃时使用。
  static const AssistantQuestionAnswer empty = AssistantQuestionAnswer(
    text: '',
  );

  final String text;
  final List<AssistantAttachmentReference> attachments;

  /// 用户实际勾选的候选标签。
  ///
  /// 与 [text] 分开记录：自填文本恰好等于某个候选时，不能靠文本反推选中项。
  final List<String> selectedOptions;

  bool get isNotEmpty => text.trim().isNotEmpty || attachments.isNotEmpty;
}

/// 面板里已粘贴导入的一张图片：附件引用 + 原始字节，后者仅供缩略图预览。
class QuestionPastedImage {
  const QuestionPastedImage({required this.reference, required this.bytes});

  final AssistantAttachmentReference reference;
  final Uint8List bytes;
}

/// 把剪贴板 PNG 字节导入附件库；返回引用与字节供面板预览。
typedef QuestionImageImporter =
    Future<QuestionPastedImage?> Function(Uint8List bytes);

/// 选项末端的推荐后缀：与 dsh 一致，`(recommended)` / `（推荐）` 从文本里
/// 摘出来只作为徽标显示，提交时仍用原始选项文本。
final RegExp _recommendedSuffix = RegExp(
  r'\s*(?:\((?:recommended|推荐)\)|（(?:recommended|推荐)）)\s*$',
  caseSensitive: false,
);

/// 拆出候选的展示文本与推荐标记。
({String label, bool recommended}) _parseOption(String raw) {
  final Match? match = _recommendedSuffix.firstMatch(raw);
  if (match == null) {
    return (label: raw, recommended: false);
  }
  return (label: raw.substring(0, match.start).trimRight(), recommended: true);
}

/// 聊天页底部的模型提问面板：一次只展示一个问题，用底部翻页在问题之间切换，
/// 逐题记录候选/自定义填写与粘贴图片，最后一页整批提交。
///
/// 每个问题独立维护草稿；提交一次性给出全部答案（未作答的按空回答）。页头
/// 显示当前问题的短标题，右侧收起/关闭；底部左侧是「‹ n/N ›」翻页，右侧
/// 「跳过 / 下一题（末题变提交）」。关闭仍按全部空回答处理。问题可在等待期间
/// 追加（模型并行 `ask_user_question` 合并到同一面板），已填内容按问题序号保留。
class AssistantQuestionPanel extends StatefulWidget {
  const AssistantQuestionPanel({
    super.key,
    required this.questions,
    required this.onSubmit,
    required this.onSkip,
    this.onClose,
    this.importImage,
  });

  /// 待回答的问题；顺序固定，追加只发生在末尾。
  final List<AssistantQuestionPrompt> questions;

  /// 提交一批回答；长度与 [questions] 一致，未作答项为空回答。
  final ValueChanged<List<AssistantQuestionAnswer>> onSubmit;

  /// 跳过全部问题；调用方按空回答处理。
  final VoidCallback onSkip;

  /// 关闭面板；为空时与跳过一致。
  final VoidCallback? onClose;

  /// 把粘贴的图片字节导入附件库；为 null 时不支持粘贴图片。
  final QuestionImageImporter? importImage;

  @override
  State<AssistantQuestionPanel> createState() => _AssistantQuestionPanelState();
}

/// 单个问题的填写状态：候选选中、自定义输入与粘贴图片。
class _QuestionDraft {
  _QuestionDraft(this.prompt);

  final AssistantQuestionPrompt prompt;
  final TextEditingController input = TextEditingController();
  final List<QuestionPastedImage> images = <QuestionPastedImage>[];

  /// 已勾选的候选序号；多选时可有多个，单选时最多一个。
  final Set<int> selectedOptions = <int>{};

  /// 自定义填写框是否持有焦点：聚焦中的自定义行按 dsh 的一致外观高亮。
  bool focused = false;

  List<String> get options => prompt.usableOptions;

  bool get multiSelect => prompt.multiSelect;

  int? get selected =>
      selectedOptions.isEmpty ? null : selectedOptions.first.toInt();

  set selected(int? value) {
    selectedOptions.clear();
    if (value != null) selectedOptions.add(value);
  }

  String? get typed {
    final String text = input.text.trim();
    return text.isEmpty ? null : text;
  }

  /// 多选时按勾选顺序拼成一行一条；单选时就是那一条。
  String get _chosenOptions => <String>[
    for (final int index in selectedOptions.toList()..sort())
      if (index >= 0 && index < options.length) options[index],
  ].join('\n');

  /// 是否已有可用答案：填写了文字、勾选了候选或至少导入一张图片。
  bool get hasAnswer =>
      typed != null || selectedOptions.isNotEmpty || images.isNotEmpty;

  AssistantQuestionAnswer get answer {
    final String chosen = typed ?? _chosenOptions;
    // 只有没自填文本时，勾选才算「选中」；填了文字就以文字为准。
    final List<String> picked = typed != null
        ? const <String>[]
        : <String>[
            for (final int index in selectedOptions.toList()..sort())
              if (index >= 0 && index < options.length) options[index],
          ];
    return AssistantQuestionAnswer(
      text: chosen,
      selectedOptions: picked,
      attachments: <AssistantAttachmentReference>[
        for (final QuestionPastedImage image in images) image.reference,
      ],
    );
  }

  void dispose() => input.dispose();
}

class _AssistantQuestionPanelState extends State<AssistantQuestionPanel> {
  final List<_QuestionDraft> _drafts = <_QuestionDraft>[];

  /// 当前翻到的页（问题序号）；问题增删时在 [_syncDrafts] 里夹紧。
  int _index = 0;
  bool _collapsed = false;
  bool _pasting = false;

  /// 粘贴图片失败时的提示；成功后清空。
  String? _pasteError;

  @override
  void initState() {
    super.initState();
    _syncDrafts();
  }

  @override
  void didUpdateWidget(AssistantQuestionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDrafts();
  }

  /// 按问题列表对齐草稿：新增问题追加草稿，减少问题释放多余草稿。
  void _syncDrafts() {
    if (_drafts.length < widget.questions.length) {
      for (
        int index = _drafts.length;
        index < widget.questions.length;
        index++
      ) {
        final _QuestionDraft draft = _QuestionDraft(widget.questions[index]);
        draft.input.addListener(_onInputChanged);
        _drafts.add(draft);
      }
    } else if (_drafts.length > widget.questions.length) {
      for (
        int index = widget.questions.length;
        index < _drafts.length;
        index++
      ) {
        _drafts[index].input.removeListener(_onInputChanged);
        _drafts[index].dispose();
      }
      _drafts.removeRange(widget.questions.length, _drafts.length);
    }
    if (_drafts.isEmpty) {
      _index = 0;
    } else if (_index >= _drafts.length) {
      _index = _drafts.length - 1;
    }
  }

  void _onInputChanged() {
    if (!mounted) return;
    setState(() {
      // 输入文字优先于候选：开始输入即取消候选选中，避免提交含义歧义。
      for (final _QuestionDraft draft in _drafts) {
        if (draft.typed != null) draft.selected = null;
      }
    });
  }

  @override
  void dispose() {
    for (final _QuestionDraft draft in _drafts) {
      draft.input.removeListener(_onInputChanged);
      draft.dispose();
    }
    super.dispose();
  }

  int get _answeredCount =>
      _drafts.where((_QuestionDraft draft) => draft.hasAnswer).length;

  /// 只要有一个问题给了回答就允许提交；整批提交时未答项为空回答。
  bool get _canSubmit => _answeredCount > 0;

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(<AssistantQuestionAnswer>[
      for (final _QuestionDraft draft in _drafts) draft.answer,
    ]);
  }

  /// 末题「跳过」：即使全未作答也能结束，未答项按空回答提交。
  void _submitAll() {
    widget.onSubmit(<AssistantQuestionAnswer>[
      for (final _QuestionDraft draft in _drafts) draft.answer,
    ]);
  }

  void _goPrev() {
    if (_index > 0) setState(() => _index -= 1);
  }

  void _goNext() {
    if (_index < _drafts.length - 1) setState(() => _index += 1);
  }

  /// 「跳过」：丢弃当前题的作答并翻到下一题；已经是最后一题时直接结束提交。
  void _skipCurrent() {
    if (_drafts.isEmpty) return;
    final bool last = _index >= _drafts.length - 1;
    final _QuestionDraft draft = _drafts[_index];
    setState(() {
      draft.selected = null;
      draft.input.clear();
      draft.images.clear();
      if (!last) _index += 1;
    });
    if (last) _submitAll();
  }

  /// Ctrl+V：剪贴板有图片就导入成当前问题的附件，否则退回普通文本粘贴。
  ///
  /// 图片读取覆盖位图（PNG/JPEG/WebP/GIF）与文件引用：从资源管理器复制的图片
  /// 剪贴板里只有路径，只认位图会让粘贴静默退化成纯文本。导入失败会回到可粘贴
  /// 提示，不再无声丢弃。
  Future<void> _paste(int index) async {
    final QuestionImageImporter? importer = widget.importImage;
    if (importer == null || _pasting || index >= _drafts.length) return;
    final _QuestionDraft draft = _drafts[index];
    _pasting = true;
    try {
      Uint8List? bytes;
      try {
        bytes = await const RichClipboardReader(
          importImage: _discardImageBytes,
        ).readImageBytes();
      } on Object {
        // 剪贴板后端不可用（无原生通道、被占用等）时退化为文本粘贴，不打断作答。
        bytes = null;
      }
      if (bytes != null) {
        final QuestionPastedImage? imported = await importer(bytes);
        if (!mounted) return;
        if (imported != null) {
          setState(() {
            draft.images.add(imported);
            _pasteError = null;
          });
          return;
        }
        setState(() => _pasteError = '图片导入失败，请重试或改用附件形式发送。');
        return;
      }
      final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
      final String? text = data?.text;
      if (!mounted || text == null || text.isEmpty) return;
      final TextSelection selection = draft.input.selection;
      final String current = draft.input.text;
      final int start = selection.isValid ? selection.start : current.length;
      final int end = selection.isValid ? selection.end : current.length;
      final String next = current.replaceRange(start, end, text);
      draft.input.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: start + text.length),
      );
    } finally {
      _pasting = false;
    }
  }

  /// 面板级粘贴快捷键：不在输入框里也能粘贴图片。
  ///
  /// 输入框自己会消费 Ctrl+V，因此那里另有一份挂载点；面板级只负责没有聚焦
  /// 任何输入框的情况（刚打开就对问题作答）。
  KeyEventResult _handlePanelPaste(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.keyV ||
        !HardwareKeyboard.instance.isControlPressed ||
        widget.importImage == null ||
        _drafts.isEmpty) {
      return KeyEventResult.ignored;
    }
    unawaited(_paste(_index.clamp(0, _drafts.length - 1)));
    return KeyEventResult.handled;
  }

  /// 自定义填写框的 Ctrl+V：有图片时粘贴图片，否则保留默认文本粘贴。
  KeyEventResult _handlePasteShortcut(
    int index,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.keyV ||
        !HardwareKeyboard.instance.isControlPressed ||
        widget.importImage == null) {
      return KeyEventResult.ignored;
    }
    unawaited(_paste(index));
    return KeyEventResult.handled;
  }

  void _select(int index, int option) {
    final _QuestionDraft draft = _drafts[index];
    setState(() {
      if (draft.multiSelect) {
        // 多选：切换单个候选的勾选状态，不清空已填文字。
        if (!draft.selectedOptions.remove(option)) {
          draft.selectedOptions.add(option);
        }
      } else {
        final bool wasSelected = draft.selectedOptions.contains(option);
        draft.selectedOptions.clear();
        if (!wasSelected) draft.selectedOptions.add(option);
        draft.input.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final int total = _drafts.length;
    // 与 dsh 的提问卡同构：抬升卡片无横幅条，头部只放 eyebrow 与右侧 24px
    // 图标动作，内容在 520 / 60vh 之内滚动，页脚承担状态与整批动作。
    // 外层 Focus 接管面板级 Ctrl+V：刚打开时没聚焦任何输入框也能粘贴图片。
    // autofocus 让面板根节点进入焦点链；用户点输入框后焦点会正常转移。
    return Focus(
      autofocus: true,
      onKeyEvent: (FocusNode node, KeyEvent event) => _handlePanelPaste(event),
      child: _buildCard(theme, scheme, total),
    );
  }

  Widget _buildCard(ThemeData theme, ColorScheme scheme, int total) {
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
        boxShadow: AppElevation.popover,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _buildHeader(theme, scheme, total),
            if (!_collapsed && _drafts.isNotEmpty) ...<Widget>[
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: math.min(
                    520,
                    MediaQuery.sizeOf(context).height * 0.6,
                  ),
                ),
                child: NotemarkScrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(right: AppScrollbar.gap),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _buildQuestionBlock(
                          theme,
                          scheme,
                          _drafts.isEmpty ? 0 : _index,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              _buildFooter(theme, scheme, total),
            ],
          ],
        ),
      ),
    );
  }

  /// 头部：左侧 eyebrow 显示当前问题的短标题，右侧是同格的收起/关闭动作。
  Widget _buildHeader(ThemeData theme, ColorScheme scheme, int total) {
    return Padding(
      padding: EdgeInsets.fromLTRB(AppSpacing.xl, 20, 20, _collapsed ? 14 : 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Text(
              _headerEyebrow(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 16 / 11,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _headerIconButton(
            tooltip: _collapsed ? '展开' : '收起',
            icon: _collapsed ? 'chevron-up' : 'chevron-down',
            size: 18,
            onPressed: () => setState(() => _collapsed = !_collapsed),
          ),
          const SizedBox(width: AppSpacing.xs),
          _headerIconButton(
            tooltip: '关闭',
            icon: 'x',
            size: 15,
            onPressed: widget.onClose ?? widget.onSkip,
          ),
        ],
      ),
    );
  }

  /// 头部图标动作：24px 网格，去掉 IconButton 默认的 48px 点击盒。
  Widget _headerIconButton({
    required String tooltip,
    required String icon,
    required double size,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: 24,
      height: 24,
      child: IconButton(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        onPressed: onPressed,
        icon: LucideIcon(icon, size: size),
      ),
    );
  }

  /// 页头 eyebrow 文案：优先当前题的短标题，没有时退回「模型提问」。
  String _headerEyebrow() {
    if (_drafts.isEmpty) return '模型提问';
    final String header =
        _drafts[_index.clamp(0, _drafts.length - 1)].prompt.cleanHeader;
    return header.isEmpty ? '模型提问' : header;
  }

  /// 页脚：左侧「‹ n/N ›」翻页，右侧「跳过 / 下一题（末题提交）」。
  Widget _buildFooter(ThemeData theme, ColorScheme scheme, int total) {
    final bool last = _index >= total - 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        10,
      ),
      child: Row(
        children: <Widget>[
          _buildPager(theme, scheme, total),
          const Spacer(),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: _skipCurrent,
            child: const Text('跳过'),
          ),
          const SizedBox(width: AppSpacing.sm),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: last ? (_canSubmit ? _submit : null) : _goNext,
            child: Text(last ? '提交' : '下一题'),
          ),
        ],
      ),
    );
  }

  /// 翻页控件：上一题、当前页/总数、下一题；单问时不显示。
  Widget _buildPager(ThemeData theme, ColorScheme scheme, int total) {
    if (total <= 1) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _pagerButton('上一题', 'chevron-left', _index > 0 ? _goPrev : null),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
          child: Text(
            '${_index + 1}/$total',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        _pagerButton(
          '下一题',
          'chevron-right',
          _index < total - 1 ? _goNext : null,
        ),
      ],
    );
  }

  Widget _pagerButton(String tooltip, String icon, VoidCallback? onPressed) {
    return SizedBox(
      width: 24,
      height: 24,
      child: IconButton(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        onPressed: onPressed,
        icon: LucideIcon(icon, size: 16),
      ),
    );
  }

  /// 单个问题块（当前页）：Markdown 题干、候选行与同形的自定义填写行。
  ///
  /// 与 dsh 的问题卡一致：题干左缩进 24，候选区退 12 成整行热区；有候选时
  /// 自定义填写行与候选行同形，无候选时给一块独立输入框。
  Widget _buildQuestionBlock(ThemeData theme, ColorScheme scheme, int index) {
    final _QuestionDraft draft = _drafts[index];
    final AssistantQuestionPrompt prompt = draft.prompt;
    final bool hasOptions = draft.options.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.sm,
            AppSpacing.xl,
            0,
          ),
          child: NotemarkMarkdownView(
            markdown: prompt.question,
            baseStyle: theme.textTheme.titleMedium?.copyWith(
              fontSize: 16,
              height: 22 / 16,
            ),
            onOpenLink: (Uri uri) =>
                unawaited(openAssistantMarkdownLink(context, uri)),
            onOpenFile: (String path) =>
                unawaited(openAssistantMarkdownTarget(context, path)),
            // 提问面板没有会话工作目录：只认绝对路径，解析失败退回行内代码。
            fileTargetResolver: resolveAssistantMarkdownFile,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, AppSpacing.sm, 12, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (
                int option = 0;
                option < draft.options.length;
                option++
              ) ...<Widget>[
                if (option > 0) const SizedBox(height: 1),
                _QuestionOptionRow(
                  index: option,
                  text: draft.options[option],
                  description: prompt.descriptionAt(option),
                  selected: draft.selectedOptions.contains(option),
                  onTap: () => _select(index, option),
                ),
              ],
              if (hasOptions) ...<Widget>[
                const SizedBox(height: 1),
                _buildCustomRow(theme, scheme, index),
              ] else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: _buildCustomBlock(theme, scheme, index),
                ),
            ],
          ),
        ),
        if (draft.images.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.sm,
              AppSpacing.xl,
              0,
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (int image = 0; image < draft.images.length; image++)
                  _QuestionPastedImageChip(
                    image: draft.images[image],
                    onRemove: () =>
                        setState(() => draft.images.removeAt(image)),
                  ),
              ],
            ),
          ),
        if (_pasteError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.sm,
              AppSpacing.xl,
              0,
            ),
            child: Text(
              _pasteError!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
      ],
    );
  }

  /// 有候选时的自定义填写行：与候选行同形，聚焦或有文本时应用选中外观。
  ///
  /// 与 dsh 一致：单选已选中某个候选时，聚焦本身不再高亮这一行，
  /// 保证组内只有一处选中反馈；开始输入会取消候选选中（见 [_onInputChanged]）。
  Widget _buildCustomRow(ThemeData theme, ColorScheme scheme, int index) {
    final _QuestionDraft draft = _drafts[index];
    final bool active =
        draft.typed != null || (draft.focused && draft.selected == null);
    return Container(
      constraints: const BoxConstraints(minHeight: 40),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: active ? scheme.surfaceContainerHigh : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          width: 0.5,
          color: active ? scheme.outlineVariant : Colors.transparent,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _leadingSeat(scheme, const LucideIcon('square-pen')),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: _buildAnswerField(theme, scheme, index, inline: true),
          ),
        ],
      ),
    );
  }

  /// 无候选问题：自由填写本身就是整个回答区，带自己的框。
  Widget _buildCustomBlock(ThemeData theme, ColorScheme scheme, int index) {
    final _QuestionDraft draft = _drafts[index];
    return Container(
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          width: 0.5,
          color: draft.focused ? scheme.primary : scheme.outlineVariant,
        ),
      ),
      child: _buildAnswerField(theme, scheme, index, inline: false),
    );
  }

  /// 自定义填写的输入层：聚焦跟踪、Ctrl+V 粘贴图片与提交快捷键共用一套。
  Widget _buildAnswerField(
    ThemeData theme,
    ColorScheme scheme,
    int index, {
    required bool inline,
  }) {
    final _QuestionDraft draft = _drafts[index];
    final int total = _drafts.length;
    final TextStyle? style = theme.textTheme.bodyMedium?.copyWith(
      height: 24 / 14,
    );
    return Focus(
      onFocusChange: (bool value) {
        if (!mounted || draft.focused == value) return;
        setState(() => draft.focused = value);
      },
      onKeyEvent: (FocusNode node, KeyEvent event) =>
          _handlePasteShortcut(index, node, event),
      child: NotemarkTextArea(
        controller: draft.input,
        minLines: inline ? 1 : 2,
        maxLines: inline ? 4 : 6,
        style: style,
        decoration: InputDecoration(
          hintText: total > 1
              ? '填写第 ${index + 1} 个问题的答案，可粘贴图片（Ctrl+V）'
              : '输入你的答案，可粘贴图片（Ctrl+V）',
          hintStyle: style?.copyWith(color: scheme.onSurfaceVariant),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.zero,
        ),
        onSubmitted: (_) {
          if (_canSubmit && index == _drafts.length - 1) {
            _submit();
          }
        },
      ),
    );
  }

  /// 候选与自定义行左侧的 20px 指示槽：与 dsh 的序号块同尺寸同材质。
  Widget _leadingSeat(ColorScheme scheme, Widget icon) {
    return Container(
      width: 20,
      height: 20,
      margin: const EdgeInsets.only(top: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: IconTheme(
        data: IconThemeData(size: 12, color: scheme.onSurfaceVariant),
        child: icon,
      ),
    );
  }
}

/// 编号候选行：40px 行高、20px 序号槽；悬停浅底，选中再描一条细边。
///
/// 序号沿用原始选项编号；末尾的「（推荐）」后缀拆成徽标显示，提交仍用原始文本。
class _QuestionOptionRow extends StatelessWidget {
  const _QuestionOptionRow({
    required this.index,
    required this.text,
    required this.selected,
    required this.onTap,
    this.description = '',
  });

  final int index;
  final String text;
  final bool selected;
  final VoidCallback onTap;

  /// 选项的一句话说明；为空时只显示标签。
  final String description;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final ({String label, bool recommended}) display = _parseOption(text);
    final TextStyle? labelStyle = theme.textTheme.bodyMedium?.copyWith(
      height: 24 / 14,
      fontWeight: FontWeight.w500,
    );
    return NotemarkInteractive(
      onTap: onTap,
      builder: (BuildContext context, NotemarkInteractionState state) {
        final Color background = selected
            ? scheme.surfaceContainerHigh
            : state.hover > 0.35
            ? scheme.surfaceContainerHigh.withValues(alpha: 0.6)
            : Colors.transparent;
        return Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            8,
            AppSpacing.md,
            8,
          ),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              width: 0.5,
              color: selected ? scheme.outlineVariant : Colors.transparent,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 20,
                height: 20,
                margin: const EdgeInsets.only(top: 2),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppRadius.xs),
                ),
                child: Text(
                  '${index + 1}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                    height: 18 / 12,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(display.label, style: labelStyle),
                        if (display.recommended)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(AppRadius.xs),
                            ),
                            child: Text(
                              '推荐',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w600,
                                height: 18 / 11,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (description.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          description,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 18 / 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.xs, top: 2),
                  child: IconTheme(
                    data: IconThemeData(size: 14, color: scheme.primary),
                    child: const LucideIcon('check'),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// [RichClipboardReader] 要求提供导入回调；面板只读字节，不在这里落盘。
Future<String?> _discardImageBytes(Uint8List bytes) async => null;

/// 已粘贴图片的缩略图；右上角按钮移除。
class _QuestionPastedImageChip extends StatelessWidget {
  const _QuestionPastedImageChip({required this.image, required this.onRemove});

  final QuestionPastedImage image;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                image.bytes,
                fit: BoxFit.cover,
                semanticLabel: image.reference.name,
                errorBuilder: (_, _, _) => const Center(child: Text('图片无法显示')),
              ),
            ),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: Material(
              color: scheme.surface.withValues(alpha: 0.85),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onRemove,
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: LucideIcon('x', size: 12, color: scheme.onSurface),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 打开提问面板并返回整批回答；取消或空回答统一返回空结果。
///
/// 聊天页使用页面级 Completer 在 composer 位置直接嵌入
/// [AssistantQuestionPanel]；此函数保留原签名，供没有页面宿主的调用方
/// 以底部 sheet 形式使用（不再使用中央 AlertDialog）。
Future<List<AssistantQuestionAnswer>> askAssistantUserQuestion(
  BuildContext context,
  List<AssistantQuestionPrompt> questions,
) async {
  final List<AssistantQuestionAnswer> empty = <AssistantQuestionAnswer>[
    for (int index = 0; index < questions.length; index++)
      AssistantQuestionAnswer.empty,
  ];
  if (!context.mounted) return empty;
  final List<AssistantQuestionAnswer>? answer =
      await showModalBottomSheet<List<AssistantQuestionAnswer>>(
        context: context,
        isScrollControlled: true,
        builder: (BuildContext sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: AssistantQuestionPanel(
              questions: questions,
              onSubmit: (List<AssistantQuestionAnswer> value) =>
                  Navigator.of(sheetContext).pop(value),
              onSkip: () => Navigator.of(sheetContext).pop(),
              onClose: () => Navigator.of(sheetContext).pop(),
            ),
          ),
        ),
      );
  return answer ?? empty;
}
