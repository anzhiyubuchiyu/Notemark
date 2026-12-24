import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../app/app_text_scale.dart';
import 'assistant_disclosure.dart';
import 'assistant_message_images.dart';
import 'assistant_message_view.dart';

part 'assistant_terminal_batch.dart';

/// 时间线分块：连续的思考与工具调用合并成「分析」块，助手正文独立成块，
/// 运行中到达的会话消息（引导、代理消息、提问回答）单独成块。
///
/// 正文出现即收束当前分析块；插入消息同样收束它：插入消息把前后两段输出
/// 分开，让它在界面上的位置就是消息到达的时刻。
class AssistantTimelineBlock {
  const AssistantTimelineBlock.analysis(this.steps, {this.startIndex = 0})
    : text = '',
      message = null;

  const AssistantTimelineBlock.text(this.text, {this.startIndex = 0})
    : steps = const <AssistantTimelineEntry>[],
      message = null;

  const AssistantTimelineBlock.insert(
    AssistantMessage this.message, {
    this.startIndex = 0,
  }) : steps = const <AssistantTimelineEntry>[],
       text = '';

  /// 分析块内的步骤（思考或工具调用）；其它块的为空。
  final List<AssistantTimelineEntry> steps;

  /// 正文块的 Markdown 文本；其它块为空串。
  final String text;

  /// 插入块对应的会话消息；其它块为空。
  final AssistantMessage? message;

  /// 本块在时间线条目里的起始下标。
  ///
  /// 分析块的展开状态用它做稳定标识：思考正文会随流式输出增长，不能拿正文
  /// 前缀当 key，否则每个增量都会换一次展开记录，正在看的内容与选区会被打断。
  final int startIndex;

  bool get isAnalysis => steps.isNotEmpty;

  bool get isInsert => message != null;
}

/// 按「正文/插入消息收束分析块」的规则把时间线条目分批。
List<AssistantTimelineBlock> groupAssistantTimeline(
  List<AssistantTimelineEntry> entries,
) {
  final List<AssistantTimelineBlock> blocks = <AssistantTimelineBlock>[];
  final List<AssistantTimelineEntry> analysis = <AssistantTimelineEntry>[];
  int analysisStart = 0;
  void flushAnalysis() {
    if (analysis.isEmpty) return;
    blocks.add(
      AssistantTimelineBlock.analysis(
        List<AssistantTimelineEntry>.of(analysis),
        startIndex: analysisStart,
      ),
    );
    analysis.clear();
  }

  for (int index = 0; index < entries.length; index++) {
    final AssistantTimelineEntry entry = entries[index];
    if (entry.isInsert) {
      flushAnalysis();
      final AssistantMessage? message = entry.message;
      if (message != null) {
        blocks.add(AssistantTimelineBlock.insert(message, startIndex: index));
      }
      continue;
    }
    if (entry.isThinking || entry.isTool) {
      if (analysis.isEmpty) analysisStart = index;
      analysis.add(entry);
      continue;
    }
    // 纯空白正文不构成段落，也不切分分析块：模型偶尔只回换行时，
    // 相邻的思考与工具仍属于同一段分析。
    if (entry.text.trim().isEmpty) continue;
    flushAnalysis();
    blocks.add(AssistantTimelineBlock.text(entry.text, startIndex: index));
  }
  flushAnalysis();
  return blocks;
}

/// 分析块步骤的动作类别：折叠头按检索读取、修改文件、执行命令三类归纳工具。
enum _ActionClass { search, edit, command, other }

/// 工具名到动作类别：读取与检索归一类，写入与编辑归一类，命令工具单列。
_ActionClass _actionClassOf(String toolName) =>
    switch (toolName.toLowerCase()) {
      'read' || 'grep' || 'find' || 'ls' => _ActionClass.search,
      'write' || 'edit' => _ActionClass.edit,
      'bash' || 'powershell' => _ActionClass.command,
      _ => _ActionClass.other,
    };

/// 工具步骤的动作名：内置工具映射成中文，其它工具保留原名。
String assistantAnalysisActionLabel(String toolName) =>
    switch (toolName.toLowerCase()) {
      'read' => '读取',
      'grep' => '搜索文件内容',
      'find' => '查找文件',
      'ls' => '浏览目录',
      'bash' || 'powershell' => '执行命令',
      'terminal_send' => '终端',
      'write' => '写入文件',
      'edit' => '编辑文件',
      _ => toolName,
    };

/// 折叠头的概括文案：按块内动作拼成一句话。
///
/// 只有思考时为「已思考」；单一动作使用完整动宾短语（如
/// 「已搜索代码并读取文件」）；多个动作按「已A、B并C」拼合，一行内展示。
String assistantAnalysisHeaderText(List<AssistantTimelineEntry> steps) {
  bool hasOtherTool = false;
  bool search = false;
  bool edit = false;
  bool command = false;
  for (final AssistantTimelineEntry entry in steps) {
    final AssistantActivity? activity = entry.activity;
    if (activity == null) continue;
    switch (_actionClassOf(activity.toolName)) {
      case _ActionClass.search:
        search = true;
      case _ActionClass.edit:
        edit = true;
      case _ActionClass.command:
        command = true;
      case _ActionClass.other:
        hasOtherTool = true;
    }
  }
  final int toolKinds = <bool>[
    search,
    edit,
    command,
  ].where((bool on) => on).length;
  final List<String> parts = <String>[
    if (search) toolKinds == 1 ? '搜索代码并读取文件' : '搜索代码',
    if (edit) '修改文件',
    if (command) '执行命令',
  ];
  if (parts.isEmpty) return hasOtherTool ? '已调用工具' : '已思考';
  if (parts.length == 1) return '已${parts.first}';
  if (parts.length == 2) return '已${parts[0]}并${parts[1]}';
  return '已${parts[0]}、${parts[1]}并${parts[2]}';
}

/// 路径类参数：读取、写入与编辑工具的摘要来源。
const List<String> _pathArgumentKeys = <String>[
  'path',
  'filePath',
  'file_path',
  'file',
  'filename',
  'target',
];

/// 检索类参数：搜索工具优先取查询词。
const List<String> _patternArgumentKeys = <String>[
  'pattern',
  'query',
  'regex',
  'keyword',
  'text',
];

/// 查找类参数：通配符与名称优先，路径其次。
const List<String> _findArgumentKeys = <String>[
  'glob',
  'name',
  'pattern',
  'query',
  'path',
];

/// 目录类参数。
const List<String> _directoryArgumentKeys = <String>[
  'path',
  'dir',
  'directory',
];

/// 命令类参数。
const List<String> _commandArgumentKeys = <String>['command', 'cmd', 'script'];

/// 各工具取摘要的参数键顺序；不在表内的工具取第一个标量参数。
List<String> _summaryKeys(String toolName) {
  switch (toolName.toLowerCase()) {
    case 'read':
    case 'write':
    case 'edit':
      return _pathArgumentKeys;
    case 'grep':
      return _patternArgumentKeys;
    case 'find':
      return _findArgumentKeys;
    case 'ls':
      return _directoryArgumentKeys;
    case 'bash':
    case 'powershell':
      return _commandArgumentKeys;
    default:
      return const <String>[];
  }
}

/// 步骤行图标：思考用脑形图标，工具按动作类别取图标。
String _stepIcon(String toolName) => switch (toolName.toLowerCase()) {
  'read' => 'file-text',
  'grep' || 'find' => 'search',
  'ls' => 'folder',
  'write' || 'edit' => 'pencil',
  'bash' || 'powershell' || 'terminal_send' => 'terminal',
  _ => 'wrench',
};

/// 分析块的稳定标识：优先取块内第一个工具调用的 id。
///
/// 工具 id 在流式与落库后一致，块内一旦出现工具就不再变，因此即使块首是
/// 仍在增长的思考文本，块标识也保持稳定，展开选择不会因思考变长或轮次完成
/// 而对不上、被强制折叠。纯思考块没有工具可依托，退而取正文前 48 字——思考
/// 只在尾部追加，越过 48 字后前缀稳定。
String assistantAnalysisExpansionKey(List<AssistantTimelineEntry> steps) {
  if (steps.isEmpty) return 'analysis:empty';
  for (final AssistantTimelineEntry step in steps) {
    final AssistantActivity? activity = step.activity;
    if (activity == null) continue;
    if (activity.toolCallId.isNotEmpty) return 'tool:${activity.toolCallId}';
    return 'tool:${activity.toolName}:${activity.argumentsJson}';
  }
  final String reasoning = steps.first.reasoning.trim();
  return reasoning.length <= 48
      ? 'thinking:$reasoning'
      : 'thinking:${reasoning.substring(0, 48)}';
}

/// 「分析」块展开状态表：按块标识记录用户的手动切换。
///
/// 分析块在流式气泡与落库消息视图之间切换、消息列表惰性回收时都会重建，
/// 展开选择放在会话级表里才不会回落到默认折叠；[reset] 清空整表。
class AssistantAnalysisExpansion {
  final Map<String, bool> _expanded = <String, bool>{};
  int _revision = 0;

  /// 版本号：每次清空递增，作用域据此通知下方各块重建。
  int get revision => _revision;

  /// 是否已有用户选择；为空时清空不改变任何显示。
  bool get isEmpty => _expanded.isEmpty;

  /// 某个块的用户选择；未选择过时为 null，按默认折叠渲染。
  bool? expandedOf(String key) => _expanded[key];

  /// 记录一次用户手动切换。
  void record(String key, {required bool expanded}) {
    _expanded[key] = expanded;
  }

  /// 清空全部选择，所有分析块回到默认折叠。
  void reset() {
    if (_expanded.isEmpty) return;
    _expanded.clear();
    _revision += 1;
  }
}

/// 会话级展开状态的作用域：同一次会话里的流式气泡与历史消息共用一张表。
///
/// [revision] 是清空时的快照：状态表本身可变，比较新旧 widget 读到的
/// 都是同一个最新值，只有快照能区分「本帧重建过一次清空」。
class AssistantAnalysisExpansionScope extends InheritedWidget {
  const AssistantAnalysisExpansionScope({
    super.key,
    required this.expansion,
    required this.revision,
    required super.child,
  });

  final AssistantAnalysisExpansion expansion;

  /// 本帧交付给下文的清空版本号。
  final int revision;

  /// 最近的会话级状态表；不在作用域内（子代理详情等独立用法）时为 null。
  static AssistantAnalysisExpansion? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AssistantAnalysisExpansionScope>()
      ?.expansion;

  @override
  bool updateShouldNotify(AssistantAnalysisExpansionScope oldWidget) =>
      !identical(expansion, oldWidget.expansion) ||
      revision != oldWidget.revision;
}

/// 「分析」块展开状态的会话级宿主：下方所有块共用一张状态表。
///
/// 用户手动展开后在轮次结束、流式收尾、列表重建与会话内容更新中保持选择；
/// 只有标签页切走（上方 TickerMode 关闭）时清空整表，各块回到默认折叠。
/// 窗口短暂失焦（切到其他应用、按全局快捷键）不会清空展开。
class AssistantAnalysisExpansionHost extends StatefulWidget {
  const AssistantAnalysisExpansionHost({super.key, required this.child});

  final Widget child;

  @override
  State<AssistantAnalysisExpansionHost> createState() =>
      _AssistantAnalysisExpansionHostState();
}

class _AssistantAnalysisExpansionHostState
    extends State<AssistantAnalysisExpansionHost> {
  final AssistantAnalysisExpansion _expansion = AssistantAnalysisExpansion();

  /// 上一次看到的 ticker 开关：标签页隐藏时 TickerMode 关闭。
  bool _tickersEnabled = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool enabled = TickerMode.valuesOf(context).enabled;
    if (enabled == _tickersEnabled) return;
    _tickersEnabled = enabled;
    // 只在实际切走标签页（TickerMode 关闭）时清空。窗口短暂失焦（切到其他
    // 应用、按下全局快捷键导致的 inactive）不在观察范围内，不会清空展开。
    if (!enabled) _expansion.reset();
  }

  @override
  Widget build(BuildContext context) {
    return AssistantAnalysisExpansionScope(
      expansion: _expansion,
      revision: _expansion.revision,
      child: widget.child,
    );
  }
}

/// 「分析」折叠块：透明的一行折叠头，展开后逐行展示思考与工具步骤。
///
/// 含终端批次的分析块默认展开；手动切换后保持用户选择。
/// 收起。运行中的块在展开内容末尾显示用时。
class AssistantAnalysisBlock extends StatefulWidget {
  const AssistantAnalysisBlock({
    super.key,
    required this.steps,
    this.blockKey,
    this.running = false,
    this.bodyStyle,
    this.toolImages = const <String, List<AssistantImage>>{},
  });

  /// 块内步骤，按发生顺序排列。
  final List<AssistantTimelineEntry> steps;

  /// 会话级展开状态表里的稳定标识；为空时按 [assistantAnalysisExpansionKey] 推导。
  ///
  /// 时间线视图传入块在条目里的起始下标；思考正文增长不会改变该值，因此流式
  /// 追加不会让展开记录、滚动位置与选区跟着换 key。
  final String? blockKey;

  /// 该块对应本轮正在进行的分析：展开内容末尾显示运行计时。
  final bool running;

  /// 折叠头字号的来源，与消息正文保持一致。
  final TextStyle? bodyStyle;

  /// 工具产出的图片，按 toolCallId 索引，内联到对应步骤行下方。
  final Map<String, List<AssistantImage>> toolImages;

  @override
  State<AssistantAnalysisBlock> createState() => _AssistantAnalysisBlockState();
}

class _AssistantAnalysisBlockState extends State<AssistantAnalysisBlock> {
  static const Duration _tick = Duration(seconds: 1);

  /// 会话级展开状态表；没有作用域时为 null。
  AssistantAnalysisExpansion? _expansion;

  /// 块内的展开状态：只在不处于会话作用域时使用（子代理详情等独立用法）。
  bool? _localExpanded;

  /// 只有用户手动展开才播展开过渡：默认折叠直接以终态布局出现。
  bool _animateOpen = false;

  /// 计时器：运行期间每秒刷新一次本地耗时。
  Timer? _elapsedTimer;
  final ValueNotifier<int> _elapsedSeconds = ValueNotifier<int>(0);
  final List<_AssistantAnalysisStep> _rows = <_AssistantAnalysisStep>[];

  bool get _expanded =>
      _expansion?.expandedOf(_blockKey) ??
      _localExpanded ??
      widget.steps.any((step) => step.activity?.isTerminalStep == true);

  /// 本块在会话级展开状态表里的标识。
  String get _blockKey =>
      widget.blockKey ?? assistantAnalysisExpansionKey(widget.steps);

  /// 最后一步是否仍在生成：思考流式中或块内尚无步骤。
  bool get _thinking => widget.steps.isEmpty || widget.steps.last.isThinking;

  @override
  void initState() {
    super.initState();
    _syncElapsedTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _expansion = AssistantAnalysisExpansionScope.maybeOf(context);
  }

  @override
  void didUpdateWidget(covariant AssistantAnalysisBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running == widget.running) return;
    _elapsedSeconds.value = 0;
    _syncElapsedTimer();
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _elapsedSeconds.dispose();
    super.dispose();
  }

  void _syncElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    if (!widget.running) return;
    _elapsedTimer = Timer.periodic(_tick, (Timer timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      _elapsedSeconds.value = timer.tick;
    });
  }

  final Set<String> _localImageExpansion = <String>{};

  // 快照只替换变化的条目。复用既有步骤使 Flutter 可以跳过整行的构建与布局。
  List<Widget> _stepRows({Map<int, Widget> summaries = const {}}) {
    final rows = <Widget>[];
    final String blockKey = _blockKey;
    int slot = 0;
    for (int i = 0; i < widget.steps.length; i++) {
      final AssistantTimelineEntry entry = widget.steps[i];
      if (!entry.isThinking && entry.activity == null) continue;
      if (entry.activity?.isTerminalStep == true) {
        final start = i;
        final parent = entry.activity!.parentToolCallId;
        while (i + 1 < widget.steps.length &&
            widget.steps[i + 1].activity?.parentToolCallId == parent &&
            widget.steps[i + 1].activity?.isTerminalStep == true) {
          i++;
        }
        final key = '$blockKey#terminal:$parent:$start';
        rows.add(
          _TerminalBatch(
            key: ValueKey(key),
            batchKey: key,
            steps: widget.steps.sublist(start, i + 1),
          ),
        );
        continue;
      }
      final _AssistantAnalysisStep? old = slot < _rows.length
          ? _rows[slot]
          : null;
      final String stepKey = '$blockKey#step$i';
      if (old == null ||
          old.stepKey != stepKey ||
          !identical(old.entry, entry) ||
          old.bodyStyle != widget.bodyStyle) {
        final row = _AssistantAnalysisStep(
          key: ValueKey<String>(stepKey),
          entry: entry,
          stepKey: stepKey,
          bodyStyle: widget.bodyStyle,
        );
        if (old == null) {
          _rows.add(row);
        } else {
          _rows[slot] = row;
        }
      }
      rows.add(_rows[slot]);
      if (summaries[i] case final summary?) rows.add(summary);
      slot++;
    }
    _rows.length = slot;
    if (!widget.running) return rows;
    return <Widget>[
      ...rows,
      SelectionContainer.disabled(
        child: ValueListenableBuilder<int>(
          valueListenable: _elapsedSeconds,
          builder: (BuildContext context, int seconds, Widget? child) =>
              _AssistantAnalysisRunStatus(
                seconds: seconds,
                thinking: _thinking,
              ),
        ),
      ),
    ];
  }

  List<AssistantImage> _imagesFor(AssistantTimelineEntry step) {
    final id = step.activity?.toolCallId;
    if (id == null) return const [];
    return step.images.isNotEmpty
        ? step.images
        : widget.toolImages[id] ?? const [];
  }

  void _toggle() {
    final bool next = !_expanded;
    if (!next) _rows.clear();
    final AssistantAnalysisExpansion? expansion = _expansion;
    if (expansion == null) {
      _localExpanded = next;
    } else {
      expansion.record(_blockKey, expanded: next);
    }
    setState(() => _animateOpen = next);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    // 折叠头与正文同字号同色，作为整块的主标题而不是灰色小标签。
    final TextStyle titleStyle =
        (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
          fontSize: _bodyFontSize(context),
          height: 1.35,
          color: scheme.onSurface,
        );
    // 只合并相邻的图像调用，摘要锚定在这一组最后一次调用之后。
    final otherSteps = <AssistantTimelineEntry>[];
    final summaries = <int, Widget>{};
    final imagesOnly =
        widget.steps.isNotEmpty &&
        widget.steps.every((step) => _imagesFor(step).isNotEmpty);
    for (int i = 0; i < widget.steps.length; i++) {
      final step = widget.steps[i];
      final images = _imagesFor(step);
      if (images.isEmpty) {
        otherSteps.add(step);
        continue;
      }
      final imageKey = 'images@${step.activity!.toolCallId}';
      final group = [...images];
      while (i + 1 < widget.steps.length) {
        final next = _imagesFor(widget.steps[i + 1]);
        if (next.isEmpty) break;
        group.addAll(next);
        i++;
      }
      summaries[i] = AssistantImageSummary(
        key: ValueKey((imageKey, _expansion?.revision)),
        images: group,
        style: titleStyle,
        initiallyExpanded:
            _expansion?.expandedOf(imageKey) ??
            _localImageExpansion.contains(imageKey),
        onExpansionChanged: (expanded) {
          if (_expansion != null) {
            _expansion!.record(imageKey, expanded: expanded);
          } else if (expanded) {
            _localImageExpansion.add(imageKey);
          } else {
            _localImageExpansion.remove(imageKey);
          }
        },
        detailsBuilder: imagesOnly
            ? (_) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _stepRows(),
              )
            : null,
      );
    }
    if (imagesOnly) return summaries.values.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 折叠头是导航控件，不参与选区：选中它只会把「已思考」这类概括文案
        // 混进复制结果。
        SelectionContainer.disabled(
          child: _AnalysisNavRow(
            onTap: _toggle,
            child: SizedBox(
              height: AppControlHeight.regular,
              child: Row(
                children: <Widget>[
                  LucideIcon(
                    _expanded ? 'chevron-down' : 'chevron-right',
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs + 2),
                  Expanded(
                    child: Text(
                      assistantAnalysisHeaderText(otherSteps),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_expanded)
          AssistantExpandIn(
            animate: _animateOpen,
            startDelay: kAssistantExpandBuffer,
            child: Padding(
              padding: const EdgeInsets.only(
                left: AppSpacing.lg,
                top: AppSpacing.xxs,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: _stepRows(summaries: summaries),
              ),
            ),
          )
        else
          ...summaries.values,
      ],
    );
  }

  /// 折叠头字号：优先取正文字号作用域，其次取宿主给定的正文样式。
  double _bodyFontSize(BuildContext context) {
    final double? scoped = AppBodyFontSize.maybeOf(context);
    if (scoped != null) return scoped;
    final double? styled = widget.bodyStyle?.fontSize;
    if (styled != null) return styled;
    return Theme.of(context).textTheme.bodyMedium?.fontSize ?? AppTextSize.body;
  }
}

/// 分析块里的一个步骤行：一条 28px 的紧凑行，思考行点开后在原位展示全文。
class _AssistantAnalysisStep extends StatefulWidget {
  const _AssistantAnalysisStep({
    super.key,
    required this.entry,
    required this.stepKey,
    this.bodyStyle,
    this.batchIndex,
  });

  final AssistantTimelineEntry entry;

  /// 步骤在会话级展开状态表里的标识：块标识 + 步骤序号。
  final String stepKey;

  /// 思考正文的字号来源，与消息正文保持一致。
  final TextStyle? bodyStyle;
  final int? batchIndex;

  @override
  State<_AssistantAnalysisStep> createState() => _AssistantAnalysisStepState();
}

class _AssistantAnalysisStepState extends State<_AssistantAnalysisStep> {
  static const double _expandedMaxHeight = 220;

  /// 非终端工具结果的显示上限。
  ///
  /// 工具结果动辄数十万字符（整文件读取、长日志），整段交给一个 Text 排版会把
  /// 一次展开变成漫长的布局与绘制，且详情区只有 220 高。详情只用于现场核对，
  /// 完整内容由原始报文承担，这里按上限截断；思考正文是用户要读的正文，不截断。
  static const int _expandedDetailChars = 20000;

  /// 会话级展开状态表；没有作用域时为 null。
  AssistantAnalysisExpansion? _expansion;

  /// 独立使用（无会话作用域）时的局部展开状态。
  bool _localExpanded = false;

  /// 只有用户点开才播展开过渡。
  bool _animateOpen = false;

  /// 展开内容的滚动控制器：消息列表关闭了子树自动滚动条，必须显式提供。
  ScrollController? _detailScroll;

  /// 上一次派生结果的输入指纹。
  ///
  /// 思考正文、参数与结果都是不可变字符串，内容没换时可直接用作判据（按值
  /// 比较：同一实例先命中，不同实例才逐字节比对）；展开状态也参与判据，因为
  /// 参数与结果正文只在展开时才需要。
  String? _cacheReasoning;
  String? _cacheToolName;
  String? _cacheArgumentsJson;
  String? _cacheResult;
  String? _cacheStatus;
  bool _cacheExpanded = false;
  _AnalysisStepDerived? _cache;

  bool get _expanded =>
      _expansion?.expandedOf(widget.stepKey) ?? _localExpanded;

  /// 取本步骤的派生结果；输入没变时复用上一次的结果。
  ///
  /// 步骤行在折叠态只需要一行摘要，但流式输出期间它会随每个快照重建：每次都
  /// 重新解码参数 JSON、把整段工具结果复制一遍再取首行，长会话里足以拖住主
  /// 线程。这里按指纹缓存，且参数与结果正文只在展开时构造。
  _AnalysisStepDerived _derivedFor(bool expanded) {
    final AssistantTimelineEntry entry = widget.entry;
    final AssistantActivity? activity = entry.activity;
    final _AnalysisStepDerived? cached = _cache;
    if (cached != null &&
        _cacheExpanded == expanded &&
        _cacheReasoning == entry.reasoning &&
        _cacheToolName == activity?.toolName &&
        _cacheArgumentsJson == activity?.argumentsJson &&
        _cacheResult == activity?.result &&
        _cacheStatus == activity?.status) {
      return cached;
    }
    _cacheExpanded = expanded;
    _cacheReasoning = entry.reasoning;
    _cacheToolName = activity?.toolName;
    _cacheArgumentsJson = activity?.argumentsJson;
    _cacheResult = activity?.result;
    _cacheStatus = activity?.status;
    final bool thinking = entry.isThinking;
    final _AnalysisStepDerived next = _AnalysisStepDerived(
      summary: thinking
          ? _firstLine(entry.reasoning)
          : activity == null
          ? ''
          : _toolStepSummary(activity),
      canExpand: thinking
          ? _hasVisibleText(entry.reasoning)
          : activity != null &&
                (_hasArguments(activity.argumentsJson) ||
                    _hasVisibleText(activity.result)),
      arguments: !thinking && expanded
          ? _prettyArguments(activity?.argumentsJson ?? '')
          : '',
      result: !thinking && expanded
          ? activity?.toolName.startsWith('terminal_') == true
                ? activity!.result
                : assistantClipText(
                    activity?.result ?? '',
                    _expandedDetailChars,
                  )
          : '',
      reasoningBody: thinking && expanded ? entry.reasoning : '',
    );
    _cache = next;
    return next;
  }

  @override
  void initState() {
    super.initState();
    // 批次内的终端步骤只保留一行摘要，参数与结果由用户点开查看；
    // 避免批次展开时同时出现多个详情滚动区。
    _localExpanded = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _expansion = AssistantAnalysisExpansionScope.maybeOf(context);
  }

  void _toggleExpanded() {
    final bool next = !_expanded;
    final AssistantAnalysisExpansion? expansion = _expansion;
    if (expansion == null) {
      _localExpanded = next;
    } else {
      expansion.record(widget.stepKey, expanded: next);
    }
    setState(() => _animateOpen = next);
  }

  @override
  void dispose() {
    _detailScroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AssistantTimelineEntry entry = widget.entry;
    final AssistantActivity? activity = entry.activity;
    final String toolName = activity?.toolName ?? '';
    final bool thinking = entry.isThinking;
    final String label = thinking
        ? '思考'
        : '${widget.batchIndex == null ? '' : '#${widget.batchIndex} '}${assistantAnalysisActionLabel(toolName)}';
    final _AnalysisStepDerived derived = _derivedFor(_expanded);
    final String summary = derived.summary;
    final bool canExpand = derived.canExpand;
    final bool failed = !thinking && isFailedToolStatus(activity?.status ?? '');
    // 参数与结果：工具行展开后显示的具体内容（折叠态为空串，不构造大字符串）。
    final String arguments = derived.arguments;
    final String result = derived.result;
    final TextStyle rowStyle = (theme.textTheme.bodySmall ?? const TextStyle())
        .copyWith(fontSize: AppTextSize.footnote, height: 1.2);
    final Widget row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: Row(
        children: <Widget>[
          LucideIcon(
            thinking ? 'brain' : _stepIcon(toolName),
            size: 14,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.xs + 2),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(
                    text: label,
                    style: rowStyle.copyWith(color: scheme.onSurface),
                  ),
                  if (summary.isNotEmpty)
                    TextSpan(
                      text: ' · $summary',
                      style: rowStyle.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!thinking && entry.running) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            LucideIcon(
              'loader-circle',
              size: 12,
              color: scheme.onSurfaceVariant,
            ),
          ],
          if (failed) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            LucideIcon('circle-alert', size: 12, color: scheme.error),
          ],
          if (canExpand) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            LucideIcon(
              _expanded ? 'chevron-down' : 'chevron-right',
              size: 12,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 步骤行本身是导航控件（「思考 · 第一行…」这类摘要），不参与选区；
        // 展开后的详情才是要看的正文，由下方单独开放选区。
        SelectionContainer.disabled(
          child: canExpand
              ? _AnalysisNavRow(
                  onTap: _toggleExpanded,
                  child: SizedBox(height: AppControlHeight.small, child: row),
                )
              : SizedBox(height: AppControlHeight.small, child: row),
        ),
        if (_expanded)
          AssistantExpandIn(
            animate: _animateOpen,
            startDelay: kAssistantExpandBuffer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl - AppSpacing.xs,
                0,
                AppSpacing.sm,
                AppSpacing.xs,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxHeight: _expandedMaxHeight,
                ),
                child: AssistantDetailScrollRegion(
                  controller: _detailScroll ??= ScrollController(),
                  // 思考正文参与外层共享选区：用 Text 而不是 SelectableText——
                  // 后者是自带编辑器的独立选区域，会切断跨段拖选，且在消息列表
                  // 里反复自绘更容易掉帧。
                  child: thinking
                      ? NotemarkSelectionBackdrop(
                          child: _ReasoningText(
                            text: derived.reasoningBody,
                            style:
                                (widget.bodyStyle ?? theme.textTheme.bodySmall)!
                                    .copyWith(
                                      fontSize: AppTextSize.footnote,
                                      height: 1.5,
                                      fontStyle: FontStyle.italic,
                                      color: scheme.onSurfaceVariant,
                                    ),
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (arguments.isNotEmpty)
                              AssistantToolDetailSection(
                                label: '参数',
                                text: arguments,
                              ),
                            if (arguments.isNotEmpty && result.isNotEmpty)
                              const SizedBox(height: AppSpacing.sm),
                            if (result.isNotEmpty)
                              AssistantToolDetailSection(
                                label: '结果',
                                text: result,
                              ),
                          ],
                        ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 长思考在原文换行或实际折行处切分，区分复制时是否需要补回换行。
class _ReasoningText extends StatefulWidget {
  const _ReasoningText({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_ReasoningText> createState() => _ReasoningTextState();
}

/// 已完成的段落单独排版和绘制，只更新流式尾部。
class _ReasoningTextState extends State<_ReasoningText> {
  static const int _target = 2048;
  final List<Widget> _parts = <Widget>[];
  int _tailStart = 0;
  double? _width;

  void _reset() {
    _parts.clear();
    _tailStart = 0;
  }

  @override
  void didUpdateWidget(covariant _ReasoningText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style != widget.style ||
        !widget.text.startsWith(oldWidget.text)) {
      _reset();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reset();
  }

  // 选区容器按 Text 的布局矩形夹取端点，宽度须贴合文字而非整列留白。
  Widget _paragraph(String text) => Align(
    alignment: AlignmentDirectional.topStart,
    child: Text(
      text,
      style: widget.style,
      textWidthBasis: TextWidthBasis.longestLine,
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.text.length <= _target) {
      return _paragraph(widget.text);
    }
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final double width = constraints.maxWidth;
        if (_width != width) {
          _reset();
          _width = width;
        }
        final String text = widget.text;
        while (_tailStart + _target < text.length) {
          final int limit = (_tailStart + _target * 2).clamp(0, text.length);
          final String sample = text.substring(_tailStart, limit);
          int end = sample.indexOf('\n', _target);
          final bool newline = end >= 0;
          if (newline) {
            if (_tailStart + end == text.length - 1) break;
          } else {
            // 没有硬换行时，用实际字形排版确定完整行边界，不向复制内容添加换行。
            if (sample.length < _target * 2 || !width.isFinite || width <= 0) {
              break;
            }
            final painter = TextPainter(
              text: TextSpan(text: sample, style: style),
              textDirection: direction,
              textScaler: scaler,
              locale: locale,
            );
            try {
              painter.layout(maxWidth: width);
              end = painter
                  .getLineBoundary(const TextPosition(offset: _target))
                  .start;
            } finally {
              painter.dispose();
            }
            if (end <= 0) break;
          }
          _parts.add(
            RepaintBoundary(
              child: NotemarkBlockSelection(
                trailingNewline: newline,
                constrainToLine: true,
                child: _paragraph(sample.substring(0, end)),
              ),
            ),
          );
          _tailStart += end + (newline ? 1 : 0);
        }
        if (_parts.isEmpty) return _paragraph(text);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[..._parts, _paragraph(text.substring(_tailStart))],
        );
      },
    );
  }
}

/// 展开内容末尾的运行状态行，显示当前阶段和本地用时。
class _AssistantAnalysisRunStatus extends StatelessWidget {
  const _AssistantAnalysisRunStatus({
    required this.seconds,
    required this.thinking,
  });

  /// 本地计时得到的秒数。
  final int seconds;

  /// 模型仍在思考（块内最后一步是思考或尚无步骤）。
  final bool thinking;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextStyle style = (theme.textTheme.bodySmall ?? const TextStyle())
        .copyWith(
          fontSize: AppTextSize.footnote,
          color: scheme.onSurfaceVariant,
        );
    return SizedBox(
      height: AppControlHeight.small,
      child: Row(
        children: <Widget>[
          // 运行状态行的引导箭头；图标集内最接近的是 arrow-right。
          LucideIcon('arrow-right', size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: AppSpacing.xs + 2),
          Expanded(
            child: Text(
              thinking ? '深度求索中，用时 $seconds秒…' : '已用 $seconds 秒',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}

/// 工具参数的可读形式：能解析成 JSON 时缩进排版，否则原样返回。
///
/// 空对象与空串不产生「参数」段，避免展开后只有一对空括号。
String _prettyArguments(String json) {
  final String trimmed = json.trim();
  if (trimmed.isEmpty || trimmed == '{}') return '';
  try {
    return const JsonEncoder.withIndent('  ').convert(jsonDecode(trimmed));
  } on FormatException {
    return trimmed;
  }
}

/// 单行摘要：只取第一行非空文本，超长截断。
///
/// 超长文本只在开头一段里找第一行：工具结果动辄数万字符，逐行 split 会把
/// 整段复制成一张行表，而摘要只需要开头那一行。
String _firstLine(String raw) {
  const int scanLimit = 8192;
  final String prefix = raw.length <= scanLimit
      ? raw
      : raw.substring(0, scanLimit);
  int start = 0;
  while (start < prefix.length) {
    final int end = prefix.indexOf('\n', start);
    final String trimmed = prefix.substring(start, end < 0 ? null : end).trim();
    if (trimmed.isNotEmpty) return assistantClipText(trimmed, 80);
    if (end < 0) break;
    start = end + 1;
  }
  return '';
}

/// 参数是否有可展示内容：空串与空对象都不产生「参数」段。
bool _hasArguments(String json) {
  final String trimmed = json.trim();
  return trimmed.isNotEmpty && trimmed != '{}';
}

/// 文本里是否至少有一个非空白字符。
///
/// 只为判断「有没有内容」而整段 trim 会把数万字符的结果复制一份，这里按有界
/// 扫描代替；开头一段扫不到时再退回整段判断，保证与 trim 语义一致。
bool _hasVisibleText(String value) {
  const int scanLimit = 4096;
  final int limit = value.length <= scanLimit ? value.length : scanLimit;
  for (int index = 0; index < limit; index++) {
    final int unit = value.codeUnitAt(index);
    if (unit != 0x20 &&
        unit != 0x09 &&
        unit != 0x0A &&
        unit != 0x0B &&
        unit != 0x0C &&
        unit != 0x0D &&
        unit != 0xA0 &&
        unit != 0x3000 &&
        unit != 0xFEFF) {
      return true;
    }
  }
  return value.length > scanLimit && value.trim().isNotEmpty;
}

/// 步骤行的一次派生结果：摘要、能否展开，以及展开后才需要的参数与结果正文。
class _AnalysisStepDerived {
  const _AnalysisStepDerived({
    required this.summary,
    required this.canExpand,
    required this.arguments,
    required this.result,
    required this.reasoningBody,
  });

  final String summary;
  final bool canExpand;
  final String arguments;
  final String result;

  /// 展开后的思考正文；非思考步骤或折叠态为空串。
  final String reasoningBody;
}

/// 工具步骤的一行摘要：按工具取参数里的第一个有意义值，缺失时退回结果首行。
String _toolStepSummary(AssistantActivity activity) {
  final Map<String, Object?> args = _arguments(activity.argumentsJson);
  if (activity.toolName == 'terminal_send' && activity.status.isNotEmpty) {
    final String command = _scalarText(args['text'] ?? args['input']);
    return command.isEmpty
        ? activity.status
        : '${activity.status} · ${_firstLine(command)}';
  }
  for (final String key in _summaryKeys(activity.toolName)) {
    final String value = _scalarText(args[key]);
    if (value.isNotEmpty) return _firstLine(value);
  }
  for (final Object? value in args.values) {
    final String scalar = _scalarText(value);
    if (scalar.isNotEmpty) return _firstLine(scalar);
  }
  return _firstLine(activity.result);
}

/// 标量参数转文本；嵌套结构不参与单行摘要。
String _scalarText(Object? value) {
  if (value is String) return value.trim();
  if (value is num || value is bool) return '$value';
  return '';
}

/// 解析工具参数；非法 JSON 按无摘要处理，步骤行只显示动作名。
Map<String, Object?> _arguments(String json) {
  if (json.trim().isEmpty) return const <String, Object?>{};
  try {
    final Object? decoded = jsonDecode(json);
    if (decoded is Map<String, dynamic>) return decoded;
  } on FormatException {
    return const <String, Object?>{};
  }
  return const <String, Object?>{};
}

/// 分析块里的导航行（折叠头、步骤行）：可点，但不要悬停/焦点高亮残留。
///
/// 这两种行都不是内容而是导航：点过之后若还留着焦点高亮，或者滚动之后悬停
/// 高亮停在原来那一行，看起来就像有个虚拟鼠标压在上面。这里自己做悬停状态，
/// 并在滚动通知经过时清掉——滚动不会产生新的悬停事件，指针相对内容已经换了
/// 位置。
class _AnalysisNavRow extends StatefulWidget {
  const _AnalysisNavRow({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_AnalysisNavRow> createState() => _AnalysisNavRowState();
}

class _AnalysisNavRowState extends State<_AnalysisNavRow> {
  bool _hovered = false;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification notification) {
        _setHovered(false);
        return false;
      },
      child: NotemarkHoverRegion(
        onEnter: (PointerEnterEvent event) => _setHovered(true),
        onExit: (PointerExitEvent event) => _setHovered(false),
        child: Material(
          color: _hovered ? theme.hoverColor : Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            // 导航行不拿键盘焦点：展开过一次之后焦点高亮会一直亮着。
            canRequestFocus: false,
            hoverColor: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.xs),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
