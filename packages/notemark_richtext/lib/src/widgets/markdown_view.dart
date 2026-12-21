import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../codecs/markdown_codec.dart';
import '../core/model/block_node.dart';
import '../core/model/block_type.dart';
import '../core/model/inline_node.dart';
import '../core/model/list_numbering.dart';
import '../core/model/rich_text_document.dart';
import '../core/model/table_model.dart';
import '../mermaid/widgets/mermaid_diagram.dart';
import 'image_source.dart';
import 'inline_code_style.dart';
import 'inline_tokens.dart';
import 'link_hover_popup.dart';
import 'table_layout.dart';

/// 链接片段语义标识前缀：命中时从 [TextSpan.semanticsIdentifier] 还原目标。
///
/// 只读渲染的链接是文本流内的 [TextSpan]，没有独立渲染对象；用语义标识携带
/// 目标地址，悬停命中时不必反推样式或闭包。
const String _linkIdPrefix = 'notemark-link://';

/// 只读渲染 Markdown 文本。
///
/// 用于对话等场景展示模型输出：解析复用 [MarkdownCodec]，绘制为纯展示组件，
/// 不创建编辑控制器、不接管焦点。空文本渲染为占位符。
///
/// 解析结果按文本内容缓存：流式输出时文本不断增长，只有内容变化才重新解析；
/// 未闭合的尾部（如正在输出的代码围栏）按纯文本增量渲染，避免整段重排闪烁。
class NotemarkMarkdownView extends StatefulWidget {
  const NotemarkMarkdownView({
    super.key,
    required this.markdown,
    this.baseStyle,
    this.selectable = true,
    this.placeholder = '…',
    this.maxImageHeight = 1200,
    this.onOpenLink,
    this.onOpenFile,
    this.fileTargetResolver,
    this.imageSourceResolver,
    this.headingKeyFor,
    this.ownSelectionArea = true,
  });

  final String markdown;

  /// 正文基准样式；为空时使用主题 `bodyMedium`。
  final TextStyle? baseStyle;

  /// 是否允许选中复制文本。
  final bool selectable;

  /// [markdown] 为空时显示的占位文本。
  final String placeholder;

  /// 图片最大高度，避免超高图片撑破气泡。
  final double maxImageHeight;

  /// 打开网址：为空时网址标记只展示、不可点击。
  final void Function(Uri uri)? onOpenLink;

  /// 打开文件路径：为空时文件标记只展示、不可点击。
  final void Function(String path)? onOpenFile;

  /// 把路径解析成绝对路径；返回 null 表示宿主找不到该文件。
  ///
  /// 渲染层据此决定是否标成可点击文件：语法像路径但解析不到的内容退回
  /// 行内代码，避免把正则片段、HTTP 接口路径误标成可打开的文件。
  final String? Function(String path)? fileTargetResolver;

  /// 把图片块来源解析成实际可加载的来源（例如相对路径转为绝对路径）。
  ///
  /// 为空时图片块直接用块里的来源，行为与普通对话正文一致。
  final String Function(String source)? imageSourceResolver;

  /// 给标题块取一个 [GlobalKey]，让宿主能把 `#锚点` 链接滚到对应标题。
  ///
  /// 参数是标题文本算出的 slug。为空时标题不带 key，锚点跳转无从定位。
  final GlobalKey Function(String slug)? headingKeyFor;

  /// 是否由本组件自己包一层选区容器。
  ///
  /// 对话里一条回答由多段正文与多个分析块拼接而成，各块自己建选区时只能
  /// 逐块选中，中间隔着分析块就断开了。此时传 false，由宿主在整块外层
  /// 只建一个选区容器，跨段拖选才能一次选中。
  final bool ownSelectionArea;

  @override
  State<NotemarkMarkdownView> createState() => _NotemarkMarkdownViewState();
}

class _NotemarkMarkdownViewState extends State<NotemarkMarkdownView> {
  /// 已解析文本与其块模型，避免重复解析。
  String? _parsedSource;
  RichTextDocument? _parsedDocument;

  /// 有序列表块 → 显示序号；与编辑器、序列化共用同一套编号规则。
  Map<String, int> _numberedByBlockId = const <String, int>{};

  /// 首帧先不解析、不绘制图片块的图片本体。
  ///
  /// 图片要读盘、按宽度解码，第一帧就做会和正文抢同一帧：进入会话时先闪一帧
  /// 图片占位，正文随后才出来。这里让首帧只排正文，图片在首帧结束后再挂上，
  /// 顺序变成「正文 → 图片」。
  bool _imagesDeferred = true;
  bool _parseFailed = false;

  /// 本视图里所有表格的选区：指针按在表外时逐个通知它们收起。
  ///
  /// 外围选区容器只会把清除事件派给真正命中的那个选择单元，点正文或旁边
  /// 的空白时表格收不到，表内的选中色就会一直挂着。
  final Set<_WholeTableSelectionDelegate> _tableDelegates =
      <_WholeTableSelectionDelegate>{};

  /// 渲染树缓存：内容/样式/主题/渲染选项都未变时（典型如仅窗口尺寸变化），
  /// 复用上次构建的子 widget，从而不再整块重建 Markdown 的文本段与控件。
  String? _renderedMarkdown;
  TextStyle? _renderedBody;
  ThemeData? _renderedTheme;
  bool? _renderedSelectable;
  double? _renderedMaxImageHeight;
  bool? _renderedHasLinkHandler;
  bool? _renderedHasFileHandler;
  String? Function(String path)? _renderedFileTargetResolver;
  String Function(String source)? _renderedImageSourceResolver;
  GlobalKey Function(String slug)? _renderedHeadingKeyFor;
  List<Widget>? _renderedChildren;

  /// 链接点击识别器，按目标文本复用。
  final Map<String, TapGestureRecognizer> _recognizers =
      <String, TapGestureRecognizer>{};

  /// 当前悬停的链接目标（非空时在链接字形上铺一层悬停底色）。
  LinkHoverTarget? _hoveredLink;

  /// 覆盖整块 Markdown 的根渲染对象：按全局落点找到指针下的段落。
  final GlobalKey _contentKey = GlobalKey();

  /// 悬停高亮变化信号：驱动高亮层重绘，不重建正文子树。
  final _LinkHoverSignal _linkHoverSignal = _LinkHoverSignal();

  /// 按全局落点命中链接：只认实际字形上的链接，空白与行距不算命中。
  LinkHoverTarget? _resolveLink(Offset globalPosition) {
    if (widget.onOpenLink == null && widget.onOpenFile == null) {
      return null;
    }
    final RenderObject? root = _contentKey.currentContext?.findRenderObject();
    if (root is! RenderBox || !root.hasSize) return null;
    final RenderParagraph? paragraph = paragraphAtGlobalPoint(
      root,
      globalPosition,
    );
    if (paragraph == null) return null;
    final Offset? local = paragraphLocalPosition(paragraph, globalPosition);
    if (local == null) return null;
    final LinkHoverTarget? target = hitTestLinkSpan(
      paragraph: paragraph,
      localPosition: local,
      linkUrlOf: _linkUrlOfSpan,
    );
    if (target == null) return null;
    // 高亮按段落区分：同一链接跨段出现时只高亮指针所在的那一段。
    return LinkHoverTarget(
      url: target.url,
      label: target.label,
      range: target.range,
      dedupeKey: '${identityHashCode(paragraph)}:${target.range}:${target.url}',
    );
  }

  /// 一段 [TextSpan] 是否是可点击链接；是则返回其目标。
  ///
  /// 链接片段的识别标记：带下划线且颜色等于主题强调色（由 `_linkSpan` 与
  /// `_tokenSpan` 生成），与普通强调文字区分；识别结果再按目标文本分类。
  String? _linkUrlOfSpan(TextSpan span) {
    final Object? data = span.semanticsIdentifier;
    if (data is! String || !data.startsWith(_linkIdPrefix)) return null;
    return data.substring(_linkIdPrefix.length);
  }

  /// 切换当前悬停的链接；只发重绘信号，不重建正文子树。
  void _setHoveredLink(LinkHoverTarget? target) {
    if (_hoveredLink?.key == target?.key) return;
    _hoveredLink = target;
    // 只通知高亮画笔层重绘，不重建正文子树。
    _linkHoverSignal.ping();
  }

  /// 给一块正文文字套悬停高亮层：命中链接时在对应文字的字形矩形上画层浅底。
  Widget _withLinkHighlight(Widget child) {
    return _LinkHighlightPaint(
      highlightOf: () => _hoveredLink,
      signal: _linkHoverSignal,
      color: linkHoverHighlightColor(Theme.of(context)),
      child: child,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_imagesDeferred) return;
      setState(() {
        _imagesDeferred = false;
        // 首帧渲染树里没有图片块，缓存必须作废，否则纠正后的这一帧仍复用旧树。
        _renderedMarkdown = null;
        _renderedChildren = null;
      });
    });
  }

  @override
  void dispose() {
    for (final TapGestureRecognizer recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    _recognizers.clear();
    _linkHoverSignal.dispose();
    super.dispose();
  }

  /// 点击链接文本：网址交给 [NotemarkMarkdownView.onOpenLink]，其余按文件路径处理。
  void _openTarget(String target) {
    final InlineToken? token = InlineTokens.classify(target);
    if (token != null && token.kind == InlineTokenKind.file) {
      widget.onOpenFile?.call(token.target);
      return;
    }
    if (token != null && token.kind == InlineTokenKind.url) {
      widget.onOpenLink?.call(Uri.parse(token.target));
      return;
    }
    final Uri? uri = Uri.tryParse(target);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      widget.onOpenLink?.call(uri);
    } else if (target.isNotEmpty) {
      widget.onOpenFile?.call(target);
    }
  }

  /// 网址或文件标记：渲为带下划线的可点击文本。
  ///
  /// 标记必须留在文本流内（TextSpan + recognizer），不能用 WidgetSpan：
  /// WidgetSpan 是独立子控件，不进入选区，拖选整段时字会被跳过，复制出来
  /// 的连接与路径就会缺字。
  InlineSpan _tokenSpan(
    InlineToken token,
    String source,
    TextStyle base,
    ThemeData theme,
  ) {
    final bool isUrl = token.kind == InlineTokenKind.url;
    final bool clickable = isUrl
        ? widget.onOpenLink != null
        : widget.onOpenFile != null;
    final TextStyle style = base.copyWith(
      color: theme.colorScheme.primary,
      decoration: clickable ? TextDecoration.underline : null,
    );
    final String text = token.textIn(source);
    if (!clickable) {
      return TextSpan(text: text, style: style);
    }
    return _linkSpan(displayText: text, target: token.target, style: style);
  }

  /// 可点击的网址/文件文本段。
  ///
  /// 用 [TapGestureRecognizer] 而不是 WidgetSpan：标记留在文本流里，既参与
  /// 拖选与复制，也不会在拖选时被反复重建（重建会打断正在进行的选区）。
  InlineSpan _linkSpan({
    required String displayText,
    required String target,
    required TextStyle style,
  }) => TextSpan(
    text: displayText,
    style: style,
    recognizer: _recognizerFor(target),
    mouseCursor: SystemMouseCursors.click,
    // 语义标识携带目标地址：悬停命中时据此判断一段文字是不是链接。
    // 不能靠样式反推，链接可能与加粗、颜色等标记叠加。
    semanticsIdentifier: '$_linkIdPrefix$target',
  );
  /// 点击目标按目标文本复用识别器：每次 build 新建设别器会不断累积对象。
  TapGestureRecognizer _recognizerFor(String target) =>
      _recognizers.putIfAbsent(
        target,
        () => TapGestureRecognizer()..onTap = () => _openTarget(target),
      );

  /// 行内代码：内容命中网址或路径时显示为可点击标记，否则显示代码胶囊。
  ///
  /// 文件候选交给宿主验证：解析不到就按行内代码渲染，不做误导性的标记。
  InlineSpan _codeSpan(InlineNode inline, TextStyle base, ThemeData theme) {
    final InlineToken? token = InlineTokens.classify(inline.text);
    if (token == null) {
      return _inlineCodeSpan(inline.text, base, theme);
    }
    final String? Function(String path)? resolver = widget.fileTargetResolver;
    if (token.kind != InlineTokenKind.url && resolver != null) {
      final String? resolved = resolver(token.target);
      if (resolved == null || resolved.trim().isEmpty) {
        return _inlineCodeSpan(inline.text, base, theme);
      }
      return _tokenSpan(token, inline.text, base, theme);
    }
    return _tokenSpan(token, inline.text, base, theme);
  }

  /// 行内代码的文本段：渲染为真正的等宽文本，而不是 WidgetSpan 胶囊。
  ///
  /// WidgetSpan 不进入文本选择流，会被复制跳过；改成 TextSpan 后行内代码
  /// 能被 SelectionArea 选中并复制。背景高亮近似胶囊底色，但少了圆角与内边距。
  InlineSpan _inlineCodeSpan(String text, TextStyle base, ThemeData theme) {
    final TextStyle style = inlineCodeTextStyle(theme, base).copyWith(
      fontSize: (base.fontSize ?? 14) * 0.875,
      backgroundColor: inlineCodeBackground(theme),
    );
    return TextSpan(text: text, style: style);
  }

  @override
  void didUpdateWidget(covariant NotemarkMarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.markdown != widget.markdown) {
      // 内容变化时解析结果失效，下次 build 重新计算。
      _parsedSource = null;
      _parsedDocument = null;
      _numberedByBlockId = const <String, int>{};
      _parseFailed = false;
      _clearRenderedCache();
      // 链接内容变了，旧的高亮目标不再对应新文字。
      _hoveredLink = null;
    }
  }

  RichTextDocument? _documentFor(String source) {
    if (_parsedSource == source) {
      return _parsedDocument;
    }
    try {
      final RichTextDocument document = _codec.decode(source);
      _parsedSource = source;
      _parsedDocument = document;
      // 序号按整篇文档的列表关系一次算好，逐块渲染时直接查表：不能用块下标，
      // 否则前面每多一个段落或标题，序号就会整体偏移。
      _numberedByBlockId = ListNumbering.numbersByBlockId(document);
      _parseFailed = false;
      return document;
    } catch (_) {
      _parsedSource = source;
      _parsedDocument = null;
      _numberedByBlockId = const <String, int>{};
      _parseFailed = true;
      return null;
    }
  }

  static final MarkdownCodec _codec = MarkdownCodec();

  /// 命中缓存的条件：除内容外，任何影响渲染结果的输入都必须一致。
  /// 主题按值比较（[ThemeData] 重写为值相等），因此在主题实际变化时会失效，
  /// 而仅窗口尺寸变化（父级重建但主题不变）时命中。
  bool _canReuseRendered(String markdown, TextStyle body, ThemeData theme) {
    final List<Widget>? cached = _renderedChildren;
    if (cached == null) {
      return false;
    }
    return _renderedMarkdown == markdown &&
        _renderedBody == body &&
        _renderedTheme == theme &&
        _renderedSelectable == widget.selectable &&
        _renderedMaxImageHeight == widget.maxImageHeight &&
        _renderedHasLinkHandler == (widget.onOpenLink != null) &&
        _renderedHasFileHandler == (widget.onOpenFile != null) &&
        _renderedFileTargetResolver == widget.fileTargetResolver &&
        _renderedImageSourceResolver == widget.imageSourceResolver &&
        _renderedHeadingKeyFor == widget.headingKeyFor;
  }

  void _storeRendered(
    String markdown,
    TextStyle body,
    ThemeData theme,
    List<Widget> children,
  ) {
    _renderedMarkdown = markdown;
    _renderedBody = body;
    _renderedTheme = theme;
    _renderedSelectable = widget.selectable;
    _renderedMaxImageHeight = widget.maxImageHeight;
    _renderedHasLinkHandler = widget.onOpenLink != null;
    _renderedHasFileHandler = widget.onOpenFile != null;
    _renderedFileTargetResolver = widget.fileTargetResolver;
    _renderedImageSourceResolver = widget.imageSourceResolver;
    _renderedHeadingKeyFor = widget.headingKeyFor;
    _renderedChildren = children;
  }

  void _clearRenderedCache() {
    _renderedMarkdown = null;
    _renderedBody = null;
    _renderedTheme = null;
    _renderedSelectable = null;
    _renderedMaxImageHeight = null;
    _renderedHasLinkHandler = null;
    _renderedHasFileHandler = null;
    _renderedFileTargetResolver = null;
    _renderedImageSourceResolver = null;
    _renderedHeadingKeyFor = null;
    _renderedChildren = null;
  }

  Widget _buildColumn(List<Widget> children) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: children,
  );

  /// 选中复制：可选中时用一个 SelectionArea 包住整块内容。
  ///
  /// 整块内原本是多个独立 SelectableText 时无法跨段选择，只能逐段复制；
  /// 改为外层 SelectionArea + 内部 Text，可一次性选中并复制多段文字。
  ///
  /// 选区颜色与行高由选区容器统一决定（[NotemarkSelectionArea] 的
  /// [NotemarkSelectionBackdrop]）：正文、行内代码与容器块在同一片选区里只有
  /// 一层颜色，且每行高度一致。这里不再单独给子树设选区色，避免同一片选区
  /// 出现两套取框口径。
  Widget _wrapSelectable(Widget child) {
    if (!widget.selectable) {
      return SelectionContainer.disabled(child: _wrapLinkHoverFrame(child));
    }
    // 按在表格之外的任何位置都先把表内选中收起来：表格作为整体单元只在外围
    // 容器命中它时才会收到清除事件。
    final Widget withOutsideTap = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _clearTableSelectionOutside,
      child: child,
    );
    // 链接悬停区覆盖整块选区容器：指针从链接移到空白或滚动偏移变化时，
    // 悬停区仍能收到离开与移动事件，面板才会按时收起。
    final Widget hoverFrame = _wrapLinkHoverFrame(withOutsideTap);
    if (!widget.ownSelectionArea) {
      // 选区容器与文本流拼接都在宿主外层：由宿主那一个容器统一负责跨段分行、
      // 滚动延伸与右键菜单，本块不再插任何选区边界，否则段与段之间的换行会
      // 因为多一层容器而丢掉。
      return hoverFrame;
    }
    // 自建选区容器：拖到视口边缘继续滚动、跨段复制按段分行、右键不折叠选区。
    // 独立预览换文后不能把旧内容的拖选坐标重放在新文字上。
    return NotemarkSelectionArea(
      key: ValueKey(widget.markdown),
      child: hoverFrame,
    );
  }

  /// 指针按在本视图内、但不在某张表上时，把那张之外的表格选中收起。
  void _clearTableSelectionOutside(PointerDownEvent event) {
    if (_tableDelegates.isEmpty) return;
    for (final _WholeTableSelectionDelegate delegate in _tableDelegates.toList(
      growable: false,
    )) {
      delegate.clearIfOutside(event.position);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String markdown = widget.markdown;
    final String source = markdown.trim();
    if (source.isEmpty) {
      return SelectionContainer.disabled(
        child: Text(widget.placeholder, style: _resolvedStyle(context)),
      );
    }
    final ThemeData theme = Theme.of(context);
    final TextStyle body = _resolvedStyle(context);
    // 内容、样式、主题与渲染选项都没变（典型如仅窗口尺寸变化）时直接复用
    // 上次构建的子 widget，避免整块 Markdown 重新构建。
    if (_canReuseRendered(markdown, body, theme)) {
      return _wrapSelectable(_buildColumn(_renderedChildren!));
    }
    final RichTextDocument? document = _documentFor(markdown);
    if (_parseFailed || document == null || document.blocks.isEmpty) {
      return _wrapSelectable(_fallback(context, markdown));
    }
    final List<Widget> children = <Widget>[];
    for (int index = 0; index < document.blocks.length; index++) {
      final BlockNode block = document.blocks.items[index];
      final Widget? rendered = _renderBlock(
        context: context,
        block: block,
        body: body,
      );
      if (rendered == null) {
        continue;
      }
      if (children.isNotEmpty) {
        children.add(SizedBox(height: _gapAfter(document, index)));
      }
      // 每块是一个选择单元：跨块选中复制时按块分行。行内片段仍在同一块内，
      // 不会被拆开；块尾补的换行由外层选区容器统一裁掉末尾多余的那个。
      children.add(
        block is ImageBlockNode || block is FileBlockNode
            ? rendered
            : NotemarkBlockSelection(child: rendered),
      );
    }
    if (children.isEmpty) {
      return _wrapSelectable(_fallback(context, markdown));
    }
    _storeRendered(markdown, body, theme, children);
    return _wrapSelectable(_buildColumn(children));
  }

  /// 链接悬停区：先高亮，停留后再弹出红框操作面板。
  ///
  /// 没有打开回调时只渲染不可点击的链接样式，不挂悬停区。
  Widget _wrapLinkHoverFrame(Widget child) {
    if (widget.onOpenLink == null && widget.onOpenFile == null) {
      return child;
    }
    return KeyedSubtree(
      key: _contentKey,
      child: LinkHoverPopup(
        resolve: _resolveLink,
        onHighlight: _setHoveredLink,
        onOpen: (LinkHoverTarget target) => _openTarget(target.url),
        readOnly: true,
        // 正文换了，链接文字与位置随之变化：面板必须立刻收起。
        contentRevision: widget.markdown,
        child: child,
      ),
    );
  }

  /// 给一段可选文字包上统一选区高亮层；不可选时不加任何多余图层。
  ///
  /// [repaint] 用于只读表格手动派发的格内选区（单击落光标、Shift+方向键）：
  /// 这类选区不经过外层选区容器，字形选区变了但高亮层收不到信号，必须由
  /// 表格自己的信号驱动重绘，字符级选区才看得见。外层容器的选区信号仍然
  /// 并入，拖选同一格内移动端点时也能刷新。
  Widget _selectableText(Widget child, {Listenable? repaint}) {
    if (!widget.selectable) return child;
    final Listenable? outer = SelectionHighlightScope.of(context);
    final Listenable? merged = repaint == null
        ? outer
        : (outer == null
              ? repaint
              : Listenable.merge(<Listenable>[repaint, outer]));
    return NotemarkSelectionBackdrop(repaint: merged, child: child);
  }

  Widget _fallback(BuildContext context, String text) {
    final TextStyle style = _resolvedStyle(context);
    return Text(text, style: style);
  }

  TextStyle _resolvedStyle(BuildContext context) =>
      widget.baseStyle ??
      Theme.of(context).textTheme.bodyMedium ??
      const TextStyle();

  /// 块之间的垂直间距：列表项彼此贴近，其余块留紧凑间距。
  double _gapAfter(RichTextDocument document, int index) {
    if (index + 1 >= document.blocks.length) {
      return 0;
    }
    final BlockType current = document.blocks.items[index].type;
    final BlockType next = document.blocks.items[index + 1].type;
    final bool tight =
        (current == BlockType.bulletedList ||
            current == BlockType.numberedList ||
            current == BlockType.todoList) &&
        current == next;
    return tight ? 2 : 4;
  }

  Widget? _renderBlock({
    required BuildContext context,
    required BlockNode block,
    required TextStyle body,
  }) {
    switch (block.type) {
      case BlockType.heading1:
      case BlockType.heading2:
      case BlockType.heading3:
      case BlockType.heading4:
      case BlockType.heading5:
      case BlockType.heading6:
        return _renderHeading(context, block, body);
      case BlockType.bulletedList:
      case BlockType.numberedList:
      case BlockType.todoList:
        return _renderListItem(context, block, body);
      case BlockType.quote:
      case BlockType.callout:
      case BlockType.toggle:
        return _renderBlockquote(context, block, body);
      case BlockType.codeBlock:
      case BlockType.formula:
        return _renderCode(context, block as CodeBlockNode);
      case BlockType.mermaid:
        return _renderMermaid(context, block as CodeBlockNode);
      case BlockType.divider:
        return const Divider(height: 16);
      case BlockType.table:
        return _renderTable(context, block as TableBlockNode, body);
      case BlockType.image:
        return _renderImage(context, block as ImageBlockNode);
      case BlockType.file:
        final FileBlockNode file = block as FileBlockNode;
        final card = _renderMediaCard(
          context,
          icon: LucideIcon(
            attachmentIconName(file.name, mimeType: file.mimeType),
          ),
          label: file.name.isEmpty ? file.path : file.name,
        );
        if (widget.onOpenFile == null || file.path.trim().isEmpty) return card;
        return InkWell(
          onTap: () => widget.onOpenFile?.call(file.path),
          borderRadius: BorderRadius.circular(6),
          child: card,
        );
      case BlockType.embed:
        final EmbedBlockNode embed = block as EmbedBlockNode;
        return _renderMediaCard(
          context,
          icon: const LucideIcon('link'),
          label: embed.title ?? embed.url,
        );
      case BlockType.paragraph:
        return _renderParagraph(context, block, body);
    }
  }

  Widget _renderParagraph(
    BuildContext context,
    BlockNode block,
    TextStyle body,
  ) {
    if (block is! TextBlockNode || block.inlines.isEmpty) {
      return const SizedBox.shrink();
    }
    final TextSpan span = _inlineSpan(context, block.inlines, body);
    return _withLinkHighlight(_selectableText(Text.rich(span)));
  }

  Widget _renderHeading(BuildContext context, BlockNode block, TextStyle body) {
    final ThemeData theme = Theme.of(context);
    // 四级以下不再逐级放大（正文宽度放不下），统一按「略强于正文」处理，
    // 与 GitHub 的观感一致：h4/h5/h6 同号，只与正文拉开字重。
    final double scale = switch (block.type) {
      BlockType.heading1 => 1.5,
      BlockType.heading2 => 1.28,
      BlockType.heading3 => 1.12,
      _ => 1.0,
    };
    final FontWeight weight = switch (block.type) {
      BlockType.heading1 || BlockType.heading2 => FontWeight.w700,
      BlockType.heading3 => FontWeight.w600,
      _ => FontWeight.w600,
    };
    final TextStyle style = (theme.textTheme.titleMedium ?? body).copyWith(
      fontSize: (body.fontSize ?? 14) * scale,
      fontWeight: weight,
      height: 1.35,
    );
    if (block is! TextBlockNode) {
      return const SizedBox.shrink();
    }
    final TextSpan span = _inlineSpan(context, block.inlines, style);
    final Widget content = _withLinkHighlight(_selectableText(Text.rich(span)));
    // 标题挂上锚点 key：宿主可把 `#标题` 链接滚到这里。slug 与 GitHub 的
    // 标题锚点同规则，并去掉 HTML 标签与实体，保证跨编辑器可互认。
    final GlobalKey Function(String slug)? keyFor = widget.headingKeyFor;
    if (keyFor == null) return content;
    final String slug = _headingSlug(block.plainText);
    if (slug.isEmpty) return content;
    return KeyedSubtree(key: keyFor(slug), child: content);
  }

  /// 标题文本 → 锚点 slug：去行内标记残留、小写、空格转连字符、去标点。
  static String _headingSlug(String title) => title
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s\-_]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), '-');


  Widget _renderListItem(
    BuildContext context,
    BlockNode block,
    TextStyle body,
  ) {
    final ThemeData theme = Theme.of(context);
    final TextSpan span = block is TextBlockNode
        ? _inlineSpan(context, block.inlines, body)
        : TextSpan(text: '', style: body);
    final String marker = switch (block.type) {
      BlockType.bulletedList => '•',
      BlockType.numberedList => '${_numberedByBlockId[block.id] ?? 1}.',
      _ => '',
    };
    final bool checked =
        block.type == BlockType.todoList && block.attributes.checked;
    // 项目符号与序号也是要复制的内容：从这一侧起拖同样要能选中。把标记包在
    // 禁用选区的容器里时，拖选从符号/序号上按下什么也不会发生，列表看起来
    // 就是选不中的；这里让它参与选区，复制时带出列表前缀。
    final Widget markerSlot = block.type == BlockType.todoList
        ? Padding(
            padding: const EdgeInsets.only(top: 2, right: 6),
            child: LucideIcon(
              checked ? 'check' : 'square',
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        : Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _selectableText(Text(marker, style: body)),
          );
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          markerSlot,
          Expanded(child: _withLinkHighlight(_selectableText(Text.rich(span)))),
        ],
      ),
    );
  }

  Widget _renderBlockquote(
    BuildContext context,
    BlockNode block,
    TextStyle body,
  ) {
    final ThemeData theme = Theme.of(context);
    final TextSpan span = block is TextBlockNode
        ? _inlineSpan(
            context,
            block.inlines,
            body.copyWith(color: theme.colorScheme.onSurfaceVariant),
          )
        : TextSpan(text: '', style: body);
    return Container(
      padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: theme.colorScheme.outlineVariant, width: 3),
        ),
      ),
      child: _withLinkHighlight(_selectableText(Text.rich(span))),
    );
  }

  Widget _renderCode(BuildContext context, CodeBlockNode block) {
    final ThemeData theme = Theme.of(context);
    final TextStyle mono = _monoStyle(theme);
    return _BlockSelectionHighlight(
      contentLength: block.code.length,
      builder: (BuildContext context, bool selected) => Container(
        key: ValueKey<String>('markdown-block-surface-${block.id}'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          // 整块被选区完整覆盖时铺与正文同源的不透明选区实色，并把代码块
          // 原有的灰底让出去：整块只有这一层颜色，落在什么背景上都和正文
          // 选区一样深，同一片选区里不会一块深一块浅。只有块内部分字符在
          // 选区里时保持灰底，字符选区按字画在它上面，看得出选中哪几个字。
          color: selected
              ? AppSelectionStyle.blockSurfaceFill(context)
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? AppSelectionStyle.blockBorder(context)
                : Colors.transparent,
          ),
        ),
        child: _selectableText(Text(block.code, style: mono)),
      ),
    );
  }

  TextStyle _monoStyle(ThemeData theme) => TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: const <String>['Menlo', 'monospace'],
    fontSize: 13,
    height: 1.45,
    color: theme.colorScheme.onSurface,
  );

  Widget _renderMermaid(BuildContext context, CodeBlockNode block) {
    final ThemeData theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: MermaidDiagram(source: block.code),
    );
  }

  /// 表格底部横向拇指的悬停区与拖拽会话统一走 [NotemarkHorizontalThumb]，
  /// 与编辑器表格、代码块共用同一套拖动交互。
  Widget _renderTable(
    BuildContext context,
    TableBlockNode block,
    TextStyle body,
  ) {
    final ThemeData theme = Theme.of(context);
    final TableModel table = block.table;
    if (table.rowCount <= 0 || table.columnCount <= 0) {
      return const SizedBox.shrink();
    }
    return _WholeTableSelectionContainer(
      key: ObjectKey(table),
      selectedText: _tableCopyText(table),
      columnCount: table.columnCount,
      rowCount: table.rowCount,
      registry: _tableDelegates,
      cellTexts: <String>[
        for (int row = 0; row < table.rowCount; row++)
          for (int column = 0; column < table.columnCount; column++)
            table.cellAt(row, column).text,
      ],
      builder:
          (
            BuildContext context,
            bool selected,
            Set<int> selectedCells,
            List<_TableCellRegistrar> cells,
            Listenable cellHighlight,
          ) => LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              const double borderWidth = 0.6;
              const double borderInset = borderWidth * 2;
              final double availableWidth =
                  constraints.maxWidth.isFinite && constraints.maxWidth > 0
                  ? math.max(1, constraints.maxWidth - borderInset)
                  : 640;
              TextStyle styleForRow(int row) => row < table.headerRows
                  ? body.copyWith(fontWeight: FontWeight.w600)
                  : body;
              final NotemarkTableLayout layout = NotemarkTableLayout.measure(
                table: table,
                availableWidth: availableWidth,
                styleForRow: styleForRow,
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
              );
              // 单元格铺满外框：布局已按可用宽度分配列宽，内容放得下时也
              // 不会在右侧留白；只有放不下时才靠横向滚动查看。
              final bool boundedWidth =
                  constraints.maxWidth.isFinite && constraints.maxWidth > 0;
              final double wrapperWidth = boundedWidth
                  ? constraints.maxWidth
                  : layout.totalWidth + borderInset;
              final Widget grid = SizedBox(
                width: layout.totalWidth,
                height: layout.totalHeight,
                child: Stack(
                  children: <Widget>[
                    for (int row = 0; row < table.rowCount; row++)
                      for (int column = 0; column < table.columnCount; column++)
                        if (!table.cellAt(row, column).hidden &&
                            !table.isCovered(row, column))
                          _buildMarkdownTableCell(
                            context,
                            table,
                            row,
                            column,
                            styleForRow(row),
                            layout.cellRect(
                              row,
                              column,
                              table.cellAt(row, column),
                            ),
                            cells[row * table.columnCount + column],
                            selected,
                            selectedCells.contains(
                              row * table.columnCount + column,
                            ),
                            cellHighlight,
                          ),
                    // 行列选区的边界：矩形外圈围一道实线，与编辑器表格同一手感。
                    if (selectedCells.isNotEmpty)
                      Positioned.fromRect(
                        rect: _selectedRangeRect(layout, table, selectedCells),
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: AppSelectionStyle.rangeBorder(context),
                                width: 1.2,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
              return Container(
                key: ValueKey<String>('markdown-block-surface-${block.id}'),
                width: wrapperWidth,
                decoration: BoxDecoration(
                  // 表格整块落入选区时铺一层与正文同源的不透明选区实色，
                  // 格间留白与边界一起变色。
                  color: selected
                      ? AppSelectionStyle.blockSurfaceFill(context)
                      : null,
                  // 外框固定在滚动区上，横向滚动时最外一圈不会跟着离开。
                  border: Border.all(
                    color: selected
                        ? AppSelectionStyle.blockBorder(context)
                        : theme.colorScheme.outlineVariant,
                    width: borderWidth,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: NotemarkTableOverflow(
                    key: ValueKey<String>('markdown-table-scroll-${block.id}'),
                    viewportWidth: math.max(1, wrapperWidth - borderInset),
                    contentWidth: layout.totalWidth,
                    contentHeight: layout.totalHeight,
                    dragHandleKey: ValueKey<String>(
                      'markdown-table-thumb-${block.id}',
                    ),
                    child: grid,
                  ),
                ),
              );
            },
          ),
    );
  }

  /// 选中矩形在表格坐标上的外框；没有选中格时返回 [Rect.zero]。
  ///
  /// 只读表格的选区按行优先序号给到各格，这里把它们折回行列矩形，围出一圈
  /// 与编辑器表格一致的边界。
  static Rect _selectedRangeRect(
    NotemarkTableLayout layout,
    TableModel table,
    Set<int> selectedCells,
  ) {
    final int columns = math.max(1, table.columnCount);
    int top = table.rowCount;
    int bottom = -1;
    int left = columns;
    int right = -1;
    for (final int index in selectedCells) {
      final int row = index ~/ columns;
      final int column = index % columns;
      if (row < 0 || row >= table.rowCount) continue;
      if (column < 0 || column >= columns) continue;
      top = math.min(top, row);
      bottom = math.max(bottom, row);
      left = math.min(left, column);
      right = math.max(right, column);
    }
    if (bottom < top || right < left) return Rect.zero;
    // 直接按行列线取矩形：范围端点可能落在合并格的覆盖格里，按格取会让
    // 窗口缩回锚点格，边框画不到实际范围。
    return Rect.fromLTRB(
      layout.columnTops[left],
      layout.rowTops[top],
      layout.columnTops[right + 1],
      layout.rowTops[bottom + 1],
    );
  }

  /// 整表选中时复制的纯文本：格间用制表符、行间用换行，与富文本只读表格
  /// 的整表复制同一口径；不能再带 Markdown 源里的「 | 」分隔符。
  static String _tableCopyText(TableModel table) {
    final List<String> lines = <String>[];
    for (int row = 0; row < table.rowCount; row++) {
      final List<String> cells = <String>[];
      for (int column = 0; column < table.columnCount; column++) {
        final TableCell cell = table.cellAt(row, column);
        if (cell.hidden) continue;
        cells.add(cell.text);
      }
      lines.add(cells.join('\t'));
    }
    return lines.join('\n');
  }

  Widget _buildMarkdownTableCell(
    BuildContext context,
    TableModel table,
    int row,
    int column,
    TextStyle style,
    Rect rect,
    _TableCellRegistrar registrar,
    bool wholeTableSelected,
    bool cellSelected,
    Listenable cellHighlight,
  ) {
    final ThemeData theme = Theme.of(context);
    final TableCell cell = table.cellAt(row, column);
    final int columnSpan = cell.colSpan.clamp(1, table.columnCount - column);
    final int rowSpan = cell.rowSpan.clamp(1, table.rowCount - row);
    final bool header = row < table.headerRows;
    final BlockAlignment alignment = column < table.columnAligns.length
        ? table.columnAligns[column]
        : BlockAlignment.left;
    // 整格底色只表示「这一格被整格选中」：格内拖到部分字符的格不铺底色，
    // 留给字形选区自己的高亮，方便看清选中的是哪几个字。
    final Color? selectionBackground = wholeTableSelected || !cellSelected
        ? null
        : AppSelectionStyle.cellBackground(context);
    // 表头灰底与整格、整表选区互斥；部分选字时保留原底色。
    final Color? headerBackground =
        header && !wholeTableSelected && !cellSelected
        ? theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6)
        : null;
    return Positioned.fromRect(
      rect: rect,
      child: KeyedSubtree(
        // 格矩形用于判定拖选起点是否落在这一格里（含内边距）。
        key: registrar.key,
        child: SelectionRegistrarScope(
          registrar: registrar,
          child: Container(
            constraints: const BoxConstraints.expand(),
            alignment: Alignment.topLeft,
            decoration: BoxDecoration(
              color: selectionBackground,
              // 只画内部格线；最外一圈由固定在滚动区上的外框补，滚动时
              // 不会出现双线，也不会把外侧边界一起卷走。
              border: Border(
                right: column + columnSpan < table.columnCount
                    ? BorderSide(
                        color: theme.colorScheme.outlineVariant,
                        width: 0.6,
                      )
                    : BorderSide.none,
                bottom: row + rowSpan < table.rowCount
                    ? BorderSide(
                        color: theme.colorScheme.outlineVariant,
                        width: 0.6,
                      )
                    : BorderSide.none,
              ),
            ),
            child: SizedBox.expand(
              child: ColoredBox(
                color: headerBackground ?? Colors.transparent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    child: _selectableText(
                      Text(
                        cell.text,
                        textAlign: switch (alignment) {
                          BlockAlignment.center => TextAlign.center,
                          BlockAlignment.right => TextAlign.right,
                          BlockAlignment.justify => TextAlign.justify,
                          BlockAlignment.left => TextAlign.left,
                        },
                        style: style,
                      ),
                      repaint: cellHighlight,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _renderImage(BuildContext context, ImageBlockNode block) {
    // 宿主可先把块里的来源解析成实际可加载的来源：本地文件的相对图片
    // 需要按当前文件所在目录展开，对话正文不传解析函数时行为不变。
    final String raw = block.source.trim();
    final String source = widget.imageSourceResolver?.call(raw) ?? raw;
    if (source.isEmpty || _imagesDeferred) {
      // 首帧不挂图片：正文先落帧，图片在下一帧出现。
      return const SizedBox.shrink();
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double availableWidth =
            constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : 560;
        final double maxWidth = availableWidth < 120 ? 120 : availableWidth;
        // 文档宽度按内容区收敛：超过内容区的比例改为贴合页面显示。
        final double requested = block.width ?? maxWidth;
        final double width = (requested.isFinite ? requested : maxWidth)
            .clamp(120.0, maxWidth)
            .toDouble();
        final ImageProvider<Object>? provider = ImageSources.provider(source);
        if (provider == null) {
          return _renderMediaCard(
            context,
            icon: LucideIcon(
              ImageSources.isSvg(source) ? 'image' : 'image-off',
            ),
            label: block.alt ?? source,
          );
        }
        final double pixelRatio = MediaQuery.devicePixelRatioOf(context);
        // 按渲染宽度解码：原图可能远大于内容区，不限制会按原始像素占用图片缓存。
        final int? cacheWidth = ImageSources.isSvg(source)
            ? null
            : (width * pixelRatio).round();
        final ImageProvider<Object> decoded = cacheWidth == null
            ? provider
            : ResizeImage(provider, width: cacheWidth);
        final Widget content = Image(
          image: decoded,
          width: width,
          fit: BoxFit.contain,
          errorBuilder:
              (BuildContext context, Object error, StackTrace? stack) =>
                  _renderMediaCard(
                    context,
                    icon: const LucideIcon('image-off'),
                    label: block.alt ?? source,
                  ),
        );
        // 内嵌图片点击放大：与对话消息里的图片预览保持同一交互（缩放 + 关闭）。
        final Widget tappable = InkWell(
          onTap: () =>
              _showImagePreview(context, provider, block.alt ?? source),
          child: content,
        );
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxImageHeight),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: tappable,
          ),
        );
      },
    );
  }

  /// 内嵌图片的大图预览：黑底、可缩放、可关闭。
  void _showImagePreview(
    BuildContext context,
    ImageProvider<Object> provider,
    String label,
  ) {
    showNotemarkDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (BuildContext dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        child: SizedBox(
          width: 900,
          height: 700,
          child: Column(
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        label.isEmpty ? '图片' : label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const LucideIcon('x', size: 16, color: Colors.white),
                  ),
                ],
              ),
              Expanded(
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5,
                  child: Image(
                    image: provider,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Text(
                      '图片无法显示',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _renderMediaCard(
    BuildContext context, {
    required Widget icon,
    required String label,
  }) {
    final ThemeData theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconTheme(
            data: IconThemeData(
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            child: icon,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// 把内联节点转换为带样式的 [TextSpan]。
  TextSpan _inlineSpan(
    BuildContext context,
    List<InlineNode> inlines,
    TextStyle base,
  ) {
    final ThemeData theme = Theme.of(context);
    final List<InlineSpan> spans = <InlineSpan>[];
    for (final InlineNode inline in inlines) {
      if (inline.text.isEmpty) {
        continue;
      }
      TextStyle style = base;
      if (inline.marks.contains(InlineMark.bold)) {
        style = style.copyWith(fontWeight: FontWeight.w700);
      }
      if (inline.marks.contains(InlineMark.italic)) {
        style = style.copyWith(fontStyle: FontStyle.italic);
      }
      if (inline.marks.contains(InlineMark.underline)) {
        style = style.copyWith(decoration: TextDecoration.underline);
      }
      if (inline.marks.contains(InlineMark.strikethrough)) {
        style = style.copyWith(decoration: TextDecoration.lineThrough);
      }
      if (inline.marks.contains(InlineMark.code)) {
        spans.add(_codeSpan(inline, base, theme));
        continue;
      }
      if (inline.marks.contains(InlineMark.highlight)) {
        style = style.copyWith(
          backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.22),
        );
      }
      if (inline.marks.contains(InlineMark.superscript)) {
        style = style.copyWith(
          fontFamily: 'Segoe UI',
          fontSize: (style.fontSize ?? 14) * .78,
          fontFeatures: const <FontFeature>[FontFeature('sups')],
        );
      } else if (inline.marks.contains(InlineMark.subscript)) {
        style = style.copyWith(
          fontFamily: 'Segoe UI',
          fontSize: (style.fontSize ?? 14) * .78,
          fontFeatures: const <FontFeature>[FontFeature('subs')],
        );
      }
      if (inline.marks.contains(InlineMark.textColor)) {
        style = style.copyWith(color: theme.colorScheme.primary);
      }
      if (inline.formula) {
        style = style.copyWith(
          fontStyle: FontStyle.italic,
          color: theme.colorScheme.secondary,
        );
      }
      final String? link = inline.link;
      if (link != null && link.isNotEmpty) {
        style = style.copyWith(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        );
        final bool clickable =
            widget.onOpenLink != null || widget.onOpenFile != null;
        if (clickable) {
          spans.add(
            _linkSpan(displayText: inline.text, target: link, style: style),
          );
        } else {
          spans.add(TextSpan(text: inline.text, style: style));
        }
        continue;
      }
      // 普通文本里的裸网址也识别成可点击标记；没有打开回调时保持纯文本。
      final List<InlineToken> tokens = widget.onOpenLink == null
          ? const <InlineToken>[]
          : InlineTokens.findUrls(inline.text);
      if (tokens.isEmpty) {
        spans.add(TextSpan(text: inline.text, style: style));
        continue;
      }
      int cursor = 0;
      for (final InlineToken token in tokens) {
        if (token.start > cursor) {
          spans.add(
            TextSpan(
              text: inline.text.substring(cursor, token.start),
              style: style,
            ),
          );
        }
        spans.add(_tokenSpan(token, inline.text, style, theme));
        cursor = token.end;
      }
      if (cursor < inline.text.length) {
        spans.add(TextSpan(text: inline.text.substring(cursor), style: style));
      }
    }
    return TextSpan(style: base, children: spans);
  }
}

/// 容器块（代码块、公式块）的选区感知：整块被选区完整覆盖时给出区域级反馈。
///
/// 这些块内部只有字形参与选区绘制，块自身的底色、留白与边界不参与，拖选
/// 跨过时只能看到几行细条，看不出「整块已被选中」。这里用
/// [SelectionListener] 包住块内容，从所在选区容器读出局部字符区间：区间覆盖
/// 整块全文时交给 [builder] 换成整块选区底色并描边。
///
/// 只有块内部分字符在区间里时不铺整块底色：容器保持原有灰底，字符选区由
/// 块内高亮层按字绘制。否则整块底色与字符选区同色，任何单字选择都会被整块
/// 底色吞掉，看起来像只能整块选中。
///
/// 判定用字符区间而不是选区状态：选区从下往上拖、跨过多段文字时，状态会在
/// 各段之间反复重算，区间本身更稳定。
///
/// 只读不改选中：它不消费任何选区事件，外层选区容器照常处理拖选与复制。
class _BlockSelectionHighlight extends StatefulWidget {
  const _BlockSelectionHighlight({
    required this.contentLength,
    required this.builder,
  });

  /// 块内可复制内容的字符数：局部区间覆盖满这个长度才算整块被选中。
  final int contentLength;

  /// 传入当前块是否被选区完整覆盖，返回块内容。
  final Widget Function(BuildContext context, bool selected) builder;

  @override
  State<_BlockSelectionHighlight> createState() =>
      _BlockSelectionHighlightState();
}

class _BlockSelectionHighlightState extends State<_BlockSelectionHighlight> {
  final SelectionListenerNotifier _notifier = SelectionListenerNotifier();

  /// 最近一次判定出的「整块被选区完整覆盖」；[SelectionListener] 通知时更新。
  bool _selected = false;

  @override
  void initState() {
    super.initState();
    _notifier.addListener(_handleSelectionChanged);
  }

  @override
  void didUpdateWidget(covariant _BlockSelectionHighlight oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 块内文字变了（流式输出、换内容）要重算一次：全文长度变化后，原来
    // 的判定可能已经不对。这里直接写字段，不走 setState：本轮 build
    // 就在去更新，在 build 阶段标脏会报错。
    if (oldWidget.contentLength != widget.contentLength) {
      _selected = _isFullyCovered();
    }
  }

  @override
  void dispose() {
    _notifier.removeListener(_handleSelectionChanged);
    _notifier.dispose();
    super.dispose();
  }

  void _handleSelectionChanged() {
    if (!mounted || !_notifier.registered) return;
    final bool selected = _isFullyCovered();
    if (selected == _selected) return;
    setState(() => _selected = selected);
  }

  /// 块内字符是否全部落在选区里。
  ///
  /// 选区起点在块之前、终点在块之后时，块内整段被选中，区间是 0 到全文长度；
  /// 在块内起拖并覆盖到块末时结果相同。只选中块内一部分字符时，区间两头不会
  /// 同时贴住块首与块末。
  bool _isFullyCovered() {
    if (widget.contentLength <= 0) return false;
    final SelectedContentRange? range = _notifier.selection.range;
    if (range == null) return false;
    return math.min(range.startOffset, range.endOffset) <= 0 &&
        math.max(range.startOffset, range.endOffset) >= widget.contentLength;
  }

  @override
  Widget build(BuildContext context) {
    return SelectionListener(
      selectionNotifier: _notifier,
      child: widget.builder(context, _selected),
    );
  }
}

/// 表格作为整体的选区单元：从表格外拖进来时整表选中，从表格内部起拖时按格内字符选择。
///
/// 表格内部每格是独立文本，格内起拖交给普通多段选区处理：可以落到具体字符位置、
/// 拖过相邻格时把经过的文字一并选中。从正文里起拖、后来经过表格时，表格作为一个
/// 整体选中，与块级选区反馈一致；两种情形按起点位置区分，互不干扰。
class _WholeTableSelectionContainer extends StatefulWidget {
  const _WholeTableSelectionContainer({
    super.key,
    required this.selectedText,
    required this.columnCount,
    required this.rowCount,
    required this.cellTexts,
    required this.registry,
    required this.builder,
  });

  /// 整表纯文本；整表被选中时作为复制内容。
  final String selectedText;

  /// 表格列数：格内拖选的复制内容按行分组，行内制表符、行间换行。
  final int columnCount;

  /// 表格行数：用于生成按格定位的 key。
  final int rowCount;

  /// 各格全文（行优先）：格内拖选按字符偏移截取复制内容。
  final List<String> cellTexts;

  /// 同一次渲染里所有表格的选区注册表：点在本表之外时由视图统一通知收起。
  final Set<_WholeTableSelectionDelegate> registry;

  /// 传入当前是否整表选中与格内拖选覆盖到的格序号（行优先），以及各格的
  /// 文字注册器（按同一个行优先序号）与格内选区高亮信号，返回块内容。
  final Widget Function(
    BuildContext context,
    bool selected,
    Set<int> selectedCells,
    List<_TableCellRegistrar> cells,
    Listenable cellHighlight,
  )
  builder;

  @override
  State<_WholeTableSelectionContainer> createState() =>
      _WholeTableSelectionContainerState();
}

class _WholeTableSelectionContainerState
    extends State<_WholeTableSelectionContainer> {
  late final _WholeTableSelectionDelegate _delegate =
      _WholeTableSelectionDelegate(
        selectedText: widget.selectedText,
        columnCount: widget.columnCount,
        cellTexts: widget.cellTexts,
      );
  bool _selected = false;
  Set<int> _selectedCells = const <int>{};

  /// 格内字符选区自己的重绘信号：单击落光标、Shift+方向键直接派发选区事件，
  /// 外层选区容器收不到变化通知，靠它把各格的高亮层刷新到最新选区。
  final _CellHighlightSignal _cellHighlight = _CellHighlightSignal();

  /// 表格键盘选字：单击单元格落一个折叠选区，再用 Shift+方向键逐字扩展。
  ///
  /// 只读 Markdown 表格里的文字是普通 `Text`，没有输入框的光标，
  /// `SelectionArea` 本身也不支持「点击落光标再键盘选字」。这里用表级焦点补上：
  /// 单击落点定位到格内字符，Shift+左右键逐字扩展，Ctrl+C 复制当前选区。
  final FocusNode _caretFocusNode = FocusNode(
    debugLabel: 'markdown-table-caret',
  );
  int _caretCell = -1;
  int _caretOffset = 0;
  int _selAnchorCell = -1;
  int _selAnchorOffset = 0;
  int _selFocusCell = -1;
  int _selFocusOffset = 0;
  Offset? _tapDownPosition;
  bool _tapMoved = false;
  int _lastTapMs = 0;
  Offset? _lastTapPosition;

  @override
  void initState() {
    super.initState();
    _delegate.cells = List.generate(
      widget.rowCount * widget.columnCount,
      (index) => _TableCellRegistrar(_delegate, index),
    );
    _delegate.addListener(_handleSelectionChanged);
    widget.registry.add(_delegate);
    // 应用任何地方按下都要判断这张表是否该让位：不只是本视图内的正文，
    // 侧栏、菜单、对话框里的点击同样要收起表内选中。
    NotemarkPointerSignal.instance.addListener(_handleGlobalPointerDown);
  }

  void _handleGlobalPointerDown(PointerDownEvent event) {
    _delegate.clearIfOutside(event.position);
  }

  RenderParagraph? _paragraphOf(int cell) {
    if (cell < 0 || cell >= _delegate.cells.length) return null;
    final BuildContext? context = _delegate.cells[cell].key.currentContext;
    final RenderObject? root = context?.findRenderObject();
    if (root == null) return null;
    RenderParagraph? paragraph;
    void visit(RenderObject node) {
      if (paragraph != null) return;
      if (node is RenderParagraph) {
        paragraph = node;
        return;
      }
      node.visitChildren(visit);
    }

    visit(root);
    return paragraph;
  }

  Selectable? _selectableOf(int cell) {
    for (final Selectable selectable in _delegate.selectables) {
      if (_delegate._gridIndex[selectable] == cell) return selectable;
    }
    return null;
  }

  (int, int)? _cellOffsetAt(Offset global) {
    for (int cell = 0; cell < _delegate.cells.length; cell++) {
      final Rect? rect = _delegate._cellRect(cell);
      if (rect == null || !rect.contains(global)) continue;
      final RenderParagraph? paragraph = _paragraphOf(cell);
      if (paragraph == null) continue;
      final TextPosition position = paragraph.getPositionForOffset(
        paragraph.globalToLocal(global),
      );
      return (cell, position.offset);
    }
    return null;
  }

  Offset? _pointForOffset(int cell, int offset) {
    final RenderParagraph? paragraph = _paragraphOf(cell);
    if (paragraph == null) return null;
    final int clamped = offset.clamp(0, paragraph.text.toPlainText().length);
    final Offset local = paragraph.getOffsetForCaret(
      TextPosition(offset: clamped),
      Rect.zero,
    );
    return paragraph.localToGlobal(local);
  }

  /// 单击单元格：把折叠选区落到点中的字符上，并拿到焦点以接住后续键盘。
  void _placeCaret(Offset global) {
    final (int, int)? hit = _cellOffsetAt(global);
    if (hit == null) return;
    _caretFocusNode.requestFocus();
    _caretCell = hit.$1;
    _caretOffset = hit.$2;
    _selAnchorCell = _selFocusCell = _caretCell;
    _selAnchorOffset = _selFocusOffset = _caretOffset;
    _delegate._isSelected = false;
    _paintCaretSelection();
  }

  /// 把当前起点/终点选区派发给各格文字，让高亮真正画出来。
  void _paintCaretSelection() {
    for (final Selectable selectable in _delegate.selectables) {
      selectable.dispatchSelectionEvent(const ClearSelectionEvent());
    }
    if (_selAnchorCell < 0 || _selFocusCell < 0) {
      _delegate._setSelectedCells(const <int>{});
      return;
    }
    // 按 (格号, 格内偏移) 的字典序定前后，反向拖/左移也能画对。
    final bool forward =
        _selAnchorCell < _selFocusCell ||
        (_selAnchorCell == _selFocusCell &&
            _selAnchorOffset <= _selFocusOffset);
    final int startCell = forward ? _selAnchorCell : _selFocusCell;
    final int startOffset = forward ? _selAnchorOffset : _selFocusOffset;
    final int endCell = forward ? _selFocusCell : _selAnchorCell;
    final int endOffset = forward ? _selFocusOffset : _selAnchorOffset;
    // 同步到 delegate：复制（getSelectedContent）以它为准，否则外层选区容器
    // 会按整块/整格返回，逐字选区复制出来就变成整格文字。
    _delegate._isSelected = false;
    _delegate._anchorCell = startCell;
    _delegate._anchorOffset = startOffset;
    _delegate._focusCell = endCell;
    _delegate._focusOffset = endOffset;
    // 跨格时范围内的格一律整格选中：与拖选、复制同一口径。
    final bool wholeCells = startCell != endCell;
    for (int cell = startCell; cell <= endCell; cell++) {
      final Selectable? selectable = _selectableOf(cell);
      if (selectable == null) continue;
      final int textLength = widget.cellTexts[cell].length;
      if (wholeCells) {
        selectable.dispatchSelectionEvent(const SelectAllSelectionEvent());
        continue;
      }
      final Offset? from = _pointForOffset(
        cell,
        startOffset.clamp(0, textLength),
      );
      final Offset? to = _pointForOffset(cell, endOffset.clamp(0, textLength));
      if (from != null && to != null) {
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(globalPosition: from),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(globalPosition: to),
        );
      }
    }
    _delegate._updateWholeCells();
    _cellHighlight.ping();
  }

  /// 在当前格内按字符移动端点；跨过格边界时接到相邻格。
  void _moveCaret(int delta) {
    if (_selFocusCell < 0) return;
    int cell = _selFocusCell;
    int offset = _selFocusOffset + delta;
    while (offset < 0 && cell > 0) {
      cell -= 1;
      offset += widget.cellTexts[cell].length;
    }
    while (offset > widget.cellTexts[cell].length &&
        cell < widget.cellTexts.length - 1) {
      offset -= widget.cellTexts[cell].length;
      cell += 1;
    }
    _selFocusCell = cell;
    _selFocusOffset = offset.clamp(0, widget.cellTexts[cell].length);
    _placeCaretDone();
  }

  void _placeCaretDone() {
    _paintCaretSelection();
  }

  KeyEventResult _handleCaretKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final LogicalKeyboardKey key = event.logicalKey;
    if (keyboard.isControlPressed &&
        (key == LogicalKeyboardKey.keyC || key == LogicalKeyboardKey.insert)) {
      final String? text = _delegate.getSelectedContent()?.plainText;
      if (text != null && text.isNotEmpty) {
        unawaited(Clipboard.setData(ClipboardData(text: text)));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (keyboard.isControlPressed && key == LogicalKeyboardKey.keyA) {
      final int lastCell = widget.cellTexts.length - 1;
      if (lastCell < 0) return KeyEventResult.ignored;
      _selAnchorCell = 0;
      _selAnchorOffset = 0;
      _selFocusCell = lastCell;
      _selFocusOffset = widget.cellTexts[lastCell].length;
      _delegate._isSelected = false;
      _paintCaretSelection();
      return KeyEventResult.handled;
    }
    if (_selFocusCell < 0) return KeyEventResult.ignored;
    final bool shift = keyboard.isShiftPressed;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _moveCaret(-1);
      if (!shift) {
        _selAnchorCell = _selFocusCell;
        _selAnchorOffset = _selFocusOffset;
        _paintCaretSelection();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _moveCaret(1);
      if (!shift) {
        _selAnchorCell = _selFocusCell;
        _selAnchorOffset = _selFocusOffset;
        _paintCaretSelection();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void didUpdateWidget(covariant _WholeTableSelectionContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _delegate.selectedText = widget.selectedText;
    _delegate.columnCount = widget.columnCount;
    _delegate.cellTexts = widget.cellTexts;
    if (!identical(oldWidget.registry, widget.registry)) {
      oldWidget.registry.remove(_delegate);
      widget.registry.add(_delegate);
    }
  }

  @override
  void dispose() {
    NotemarkPointerSignal.instance.removeListener(_handleGlobalPointerDown);
    widget.registry.remove(_delegate);
    _delegate.removeListener(_handleSelectionChanged);
    _delegate.dispose();
    _caretFocusNode.dispose();
    _cellHighlight.dispose();
    super.dispose();
  }

  void _handleSelectionChanged() {
    // 格内拖选每次端点变化都要刷新字形选区高亮：格子不铺整格底色时，
    // 选中范围只靠这一层表现。
    _cellHighlight.ping();
    final bool selected = _delegate.wholeTableSelected;
    final Set<int> cells = _delegate.selectedCells;
    final bool cellsChanged =
        cells.length != _selectedCells.length ||
        !cells.every(_selectedCells.contains);
    if (selected == _selected && !cellsChanged) return;
    setState(() {
      _selected = selected;
      _selectedCells = cells;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _caretFocusNode,
      onKeyEvent: _handleCaretKey,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (PointerDownEvent event) {
          _tapDownPosition = event.position;
          _tapMoved = false;
        },
        onPointerMove: (PointerMoveEvent event) {
          final Offset? down = _tapDownPosition;
          if (down != null && (event.position - down).distance > 4) {
            _tapMoved = true;
          }
        },
        onPointerUp: (PointerUpEvent event) {
          final Offset? down = _tapDownPosition;
          _tapDownPosition = null;
          // 只把「没有拖动的单击」当落光标；拖动交给 SelectionArea 选字。
          if (down != null && !_tapMoved) {
            final Offset position = event.position;
            final int now = DateTime.now().millisecondsSinceEpoch;
            final Offset? last = _lastTapPosition;
            final bool doubleTap =
                last != null &&
                now - _lastTapMs < 350 &&
                (position - last).distance < 8;
            _lastTapMs = now;
            _lastTapPosition = position;
            // 双击/三击交给 SelectionArea 选词/选段，不能把它再收成光标。
            if (!doubleTap) {
              // 延到帧末：先把这一次指针交给 SelectionArea 处理完，再落光标，
              // 否则随后它自己的抬起清选区会把刚落的折叠选区抹掉。
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _placeCaret(position);
              });
            }
          }
        },
        onPointerCancel: (_) {
          _tapDownPosition = null;
          _tapMoved = false;
        },
        // 只有格内键盘选字由表格持焦；鼠标拖选由外层共享选区提供。
        child: WindowsTextSelectionBridge.wrap(
          changes: Listenable.merge([_caretFocusNode, _cellHighlight]),
          selectedText: () => _caretFocusNode.hasPrimaryFocus
              ? _delegate.getSelectedContent()?.plainText
              : null,
          child: SelectionContainer(
            delegate: _delegate,
            child: widget.builder(
              context,
              _selected,
              _selectedCells,
              _delegate.cells,
              _cellHighlight,
            ),
          ),
        ),
      ),
    );
  }
}

/// 只发信号的 [ChangeNotifier]：表格格内字符选区变化时用来重绘各格高亮层。
class _CellHighlightSignal extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// 被合并覆盖的格和空格没有文字片段，不能把片段序号当成网格序号。
class _TableCellRegistrar implements SelectionRegistrar {
  _TableCellRegistrar(this.owner, this.index);

  final _WholeTableSelectionDelegate owner;
  final int index;
  final key = GlobalKey();

  @override
  void add(Selectable selectable) {
    owner._gridIndex[selectable] = index;
    owner.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    owner.remove(selectable);
    owner._gridIndex.remove(selectable);
  }
}

/// 表格选区容器：区分「外部拖入」与「内部起拖」两种来源。
///
/// 起点落在表格外（从正文拖进来）时把选区归一成整表全选或清空，鼠标停在表格
/// 任意一行一列都是同一个结果；起点落在表格内时完全不干预，交给子文本按字符
/// 生成选区，拖过其它格就把那些格里的文字一并选中。
class _WholeTableSelectionDelegate
    extends MultiSelectableSelectionContainerDelegate {
  _WholeTableSelectionDelegate({
    required this.selectedText,
    required this.columnCount,
    required this.cellTexts,
  });

  /// 整表纯文本；整表选中时作为复制内容。
  String selectedText;

  /// 表格列数：格内拖选的复制内容按行分组。
  int columnCount;

  /// 各格全文（行优先），复制内容按它截取。
  List<String> cellTexts;

  late final List<_TableCellRegistrar> cells;
  final _gridIndex = <Selectable, int>{};

  @override
  Comparator<Selectable> get compareOrder =>
      (a, b) => _gridIndex[a]!.compareTo(_gridIndex[b]!);

  bool _isSelected = false;

  /// 本次跨格拖选的行列矩形；格内选字与无选区时为 null。
  ///
  /// 铺色、复制与各格的整格选区都以它为准：三者出自同一份矩形，不会出现
  /// 「看到选中了、复制却没有」这类不一致。
  TableRange? _range;

  /// 拖选两端：格序号（行优先）与格内字符偏移；-1 表示该端不在格上。
  int _anchorCell = -1;
  int _anchorOffset = 0;
  int _focusCell = -1;
  int _focusOffset = 0;

  /// 格内拖选覆盖到的格序号（行优先）：容器按它给每格铺同一层选区实色。
  Set<int> _selectedCells = const <int>{};
  Set<int> get selectedCells => _selectedCells;

  /// 是否处于「整表选中」：由外部拖入表格时成立。格内拖选不改变它。
  bool get wholeTableSelected => _isSelected;

  /// 本次拖选的起点是否落在表格内。[SelectionEventType.startEdgeUpdate] 时更新。
  bool _startedInside = false;
  Offset? _adjustedStartEdge;
  Offset? _adjustedEndEdge;

  @override
  void ensureChildUpdated(Selectable selectable) {
    if (_isSelected) {
      dispatchSelectionEventToChild(
        selectable,
        const SelectAllSelectionEvent(),
      );
    }
  }

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) {
    // 双击落在格子文字上时按词选择那一格里的词；整表选中仍走外部拖入。
    _anchorCell = _focusCell = -1;
    _isSelected = false;
    _range = null;
    _setSelectedCells(const <int>{});
    return super.handleSelectWord(event);
  }

  @override
  SelectionResult handleSelectAll(SelectAllSelectionEvent event) {
    final bool changed = !_isSelected;
    _isSelected = true;
    _setSelectedCells(const <int>{});
    if (changed) notifyListeners();
    return super.handleSelectAll(event);
  }

  @override
  SelectionResult handleClearSelection(ClearSelectionEvent event) {
    final bool changed = _isSelected || _anchorCell >= 0 || _focusCell >= 0;
    _isSelected = false;
    _anchorCell = -1;
    _focusCell = -1;
    _range = null;
    _setSelectedCells(const <int>{});
    if (changed) notifyListeners();
    return super.handleClearSelection(event);
  }

  /// 落点在本表之外时清掉表内的选中（整表选中与格内字符选区一起）。
  ///
  /// 点正文或表格旁边时，外围选区容器不会把清除事件派到这张表上（它只发给
  /// 真正命中的那个选择单元），表内的选中色就会一直挂着。由宿主在指针按下时
  /// 按表矩形逐个通知。
  void clearIfOutside(Offset globalPosition) {
    if (selectables.isEmpty && !_isSelected) return;
    if (containerSize.isEmpty) return;
    final Rect rect = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & containerSize,
    );
    if (rect.contains(globalPosition)) return;
    clearInternalSelection();
  }

  /// 收起表内的选中：整表选中、拖选两端与各格自己的选区一起收。
  void clearInternalSelection() {
    final bool had =
        _isSelected ||
        _selectedCells.isNotEmpty ||
        _anchorCell >= 0 ||
        _focusCell >= 0;
    if (!had) return;
    _isSelected = false;
    _anchorCell = -1;
    _focusCell = -1;
    _range = null;
    _setSelectedCells(const <int>{});
    for (final Selectable selectable in selectables) {
      selectable.dispatchSelectionEvent(const ClearSelectionEvent());
    }
    notifyListeners();
  }

  void _setSelectedCells(Set<int> cells) {
    final bool same =
        cells.length == _selectedCells.length &&
        cells.every(_selectedCells.contains);
    if (same) return;
    _selectedCells = cells;
    notifyListeners();
  }

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    final Rect containerRect = Rect.fromLTWH(
      0,
      0,
      containerSize.width,
      containerSize.height,
    );
    final Matrix4 globalToLocal = getTransformTo(null)..invert();
    final Offset localOffset = MatrixUtils.transformPoint(
      globalToLocal,
      event.globalPosition,
    );
    final Offset adjustOffset = SelectionUtils.adjustDragOffset(
      containerRect,
      localOffset,
    );
    if (event.type == SelectionEventType.startEdgeUpdate) {
      // 起点按未调整的落点判定：落在容器外的点会被吸附到边界，不能拿吸附后
      // 的位置区分「外部拖入」与「内部起拖」。只要起点落在某格的范围里（含
      // 格子内边距）就是格内起拖；落在格间边框、表格留白或表格外才按整表。
      _startedInside = _hitTestCellAt(localOffset);

      _adjustedStartEdge = adjustOffset;
      _adjustedEndEdge = null;
    } else {
      _adjustedEndEdge = adjustOffset;
    }
    if (_startedInside) {
      // 内部起拖：按格生成字符选区，拖过相邻格就把它们里的文字一并带上。
      // 整表选中标记同时让位：内部拖选不是整表选中，表格不能整块铺色。
      final bool wasSelected = _isSelected;
      _isSelected = false;
      final SelectionResult result = _applyInsideSelection(
        _adjustedStartEdge ?? localOffset,
        adjustOffset,
      );
      if (wasSelected) notifyListeners();
      return result;
    }
    if (_adjustedStartEdge != null && _adjustedEndEdge != null) {
      final Rect selectionRect = Rect.fromPoints(
        _adjustedStartEdge!,
        _adjustedEndEdge!,
      );
      if (!selectionRect.intersect(containerRect).isEmpty) {
        handleSelectAll(const SelectAllSelectionEvent());
      } else {
        super.handleClearSelection(const ClearSelectionEvent());
      }
    } else {
      super.handleClearSelection(const ClearSelectionEvent());
    }
    return SelectionUtils.getResultBasedOnRect(containerRect, localOffset);
  }

  @override
  SelectedContent? getSelectedContent() {
    if (_isSelected) {
      return SelectedContent(plainText: selectedText);
    }
    // 格内拖选：按拖选两端在格里的字符偏移截取各格文字，行内用制表符、
    // 行间用换行拼起来——与编辑器里表格选区的复制结果同一口径。
    // 各格自己的选区状态只负责画高亮，复制不依赖它：拖选结束后子选区可能
    // 被外围选区容器收走，但拖选两端不会变。
    if (_anchorCell < 0 || _focusCell < 0) return super.getSelectedContent();
    final String? text = _selectionText();
    if (text == null || text.isEmpty) return null;
    return SelectedContent(plainText: text);
  }

  /// 按拖选两端截取的纯文本；没有拖选时返回 null。
  ///
  /// 跨格时按行列矩形取整格文字：拖着看到哪几格，复制到的就是哪几格。
  /// 起止落在同一格时按字符截取，格内选字与单击落点都走这一支。
  String? _selectionText() {
    if (_anchorCell < 0 || _focusCell < 0) return null;
    final int columns = math.max(1, columnCount);
    final TableRange? range = _range;
    if (range != null) {
      return <String>[
        for (int row = range.top; row <= range.bottom; row++)
          <String>[
            for (int column = range.left; column <= range.right; column++)
              _cellTextAt(row * columns + column),
          ].join('\t'),
      ].join('\n');
    }
    final int first = _anchorCell;
    final int last = _focusCell;
    final List<String> lines = <String>[];
    for (int index = first; index <= last; index++) {
      final String text = _cellTextAt(index);
      final int start = index == first
          ? _anchorOffset.clamp(0, text.length)
          : 0;
      final int end = index == last
          ? _focusOffset.clamp(0, text.length)
          : text.length;
      final String part = end > start ? text.substring(start, end) : '';
      // 行首（包括拖选起点之后的换行）开新行，其余格接在当前行后面。
      if (index == first || index % columns == 0) {
        lines.add(part);
      } else {
        lines[lines.length - 1] = '${lines.last}\t$part';
      }
    }
    if (lines.isEmpty) return null;
    return lines.join('\n');
  }

  /// 某一格（行优先序号）的全文；序号越界时按空串处理。
  String _cellTextAt(int index) =>
      index >= 0 && index < cellTexts.length ? cellTexts[index] : '';

  /// 落点是否落在某个格子的范围里（含格子内边距，未调整的容器局部坐标）。
  ///
  /// 按格子矩形而不是文字行框判定：字上下的行距、格子上下的内边距都是「在
  /// 这一格里」的位置，按住那里起拖就应该是格内选字，不能因为没压到字形而
  /// 整表铺色。
  bool _hitTestCellAt(Offset localOffset) {
    if (cells.isEmpty) return false;
    final Offset global = MatrixUtils.transformPoint(
      getTransformTo(null),
      localOffset,
    );
    for (int index = 0; index < cells.length; index++) {
      final Rect? rect = _cellRect(index);
      if (rect != null && rect.contains(global)) return true;
    }
    return false;
  }

  /// 某格在屏幕坐标上的矩形；格子还没上屏时返回 null。
  Rect? _cellRect(int index) {
    if (index < 0 || index >= cells.length) return null;
    final BuildContext? context = cells[index].key.currentContext;
    final RenderObject? object = context?.findRenderObject();
    if (object is! RenderBox || !object.hasSize) return null;
    return MatrixUtils.transformRect(
      object.getTransformTo(null),
      Offset.zero & object.size,
    );
  }

  /// 把拖选落成各格自己的字符选区。
  ///
  /// 起止在同一格时按字符从落点选到落点；跨出这一格之后整段按行列矩形取
  /// 整格，端点格不再按落点截半格。铺色与复制都以同一份矩形为准。
  SelectionResult _applyInsideSelection(Offset startLocal, Offset endLocal) {
    if (selectables.isEmpty) return SelectionResult.none;
    final toGlobal = getTransformTo(null);
    final start = MatrixUtils.transformPoint(toGlobal, startLocal);
    final end = MatrixUtils.transformPoint(toGlobal, endLocal);
    final a = _nearestCell(start);
    final b = _nearestCell(end);
    if (a < 0 || b < 0) return SelectionResult.none;

    // 网格序号用于铺色和复制；Flutter 的边界序号只指向实际注册的文字。
    final first = math.min(a, b);
    final last = math.max(a, b);
    _anchorCell = first;
    _anchorOffset = 0;
    _focusCell = last;
    _focusOffset = cellTexts[last].length;
    // 范围按行列矩形算：行优先序号区间会连带选中起点行右侧、终点行左侧
    // 那些根本没拖到的格，复制又不含它们，高亮与复制就对不上。
    final int columns = math.max(1, columnCount);
    final TableRange? range = first == last
        ? null
        : TableRange(
            startRow: first ~/ columns,
            startColumn: first % columns,
            endRow: last ~/ columns,
            endColumn: last % columns,
          );
    _range = range;
    int firstText = -1;
    int lastText = -1;
    for (int i = 0; i < selectables.length; i++) {
      final selectable = selectables[i];
      final cell = _gridIndex[selectable]!;
      // 格内选字只有起点那一格参与；跨格时按行列矩形判定。
      final bool inRange = range == null
          ? cell == first
          : range.contains(cell ~/ columns, cell % columns);
      if (!inRange) {
        selectable.dispatchSelectionEvent(const ClearSelectionEvent());
        continue;
      }
      if (firstText < 0) firstText = i;
      lastText = i;
      if (first == last) {
        // 格内选字：起止都落在这一个格里，按落点选字符。
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(globalPosition: start),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(globalPosition: end),
        );
        final selection = selectable.getSelection();
        if (selection != null) {
          _anchorOffset = math.min(selection.startOffset, selection.endOffset);
          _focusOffset = math.max(selection.startOffset, selection.endOffset);
        }
        continue;
      }
      // 跨格：范围内的格一律整格选中，含两端格。
      selectable.dispatchSelectionEvent(const SelectAllSelectionEvent());
    }
    currentSelectionStartIndex = firstText;
    currentSelectionEndIndex = lastText;
    _updateWholeCells();
    return SelectionResult.none;
  }

  /// 跨格拖选覆盖到的格：按行列矩形范围铺整格色，与编辑器同一口径。
  ///
  /// 格只要落在拖选范围里就整格铺色：跨格这一段整格选中，铺色与复制同源。
  ///
  /// 范围必须按「行 × 列」算，不能用行优先的网格序号线性区间：序号区间会把
  /// 起点行右侧、终点行左侧那些根本没拖到的格一起铺上（表格越宽越明显）。
  ///
  /// 格内选字（起止在同一格）不铺整格色：那一格只显示字符选区。
  void _updateWholeCells() {
    final TableRange? range = _range;
    if (range == null) {
      _setSelectedCells(const <int>{});
      return;
    }
    final int columns = math.max(1, columnCount);
    _setSelectedCells(<int>{
      for (int row = range.top; row <= range.bottom; row++)
        for (int column = range.left; column <= range.right; column++)
          row * columns + column,
    });
  }

  /// 空格与合并格按实际边界命中；拖到边框或表外时使用最近的格。
  int _nearestCell(Offset point) {
    int nearest = -1;
    double best = double.infinity;
    for (int i = 0; i < cells.length; i++) {
      final rect = _cellRect(i);
      if (rect == null || rect.isEmpty) continue;
      if (rect.contains(point)) return i;
      final dx = point.dx - point.dx.clamp(rect.left, rect.right);
      final dy = point.dy - point.dy.clamp(rect.top, rect.bottom);
      final distance = dx * dx + dy * dy;
      if (distance < best) {
        best = distance;
        nearest = i;
      }
    }
    return nearest;
  }
}


/// 悬停高亮重绘信号：只通知高亮层重画，不重建正文子树。
class _LinkHoverSignal extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// 只读渲染里链接悬停的高亮层：在 [RenderParagraph] 的字形矩形上铺浅底。
///
/// 段落本身不因悬停而改变文本样式或重建——高亮画在段落之上的独立画笔层，
/// 不影响拖选、复制与已有的行内样式。
class _LinkHighlightPaint extends StatefulWidget {
  const _LinkHighlightPaint({
    required this.child,
    required this.highlightOf,
    required this.signal,
    required this.color,
  });

  final Widget child;

  /// 当前悬停目标；只读它的区间与命中的段落。
  final LinkHoverTarget? Function() highlightOf;

  /// 高亮变化信号。
  final Listenable signal;

  final Color color;

  @override
  State<_LinkHighlightPaint> createState() => _LinkHighlightPaintState();
}

class _LinkHighlightPaintState extends State<_LinkHighlightPaint> {
  @override
  void initState() {
    super.initState();
    widget.signal.addListener(_handleSignal);
  }

  @override
  void didUpdateWidget(covariant _LinkHighlightPaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.signal, widget.signal)) {
      oldWidget.signal.removeListener(_handleSignal);
      widget.signal.addListener(_handleSignal);
    }
  }

  @override
  void dispose() {
    widget.signal.removeListener(_handleSignal);
    super.dispose();
  }

  void _handleSignal() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return _LinkHighlightBox(
      target: widget.highlightOf(),
      color: widget.color,
      child: widget.child,
    );
  }
}

/// 高亮画笔层：包住一段文字，把悬停链接的字形矩形铺上浅底。
class _LinkHighlightBox extends SingleChildRenderObjectWidget {
  const _LinkHighlightBox({
    required this.target,
    required this.color,
    required Widget super.child,
  });

  final LinkHoverTarget? target;
  final Color color;

  @override
  _RenderLinkHighlightBox createRenderObject(BuildContext context) =>
      _RenderLinkHighlightBox(target: target, color: color);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLinkHighlightBox renderObject,
  ) {
    renderObject
      ..target = target
      ..color = color;
  }
}

class _RenderLinkHighlightBox extends RenderProxyBox {
  _RenderLinkHighlightBox({this.target, required this.color});

  LinkHoverTarget? target;
  Color color;

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintHighlight(context, offset);
    super.paint(context, offset);
  }

  void _paintHighlight(PaintingContext context, Offset offset) {
    final LinkHoverTarget? current = target;
    final TextRange? range = current?.range;
    final Object? anchor = current?.anchor;
    if (current == null || range == null || anchor is! RenderParagraph) {
      return;
    }
    if (!anchor.attached || !anchor.hasSize) return;
    // 高亮只属于指针所在的那个段落：锚点不在本子树里就不画。
    if (_paragraphUnder(this) != anchor) return;
    final List<Rect> rects = linkSpanRects(anchor, range);
    if (rects.isEmpty) return;
    final Matrix4 transform = anchor.getTransformTo(this);
    final Paint paint = Paint()..color = color;
    for (final Rect rect in rects) {
      final Rect host = MatrixUtils.transformRect(transform, rect);
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(host.shift(offset), const Radius.circular(2)),
        paint,
      );
    }
  }

  /// 本子树里唯一的 [RenderParagraph]（段落、标题、列表项各有一个）。
  RenderParagraph? _paragraphUnder(RenderObject root) {
    RenderParagraph? found;
    void visit(RenderObject node) {
      if (found != null) return;
      if (node is RenderParagraph) {
        found = node;
        return;
      }
      node.visitChildren(visit);
    }

    visit(root);
    return found;
  }
}
