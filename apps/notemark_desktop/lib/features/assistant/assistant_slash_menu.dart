import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 输入框里的斜杠命令候选浮层。
///
/// 输入以 `/` 开头时列出可用命令：桌面端自带的会话命令排在前面，其余来自 Pi 已
/// 加载的提示词模板与宿主下发的技能。本组件只负责把候选渲染成一张浮层卡片，由
/// 调用方用 [OverlayPortal] 把它锚到输入框上方——它不参与输入区的布局，因此展开
/// 与收起都不会挤压正文或被输入框顶动。
///
/// 列表按固定行高惰性构建：候选很多时只渲染可视行，键盘移动高亮再按行偏移滚动，
/// 不再为每一行建全局键、也不在每次输入时重建整张列表。
class AssistantSlashMenu extends StatefulWidget {
  const AssistantSlashMenu({
    super.key,
    required this.commands,
    required this.activeIndex,
    required this.onSelected,
    this.disabledReason,
    this.onHighlight,
    this.loading = false,
  });

  final List<AssistantSlashCommand> commands;
  final int activeIndex;
  final ValueChanged<int>? onHighlight;
  final void Function(AssistantSlashCommand command) onSelected;

  /// 是否正在拉取远端命令：为真时在尾部显示一行「正在载入」提示，让晚到的
  /// 技能与模板有可预期的过渡，而不是凭空冒出来。
  final bool loading;

  /// 不可用原因；返回非空时该行置灰且不响应选择。
  final String? Function(AssistantSlashCommand command)? disabledReason;

  /// 浮层最大高度：命令多时内部滚动，不把浮层撑出屏幕。
  static const double maxHeight = 300;

  @override
  State<AssistantSlashMenu> createState() => _AssistantSlashMenuState();
}

/// 分组标题行高。
const double _headerHeight = 26;

/// 候选行高。
const double _rowHeight = 34;

/// 列表上下内边距。
const double _listPadding = 4;

/// 载入提示行高。
const double _loadingHeight = 30;

class _AssistantSlashMenuState extends State<AssistantSlashMenu> {
  final ScrollController _scroll = ScrollController();

  /// 本帧是否已安排一次高亮跟随：连续按键在同一帧里只跳一次，避免多段动画
  /// 互相抢滚动位置而产生抖动。
  bool _revealScheduled = false;
  int? _hoveredIndex;

  void _highlight(int index) {
    if (index == widget.activeIndex || widget.onHighlight == null) return;
    _hoveredIndex = index;
    widget.onHighlight!(index);
  }

  @override
  void didUpdateWidget(covariant AssistantSlashMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 指针选中边缘行时保持列表静止，避免行滑出指针下方。
    if ((oldWidget.activeIndex != widget.activeIndex &&
            widget.activeIndex != _hoveredIndex) ||
        !identical(oldWidget.commands, widget.commands)) {
      _revealActive();
    }
    _hoveredIndex = null;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 把候选按来源拍平成「组标题 / 候选行」，两种行高都是定值，便于按偏移滚动。
  List<_SlashListItem> _buildItems() {
    final List<_SlashListItem> items = <_SlashListItem>[];
    AssistantSlashCommandKind? lastKind;
    for (int index = 0; index < widget.commands.length; index++) {
      final AssistantSlashCommand command = widget.commands[index];
      if (lastKind != command.kind) {
        items.add(_SlashListItem.header(command.kind));
        lastKind = command.kind;
      }
      items.add(_SlashListItem.row(command, index));
    }
    return items;
  }

  double _contentHeight(List<_SlashListItem> items) {
    double height = _listPadding * 2;
    for (final _SlashListItem item in items) {
      height += item.isHeader ? _headerHeight : _rowHeight;
    }
    return height;
  }

  /// 高亮行的顶部偏移（只按行本身算，不再回退到分组标题）。
  double _rowTopOf(List<_SlashListItem> items, int commandIndex) {
    double y = _listPadding;
    for (final _SlashListItem item in items) {
      if (item.isHeader) {
        y += _headerHeight;
      } else {
        if (item.commandIndex == commandIndex) return y;
        y += _rowHeight;
      }
    }
    return y;
  }

  /// 高亮变化后按行偏移滚动：只做最小位移，只把目标行带回可视区。
  ///
  /// - 上下越界时只补足到「行完整可见」，并额外留出一行的高亮缓冲，
  ///   让下一次方向键不至于紧接着又要滚动；
  /// - 不会因为分组标题滚出而整段跳回标题，避免方向键移动时乱跳；
  /// - 同一帧多次变化合并为一次，用无动画的 jumpTo 直接到位，避免多段动画
  ///   叠加造成滚动位置抖动。
  void _revealActive() {
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _revealScheduled = false;
      if (!mounted || !_scroll.hasClients) return;
      final int index = widget.activeIndex;
      if (index < 0 || index >= widget.commands.length) return;
      final double rowTop = _rowTopOf(_buildItems(), index);
      final double viewport = _scroll.position.viewportDimension;
      final double current = _scroll.offset;
      final double maxScroll = _scroll.position.maxScrollExtent;
      // 缓冲一行：高亮贴着边缘时也提前把相邻行带进视野。
      final double padding = math.min(_rowHeight, viewport / 2);
      double target = current;
      if (rowTop < current + padding) {
        target = rowTop - padding;
      } else if (rowTop + _rowHeight > current + viewport - padding) {
        target = rowTop + _rowHeight - viewport + padding;
      }
      target = target.clamp(0.0, maxScroll);
      if ((target - current).abs() < 0.5) return;
      _scroll.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<_SlashListItem> items = _buildItems();
    final double contentHeight = _contentHeight(items);
    final double footerHeight = widget.loading ? _loadingHeight : 0;
    final double listHeight = math.min(
      contentHeight,
      AssistantSlashMenu.maxHeight - footerHeight - 2,
    );
    // 用 AnimatedSize 让技能/模板晚到时卡片高度平滑增长，而不是硬跳一下。
    return AnimatedSize(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      alignment: Alignment.bottomCenter,
      clipBehavior: Clip.none,
      child: Container(
        height: listHeight + footerHeight + 2,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh.withValues(alpha: 1),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
            ),
          ),
          boxShadow: theme.brightness == Brightness.light
              ? AppElevation.popover
              : const <BoxShadow>[],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: NotemarkScrollbar(
                  controller: _scroll,
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(vertical: _listPadding),
                    itemCount: items.length,
                    itemBuilder: (BuildContext context, int index) {
                      final _SlashListItem item = items[index];
                      if (item.isHeader) {
                        return _SlashGroupHeader(kind: item.headerKind!);
                      }
                      final AssistantSlashCommand command = item.command!;
                      return _SlashRow(
                        command: command,
                        active: item.commandIndex == widget.activeIndex,
                        disabledReason: widget.disabledReason?.call(command),
                        onHighlight: () => _highlight(item.commandIndex),
                        onTap: () => widget.onSelected(command),
                      );
                    },
                  ),
                ),
              ),
              if (widget.loading) const _SlashLoadingRow(),
            ],
          ),
        ),
      ),
    );
  }
}

/// 拍平后的列表项：分组标题或一条候选。
class _SlashListItem {
  const _SlashListItem.header(AssistantSlashCommandKind this.headerKind)
    : command = null,
      commandIndex = -1;

  const _SlashListItem.row(
    AssistantSlashCommand this.command,
    this.commandIndex,
  ) : headerKind = null;

  final AssistantSlashCommandKind? headerKind;
  final AssistantSlashCommand? command;
  final int commandIndex;

  bool get isHeader => headerKind != null;
}

/// 候选分组的标题：来源在菜单里直接可读，不靠图标猜。
class _SlashGroupHeader extends StatelessWidget {
  const _SlashGroupHeader({required this.kind});

  final AssistantSlashCommandKind kind;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return SizedBox(
      height: _headerHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            kind.groupLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
        ),
      ),
    );
  }
}

/// 来源在菜单里的分组名。
extension on AssistantSlashCommandKind {
  String get groupLabel => switch (this) {
    AssistantSlashCommandKind.session => '会话命令',
    AssistantSlashCommandKind.prompt => '提示词模板',
    AssistantSlashCommandKind.skill => '技能',
  };
}

/// 远端命令还在加载时的尾部提示行：让晚到的技能与模板可预期。
class _SlashLoadingRow extends StatelessWidget {
  const _SlashLoadingRow();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      height: _loadingHeight,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: <Widget>[
          IconTheme(
            data: IconThemeData(size: 13, color: scheme.onSurfaceVariant),
            child: const LucideIcon('loader-circle'),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '正在载入命令与技能…',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SlashRow extends StatelessWidget {
  const _SlashRow({
    required this.command,
    required this.active,
    required this.onHighlight,
    required this.onTap,
    this.disabledReason,
  });

  final AssistantSlashCommand command;
  final bool active;
  final VoidCallback onHighlight;
  final VoidCallback onTap;
  final String? disabledReason;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool enabled = disabledReason == null;
    final bool selected = active && enabled;
    final Color foreground = enabled
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.4);
    final TextStyle? detail = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant.withValues(alpha: enabled ? 0.85 : 0.65),
    );
    return Semantics(
      selected: selected,
      enabled: enabled,
      button: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        // 菜单展开和键盘滚动也会触发 enter，仅实际移动指针时改变选中项。
        onHover: enabled
            ? (event) {
                if (!event.synthesized && event.delta != Offset.zero) {
                  onHighlight();
                }
              }
            : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: Container(
            height: _rowHeight,
            margin: const EdgeInsets.symmetric(horizontal: 5),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: selected ? scheme.onSurface.withValues(alpha: 0.09) : null,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  flex: 5,
                  child: Row(
                    children: <Widget>[
                      Flexible(
                        flex: 3,
                        child: Text(
                          command.displayInvocation,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: foreground,
                            fontWeight: FontWeight.w500,
                            fontFamily: NotemarkTheme.monoFont,
                          ),
                        ),
                      ),
                      if (command.argumentHint.isNotEmpty) ...<Widget>[
                        const SizedBox(width: 6),
                        Flexible(
                          flex: 2,
                          child: Text(
                            command.argumentHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: detail,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 6,
                  child: Text(
                    disabledReason ?? command.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: detail,
                  ),
                ),
                SizedBox(
                  width: 22,
                  child: selected
                      ? Icon(
                          Icons.keyboard_return_rounded,
                          size: 15,
                          color: scheme.onSurfaceVariant,
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入文本拆出的斜杠调用：命令名与参数。
///
/// 只做字符串切分，不判断命令是否由宿主实现；调用方按名字路由。
class AssistantSlashInvocation {
  const AssistantSlashInvocation(this.name, this.arguments);

  /// 不含前导斜杠的命令名，例如 `compact`。
  final String name;

  /// 命令名之后的参数；没有参数时为空字符串。
  final String arguments;

  /// 解析以斜杠开头的文本；不是斜杠命令时返回 null。
  static AssistantSlashInvocation? parse(String text) {
    final String trimmed = text.trim();
    if (!trimmed.startsWith('/')) return null;
    final int space = trimmed.indexOf(RegExp(r'\s'));
    final String name = space < 0
        ? trimmed.substring(1)
        : trimmed.substring(1, space);
    if (name.isEmpty) return null;
    final String arguments = space < 0
        ? ''
        : trimmed.substring(space + 1).trim();
    return AssistantSlashInvocation(name, arguments);
  }
}

/// 斜杠命令输入状态机：识别 `/` 开头的编辑、过滤候选并接管方向键与回车。
///
/// 与输入框解耦，便于单独测试：只做「当前文本 → 候选清单 + 是否展开」的推导，
/// 键位处理由 [handleKey] 决定是否消费。
class AssistantSlashController extends ChangeNotifier {
  AssistantSlashController({
    required this.sessionCommands,
    this.maxVisible = 8,
    this.availabilityOf,
  }) {
    // 会话命令常驻：首帧敲入 `/` 就能看到，不必等远端清单返回。
    _commands = <AssistantSlashCommand>[...sessionCommands];
  }

  /// 桌面端自带的会话命令：直接执行，不发给模型。
  final List<AssistantSlashCommand> sessionCommands;

  /// 一屏大约能放下多少条候选：PageUp / PageDown 按它翻页。
  final int maxVisible;

  /// 某条命令当前不可用的原因；返回 null 表示可用。
  ///
  /// 可用性由页面按运行状态判定，菜单只负责置灰与拒绝选择。
  final String? Function(AssistantSlashCommand command)? availabilityOf;

  /// 命令当前不可用的原因；可用时为 null。
  String? reasonOf(AssistantSlashCommand command) =>
      availabilityOf?.call(command);

  /// 命令当前是否不可用。
  bool isDisabled(AssistantSlashCommand command) => reasonOf(command) != null;

  List<AssistantSlashCommand> _commands = const <AssistantSlashCommand>[];
  List<AssistantSlashCommand> _filtered = const <AssistantSlashCommand>[];
  int _activeIndex = 0;
  bool _open = false;

  /// 当前输入是否正处于「只敲了斜杠命令名、还没有写参数」的状态。
  ///
  /// 与 [_open] 区分开：候选为空时菜单不展开，但用户仍在打字；远端清单晚到后
  /// 要按当前输入立即重算，把刚加载到的技能补进候选。
  bool _typing = false;
  String _query = '';

  /// 用户按 Esc 收起时的查询词。
  ///
  /// 同一组候选被收起后不再随下一次按键自动弹开，否则 Esc 形同虚设；查询词
  /// 一变（继续打字或删字）就清空，重新按新查询展开。
  String? _dismissedQuery;

  /// 是否正在拉取远端命令；页面在拉取前后置位，菜单据此显示载入提示。
  bool _loading = false;

  /// 是否正在拉取远端命令。
  bool get isLoading => _loading;

  /// 更新载入状态；由页面在拉取远端清单前后调用。
  void setLoading(bool value) {
    if (_loading == value) return;
    _loading = value;
    notifyListeners();
  }

  /// 全部候选，会话命令在前。
  List<AssistantSlashCommand> get commands => _commands;

  /// 当前过滤结果；为空时菜单不展开。
  List<AssistantSlashCommand> get filtered => _filtered;

  int get activeIndex => _activeIndex;

  /// 菜单是否应该展开。
  bool get isOpen => _open && _filtered.isNotEmpty;

  /// 当前高亮的命令；没有候选时为 null。
  AssistantSlashCommand? get active =>
      _activeIndex >= 0 && _activeIndex < _filtered.length
      ? _filtered[_activeIndex]
      : null;

  /// 用 Pi 侧返回的命令刷新候选（不含会话命令）。
  ///
  /// 远端清单是异步到达的：用户先敲 `/` 时可能只看到会话命令，技能与模板稍后
  /// 才加载出来。若此刻仍停留在斜杠输入里，必须按当前输入立即重算，否则新到的
  /// 候选要等下一次按键才会出现——表现为「搜不到技能」。
  void updateRemote(List<AssistantSlashCommand> remote) {
    _commands = <AssistantSlashCommand>[...sessionCommands, ...remote];
    if (_typing) {
      // 保留当前高亮：技能晚到时不应把用户已经移动到的选中项拉回首项。
      _recompute(resetActive: false);
    } else {
      notifyListeners();
    }
  }

  /// 按当前输入文本重算候选。
  ///
  /// 只在「整段输入以单个斜杠开头且还没有空格」时展开：一旦用户开始写参数
  /// （出现空格）或输入了别的正文，菜单就收起，避免挡住正常写作。
  void syncWithText(String text) {
    final String trimmed = text.trimLeft();
    final bool typingCommand =
        trimmed.startsWith('/') &&
        !trimmed.startsWith('//') &&
        !trimmed.contains(RegExp(r'\s'));
    if (!typingCommand) {
      // 离开斜杠输入：Esc 的「不再自动展开」也一并失效。
      _dismissedQuery = null;
      if (_close()) notifyListeners();
      return;
    }
    final String query = trimmed.substring(1).toLowerCase();
    // 查询词变了才重新允许展开；同一组候选被 Esc 收起后保持收起。
    if (_dismissedQuery != null && _dismissedQuery != query) {
      _dismissedQuery = null;
    }
    if (_dismissedQuery != null) {
      if (_close()) notifyListeners();
      return;
    }
    if (_typing && _query == query) return;
    _typing = true;
    _query = query;
    _recompute();
  }

  /// 按当前查询词过滤，命中命令名、描述或来源路径；技能以 `skill:<name>`
  /// 命名，敲 `<name>` 也能命中。
  ///
  /// [resetActive] 为 true 时（用户改了输入）高亮回到首项；为 false 时（远端
  /// 清单晚到）尽量保持原来的高亮项，避免选中项突然跳回顶部。
  void _recompute({bool resetActive = true}) {
    final AssistantSlashCommand? previous = resetActive ? null : active;
    _filtered = <AssistantSlashCommand>[
      for (final AssistantSlashCommand command in _commands)
        if (_query.isEmpty ||
            command.name.toLowerCase().contains(_query) ||
            command.description.toLowerCase().contains(_query) ||
            command.path.toLowerCase().contains(_query))
          command,
    ];
    if (_filtered.isEmpty) {
      _activeIndex = 0;
    } else if (previous != null) {
      final int kept = _filtered.indexWhere(
        (AssistantSlashCommand command) =>
            command.invocation == previous.invocation,
      );
      _activeIndex = kept >= 0
          ? kept
          : _activeIndex.clamp(0, _filtered.length - 1);
    } else {
      _activeIndex = 0;
    }
    // 过滤后落在不可用项上时挪到最近的可用项，避免「高亮着却按回车没反应」。
    _activeIndex = _snapToEnabled(_activeIndex);
    _open = _filtered.isNotEmpty;
    notifyListeners();
  }

  void highlight(int index) {
    if (!isOpen ||
        index == _activeIndex ||
        index < 0 ||
        index >= _filtered.length ||
        isDisabled(_filtered[index])) {
      return;
    }
    _activeIndex = index;
    notifyListeners();
  }

  /// 收起菜单。
  ///
  /// 记住当前查询词：同一组候选不会因为下一次按键又弹开，用户再敲一个字
  /// （查询词变化）才会按新结果重新展开。
  void dismiss() {
    if (_open || _typing) _dismissedQuery = _query;
    if (_close()) notifyListeners();
  }

  /// 从 [index] 起找最近的可用项；全部不可用时原样返回。
  int _snapToEnabled(int index) {
    if (_filtered.isEmpty) return 0;
    if (!isDisabled(_filtered[index])) return index;
    final int? after = _nextEnabled(index, 1);
    if (after != null) return after;
    final int? before = _nextEnabled(index, -1);
    return before ?? index;
  }

  /// 从 [from] 出发按 [direction] 找下一个可用项；该方向没有可用项时返回 null。
  int? _nextEnabled(int from, int direction) {
    for (
      int index = from + direction;
      index >= 0 && index < _filtered.length;
      index += direction
    ) {
      if (!isDisabled(_filtered[index])) return index;
    }
    return null;
  }

  /// 高亮按 [direction] 移动一项，跳过不可用项。
  ///
  /// 到头就停住，不回绕：候选多时按住方向键越过末项又跳回首项，看起来像
  /// 「卡了一下然后乱跳」，比停住难理解得多。
  void _moveActive(int direction) {
    final int? next = _nextEnabled(_activeIndex, direction);
    if (next == null) return;
    _activeIndex = next;
    notifyListeners();
  }

  /// 高亮翻页：朝 [direction] 连续移动，最多一屏。
  void _movePage(int direction) {
    final int steps = math.max(1, maxVisible - 1);
    int index = _activeIndex;
    for (int step = 0; step < steps; step++) {
      final int? next = _nextEnabled(index, direction);
      if (next == null) break;
      index = next;
    }
    if (index == _activeIndex) return;
    _activeIndex = index;
    notifyListeners();
  }

  /// 高亮跳到首项（[toEnd] 为 false）或末项（[toEnd] 为 true），跳过不可用项。
  void _moveEdge({required bool toEnd}) {
    // 跳末项从尾部往回找第一个可用项，跳首项从头部往后找。
    final int from = toEnd ? _filtered.length : -1;
    final int step = toEnd ? -1 : 1;
    final int? target = _nextEnabled(from, step);
    if (target == null || target == _activeIndex) return;
    _activeIndex = target;
    notifyListeners();
  }

  /// 处理一次按键事件；返回 true 表示该键已被菜单消费，输入框不应再处理。
  ///
  /// 只在菜单展开时接管导航键：
  /// - 方向键与翻页键跳过不可用项，到头停住而不回绕；
  /// - Tab 前进、Shift+Tab 后退；
  /// - 带 Alt/Ctrl/Cmd 的组合键一律不接管，留给宿主快捷键；
  /// - 输入法正在组字（[composing]）时不接管任何键，否则会打断中文选词。
  bool handleKeyEvent(KeyEvent event, {bool composing = false}) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (!isOpen || composing) return false;
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (keyboard.isAltPressed ||
          keyboard.isControlPressed ||
          keyboard.isMetaPressed) {
        return false;
      }
      dismiss();
      return true;
    }
    if (keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    return _handleNavigationKey(key, backwards: keyboard.isShiftPressed);
  }

  /// 处理一次导航键；返回是否消费。
  ///
  /// 供测试与不依赖修饰键的调用方直接驱动，[handleKeyEvent] 在检查完修饰键
  /// 与组字状态后落到这里。
  bool handleKey(
    LogicalKeyboardKey key, {
    bool composing = false,
    bool backwards = false,
  }) {
    if (!isOpen || composing) return false;
    if (key == LogicalKeyboardKey.escape) {
      dismiss();
      return true;
    }
    return _handleNavigationKey(key, backwards: backwards);
  }

  bool _handleNavigationKey(LogicalKeyboardKey key, {required bool backwards}) {
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveActive(1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveActive(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.tab) {
      _moveActive(backwards ? -1 : 1);
      return true;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _movePage(1);
      return true;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _movePage(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.end) {
      _moveEdge(toEnd: true);
      return true;
    }
    if (key == LogicalKeyboardKey.home) {
      _moveEdge(toEnd: false);
      return true;
    }
    return false;
  }

  /// 清空展开状态；返回是否发生了实际变化。
  bool _close() {
    final bool changed =
        _open || _typing || _filtered.isNotEmpty || _query.isNotEmpty;
    _open = false;
    _typing = false;
    _filtered = const <AssistantSlashCommand>[];
    _activeIndex = 0;
    _query = '';
    return changed;
  }
}
