import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import 'drag_isolation.dart';
import 'tokens.dart';

/// 贴边滚动条：拇指外缘与滚动区外缘重合的统一封装。
///
/// 尺寸全部取自 [AppScrollbar]，与 `NotemarkTheme` 的 `scrollbarTheme` 一致：
/// 拇指宽 [AppScrollbar.thickness]、圆角 [AppScrollbar.radius]、两端留白
/// [AppScrollbar.endMargin]、交叉轴位置 [AppScrollbar.edgeInset]（0，即贴边）。
/// 这些值显式写在组件上，滚动区局部覆盖主题时拇指仍贴外缘。
///
/// 桌面端纵向滚动区的拇指由 Material 自动提供（绑定真实滚动位置，可直接拖动），
/// 本组件在没有 [controller] 时原样返回 child，不再叠加第二条；传入 [controller]
/// 表示该区域需要显式条（横向标签条、文本域、常驻拇指），此时子树里关掉自动条，
/// 只保留这一条，拇指可拖动。
///
/// 内容与外缘的距离由滚动区自身的（或列表行的）内边距给到，至少
/// [AppScrollbar.gap]；多行文本域统一用 [NotemarkTextArea]。
///
/// [thumbVisibility] 为 true 时必须同时提供 [controller]，该控制器要关联到
/// 被包裹的滚动视图；为 false 时滚动条按滚动通知显示并在停止后淡出。
class NotemarkScrollbar extends StatelessWidget {
  const NotemarkScrollbar({
    super.key,
    this.controller,
    this.thumbVisibility = false,
    this.scrollbarOrientation,
    this.notificationPredicate,
    required this.child,
  });

  /// 滚动视图的控制器；为 null 时滚动条只跟随滚动通知绘制。
  final ScrollController? controller;

  /// 是否常驻显示拇指；为 true 时必须提供 [controller]。
  final bool thumbVisibility;

  /// 滚动条方向；为 null 时按滚动轴与书写方向自动取右侧或底部。
  final ScrollbarOrientation? scrollbarOrientation;

  final ScrollNotificationPredicate? notificationPredicate;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final TargetPlatform platform = Theme.of(context).platform;
    final bool desktop =
        platform == TargetPlatform.windows ||
        platform == TargetPlatform.linux ||
        platform == TargetPlatform.macOS;
    // 桌面端 Material 会给每个纵向滚动视图自动加一条绑定真实滚动位置的滚动条，
    // 拇指可以直接拖动；这里没有显式控制器时不再包第二层，避免两条拇指且显式条
    // 无法拖动。传入控制器说明该区域需要显式条（横向标签条、文本域、常驻拇指），
    // 此时在子树里关掉自动条，只留这一条。
    //
    // 滚动条的拇指拖动由框架内部识别器处理、没有对外回调，因此用
    // [NotemarkDragSensor] 判定「按下后移动」进入拖拽会话，让拖动期间不再触发
    // 沿途控件的悬停反馈。
    if (desktop && controller == null) {
      return NotemarkDragSensor(child: child);
    }
    return NotemarkDragSensor(
      child: ScrollConfiguration(
        behavior: const NotemarkManualScrollbarBehavior(),
        child: ScrollbarTheme(
          data: ScrollbarTheme.of(context).copyWith(
            thickness: const WidgetStatePropertyAll<double>(
              AppScrollbar.thickness,
            ),
            radius: AppScrollbar.radius,
            mainAxisMargin: AppScrollbar.endMargin,
            crossAxisMargin: AppScrollbar.edgeInset,
          ),
          child: Scrollbar(
            controller: controller,
            thumbVisibility: thumbVisibility,
            scrollbarOrientation: scrollbarOrientation,
            notificationPredicate: notificationPredicate,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 关闭 Material 自动滚动条的行为，只用于已经显式提供滚动条的子树。
///
/// 桌面端 [MaterialScrollBehavior] 会按平台给每个纵向 `Scrollable` 自动包一层
/// [Scrollbar]；显式滚动条区域用它把自动条关掉，保证同一滚动区只有一条、且这条
/// 由调用方的控制器驱动（可拖动）。滚动物理、过滚动指示等其余行为沿用
/// [MaterialScrollBehavior]。
class NotemarkManualScrollbarBehavior extends MaterialScrollBehavior {
  const NotemarkManualScrollbarBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}

/// 多行文本域：滚动条贴控件外缘，内容右侧留出 [AppScrollbar.gap]。
///
/// 与直接使用 [TextField] 相比：
/// - 外层 [NotemarkScrollbar] 在控件最外缘画拇指，右缘与输入框边框重合；
/// - 关闭 `EditableText` 自带的内部滚动条，只有一条拇指；
/// - 内容内边距的右侧不小于 [AppScrollbar.gap]，文字不会被拇指压住。
///
/// [contentPadding] 省略时按 [decoration] 的内边距取值，仍不足 [gap] 的右侧
/// 余量会补到 [gap]；[decoration] 也没有时用 [gap] 作为左右内边距。
class NotemarkTextArea extends StatefulWidget {
  const NotemarkTextArea({
    super.key,
    this.controller,
    this.scrollController,
    this.focusNode,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.expands = false,
    this.minLines,
    this.maxLines,
    this.keyboardType,
    this.textAlign = TextAlign.start,
    this.textAlignVertical,
    this.style,
    this.decoration,
    this.contentPadding,
    this.rightGap = AppScrollbar.gap,
    this.onChanged,
    this.onSubmitted,
  }) : assert(
         !expands || (minLines == null && maxLines == null),
         'expands 为 true 时 minLines 与 maxLines 必须为空',
       );

  final TextEditingController? controller;

  /// 纵向滚动控制器；省略时由文本域自己创建并随控件释放。
  final ScrollController? scrollController;

  final FocusNode? focusNode;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final bool expands;
  final int? minLines;
  final int? maxLines;
  final TextInputType? keyboardType;
  final TextAlign textAlign;
  final TextAlignVertical? textAlignVertical;
  final TextStyle? style;
  final InputDecoration? decoration;

  /// 覆盖内容内边距；右侧余量不足 [rightGap] 时会补到该值。
  final EdgeInsets? contentPadding;

  /// 内容右侧与控件外缘的最小间距。
  ///
  /// 默认为 [AppScrollbar.gap]，给贴边滚动条留出位置。嵌在已有内边距的容器里
  /// （例如输入胶囊，左右内边距由卡片自己给到）时传 0，避免文字右缘被再压进
  /// 一段空白、与左侧起始线不对称。
  final double rightGap;

  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<NotemarkTextArea> createState() => _NotemarkTextAreaState();
}

class _NotemarkTextAreaState extends State<NotemarkTextArea> {
  ScrollController? _internalScrollController;

  ScrollController get _scrollController =>
      widget.scrollController ?? _internalScrollController!;

  @override
  void initState() {
    super.initState();
    if (widget.scrollController == null) {
      _internalScrollController = ScrollController();
    }
  }

  @override
  void didUpdateWidget(NotemarkTextArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scrollController == null) {
      // 外部控制器切换回内部来源：重新创建一条，保持单一来源。
      _internalScrollController ??= ScrollController();
      return;
    }
    // 外部控制器接管：内部控制器立刻退出，等本帧重建完成后释放。
    final ScrollController? staleInternal = _internalScrollController;
    _internalScrollController = null;
    if (staleInternal != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (Duration _) => staleInternal.dispose(),
      );
    }
  }

  @override
  void dispose() {
    _internalScrollController?.dispose();
    super.dispose();
  }

  /// 内容内边距：右侧至少 [rightGap]。
  EdgeInsets _contentPadding() {
    final EdgeInsets? source =
        widget.contentPadding ?? _asInsets(widget.decoration?.contentPadding);
    final EdgeInsets base =
        source ??
        EdgeInsets.symmetric(
          horizontal: math.max(widget.rightGap, AppSpacing.xs),
          vertical: AppSpacing.md,
        );
    if (base.right >= widget.rightGap) {
      return base;
    }
    return EdgeInsets.fromLTRB(
      base.left,
      base.top,
      widget.rightGap,
      base.bottom,
    );
  }

  static EdgeInsets? _asInsets(EdgeInsetsGeometry? geometry) =>
      geometry is EdgeInsets ? geometry : null;

  @override
  Widget build(BuildContext context) {
    final InputDecoration decoration =
        (widget.decoration ?? const InputDecoration()).copyWith(
          contentPadding: _contentPadding(),
        );
    return NotemarkScrollbar(
      controller: _scrollController,
      child: TextField(
        controller: widget.controller,
        scrollController: _scrollController,
        focusNode: widget.focusNode,
        enabled: widget.enabled,
        readOnly: widget.readOnly,
        autofocus: widget.autofocus,
        expands: widget.expands,
        minLines: widget.minLines,
        maxLines: widget.maxLines,
        keyboardType: widget.keyboardType,
        textAlign: widget.textAlign,
        textAlignVertical: widget.textAlignVertical,
        style: widget.style,
        decoration: decoration,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
      ),
    );
  }
}

/// 惰性列表的总高度来源。
///
/// 宿主逐条上报已完成布局的高度，[estimatedTotalFor] 据此给出整批条目的估算
/// 总高：本批基线冻结时已测的条目按各自的实测值计入，其余条目按冻结的基线均高
/// 计入。基线一经冻结就不再随新增测量变化，因此滚动中新条目陆续被实测不会把
/// 总高一路抬高——总高只在条目增减或基线内条目改高时变化，滚动条拇指长度才
/// 不会随滚动位置持续变化。
class NotemarkExtentLedger {
  NotemarkExtentLedger({this.meanBaseline = false});

  /// 冻结基线时是否用已测值的均值而不是中位数。
  ///
  /// 中位数适合条目高度集中在少数几档、偶尔一两条特别高的场景（消息区），
  /// 能避免单条极值把总高拉高；但当条目高度分成两档（例如正文里长/短块交替）
  /// 时中位数会系统性偏低，按它补齐会让总高一路低估、滚动中逐次变大，滚动条
  /// 拇指反而持续伸缩。编辑器正文的块高度分布更接近后者，用均值估算总高更准。
  final bool meanBaseline;

  final Map<Object, double> _measured = <Object, double>{};

  /// 冻结时已实测的条目：它们的实测值直接计入估算总高。
  ///
  /// 之后才测到的条目不再加入，避免估算总高随滚动位置漂移。
  Set<Object>? _baselined;

  /// 冻结的基线高度：不在 [_baselined] 里的条目按该高度计入估算总高。
  ///
  /// 取冻结时已测值的**中位数**而不是均值：一批条目里只要有一条特别高（展开
  /// 的分析块、整页图片），均值就被拉高，未测条目按它补齐会让整批总高远超真实
  /// 内容，滚到底时尾部留下一大片空白。中位数对单条极值不敏感，又与滚动位置
  /// 无关（冻结后不再变化），估算总高才能在整个滚动过程中保持恒定。
  double _baselineExtent = 0;

  /// 冻结基线需要的最少实测条目数。
  ///
  /// 样本太少时均值不足以代表整批条目，偏差会被整批未测条目放大，因此先累积到
  /// 该数量再冻结。
  static const int baselineSamples = 24;

  double? extentOf(Object key) => _measured[key];

  /// 已测量条目的平均高度；尚无测量时返回 0。
  ///
  /// 仅供需要按条目顺序逐条累加定位的场景（如滚动锚点）使用。
  double get averageMeasuredExtent {
    if (_measured.isEmpty) return 0;
    double sum = 0;
    for (final double value in _measured.values) {
      sum += value;
    }
    return sum / _measured.length;
  }

  /// 未参与基线的条目的估算高度；基线未冻结时为 null。
  double? get baselineExtent => _baselined == null ? null : _baselineExtent;

  /// 单条条目的估算高度，口径与 [estimatedTotalFor] 一致；无实测且基线未冻结
  /// 时为 null。
  double? baselineExtentFor(Object key) {
    final Set<Object>? baselined = _baselined;
    if (baselined == null) return _measured[key];
    return baselined.contains(key)
        ? _measured[key] ?? _baselineExtent
        : _baselineExtent;
  }

  /// 记录一条已完成布局的高度；返回是否发生了变化。
  ///
  /// 本批实测条目累积到 [baselineSamples] 条时冻结基线，此后新测到的条目只
  /// 记录自身高度，不再参与估算总高。
  bool record(Object key, double extent) {
    if (extent <= 0) return false;
    if (_measured[key] == extent) return false;
    _measured[key] = extent;
    if (_baselined == null && _measured.length >= baselineSamples) {
      _baselined = Set<Object>.of(_measured.keys);
      _baselineExtent = meanBaseline
          ? _meanMeasuredExtent
          : _medianMeasuredExtent;
    }
    return true;
  }

  /// 丢弃全部实测值与基线，回到未测量状态。
  ///
  /// 宿主换了另一批条目时使用：条目键可能跨屏重复，残留值会把总高按上一批
  /// 的高度算。
  void clear() {
    _measured.clear();
    _baselined = null;
    _baselineExtent = 0;
  }

  /// 给定条目的键顺序，累加已实测条目的高度；未测条目不计入。
  ///
  /// 这是不含任何估算的精确和，供需要「只认实测值」的口径使用；喂给惰性列表
  /// 的整批总高用 [estimatedTotalFor]。
  double totalFor(List<Object> keys) {
    if (keys.isEmpty) return 0;
    double total = 0;
    for (final Object key in keys) {
      final double? extent = _measured[key];
      if (extent == null) continue;
      total += extent;
    }
    return total;
  }

  /// 整批条目的估算总高：基线内条目按实测值，其余按冻结的基线高度。
  ///
  /// 总高必须覆盖整批条目而不是只覆盖已测部分，否则惰性列表的滚动范围只能跟着
  /// 「已构建到哪」一起长大：每滚一屏总高就抬高一段，滚动条拇指随之变短。按
  /// 冻结基线补齐后，估算总高只随条目数变化，与滚动到了哪里无关，整段滚动中
  /// 保持恒定；估算偏低时由真实布局兜底，不会出现滚不到底的留白。
  ///
  /// 基线由 [record] 在本批累积到 [baselineSamples] 条实测值时冻结（取已测值的
  /// 中位数）；此前没有可用样本，退回 [totalFor] 的实测累加（此时条目少、很快
  /// 全部实测）。
  double estimatedTotalFor(List<Object> keys) {
    if (keys.isEmpty) return 0;
    final Set<Object>? baselined = _baselined;
    if (baselined == null) return totalFor(keys);
    double total = 0;
    for (final Object key in keys) {
      total += baselined.contains(key)
          ? _measured[key] ?? _baselineExtent
          : _baselineExtent;
    }
    return total;
  }

  /// 已测值的中位数：冻结基线用它，单条超高条目不会把整批估算拉高。
  double get _medianMeasuredExtent {
    if (_measured.isEmpty) return 0;
    final List<double> values = _measured.values.toList()..sort();
    final int middle = values.length ~/ 2;
    if (values.length.isOdd) return values[middle];
    return (values[middle - 1] + values[middle]) / 2;
  }

  /// 已测值的均值：条目高度分两档时比中位数更接近整批总高。
  double get _meanMeasuredExtent {
    if (_measured.isEmpty) return 0;
    double sum = 0;
    for (final double value in _measured.values) {
      sum += value;
    }
    return sum / _measured.length;
  }
}

/// 已知内容总高度的惰性列表 delegate。
///
/// `ListView.builder` 的默认 delegate 不提供总高度，滚动时 [RenderSliverList]
/// 只能拿「当前已构建子项的平均高度 × 剩余条数」外推 `maxScrollExtent`
/// （见 `SliverMultiBoxAdaptorElement._extrapolateMaxScrollOffset`）。子项高度
/// 不等时，这个估算值会随已构建集合不断变化，滚动条拇指长度因此在滚动过程中
/// 反复突变，看起来像内容在反复加载。
///
/// 宿主能给出全部条目的精确总高度（例如按已测高度累加）时，用本 delegate
/// 直接返回该值，滚动条长度在整段滚动中保持恒定；子项仍按需构建，惰性加载不变。
class NotemarkMeasuredExtentChildDelegate extends SliverChildBuilderDelegate {
  NotemarkMeasuredExtentChildDelegate(
    super.builder, {
    required super.childCount,
    required this.totalExtent,
    super.findChildIndexCallback,
  });

  /// 全部条目的总高度（主轴方向）。用它代替框架的均值外推。
  ///
  /// 尚无实测值（小于等于 0）时返回 null，回落框架原本的估算：此前还未测到
  /// 任何条目，没有可靠依据，硬填一个小值只会让滚动范围缩水。
  final double totalExtent;

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    if (totalExtent <= 0) return null;
    // 必须覆盖已构建部分的真实底部：框架在 performLayout 里有
    // `estimate >= endScrollOffset - childScrollOffset(firstChild)` 断言，
    // 台账低于实际布局底部时直接抛错。抬高不影响稳定性：真正把
    // scrollExtent 固定成台账值的是 [NotemarkStableExtentRenderSliver]。
    return totalExtent > trailingScrollOffset
        ? totalExtent
        : trailingScrollOffset;
  }
}

/// 内容总高固定的惰性列表 sliver。
///
/// [NotemarkMeasuredExtentChildDelegate] 只影响 [RenderSliverList.performLayout]
/// 的「未到达末尾」分支：一旦布局到最后一个子项，`reachedEnd=true` 会改用真实
/// 布局底部 `endScrollOffset` 作为 `scrollExtent`。这两个值之间的硬跳会直接反映
/// 到 Scrollbar 的拇指长度，表现为滚动中拇指一闪一闪。
///
/// 本 sliver 在父类完成布局后把 `scrollExtent`/`maxPaintExtent` 固定为宿主给出的
/// 总高，只有尚未测到任何条目（[totalExtent] <= 0）时才回落到框架计算。子项仍由
/// 父类按需布局，惰性加载与滚动位置修正保持不变。
class NotemarkStableExtentSliver extends SliverMultiBoxAdaptorWidget {
  const NotemarkStableExtentSliver({
    super.key,
    required super.delegate,
    required this.totalExtent,
  });

  /// 全部条目的稳定总高；尚无实测值时传 0 回落到框架默认。
  final double totalExtent;

  @override
  RenderSliverList createRenderObject(BuildContext context) {
    final SliverMultiBoxAdaptorElement element =
        context as SliverMultiBoxAdaptorElement;
    return NotemarkStableExtentRenderSliver(
      childManager: element,
      initialExtent: totalExtent,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    NotemarkStableExtentRenderSliver renderObject,
  ) {
    renderObject.totalExtent = totalExtent;
  }
}

/// [NotemarkStableExtentSliver] 的渲染对象：布局后固定 scrollExtent。
class NotemarkStableExtentRenderSliver extends RenderSliverList {
  NotemarkStableExtentRenderSliver({
    required super.childManager,
    required double initialExtent,
  }) : _totalExtent = initialExtent;

  double _totalExtent;

  /// 宿主给出的稳定总高；变化时重新布局并重算 scrollExtent。
  double get totalExtent => _totalExtent;

  set totalExtent(double value) {
    if (_totalExtent == value) return;
    _totalExtent = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    final SliverGeometry? current = geometry;
    if (totalExtent <= 0 || current == null || current.scrollExtent <= 0) {
      return;
    }
    // 已布局到最后一条子项时，框架给出的 scrollExtent 就是真实内容底部，直接采用。
    // 台账总高是「已测高度 + 未测条目按基线补齐」的估算，含图片/表格等高块时
    // 基线偏高，估出来的总高会超过真实内容；若此时仍取 max(台账, 真实)，滚动范围
    // 就被撑到内容之外，滚到底后尾部留出一大片可继续拖动的空白。到末尾以真实
    // 底部收口，滚到底即停在最后一行。
    //
    // 尚未布局到末尾时仍以台账总高为准，滚动中拇指长度保持稳定；真实布局底部
    // 超过估算时抬高到真实值，避免滚动范围短于已加载内容。
    final bool reachedEnd = _reachedEnd();
    final double stable = reachedEnd
        ? current.scrollExtent
        : math.max(totalExtent, current.scrollExtent);
    if (stable == current.scrollExtent && stable == current.maxPaintExtent) {
      return;
    }
    geometry = current.copyWith(
      scrollExtent: stable,
      maxPaintExtent: reachedEnd
          ? stable
          : math.max(current.maxPaintExtent, stable),
    );
  }

  /// 最后一条子项是否已经布局出来（到达真实末尾）。
  ///
  /// 用「已布局的最后一条是不是最后一条子项」判断，而不是统计从头开始的连续
  /// 子项数量：滚动到中后段时开头的子项已被回收，统计数量会误判成未到末尾。
  bool _reachedEnd() {
    final int? total = childManager.estimatedChildCount;
    final RenderBox? last = lastChild;
    if (total == null || last == null) return false;
    final Object? parentData = last.parentData;
    return parentData is SliverMultiBoxAdaptorParentData &&
        parentData.index == total - 1;
  }
}
