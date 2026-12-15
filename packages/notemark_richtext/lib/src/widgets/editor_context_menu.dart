part of 'notemark_rich_text_editor.dart';

/// 菜单条目的三种形态：可点项、分组标题、分隔线。
enum _EditorMenuKind { item, section, divider }

/// 编辑器右键菜单的一个条目。
///
/// 菜单完全自建而不走 [showMenu]：框架的弹出菜单只有扁平列表，承载不了
/// 「文字格式 / 段落 / 插入」这类子菜单，也没有快捷键列与勾选列，而这些正是
/// 把工具栏功能搬进右键之后必须有的表达。
class _EditorMenuEntry {
  const _EditorMenuEntry.item({
    required this.value,
    required this.label,
    this.icon,
    this.shortcut,
    this.enabled = true,
    this.checked = false,
    this.danger = false,
    this.children,
  }) : kind = _EditorMenuKind.item,
       section = '';

  const _EditorMenuEntry.section(this.section)
    : kind = _EditorMenuKind.section,
      value = null,
      label = '',
      icon = null,
      shortcut = null,
      enabled = false,
      checked = false,
      danger = false,
      children = null;

  const _EditorMenuEntry.divider()
    : kind = _EditorMenuKind.divider,
      section = '',
      value = null,
      label = '',
      icon = null,
      shortcut = null,
      enabled = false,
      checked = false,
      danger = false,
      children = null;

  final _EditorMenuKind kind;

  /// 分组标题文字。
  final String section;

  /// 选中后回传给调用方的标识。
  final String? value;

  /// 条目名称。
  final String label;

  /// Lucide 图标名；可为空。
  final String? icon;

  /// 快捷键提示；只写真正实现了的组合，不写不存在的承诺。
  final String? shortcut;

  final bool enabled;

  /// 当前生效：显示勾选。
  final bool checked;

  /// 破坏性动作：文字用错误色。
  final bool danger;

  /// 子菜单；非空时本条目只负责展开，不直接回传。
  final List<_EditorMenuEntry>? children;

  bool get hasChildren => children != null && children!.isNotEmpty;
}

/// 菜单行高与外边距。行高固定，菜单总高才能在展开前算准并做边缘翻转。
const double _menuItemHeight = 30;
const double _menuSectionHeight = 26;
const double _menuDividerHeight = 9;
const double _menuPadding = 6;
const double _menuEdgeGap = 8;

/// 子菜单相对父菜单的横向间距。
const double _menuChildGap = 2;

/// 展开子菜单前的悬停等待：鼠标横向扫过父菜单时不会连着弹出一串子菜单。
const Duration _menuOpenDelay = Duration(milliseconds: 120);

/// 收起子菜单前的等待：鼠标从父项移到子菜单时不会把它提前关掉。
const Duration _menuCloseDelay = Duration(milliseconds: 180);

/// 菜单最多嵌套的层数：再深就不是右键菜单了。
const int _menuMaxDepth = 3;

/// 菜单面板外圈描边的宽度：尺寸估算必须把它算进去，否则内容会被紧约束挤掉
/// 最后一个像素并报溢出。
const double _menuBorderWidth = 1;

/// 按条目清单估算菜单高度。行高都是常量，估算值与实际渲染一致。
double _menuHeight(List<_EditorMenuEntry> entries) {
  double height = _menuPadding * 2 + _menuBorderWidth * 2;
  for (final _EditorMenuEntry entry in entries) {
    height += switch (entry.kind) {
      _EditorMenuKind.item => _menuItemHeight,
      _EditorMenuKind.section => _menuSectionHeight,
      _EditorMenuKind.divider => _menuDividerHeight,
    };
  }
  return height;
}

/// 菜单面板的外框尺寸：内容宽高加上两侧描边。
Size _menuSize(List<_EditorMenuEntry> entries, double contentWidth) =>
    Size(contentWidth + _menuBorderWidth * 2, _menuHeight(entries));

/// 一层已打开的菜单。
typedef _EditorMenuLayer = ({
  List<_EditorMenuEntry> entries,
  OverlayEntry entry,
  int parentIndex,
});

/// 一次右键菜单会话：根菜单、已展开的子菜单链、键盘导航与结果。
///
/// 菜单不请求焦点：正文输入框的焦点在整个过程中不动，右键仍然只是「定菜单
/// 的位置」。键盘导航因此不能靠 [Focus] 节点，改用 [HardwareKeyboard] 的全局
/// 回调，在菜单打开期间消费方向键、回车与 Esc，其余按键照原样放行。
class _EditorMenuSession {
  _EditorMenuSession({
    required this.owner,
    required this.overlay,
    required this.overlayBox,
    required this.entries,
    required Offset anchor,
  }) : _rootAnchor = anchor;

  final BuildContext owner;
  final OverlayState overlay;
  final RenderBox overlayBox;
  final List<_EditorMenuEntry> entries;

  /// 根菜单锚点（Overlay 局部坐标）。
  final Offset _rootAnchor;

  final Completer<String?> _result = Completer<String?>();

  final List<_EditorMenuLayer> _stack = <_EditorMenuLayer>[];

  /// 每层的高亮下标；-1 表示没有高亮项。
  final List<ValueNotifier<int>> _highlights = <ValueNotifier<int>>[];

  /// 每层条目在屏幕上的渲染对象，供子菜单定位。
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};

  final List<Timer> _timers = <Timer>[];

  /// 每个待触发计时器属于哪一项（「层:下标」）；按项作废时才不会误伤同层其他父项。
  final Map<Timer, String> _timerOwners = <Timer, String>{};
  bool _closed = false;

  /// 根菜单宽度；子菜单略窄。
  static const double rootWidth = 236;
  static const double childWidth = 216;

  /// 当前存活的菜单会话。
  ///
  /// 同一时刻只会有一个菜单：面板铺了全屏点击层，点开第二个会先关掉第一个。
  static _EditorMenuSession? _active;

  /// 关掉当前打开的菜单（不返回选中值）；没有打开的菜单时什么都不做。
  static void dismissActive() => _active?.close();

  static void dismissFor(BuildContext owner) {
    if (identical(_active?.owner, owner)) dismissActive();
  }

  /// 打开菜单并等待用户选择；关闭时返回选中的 value，未选择返回 null。
  static Future<String?> show(
    BuildContext context,
    Offset globalPosition,
    List<_EditorMenuEntry> entries,
  ) {
    final OverlayState? overlay = Overlay.maybeOf(context);
    final RenderBox? box = overlay?.context.findRenderObject() as RenderBox?;
    if (overlay == null || box == null || !box.attached) {
      return Future<String?>.value();
    }
    dismissActive();
    final _EditorMenuSession session = _EditorMenuSession(
      owner: context,
      overlay: overlay,
      overlayBox: box,
      entries: entries,
      anchor: box.globalToLocal(globalPosition),
    );
    session._openRoot();
    return session._result.future;
  }

  bool get isClosed => _closed;

  /// 当前所在层数（根为 0）。
  int get _depth => _stack.length - 1;

  static String _itemKeyName(int depth, int index) => '$depth:$index';

  void _openRoot() {
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext context) => _buildLayer(0),
    );
    _stack.add((entries: entries, entry: entry, parentIndex: -1));
    _highlights.add(ValueNotifier<int>(-1));
    overlay.insert(entry);
    HardwareKeyboard.instance.addHandler(_handleKey);
    _EditorMenuSession._active = this;
  }

  /// [depth] 层的第 [index] 项当前是否已经展开了子菜单。
  bool _hasChildOf(int depth, int index) =>
      _stack.length > depth + 1 && _stack[depth + 1].parentIndex == index;

  /// [depth] 这一层是从上一层的哪一项展开的；根层返回 -1。
  int _parentIndexOf(int depth) =>
      depth > 0 && depth < _stack.length ? _stack[depth].parentIndex : -1;

  /// 从 [parentDepth] 层的第 [parentIndex] 项展开子菜单。
  ///
  /// 同一项已经展开时直接返回，不拆也不重建浮层：拆了再插会在屏幕上留下一帧
  /// 消失一帧出现，肉眼看就是子菜单闪一下。
  void _openChild(
    int parentDepth,
    int parentIndex,
    List<_EditorMenuEntry> children,
  ) {
    if (_closed || _stack.length > _menuMaxDepth) return;
    // 已经展开的就是这一项：什么都不做。必须放在 _closeFrom 之前判断，
    // 否则重复进入会把刚建好的子菜单拆掉重建。
    if (_hasChildOf(parentDepth, parentIndex)) return;
    _closeFrom(parentDepth);
    final int depth = parentDepth + 1;
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext context) => _buildLayer(depth),
    );
    _stack.add((entries: children, entry: entry, parentIndex: parentIndex));
    _highlights.add(ValueNotifier<int>(-1));
    overlay.insert(entry);
  }

  /// 收起比 [depth] 更深的所有层。
  void _closeFrom(int depth) {
    while (_stack.length - 1 > depth) {
      final _EditorMenuLayer top = _stack.removeLast();
      final ValueNotifier<int> highlight = _highlights.removeLast();
      highlight.dispose();
      top.entry.remove();
    }
  }

  /// 关闭整份菜单。[value] 非空表示用户选中了一项。
  void close([String? value]) {
    if (_closed) return;
    _closed = true;
    if (identical(_EditorMenuSession._active, this)) {
      _EditorMenuSession._active = null;
    }
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _cancelTimers();
    _timerOwners.clear();
    for (final _EditorMenuLayer layer in _stack.reversed) {
      layer.entry.remove();
    }
    _stack.clear();
    for (final ValueNotifier<int> highlight in _highlights) {
      highlight.dispose();
    }
    _highlights.clear();
    if (!_result.isCompleted) _result.complete(value);
  }

  void _select(_EditorMenuEntry entry) {
    if (!entry.enabled || entry.hasChildren) return;
    close(entry.value);
  }

  /// 当前层的可点下标序列：只含启用且没有子菜单的项。
  List<int> _enabledIndexes(int depth) => <int>[
    for (int i = 0; i < _stack[depth].entries.length; i++)
      if (_stack[depth].entries[i].kind == _EditorMenuKind.item &&
          _stack[depth].entries[i].enabled &&
          !_stack[depth].entries[i].hasChildren)
        i,
  ];

  void _moveHighlight(int delta) {
    if (_stack.isEmpty) return;
    final int depth = _depth;
    final List<int> options = _enabledIndexes(depth);
    final ValueNotifier<int> highlight = _highlights[depth];
    if (options.isEmpty) {
      highlight.value = -1;
      return;
    }
    final int current = options.indexOf(highlight.value);
    final int next = current < 0
        ? (delta > 0 ? 0 : options.length - 1)
        : (current + delta) % options.length;
    highlight.value = options[next];
  }

  void _activateHighlighted() {
    final int depth = _depth;
    final int index = _highlights[depth].value;
    if (index < 0 || index >= _stack[depth].entries.length) return;
    final _EditorMenuEntry entry = _stack[depth].entries[index];
    if (entry.hasChildren) {
      _openChild(depth, index, entry.children!);
      return;
    }
    _select(entry);
  }

  bool _handleKey(KeyEvent event) {
    if (_closed || event is! KeyDownEvent) return false;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      close();
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      final int index = _highlights[_depth].value;
      if (index >= 0 && _stack[_depth].entries[index].hasChildren) {
        _openChild(_depth, index, _stack[_depth].entries[index].children!);
        return true;
      }
      return false;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_stack.length > 1) {
        _closeFrom(_stack.length - 2);
        return true;
      }
      return false;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _activateHighlighted();
      return true;
    }
    return false;
  }

  void _schedule(Timer timer) {
    _timers.add(timer);
  }

  void _cancelTimers() {
    for (final Timer timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    _timerOwners.clear();
  }

  /// 只作废「某一项」的展开/收起计时器。
  ///
  /// 必须按项而不是按层：鼠标从 A 项移到同层的 B 项时，A 的 exit 与 B 的 enter
  /// 都会触发，顺序不固定。按层作废时，exit(A) 会把 enter(B) 刚排的展开计时器
  /// 一起清掉，子菜单就永远等不到触发——表现就是 hover 不展开、非要点一下。
  void _cancelTimerOf(int depth, int index) {
    final String slot = '$depth:$index';
    _timers.removeWhere((Timer timer) {
      if (_timerOwners[timer] == slot) {
        timer.cancel();
        return true;
      }
      return false;
    });
  }

  /// 记下计时器属于哪一项，供 [_cancelTimerOf] 按项作废。
  void _scheduleFor(int depth, int index, Timer timer) {
    _timerOwners[timer] = '$depth:$index';
    _schedule(timer);
  }

  /// 子菜单锚点：父项右上角；右侧放不下时改放到父菜单左侧。
  Offset _childAnchor(int parentDepth, int parentIndex) {
    final GlobalKey? key = _itemKeys[_itemKeyName(parentDepth, parentIndex)];
    final RenderBox? item =
        key?.currentContext?.findRenderObject() as RenderBox?;
    if (item == null || !item.attached || !item.hasSize) {
      return _rootAnchor;
    }
    final Offset topRight = overlayBox.globalToLocal(
      item.localToGlobal(Offset(item.size.width, 0)),
    );
    if (topRight.dx + childWidth + _menuBorderWidth * 2 + _menuEdgeGap <=
        overlayBox.size.width) {
      return Offset(topRight.dx + _menuChildGap, topRight.dy);
    }
    final Offset topLeft = overlayBox.globalToLocal(
      item.localToGlobal(Offset.zero),
    );
    return Offset(
      topLeft.dx - childWidth - _menuBorderWidth * 2 - _menuChildGap,
      topLeft.dy,
    );
  }

  Widget _buildLayer(int depth) {
    if (_closed || depth >= _stack.length) {
      return const SizedBox.shrink();
    }
    final _EditorMenuLayer layer = _stack[depth];
    final double contentWidth = depth == 0 ? rootWidth : childWidth;
    final Offset anchor = depth == 0
        ? _rootAnchor
        : _childAnchor(depth - 1, layer.parentIndex);
    return Stack(
      children: <Widget>[
        // 只有根层铺点击层：子层再铺一层会把父菜单整层盖住，父项既收不到悬停
        // 也点不到，子菜单一开父菜单就成了死的——表现就是二级菜单闪一下又消失。
        if (depth == 0)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: close,
              child: const SizedBox.expand(),
            ),
          ),
        CustomSingleChildLayout(
          delegate: _EditorMenuLayout(
            anchor: anchor,
            childSize: _menuSize(layer.entries, contentWidth),
          ),
          // 指针离开这一层时清掉悬停高亮：高亮只表示「指针此刻在这一项上」，
          // 不是菜单自己的选中态。子菜单在侧边展开时，父层的高亮同样归零。
          child: MouseRegion(
            onExit: (_) => clearHighlight(depth),
            child: _EditorMenuSurface(
              key: ValueKey<String>('editor-menu-layer-$depth'),
              session: this,
              depth: depth,
              entries: layer.entries,
              width: contentWidth,
            ),
          ),
        ),
      ],
    );
  }

  GlobalKey keyFor(int depth, int index) =>
      _itemKeys.putIfAbsent(_itemKeyName(depth, index), () => GlobalKey());

  ValueNotifier<int> highlightOf(int depth) =>
      _highlights[depth < _highlights.length ? depth : 0];

  /// 清掉某一层的悬停高亮。
  ///
  /// 高亮由指针位置驱动，不是「上次经过的项」留下的痕迹：指针离开这一层
  /// （或离开菜单项）后必须归零，否则菜单关闭、子菜单展开后父项仍亮着，
  /// 看起来像同时有多个项处于选中态。
  void clearHighlight(int depth) {
    if (_closed || depth < 0 || depth >= _highlights.length) return;
    if (_highlights[depth].value != -1) {
      _highlights[depth].value = -1;
    }
  }

  /// 只清掉这一层里仍停留在 [index] 上的高亮。
  ///
  /// 同一帧里先进入 B、再离开 A 时，离开回调不能把 B 的高亮一起抹掉，
  /// 因此按当前值比较，而不是无条件归零。
  void clearHighlightOf(int depth, int index) {
    if (_closed || depth < 0 || depth >= _highlights.length) return;
    if (_highlights[depth].value == index) {
      _highlights[depth].value = -1;
    }
  }
}

/// 菜单浮层的定位：默认以锚点为左上角展开，贴近右缘或下缘时向内翻转。
class _EditorMenuLayout extends SingleChildLayoutDelegate {
  const _EditorMenuLayout({required this.anchor, required this.childSize});

  final Offset anchor;
  final Size childSize;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(childSize);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double x = anchor.dx;
    double y = anchor.dy;
    if (x + childSize.width > size.width - _menuEdgeGap) {
      x = size.width - _menuEdgeGap - childSize.width;
    }
    if (y + childSize.height > size.height - _menuEdgeGap) {
      y = size.height - _menuEdgeGap - childSize.height;
    }
    return Offset(
      x.clamp(
        _menuEdgeGap,
        math.max(_menuEdgeGap, size.width - childSize.width - _menuEdgeGap),
      ),
      y.clamp(
        _menuEdgeGap,
        math.max(_menuEdgeGap, size.height - childSize.height - _menuEdgeGap),
      ),
    );
  }

  @override
  bool shouldRelayout(covariant _EditorMenuLayout oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.childSize != childSize;
}

/// 一层面板的实体：分组标题、分隔线、可点项与子菜单入口。
class _EditorMenuSurface extends StatelessWidget {
  const _EditorMenuSurface({
    super.key,
    required this.session,
    required this.depth,
    required this.entries,
    required this.width,
  });

  final _EditorMenuSession session;
  final int depth;
  final List<_EditorMenuEntry> entries;
  final double width;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: theme.colorScheme.outlineVariant),
          boxShadow: AppElevation.popover,
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: _menuPadding),
          child: ValueListenableBuilder<int>(
            valueListenable: session.highlightOf(depth),
            builder: (BuildContext context, int highlighted, Widget? child) =>
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (int index = 0; index < entries.length; index++)
                      _buildEntry(
                        context,
                        theme,
                        entries[index],
                        index,
                        highlighted == index,
                      ),
                  ],
                ),
          ),
        ),
      ),
    );
  }

  Widget _buildEntry(
    BuildContext context,
    ThemeData theme,
    _EditorMenuEntry entry,
    int index,
    bool highlighted,
  ) {
    switch (entry.kind) {
      case _EditorMenuKind.section:
        return SizedBox(
          height: _menuSectionHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                entry.section,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      case _EditorMenuKind.divider:
        return SizedBox(
          height: _menuDividerHeight,
          child: Center(
            child: Container(
              height: 1,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: theme.colorScheme.outlineVariant,
            ),
          ),
        );
      case _EditorMenuKind.item:
        break;
    }

    final Color foreground = !entry.enabled
        ? theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.45)
        : entry.danger
        ? theme.colorScheme.error
        : theme.colorScheme.onSurface;
    final Widget row = Row(
      children: <Widget>[
        SizedBox(
          width: 18,
          child: entry.checked
              ? Icon(
                  Icons.check,
                  size: 14,
                  color: entry.enabled ? theme.colorScheme.primary : foreground,
                )
              : entry.icon == null
              ? null
              : LucideIcon(entry.icon!, size: 15, color: foreground),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            entry.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
          ),
        ),
        if (entry.hasChildren)
          LucideIcon('chevron-right', size: 14, color: foreground)
        else if (entry.shortcut != null)
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Text(
              entry.shortcut!,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: entry.enabled ? 0.8 : 0.4,
                ),
              ),
            ),
          ),
      ],
    );

    return SizedBox(
      key: session.keyFor(depth, index),
      height: _menuItemHeight,
      child: MouseRegion(
        onEnter: (_) {
          session.highlightOf(depth).value = index;
          // 只作废本项自己的计时器：鼠标从同层另一项移过来时，那一项的 exit
          // 已经排了收起，不能连带把本项刚排的展开清掉。
          session._cancelTimerOf(depth, index);
          if (depth > 0) {
            // 本项在子菜单里：父层挂着的收起计时器必须作废，否则它到点会把
            // 鼠标正停着的子菜单关掉。父项下标就是上一层的 parentIndex。
            session._cancelTimerOf(depth - 1, session._parentIndexOf(depth));
          }
          if (!entry.hasChildren || !entry.enabled) return;
          session._scheduleFor(
            depth,
            index,
            Timer(_menuOpenDelay, () {
              if (!session.isClosed) {
                session._openChild(depth, index, entry.children!);
              }
            }),
          );
        },
        onExit: (_) {
          // 悬停高亮只属于指针停留的这一项：指针一离开就取消，菜单里不会
          // 留下一个「亮着但没被指着」的项。
          session.clearHighlightOf(depth, index);
          if (!entry.hasChildren) return;
          // 已经展开到子菜单时不再排收起计时器：鼠标离开父项进子菜单是正常
          // 路径。这里排一个收起再被撤销，与渲染帧交错时就会闪一下。
          if (session._hasChildOf(depth, index)) return;
          session._cancelTimerOf(depth, index);
          session._scheduleFor(
            depth,
            index,
            Timer(_menuCloseDelay, () {
              if (!session.isClosed) session._closeFrom(depth);
            }),
          );
        },
        child: InkWell(
          // 菜单不抢正文焦点：点菜单项之后光标仍在原来的位置闪烁。
          canRequestFocus: false,
          focusColor: Colors.transparent,
          hoverColor: Colors.transparent,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          onTap: entry.enabled
              ? () => entry.hasChildren
                    ? session._openChild(depth, index, entry.children!)
                    : session._select(entry)
              : null,
          child: Container(
            color: highlighted && entry.enabled
                ? AppSelectionStyle.hoverBackground(context)
                : Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: row,
          ),
        ),
      ),
    );
  }
}

/// 工具栏下拉的点击触发器：点击展开，再点或点菜单外收起。
///
/// 菜单本体由 [_EditorMenuSession] 提供：工具栏四个下拉与右键菜单共用同一套条目
/// 渲染、键盘导航与定位翻转，交互不再各写一套。
class _ToolbarHoverMenu extends StatefulWidget {
  const _ToolbarHoverMenu({
    required this.anchorKey,
    required this.tooltip,
    required this.icon,
    required this.entries,
    required this.onOpen,
    this.active = false,
  });

  final GlobalKey anchorKey;
  final String tooltip;
  final String icon;
  final List<_EditorMenuEntry> entries;
  final bool active;

  /// 真正展开菜单：交给宿主算锚点并等待结果。
  final Future<void> Function(GlobalKey anchorKey) onOpen;

  @override
  State<_ToolbarHoverMenu> createState() => _ToolbarHoverMenuState();
}

class _ToolbarHoverMenuState extends State<_ToolbarHoverMenu> {
  /// 当前下拉是否已展开。
  bool _open = false;

  /// 指针是否停在按钮上。只用于视觉反馈，悬停不展开面板。
  bool _hovered = false;

  Future<void> _show() async {
    if (!mounted || _open) return;
    _open = true;
    setState(() {});
    await widget.onOpen(widget.anchorKey);
    if (!mounted) return;
    _open = false;
    setState(() {});
  }

  void _hide() {
    if (!_open) return;
    _open = false;
    // 必须把菜单会话一起关掉：面板是 Overlay 里的独立浮层，只复位本地标志
    // 会让面板一直挂在屏幕上。
    _EditorMenuSession.dismissActive();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool highlighted = widget.active || _open;
    // 与普通 IconButton 保持一致的悬停反馈：选中/展开用主色浅底，纯悬停
    // 只铺一层 onSurface 浅灰。悬停不展开面板，只提示「这里可点」。
    final Color background = highlighted
        ? scheme.primary.withValues(alpha: 0.12)
        : _hovered
        ? scheme.onSurface.withValues(alpha: 0.06)
        : Colors.transparent;
    return Tooltip(
      message: widget.tooltip,
      triggerMode: TooltipTriggerMode.manual,
      child: NotemarkHoverRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          key: widget.anchorKey,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_open) {
              _hide();
            } else {
              unawaited(_show());
            }
          },
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppDuration.fast),
            curve: AppDuration.easeStandard,
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Center(
              child: LucideIcon(
                widget.icon,
                size: 17,
                color: highlighted ? scheme.primary : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
