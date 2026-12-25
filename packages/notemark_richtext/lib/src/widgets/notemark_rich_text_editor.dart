import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../controller/notemark_rich_text_controller.dart';
import '../codecs/html_codec.dart';
import '../codecs/html_table_codec.dart';
import '../codecs/markdown_codec.dart';
import '../core/model/block_node.dart';
import '../core/model/block_type.dart';
import '../core/model/comment_model.dart';
import '../core/model/inline_node.dart';
import '../core/model/document_position.dart';
import '../core/model/list_numbering.dart';
import '../core/model/rich_text_document.dart';
import '../core/model/table_model.dart';
import '../mermaid/widgets/mermaid_diagram.dart';
import 'media_selection.dart';
import 'image_source.dart';
import 'inline_code_style.dart';
import 'rich_clipboard_data.dart';
import 'code_highlighting.dart';
import 'editor_navigation_panels.dart';
import 'formula_view.dart';
import 'link_hover_popup.dart';
import 'link_hover_region.dart';
import 'rich_text_color_picker_dialog.dart';
import 'table_layout.dart';
import '../core/commands/block_commands.dart';
import '../core/commands/extra_commands.dart';
import '../core/commands/inline_commands.dart';
import '../core/commands/media_commands.dart';
import '../core/commands/text_commands.dart';

part 'editor_tool_actions.dart';
part 'editor_context_menu.dart';

/// 块级富文本编辑器组件。
class NotemarkRichTextEditor extends StatefulWidget {
  const NotemarkRichTextEditor({
    super.key,
    required this.controller,
    this.readOnly = false,
    this.autofocus = false,
    this.showToolbar = true,
    this.toolbarTrailing,
    this.toolbarMenuBuilder,
    this.onToolbarMenuSelected,
    this.placeholder = '开始记录…',
    this.onChanged,
    this.onSave,
    this.onFocusLost,
    this.textStyle,
    this.onOpenFile,
    this.onReadRichClipboard,
    this.onWriteRichClipboard,
    this.onPickImage,
    this.onPickFile,
    this.onImportMediaPaths,
    this.imageSourceResolver,
  });

  final NotemarkRichTextController controller;
  final bool readOnly;
  final bool autofocus;
  final bool showToolbar;

  /// 宿主提供的保存、批注等操作，固定在工具栏右侧。
  final Widget? toolbarTrailing;
  final List<PopupMenuEntry<String>> Function(BuildContext)? toolbarMenuBuilder;
  final ValueChanged<String>? onToolbarMenuSelected;
  final String placeholder;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onSave;

  /// 正文编辑区失去焦点时回调（焦点从编辑器内的任一输入框完全离开）。
  ///
  /// 宿主用它做「焦点消失后保存」：不再按输入停顿落盘，而是等用户真正离开
  /// 编辑区。只在焦点从「有」变为「无」时触发一次，编辑器内部换块不触发。
  final VoidCallback? onFocusLost;
  final TextStyle? textStyle;

  /// 点击文件块时的打开回调；由宿主接入系统「打开方式」。
  final ValueChanged<String>? onOpenFile;

  /// 读取系统富剪贴板（图片、文件、HTML）；为空时回退到 Flutter 文本剪贴板。
  final Future<RichClipboardData?> Function()? onReadRichClipboard;

  /// 把复制内容写入系统剪贴板（[html] 供外部应用保留格式，[text] 为纯文本）。
  /// 为空时回退为只写纯文本到 Flutter 文本剪贴板。
  final Future<void> Function(String html, String text)? onWriteRichClipboard;

  /// 选择本地图片并返回附件引用；未提供或取消时只提示，不再弹出地址输入。
  final Future<MediaSelection?> Function()? onPickImage;

  /// 选择本地文件并返回附件引用；为空时回退到字段输入。
  final Future<MediaSelection?> Function()? onPickFile;

  /// 粘贴或拖入本地文件时，由宿主复制进空间附件目录并登记，再返回可用于插入的引用。
  final Future<List<MediaSelection>> Function(List<String> paths)?
  onImportMediaPaths;

  /// 宿主提供的图片路径解析器；文件预览和富文本编辑可共用路径语义。
  final String Function(String source)? imageSourceResolver;

  @override
  State<NotemarkRichTextEditor> createState() => _NotemarkRichTextEditorState();
}

/// 编辑区空白处的兜底点击识别器。
///
/// 落点在真实输入区内时它根本不加入手势竞技场：外层点击识别器与输入框
/// 自己的拖选手势在同一场里竞争时，输入框的拖选只更新第一步就停住
/// （表现为块内横向拖选只选中一个字）。空白、行间留白与正文栏外两侧
/// 仍由它接住，落点按最近文字聚焦。
class _BlankAreaTapGestureRecognizer extends TapGestureRecognizer {
  _BlankAreaTapGestureRecognizer({required this.isEditableAt});

  /// 该全局落点是否落在真实输入区内。
  final bool Function(Offset globalPosition) isEditableAt;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (isEditableAt(event.position)) {
      return false;
    }
    return super.isPointerAllowed(event);
  }
}

class _NotemarkRichTextEditorState extends State<NotemarkRichTextEditor> {
  final Map<String, TextEditingController> _textControllers =
      <String, TextEditingController>{};
  final Map<String, FocusNode> _focusNodes = <String, FocusNode>{};
  final Map<String, TextEditingController> _cellControllers =
      <String, TextEditingController>{};
  final Map<String, FocusNode> _cellFocusNodes = <String, FocusNode>{};

  bool _showFind = false;
  bool _showReplace = false;
  bool _showOutline = false;
  final ValueNotifier<int?> _hoveredBlockIndex = ValueNotifier<int?>(null);

  /// 正在打开行操作菜单的块 ID；菜单打开期间该块的方块保持可见。
  String? _blockMenuBlockId;
  String _findQuery = '';
  final Map<String, bool> _toggleOverrides = <String, bool>{};
  final Set<String> _inlineSourceBlocks = <String>{};

  /// 当前选中的图片块 id；单击图片显示尺寸与对齐工具条。
  String? _selectedImageId;

  static const double _minImageWidth = 120;
  static const double _maxImageHeight = 1200;
  void _refreshEditorTools(VoidCallback action) {
    if (mounted) setState(action);
  }

  late RichTextDocument _lastDocument;
  late Object _documentSession;

  bool _isCurrent(Object session) =>
      mounted && identical(session, widget.controller.documentSession);
  bool _syncing = false;

  /// 表格合并选择：在单元格上拖拽得到的矩形范围（起点与终点为锚点单元格）。
  ({String blockId, int row, int column})? _tableStart;
  ({String blockId, int row, int column})? _tableEnd;
  ({String blockId, String message})? _tableNotice;

  /// 表格单元格的渲染对象：拖拽选行列时按真实矩形命中，合并区域也按
  /// 可见锚点单元格计算。
  final Map<String, GlobalKey> _tableCellKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey<NotemarkTableOverflowState>> _tableOverflowKeys =
      <String, GlobalKey<NotemarkTableOverflowState>>{};

  /// 整张表格容器的渲染对象（含表格工具条与格子留白）。
  ///
  /// 「点击别处收起表格选区」按容器矩形判定落点：点表格工具条（合并、拆分）
  /// 或格子内边距时落点仍在矩形内，选区不该先被收掉。
  final Map<String, GlobalKey> _tableBlockKeys = <String, GlobalKey>{};
  String? _tablePointerBlockId;
  ({int row, int column})? _tablePointerAnchor;
  Offset? _tablePointerDown;
  bool _tablePointerDragging = false;

  /// 指针按在单元格上的这段时间。
  ///
  /// 按下只是「我要从这儿开始」：这一下不该让输入光标先闪出来，写字光标
  /// 属于抬起落定之后；拖选期间同样一直按住，所以按住期间整张表的格子不
  /// 画插入符，抬起即恢复。
  bool _tablePointerHeld = false;

  /// 本次按下是否落在字形排版之外、需要由表格层接管格内选字。
  bool _tableCellDragFromTable = false;

  /// 格内起拖时的字符锚点：按下落在格子留白或行距上时由表格层接管。
  ///
  /// 输入框只认得落在自己排版范围内的按下，按在格子的内边距、字上下行距
  /// 这类「在这一格里、但没压到字形」的位置起拖，字符选区根本不会开始。
  /// 这里记下落点对应的字符位置，格内移动时按字符扩选。
  int? _tableCellDragAnchorOffset;

  /// 跨格拖选期间由表格层独占字符选区。
  ///
  /// 起点格的输入框也在拖选手势里：它会把选中范围按自己的落点重算，跨到
  /// 邻格之后常被算成折叠选区，输入光标就重新闪起来。拖到第二格时关上
  /// 各格的交互式选区，选区只由表格层写入，光标随之消失。
  bool _tableDragOwnsSelection = false;

  /// 跨块拖选：块级渲染对象缓存与指针起点。
  final Map<String, GlobalKey> _blockKeys = <String, GlobalKey>{};

  /// 每块实测高度缓存（按 block id）。
  ///
  /// 视口内布局过一次就记下真实高度；列表把块回收后缓存仍保留，长文档
  /// 拖到视口外时用它能继续换算落点，不依赖块是否还活着。
  final Map<String, double> _blockHeightCache = <String, double>{};

  /// 文档几何：各块相对正文顶部的累计 top 与高度。
  ///
  /// 由 [_ensureBlockGeometry] 按块顺序累加，top 单调递增，是视口外命中的
  /// 唯一依据。
  List<double> _blockTops = const <double>[];
  List<double> _blockHeights = const <double>[];
  bool _geometryDirty = true;

  /// 本次按下是否落在真实输入区内。
  ///
  /// 只有落在输入区内，块内拖选才交给 TextField 原生处理；从正文两侧留白
  /// 或块间留白按下时由外层接管，否则空白处拖不出选区。
  bool _selectionPointerDownOnEditable = false;

  /// 本次按下是否落在滚动条或横向拇指上。
  ///
  /// 滚动条画在内容之上，不属于文字排版：按在它上面拖动只是滚动，整个拖选
  /// 路径都不该启动。不单是「不算输入区”——落点在输入区外本来就由外层接管
  /// 拖选（空白处拖得出选区），滚动条必须直接跳过。
  bool _selectionPointerDownOnScrollbar = false;

  /// 当前已挂载（视口内）的块索引，升序。
  ///
  /// 每帧末尾刷新一次：命中测试只遍历这些块，不再对全文逐块查
  /// `currentContext`，长文档拖选不会随块数线性变慢。
  List<int> _mountedBlockIndices = const <int>[];

  /// 本帧是否已安排过已挂载块刷新：一帧只扫一遍，避免块数 × 块数。
  bool _mountedRefreshScheduled = false;

  /// 行首方块手柄的渲染对象缓存：行操作菜单按手柄的实际位置展开。
  final Map<String, GlobalKey> _blockHandleKeys = <String, GlobalKey>{};

  /// 指针当前悬停的链接：编辑区给它铺一层与 agent 页面一致的悬停底色。
  EditorLinkRange? _hoveredLink;

  /// 一次可能落在站内链接上的按下；抬起时仍是同一条链接才算点击。
  EditorLinkRange? _linkTapCandidate;
  Offset? _linkTapDown;

  /// 用户拖出的跨块选区。
  ///
  /// 输入框自身的选区变化（包括键入时末端局部选区折叠）会把文档选区改写成
  /// 单块，单靠 [NotemarkRichTextController.selection] 在 `onChanged` 里已经
  /// 看不到跨块范围。这里在拖选时另存一份，只在用户重新落点或执行命令后清掉，
  /// 让键入、粘贴与退格都按完整选区处理。
  DocumentSelection? _crossBlockSelection;

  /// 当前应当参与编辑与剪贴板动作的选区。
  ///
  /// 拖选之后输入框聚焦可能把文档选区收缩成末端单块；只要用户还没有重新
  /// 落点，跨块选区就仍是「看到的那一段」，快捷键与菜单都应按它执行。
  DocumentSelection get _effectiveSelection =>
      _crossBlockSelection ?? widget.controller.selection;

  // 普通段内、格内选择由 EditableText 自己报告。跨块、跨格以及从留白
  // 起拖时，输入框中的局部范围不足以代表屏幕上高亮的完整文本。
  bool get _ownsTextSelection {
    final selection = _effectiveSelection;
    return _hasTableSelection ||
        (!selection.isCollapsed &&
            (_selectionDragging ||
                selection.anchor.blockIndex != selection.extent.blockIndex));
  }

  String? _windowsSelectionText() {
    if (!_ownsTextSelection ||
        (!_editorRootFocusNode.hasPrimaryFocus && !_editorHasFocus)) {
      return null;
    }
    if (_hasTableSelection) return _tableSelectionClipboardText();
    return widget.controller.selectedText(range: _effectiveSelection);
  }

  Widget _editorField({required FocusNode focusNode, required Widget child}) {
    final field = NotemarkSecondaryTapInterceptor(
      onSecondaryTap: _showEditorContextMenu,
      child: child,
    );
    if (!WindowsTextSelectionBridge.supported) return field;
    // 只撤下当前输入框的局部语义，保留其真实焦点、组字连接与其他控件。
    return ExcludeSemantics(
      excluding: focusNode.hasPrimaryFocus && _ownsTextSelection,
      child: field,
    );
  }

  /// 上一帧编辑区是否持有焦点；用于只在「有 → 无」跳变时回调 [onFocusLost]。
  bool _hadEditorFocus = false;

  /// 工具栏各下拉按钮的渲染对象：菜单锚在各自的下沿。
  final GlobalKey _blockTypeAnchorKey = GlobalKey();
  final GlobalKey _listAnchorKey = GlobalKey();
  final GlobalKey _paragraphAnchorKey = GlobalKey();
  final GlobalKey _insertAnchorKey = GlobalKey();

  /// 块类型按钮的悬停态：只驱动浅底反馈，悬停不展开菜单。
  final ValueNotifier<bool> _blockTypeHovered = ValueNotifier<bool>(false);

  final ScrollController _scroll = ScrollController();

  /// 各正文块已测量的高度：滚动条总高按它累加，不再让框架按已构建子项
  /// 均值外推。子项高矮不一时均值会随已构建集合不断变化，滚动条拇指长度
  /// 因此在滚动中反复伸缩、看起来像内容在反复加载。
  final NotemarkExtentLedger _extents = NotemarkExtentLedger(
    meanBaseline: true,
  );

  /// 上一次构建的条目键顺序：整批换成另一批时丢弃旧实测值与基线。
  List<String> _extentKeys = const <String>[];

  /// 已安排一次「总高变化后重建」：合并到每帧最多一次。
  bool _extentRebuildScheduled = false;

  /// 表格行高的「实际排版下限」：按块 id → 行号 → 最小高度。
  ///
  /// 行高原先只用 TextPainter 预测，可编辑单元格（TextField）因光标余量与
  /// 字体回退，实际排版可能比预测多一行；这里在布局后按真实渲染对象回填，
  /// 保证行高足够、文字不被上下裁。
  final Map<String, Map<int, double>> _tableRowFloors =
      <String, Map<int, double>>{};

  /// 已排队但尚未执行的表格行高重测（每块每帧一次）。
  final Set<String> _tableRowMeasureQueued = <String>{};

  /// 编辑器根焦点：正文输入框都不持焦时由它接住撤销/重做等正文快捷键。
  ///
  /// 输入框自己持焦时由下面的 [CallbackShortcuts] 处理；没有光标（没点进任何
  /// 正文块）时按键原本无处可去，撤销就不触发。根焦点让编辑区本身能接键。
  final FocusNode _editorRootFocusNode = FocusNode(
    debugLabel: 'notemark-rich-editor-root',
  );

  /// 正在因撤销/重做之类重建后恢复焦点：此时编辑器内短暂的失焦不向上报，
  /// 否则会被宿主当成「离开编辑区」误触保存。
  bool _restoringFocus = false;

  /// 正在恢复焦点时忽略的连续失焦标记，避免多帧重复上报。
  bool _focusLossPending = false;
  Offset? _selectionPointerDown;
  bool _selectionDragging = false;
  Offset? _selectionPointerPosition;
  Timer? _selectionScrollTimer;
  final GlobalKey _selectionViewport = GlobalKey();

  /// 外层接管的拖选期间挂着的全局 Ctrl+C 处理器；未接管时为 null。
  ///
  /// 见 [_installOwnedDragCopyHandler]：拖选期间没有任何输入框持有焦点，
  /// 快捷键链收不到按键，只能由全局处理器累住。
  bool Function(KeyEvent)? _ownedDragCopyHandler;

  @override
  void initState() {
    super.initState();
    widget.controller.readOnly = widget.readOnly;
    // 组字状态以输入框自己的组合区间为准：`onChanged` 只在上屏文本与组合串
    // 不同时才触发，漏一次回调就会让标志永久停在 true，退格合并空行、Tab
    // 缩进与自动保存会跟着一起失效。
    widget.controller.composingProbe = _probeComposing;
    widget.controller.addListener(_onControllerChanged);
    // 表格选区在应用任何地方按下时都要判断是否该收起：不只编辑区内部。
    NotemarkPointerSignal.instance.addListener(_handleGlobalPointerDown);
    _scroll.addListener(_clearHoveredBlockOnScroll);
    _documentSession = widget.controller.documentSession;
    _lastDocument = widget.controller.document;
    _syncTextFields();
    if (widget.autofocus) {
      final session = _documentSession;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isCurrent(session)) _focusBlock(0, 0);
      });
    }
  }

  /// 回读当前聚焦输入框的真实组合状态。
  ///
  /// 组合区间比控制器记录的最后一次回调结果更新得更早也更准：上屏那一刻
  /// 文本可能一字未变，`onChanged` 不触发，但输入框的 `composing` 已经折叠，
  /// 这里能立刻看出组字结束。
  bool _probeComposing() {
    for (final MapEntry<String, TextEditingController> entry
        in _textControllers.entries) {
      final bool focused = _focusNodes[entry.key]?.hasFocus ?? false;
      if (!focused) {
        continue;
      }
      final TextRange composing = entry.value.value.composing;
      return composing.isValid && !composing.isCollapsed;
    }
    for (final MapEntry<String, TextEditingController> entry
        in _cellControllers.entries) {
      final bool focused = _cellFocusNodes[entry.key]?.hasFocus ?? false;
      if (!focused) {
        continue;
      }
      final TextRange composing = entry.value.value.composing;
      return composing.isValid && !composing.isCollapsed;
    }
    return false;
  }

  @override
  void didUpdateWidget(covariant NotemarkRichTextEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      // 旧控制器不再由本编辑器回读组字状态，清掉避免读到过期的输入框。
      if (oldWidget.controller.composingProbe == _probeComposing) {
        oldWidget.controller.composingProbe = null;
      }
      widget.controller.composingProbe = _probeComposing;
      widget.controller.addListener(_onControllerChanged);
      widget.controller.readOnly = widget.readOnly;
      _resetDocument();
    } else if (oldWidget.readOnly != widget.readOnly) {
      _EditorMenuSession.dismissFor(context);
      widget.controller.readOnly = widget.readOnly;
    }
  }

  /// 文档装载是输入框的生命周期边界。不同文档可以使用相同的块 ID，
  /// 不能把旧文档的组字、光标、跨块选区或表格拖选带到新文档。
  void _resetDocument() {
    _documentSession = widget.controller.documentSession;
    _lastDocument = widget.controller.document;
    _cancelSelectionDrag();
    _crossBlockSelection = null;
    _blockMenuBlockId = null;
    _selectedImageId = null;
    _hoveredLink = null;
    _linkTapCandidate = null;
    _linkTapDown = null;
    _toggleOverrides.clear();
    _inlineSourceBlocks.clear();
    _blockHeightCache.clear();
    _mountedBlockIndices = const [];
    _geometryDirty = true;
    _hadEditorFocus = false;
    final controllers = [
      ..._textControllers.values,
      ..._cellControllers.values,
    ];
    final nodes = [..._focusNodes.values, ..._cellFocusNodes.values];
    _textControllers.clear();
    _cellControllers.clear();
    _focusNodes.clear();
    _cellFocusNodes.clear();
    _clearTableSelection();
    // 旧输入框要等当前帧卸载后才能释放。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final node in nodes) {
        node.dispose();
      }
      for (final controller in controllers) {
        controller.dispose();
      }
    });
    _syncTextFields();
  }

  void _cancelSelectionDrag() {
    _EditorMenuSession.dismissFor(context);
    _selectionScrollTimer?.cancel();
    _selectionScrollTimer = null;
    _uninstallOwnedDragCopyHandler();
    if (_selectionDragging) NotemarkDragSession.endDrag();
    if (_tablePointerDragging) NotemarkDragSession.endDrag();
    _selectionDragging = false;
    _selectionPointerDown = null;
    _selectionPointerPosition = null;
    _selectionPointerDownOnEditable = false;
    _selectionPointerDownOnScrollbar = false;
    _tablePointerDragging = false;
    _tablePointerBlockId = null;
    _tablePointerAnchor = null;
    _tablePointerDown = null;
    _tableCellDragFromTable = false;
    _tableCellDragAnchorOffset = null;
  }

  @override
  void dispose() {
    NotemarkPointerSignal.instance.removeListener(_handleGlobalPointerDown);
    widget.controller.removeListener(_onControllerChanged);
    if (widget.controller.composingProbe == _probeComposing) {
      widget.controller.composingProbe = null;
    }
    _cancelSelectionDrag();
    _hoveredBlockIndex.dispose();
    _blockTypeHovered.dispose();
    _scroll.removeListener(_clearHoveredBlockOnScroll);
    _scroll.dispose();
    _editorRootFocusNode.dispose();
    for (final TextEditingController controller in _textControllers.values) {
      controller.dispose();
    }
    for (final FocusNode node in _focusNodes.values) {
      node.dispose();
    }
    for (final TextEditingController controller in _cellControllers.values) {
      controller.dispose();
    }
    for (final FocusNode node in _cellFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) {
      return;
    }
    if (!_isCurrent(_documentSession)) {
      setState(_resetDocument);
      return;
    }
    // 文档层面出现跨块选区时另存一份：输入框自己的选区变化随后可能把它
    // 收缩成单块，键入与退格仍要按完整跨块范围处理。
    final bool wasFocused = _editorHasFocus;
    final bool documentWillChange = !identical(
      widget.controller.document,
      _lastDocument,
    );
    if (documentWillChange && wasFocused) _restoringFocus = true;
    final DocumentSelection current = widget.controller.selection;
    if (!current.isCollapsed &&
        current.start.blockIndex != current.end.blockIndex) {
      _crossBlockSelection = current;
    } else if (_selectionDragging || documentWillChange) {
      _crossBlockSelection = null;
    }
    final document = widget.controller.document;
    final tableId = _tableStart?.blockId ?? _tableNotice?.blockId;
    if (tableId != null && !identical(document, _lastDocument)) {
      final previous = _lastDocument.blockById(tableId);
      final current = document.blockById(tableId);
      if (previous is! TableBlockNode ||
          current is! TableBlockNode ||
          !identical(previous.table, current.table)) {
        _clearTableSelection(keepFocused: false);
      }
    }
    // 跨块选区底色由本组件的文档选区推导，选区变化必须触发重建。
    // setSelectionSilently 不通知监听，因此不会在这里形成回环。
    setState(_syncTextFields);
    if (documentWillChange) {
      _lastDocument = document;
      _geometryDirty = true;
      widget.onChanged?.call(widget.controller.serialize());
      // 编辑中曾有焦点（包括撤销/重做重建块导致当前输入框被拆掉的情况）就
      // 把焦点交回恢复后的光标块：否则光标会消失，后续撤销也无处接键。
      if (wasFocused) {
        final session = _documentSession;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _restoringFocus = false;
          if (!mounted || !_isCurrent(session)) return;
          // 光标可能在本次变更中换了块，按帧时的最新选区判断；
          // 输入法组合期间不动焦点，避免打断上屏。
          if (widget.controller.isComposing) return;
          final DocumentPosition caret = widget.controller.selection.caret;
          final BlockNode block = widget.controller.document.blockAt(
            caret.blockIndex,
          );
          if (block is! TextBlockNode && block is! CodeBlockNode) return;
          final FocusNode? target = _focusNodes[block.id];
          if (target != null && !target.hasFocus) {
            _focusBlock(caret.blockIndex, caret.offset);
          }
        });
      } else {
        _restoringFocus = false;
      }
    }
  }

  /// 左侧留白宽度；用于让块文本与行首对齐，并作为坐标命中测试的偏移量。
  static const double _gutterWidth = 18;

  /// 正文列最大宽度；与 build 里的 ConstrainedBox 保持一致。
  static const double _contentWidth = 1000;

  /// 正文列表顶部留白；把滚动内容坐标对齐到第一块顶部。
  static const double _editorTopPadding = 48;

  /// 工具栏左侧内缩：与正文列表的水平留白一致，工具栏的首个控件落在行首槽位
  /// 的正上方，而不是浮在版心之外。
  static const double _toolbarInset = 6;

  /// 行首手柄的最小方块边长；非文本块没有正文行高时，行首槽位取这个高度。
  static const double _blockHandleExtent = 16;

  /// 行首竖条在首行行高基础上额外拉长的长度。
  static const double _blockHandleBarExtra = 4;

  /// 行首竖条距内容左缘的间距，让竖条离首字更远。
  static const double _blockHandleLeftInset = 2;

  /// 由文档同步到 TextField 时置位，避免把回写当作用户选区变化。
  bool _applyingFromDocument = false;

  /// 创建带选区监听与富文本渲染的文本控制器。
  ///
  /// TextField 的选区变化（拖选、Shift+方向键、三击选段）不会经过 `onChanged`，
  /// 若不同步给 [NotemarkRichTextController]，工具栏按钮会把选区误判为折叠，
  /// 导致「选中文本后点加粗/高亮无反应」。
  ///
  /// 同时重写 `buildTextSpan`：按 [InlineNode.marks] 生成带样式的 [TextSpan]，
  /// 使输入的内联格式即时可见（Obsidian 式「输入即预览」）。
  TextEditingController _createTextController(String blockId, String text) {
    final _RichTextEditingController controller = _RichTextEditingController(
      initialText: text,
    );
    controller.blockIdResolver = () =>
        widget.controller.document.indexOfBlockId(blockId);
    controller.inlinesResolver = () {
      final int index = widget.controller.document.indexOfBlockId(blockId);
      if (index < 0) {
        return const <InlineNode>[];
      }
      final BlockNode block = widget.controller.document.blockAt(index);
      return block is TextBlockNode ? block.inlines : const <InlineNode>[];
    };
    controller.codeLanguageResolver = () {
      final BlockNode? block = widget.controller.document.blockById(blockId);
      return block is CodeBlockNode && block.type == BlockType.codeBlock
          ? (block.language ?? 'text')
          : null;
    };
    controller.findQueryResolver = () => _findQuery;
    controller.hoveredLinkResolver = () => _hoveredLink;
    controller.baseStyleResolver = () {
      final int index = widget.controller.document.indexOfBlockId(blockId);
      if (index < 0) {
        return const TextStyle();
      }
      final BlockNode block = widget.controller.document.blockAt(index);
      return block is TextBlockNode
          ? _styleFor(block, Theme.of(context), widget.textStyle)
          : const TextStyle();
    };
    controller.selectionListener = () {
      if (!identical(_textControllers[blockId], controller) ||
          _applyingFromDocument ||
          _syncing ||
          _selectionDragging) {
        return;
      }
      // 新挂载的输入框会把选区从无效值归一化，这类事件不代表用户移动光标；
      // 已有输入框聚焦时，忽略其他块发来的选区变化，否则光标会被拽进那一块。
      if ((_focusNodes[blockId]?.hasFocus ?? false) == false &&
          _focusNodes.values.any((FocusNode node) => node.hasFocus)) {
        return;
      }
      final int index = widget.controller.document.indexOfBlockId(blockId);
      if (index < 0) {
        return;
      }
      final TextSelection selection = controller.selection;
      if (!selection.isValid) {
        return;
      }
      final int base = selection.baseOffset.clamp(0, controller.text.length);
      final int extent = selection.extentOffset.clamp(
        0,
        controller.text.length,
      );
      final DocumentSelection current = widget.controller.selection;
      if (current.anchor.blockIndex == index &&
          current.extent.blockIndex == index &&
          current.anchor.offset == base &&
          current.extent.offset == extent) {
        return;
      }
      // 纯选区移动（方向键、点击）收缩到光标时，拖选留下的跨块范围随之作废；
      // 键入时输入框文本与文档还不一致，不能在这里清掉，否则 onChanged
      // 看不到完整选区。点击已在指针按下时清过，这里只兜住键盘路径。
      final BlockNode currentBlock = widget.controller.document.blockAt(index);
      final bool textMatchesDocument =
          currentBlock is TextBlockNode &&
          controller.text == currentBlock.plainText;
      if (textMatchesDocument && selection.isCollapsed) {
        _crossBlockSelection = null;
      }
      widget.controller.setSelectionSilently(
        DocumentSelection(
          DocumentPosition(index, base),
          DocumentPosition(index, extent),
        ),
      );
      setState(() {});
    };
    return controller;
  }

  void _syncTextFields() {
    if (_syncing) {
      return;
    }
    _syncing = true;
    final Set<String> liveIds = <String>{};
    final Set<String> liveBlockIds = <String>{};
    final Set<String> liveTableIds = <String>{};
    final Set<String> liveCellIds = <String>{};
    final Set<String> liveImageIds = <String>{};
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    for (int index = 0; index < blocks.length; index++) {
      final BlockNode block = blocks[index];
      liveBlockIds.add(block.id);
      if (block is ImageBlockNode) {
        liveImageIds.add(block.id);
      }
      if (block is TextBlockNode) {
        liveIds.add(block.id);
        final String text = InlineNodes.plainText(block.inlines);
        final TextEditingController controller = _textControllers.putIfAbsent(
          block.id,
          () => _createTextController(block.id, text),
        );
        if (controller.text != text) {
          final TextRange composing = controller.value.composing;
          if (composing.isValid && !composing.isCollapsed) {
            continue;
          }
          final TextSelection selection = _selectionForWriteBack(
            index,
            controller.selection,
            controller.text,
            text,
          );
          _applyingFromDocument = true;
          controller.value = TextEditingValue(text: text, selection: selection);
          _applyingFromDocument = false;
        }
      } else if (block is CodeBlockNode) {
        liveIds.add(block.id);
        final TextEditingController controller = _textControllerFor(
          block.id,
          block.code,
        );
        if (controller.text != block.code) {
          final TextRange composing = controller.value.composing;
          if (composing.isValid && !composing.isCollapsed) {
            continue;
          }
          final TextSelection selection = _selectionForWriteBack(
            index,
            controller.selection,
            controller.text,
            block.code,
          );
          _applyingFromDocument = true;
          controller.value = TextEditingValue(
            text: block.code,
            selection: selection,
          );
          _applyingFromDocument = false;
        }
      } else if (block is TableBlockNode) {
        liveTableIds.add(block.id);
        for (int r = 0; r < block.table.rowCount; r++) {
          for (int c = 0; c < block.table.columnCount; c++) {
            final cell = block.table.cellAt(r, c);
            if (cell.hidden || block.table.isCovered(r, c)) continue;
            final String key = '${block.id}:$r:$c';
            liveCellIds.add(key);
            final String text = cell.text;
            final TextEditingController controller = _cellControllers
                .putIfAbsent(key, () => TextEditingController(text: text));
            if (controller.text != text) {
              final TextRange composing = controller.value.composing;
              if (composing.isValid && !composing.isCollapsed) {
                continue;
              }
              controller.value = TextEditingValue(
                text: text,
                selection: TextSelection.collapsed(offset: text.length),
              );
            }
          }
        }
      }
    }
    final List<String> stale = _textControllers.keys
        .where((String id) => !liveIds.contains(id))
        .toList();
    for (final String id in stale) {
      _textControllers.remove(id)?.dispose();
      _focusNodes.remove(id)?.dispose();
    }
    final Set<String> staleCellIds = <String>{
      ..._cellControllers.keys.where((String id) => !liveCellIds.contains(id)),
      ..._cellFocusNodes.keys.where((String id) => !liveCellIds.contains(id)),
    };
    for (final String id in staleCellIds) {
      final TextEditingController? controller = _cellControllers.remove(id);
      final FocusNode? node = _cellFocusNodes.remove(id);
      _tableCellKeys.remove(id);
      if (controller != null || node != null) {
        // 单元格先从缓存解绑，等删行/删表导致的旧输入框卸载后再释放节点。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          node?.dispose();
          controller?.dispose();
        });
      }
    }
    _blockKeys.removeWhere(
      (String id, GlobalKey key) => !liveBlockIds.contains(id),
    );
    _blockHandleKeys.removeWhere(
      (String id, GlobalKey key) => !liveBlockIds.contains(id),
    );
    _blockHeightCache.removeWhere(
      (String id, double height) => !liveBlockIds.contains(id),
    );
    _tableBlockKeys.removeWhere(
      (String id, GlobalKey key) => !liveTableIds.contains(id),
    );
    _tableOverflowKeys.removeWhere(
      (String id, GlobalKey<NotemarkTableOverflowState> key) =>
          !liveTableIds.contains(id),
    );
    _toggleOverrides.removeWhere(
      (String id, bool value) => !liveBlockIds.contains(id),
    );
    _inlineSourceBlocks.removeWhere((String id) => !liveBlockIds.contains(id));
    if (_selectedImageId != null && !liveImageIds.contains(_selectedImageId)) {
      _selectedImageId = null;
    }
    _tableCellKeys.removeWhere(
      (String id, GlobalKey key) => !liveCellIds.contains(id),
    );
    _syncing = false;
  }

  TextEditingController _textControllerFor(String id, String text) =>
      _textControllers.putIfAbsent(id, () => _createTextController(id, text));

  FocusNode _focusNodeFor(String id) => _focusNodes.putIfAbsent(id, () {
    final FocusNode node = FocusNode();
    node.addListener(() {
      if (!mounted || !identical(_focusNodes[id], node)) return;
      setState(() {
        if (!node.hasFocus) _inlineSourceBlocks.remove(id);
      });
      _notifyEditorFocusChanged();
    });
    return node;
  });

  TextEditingController _cellControllerFor(
    String blockId,
    int row,
    int column,
    String text,
  ) => _cellControllers.putIfAbsent(
    '$blockId:$row:$column',
    () => TextEditingController(text: text),
  );

  /// 文档回写正文时输入框应取的选区。
  ///
  /// 撤销/重做成对恢复文档与选区，文档选区才是权威：只按前后公共前后缀
  /// 平移输入框自己的旧光标时，撤销一次删除正好让光标停在删除点，平移后
  /// 原地不动，表现为「文字回来了、光标没回来」。
  ///
  /// 只有文档选区整段落在本块内才采用它；跨块选区由叠加层绘制，输入框
  /// 仍按 [TextSelection] 平移，不强行压缩到本块。
  TextSelection _selectionForWriteBack(
    int index,
    TextSelection current,
    String oldText,
    String newText,
  ) {
    final DocumentSelection document = widget.controller.selection;
    if (document.anchor.blockIndex == index &&
        document.extent.blockIndex == index) {
      return TextSelection(
        baseOffset: document.anchor.offset.clamp(0, newText.length),
        extentOffset: document.extent.offset.clamp(0, newText.length),
      );
    }
    return _remapSelection(current, oldText, newText);
  }

  /// 文本被文档回写替换时，按前后公共前后缀映射选区，避免光标被强制折叠。
  TextSelection _remapSelection(
    TextSelection selection,
    String oldText,
    String newText,
  ) {
    if (!selection.isValid) {
      return TextSelection.collapsed(offset: newText.length);
    }
    int prefix = 0;
    while (prefix < oldText.length &&
        prefix < newText.length &&
        oldText[prefix] == newText[prefix]) {
      prefix++;
    }
    int suffix = 0;
    while (suffix < oldText.length - prefix &&
        suffix < newText.length - prefix &&
        oldText[oldText.length - 1 - suffix] ==
            newText[newText.length - 1 - suffix]) {
      suffix++;
    }
    final int delta = newText.length - oldText.length;
    int map(int offset) {
      if (offset <= prefix) {
        return offset.clamp(0, newText.length);
      }
      if (offset >= oldText.length - suffix) {
        return (offset + delta).clamp(0, newText.length);
      }
      return prefix.clamp(0, newText.length);
    }

    return TextSelection(
      baseOffset: map(selection.baseOffset),
      extentOffset: map(selection.extentOffset),
    );
  }

  FocusNode _cellFocusNodeFor(String blockId, int row, int column) =>
      _cellFocusNodes.putIfAbsent('$blockId:$row:$column', () {
        final FocusNode node = FocusNode();
        node.addListener(() {
          if (!mounted ||
              !identical(_cellFocusNodes['$blockId:$row:$column'], node)) {
            return;
          }
          _notifyEditorFocusChanged();
          setState(() {});
          if (node.hasFocus) {
            final index = widget.controller.document.indexOfBlockId(blockId);
            if (index >= 0) _setCaret(index, 0);
            _revealTableCellInViewport(blockId, row, column);
          }
        });
        // Ctrl+C 在表格选区存在时由表格统一拼接：跨格选区不在单个输入框里。
        node.onKeyEvent = _handleTableCellKeyEvent;
        return node;
      });

  /// 编辑区内是否仍有输入框持有焦点（含块内输入框与表格单元格）。
  bool get _editorHasFocus =>
      _focusNodes.values.any((FocusNode node) => node.hasFocus) ||
      _cellFocusNodes.values.any((FocusNode node) => node.hasFocus);

  /// 焦点从「有」变为「无」时回调宿主一次。
  ///
  /// 只在跳变时触发：编辑器内部换块、点工具栏（工具栏不参与焦点遍历）、展开
  /// 二级面板都会让某个输入框失焦，但同时另一个输入框拿到焦点，整体状态没变，
  /// 不应该被当成「离开编辑区」。
  void _notifyEditorFocusChanged() {
    final bool has = _editorHasFocus;
    if (has == _hadEditorFocus) return;
    _hadEditorFocus = has;
    if (has) {
      _focusLossPending = false;
      return;
    }
    if (_focusLossPending) return;
    _focusLossPending = true;
    // 失焦延到帧末再报：撤销/重做重建文档结构时可能短暂拆掉当前焦点节点，
    // 下一帧又会把焦点恢复到新的光标块。这种瞬时失焦不是用户离开编辑区，
    // 不能触发保存。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusLossPending = false;
      if (!mounted) return;
      if (_restoringFocus || _editorHasFocus) {
        _hadEditorFocus = _editorHasFocus;
        return;
      }
      widget.onFocusLost?.call();
    });
  }

  /// 撤销/重做后把焦点交给恢复后的光标块，让光标出现在正确位置。
  ///
  /// 无光标（根焦点）触发撤销、或撤销掉了当前持焦的块时，都需要这次补焦。
  void _restoreCaretFocus() {
    final session = _documentSession;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrent(session)) return;
      if (widget.controller.isComposing) return;
      final DocumentPosition caret = widget.controller.selection.caret;
      final List<BlockNode> blocks = widget.controller.document.blocks.items;
      if (caret.blockIndex < 0 || caret.blockIndex >= blocks.length) return;
      final BlockNode block = blocks[caret.blockIndex];
      if (block is! TextBlockNode && block is! CodeBlockNode) return;
      if (_focusNodes[block.id]?.hasFocus ?? false) return;
      _focusBlock(caret.blockIndex, caret.offset);
    });
  }

  /// 编辑器根焦点上的正文快捷键：只处理「没有任何输入框持焦」时的情况。
  ///
  /// 有输入框持焦时这些键由 [CallbackShortcuts] 优先处理；这里兵兵接住无光标
  /// 时的撤销/重做/保存，让编辑区不点进正文也能撤销。
  KeyEventResult _handleEditorRootKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_editorHasFocus) return KeyEventResult.ignored;
    if (!_editorRootFocusNode.hasPrimaryFocus) return KeyEventResult.ignored;
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final LogicalKeyboardKey key = event.logicalKey;
    final bool control = keyboard.isControlPressed && !keyboard.isAltPressed;
    final bool shift = keyboard.isShiftPressed;
    if (control && !shift && key == LogicalKeyboardKey.keyZ) {
      if (widget.controller.undo()) {
        _restoreCaretFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (control &&
        ((shift && key == LogicalKeyboardKey.keyZ) ||
            (!shift && key == LogicalKeyboardKey.keyY))) {
      if (widget.controller.redo()) {
        _restoreCaretFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (control && key == LogicalKeyboardKey.keyS && widget.onSave != null) {
      widget.onSave!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool get _cellHasFocus => _cellFocusNodes.values.any((node) => node.hasFocus);

  /// 正文命令只包住文档视口，查找和替换框保留原生编辑快捷键。
  Map<ShortcutActivator, VoidCallback> _documentShortcuts() {
    final cellFocused = _cellHasFocus;
    return {
      if (!_readOnly && !cellFocused) ...{
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            unawaited(_editLink()),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
            widget.controller.toggleMark(InlineMark.bold),
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): () =>
            widget.controller.toggleMark(InlineMark.italic),
        const SingleActivator(LogicalKeyboardKey.keyU, control: true): () =>
            widget.controller.toggleMark(InlineMark.underline),
        const SingleActivator(LogicalKeyboardKey.backspace, control: true):
            widget.controller.deleteWordBackward,
        const SingleActivator(LogicalKeyboardKey.delete, control: true):
            widget.controller.deleteWordForward,
      },
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
          widget.controller.undo,
      const SingleActivator(
        LogicalKeyboardKey.keyZ,
        control: true,
        shift: true,
      ): widget.controller.redo,
      const SingleActivator(LogicalKeyboardKey.keyY, control: true):
          widget.controller.redo,
      // 宿主菜单的「全选」按 Ctrl+A 绑定查找这里：菜单命令一次即整篇选中；
      // 键盘 Ctrl+A 由块级按键处理器接管，仍是两级节奏。表格单元格有自己的
      // 选区，聚焦单元格时保留原生整格全选。
      if (!cellFocused)
        const SingleActivator(LogicalKeyboardKey.keyA, control: true):
            _selectAllWholeDocument,
      if (!cellFocused && !_effectiveSelection.isCollapsed) ...{
        const SingleActivator(LogicalKeyboardKey.keyC, control: true): () =>
            unawaited(_copySelection()),
        const SingleActivator(LogicalKeyboardKey.insert, control: true): () =>
            unawaited(_copySelection()),
        const SingleActivator(LogicalKeyboardKey.keyX, control: true): () =>
            unawaited(_cutSelection()),
      },
      const SingleActivator(LogicalKeyboardKey.keyV, control: true): () =>
          unawaited(_pasteFromClipboard()),
    };
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<int> visibleBlocks = _visibleEditorBlocks();
    final bool trailingBlankRow = _needsTrailingBlankRow(visibleBlocks);
    // 整棵编辑树统一选区色：输入框原生选区与跨块叠加层用同一个不透明
    // 选区实色，重叠处不会叠加出深浅，行内代码与高亮标记的底色也只会被
    // 这一层盖住，看起来是同一种选中色。
    // 输入框的原生选区色来自 TextSelectionTheme，不走 DefaultSelectionStyle；
    // 把整棵树压成透明，块内与跨块的选中色就只剩文档选区叠加层这一层，
    // 与只读视图（SelectionArea 用 DefaultSelectionStyle 取同一个色）完全一致。
    final Widget editorBody = TextSelectionTheme(
      data: const TextSelectionThemeData(
        selectionColor: Color(0x00000000),
        selectionHandleColor: Color(0x00000000),
      ),
      child: DefaultSelectionStyle(
        // 可选中文本（非输入框）同样取叠加层颜色，不再另画一套。
        selectionColor: const Color(0x00000000),
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
                _refreshEditorTools(() => _showFind = true),
            const SingleActivator(LogicalKeyboardKey.keyH, control: true): () =>
                _refreshEditorTools(() {
                  _showFind = true;
                  _showReplace = !_readOnly;
                }),
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                _refreshEditorTools(() {
                  _showFind = false;
                  _findQuery = '';
                }),
            if (widget.onSave != null)
              const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                  widget.onSave!,
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // 只读也照常渲染工具栏：只读与编辑只差可编辑性，工具栏与
              // 底部状态条的位置、高度都不跳动。写类动作由工具栏自身置灰。
              if (widget.showToolbar) _buildToolbar(theme),
              // 查找栏按键即出现（不改布局高度），只用淡入柔化；替换行由它自己展开。
              // 查找栏是普通输入框，选区色恢复为可见：正文输入框的选区已改由
              // 叠加层绘制，透明色不应外溢到工具栏与查找栏。
              if (_showFind)
                TextSelectionTheme(
                  data: TextSelectionThemeData(
                    selectionColor: AppSelectionStyle.selectionColor(context),
                  ),
                  child: DefaultSelectionStyle(
                    selectionColor: AppSelectionStyle.blockSurfaceFill(context),
                    child: NotemarkReveal(
                      child: RichEditorFindBar(
                        key: ObjectKey(widget.controller),
                        controller: widget.controller,
                        replace: _showReplace,
                        readOnly: widget.readOnly,
                        onNavigate: (int index, int start, int end) =>
                            unawaited(_navigateEditorBlock(index, start, end)),
                        onQueryChanged: (String query) =>
                            _refreshEditorTools(() => _findQuery = query),
                        onClose: () => _refreshEditorTools(() {
                          _showFind = false;
                          _findQuery = '';
                        }),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: CallbackShortcuts(
                        bindings: _documentShortcuts(),
                        child: NotemarkScrollbar(
                          controller: _scroll,
                          thumbVisibility: true,
                          child: Listener(
                            key: _selectionViewport,
                            onPointerDown: _handleSelectionPointerDown,
                            onPointerMove: _handleSelectionPointerMove,
                            onPointerUp: _handleSelectionPointerUp,
                            onPointerCancel: _handleSelectionPointerUp,
                            child: MouseRegion(
                              // 整个可读区域（含行间留白与正文栏两侧空白）都是
                              // 文本区域，指针保持 I 形文本光标。
                              cursor: SystemMouseCursors.text,
                              child: RawGestureDetector(
                                // 行与行之间的留白属于上一行或下一行的块内边距，
                                // 点击时按最近文字落点把焦点交给邻近的行。
                                //
                                // 这一层必须包在 ConstrainedBox 之外：正文栏被限制成
                                // 最大 1000 宽并居中，栏外的左右两侧各留大片空白。
                                // 兜底点击放在栏内时，点在栏外空白处的指针根本命不中它，
                                // 表现为「点了短行右侧空白完全没反应、光标换不出来」。
                                //
                                // 用自定识别器而不是普通 TapGestureRecognizer：
                                // 落点在输入区内时它不进场，否则会与输入框的拖选手势
                                // 同场竞争，块内拖选只走出第一步就停住。
                                behavior: HitTestBehavior.opaque,
                                gestures: <Type, GestureRecognizerFactory>{
                                  _BlankAreaTapGestureRecognizer:
                                      GestureRecognizerFactoryWithHandlers<
                                        _BlankAreaTapGestureRecognizer
                                      >(
                                        () => _BlankAreaTapGestureRecognizer(
                                          isEditableAt: _hitTestEditable,
                                        ),
                                        (
                                          _BlankAreaTapGestureRecognizer
                                          instance,
                                        ) {
                                          instance.onTapUp = _handleEditorTapUp;
                                        },
                                      ),
                                },
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: _contentWidth,
                                    ),
                                    child: ScrollConfiguration(
                                      behavior: ScrollConfiguration.of(
                                        context,
                                      ).copyWith(scrollbars: false),
                                      child: Builder(
                                        builder: (BuildContext context) {
                                          final List<String> itemKeys =
                                              <String>[
                                                for (final int blockIndex
                                                    in visibleBlocks)
                                                  'rich-editor-item-${widget.controller.document.blockAt(blockIndex).id}',
                                                if (trailingBlankRow)
                                                  'rich-editor-trailing',
                                              ];
                                          final double totalExtent =
                                              _commitExtent(itemKeys);

                                          Widget buildItem(int index) {
                                            if (index >=
                                                visibleBlocks.length) {
                                              return _MeasuredItem(
                                                key: const ValueKey<String>(
                                                  'rich-editor-trailing',
                                                ),
                                                onMeasured: (double extent) =>
                                                    _recordEditorExtent(
                                                      'rich-editor-trailing',
                                                      extent,
                                                    ),
                                                child: _buildTrailingBlankRow(
                                                  theme,
                                                ),
                                              );
                                            }
                                            final int blockIndex =
                                                visibleBlocks[index];
                                            final BlockNode block = widget
                                                .controller
                                                .document
                                                .blockAt(blockIndex);
                                            final String itemKey =
                                                'rich-editor-item-${block.id}';
                                            return _MeasuredItem(
                                              key: ValueKey<String>(itemKey),
                                              onMeasured: (double extent) =>
                                                  _recordEditorExtent(
                                                    itemKey,
                                                    extent,
                                                  ),
                                              child: _buildBlock(
                                                context,
                                                theme,
                                                blockIndex,
                                              ),
                                            );
                                          }

                                          int? indexOfKey(Key key) {
                                            for (
                                              int itemIndex = 0;
                                              itemIndex < visibleBlocks.length;
                                              itemIndex++
                                            ) {
                                              final BlockNode block = widget
                                                  .controller
                                                  .document
                                                  .blockAt(
                                                    visibleBlocks[itemIndex],
                                                  );
                                              if (key ==
                                                  ValueKey<String>(
                                                    'rich-editor-item-${block.id}',
                                                  )) {
                                                return itemIndex;
                                              }
                                            }
                                            if (key ==
                                                const ValueKey<String>(
                                                  'rich-editor-trailing',
                                                )) {
                                              return itemKeys.length - 1;
                                            }
                                            return null;
                                          }

                                          return CustomScrollView(
                                            controller: _scroll,
                                            // 预留一屏外的缓存：块高随窗口宽度变化时，
                                            // 避免刚回收的块被反复重建、抬高实测总高。
                                            scrollCacheExtent:
                                                const ScrollCacheExtent.pixels(
                                                  1600,
                                                ),
                                            slivers: <Widget>[
                                              SliverPadding(
                                                // 正文与工具栏留出 64 逻辑像素的呼吸空间；
                                                // 右侧留出 AppScrollbar.gap，拇指贴编辑区外缘时
                                                // 不压住行尾文字（列表居中且限制最大宽度）。
                                                padding:
                                                    const EdgeInsets.fromLTRB(
                                                      14,
                                                      _editorTopPadding,
                                                      AppScrollbar.gap,
                                                      24,
                                                    ),
                                                sliver: NotemarkStableExtentSliver(
                                                  totalExtent: totalExtent,
                                                  delegate:
                                                      NotemarkMeasuredExtentChildDelegate(
                                                        (
                                                          BuildContext context,
                                                          int index,
                                                        ) => buildItem(index),
                                                        childCount:
                                                            itemKeys.length,
                                                        totalExtent:
                                                            totalExtent,
                                                        findChildIndexCallback:
                                                            indexOfKey,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 大纲从右侧展开，正文宽度随过渡收放。
                    NotemarkAnimatedRevealSlot(
                      visible: _showOutline,
                      axis: Axis.horizontal,
                      duration: AppDuration.fast,
                      child: RichEditorOutline(
                        key: ObjectKey(widget.controller),
                        controller: widget.controller,
                        onNavigate: (int index) =>
                            unawaited(_navigateEditorBlock(index, 0, 0)),
                        onClose: () =>
                            _refreshEditorTools(() => _showOutline = false),
                      ),
                    ),
                  ],
                ),
              ),
              _buildStatusBar(theme),
            ],
          ),
        ),
      ),
    );
    // 点击编辑区之外（侧栏、页面其他区域）也收起表格选区：只读态没有输入框
    // 接替焦点，只靠编辑区自己的指针监听收不到区外的事件。
    //
    // 外层再加一个根焦点：正文输入框都不持焦（没有光标）时，编辑区本身仍能
    // 接住撤销/重做/保存快捷键；有输入框持焦时这段不介入，交给内层。
    return Focus(
      focusNode: _editorRootFocusNode,
      skipTraversal: true,
      onKeyEvent: _handleEditorRootKey,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (PointerDownEvent event) {
          if (!_editorHasFocus && !_editorRootFocusNode.hasFocus) {
            _editorRootFocusNode.requestFocus();
          }
        },
        child: TapRegion(
          behavior: HitTestBehavior.opaque,
          onTapInside: (PointerDownEvent event) =>
              _dismissTableSelectionAt(event.position),
          onTapOutside: (PointerDownEvent event) {
            if (_hasTableSelection) setState(_clearTableSelection);
          },
          child: WindowsTextSelectionBridge.wrap(
            changes: _editorRootFocusNode,
            selectedText: _windowsSelectionText,
            child: editorBody,
          ),
        ),
      ),
    );
  }

  /// 底部轻量状态栏：提示光标当前所在的行（段落）与列（字符偏移）。
  ///
  /// 有选区时左侧补上选中的字数：文字格式、批注、复制这些动作都只作用于选区，
  /// 用户需要一眼看出「现在确实有选区」，否则置灰的菜单项会显得莫名其妙。
  Widget _buildStatusBar(ThemeData theme) {
    final DocumentSelection selection = widget.controller.selection;
    final DocumentPosition caret = selection.caret;
    final int line = caret.blockIndex + 1;
    final int column = caret.offset + 1;
    final int selected = selection.isCollapsed
        ? 0
        : widget.controller.selectedText().length;
    final TextStyle? style = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Container(
      height: AppControlHeight.statusBar,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        color: theme.colorScheme.surfaceContainerLow,
      ),
      child: Row(
        children: <Widget>[
          if (selected > 0)
            Text('已选 $selected 字', style: style)
          else
            const SizedBox.shrink(),
          const Spacer(),
          Text('行 $line / 列 $column', style: style),
        ],
      ),
    );
  }

  /// 工具栏只是编辑动作入口：整条工具栏不参与焦点遍历，也不把焦点从正文
  /// 抢走。点按钮、开二级面板时正文编辑器始终保持焦点，光标继续闪烁。
  Widget _buildToolbar(ThemeData theme) =>
      ExcludeFocus(child: buildRichEditorToolbar(theme));

  Set<InlineMark> _selectionMarks([DocumentSelection? selection]) {
    final Set<InlineMark> result = <InlineMark>{};
    selection ??= _effectiveSelection;
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    Set<InlineMark>? intersection;
    for (
      int index = selection.start.blockIndex;
      index <= selection.end.blockIndex;
      index++
    ) {
      final BlockNode block = blocks[index];
      if (block is! TextBlockNode) {
        continue;
      }
      final int from = index == selection.start.blockIndex
          ? selection.start.offset
          : 0;
      final int to = index == selection.end.blockIndex
          ? selection.end.offset
          : block.plainText.length;
      final List<InlineNode> slice = InlineNodes.slice(block.inlines, from, to);
      if (slice.isEmpty) {
        continue;
      }
      final Set<InlineMark> marks = <InlineMark>{...slice.first.marks};
      for (final InlineNode node in slice.skip(1)) {
        marks.retainAll(node.marks);
      }
      intersection = intersection == null
          ? marks
          : (intersection..retainAll(marks));
    }
    result.addAll(intersection ?? const <InlineMark>{});
    return result;
  }

  /// 末尾空行是否需要补一个占位行。
  ///
  /// 文档最后一行已经是空段落时，那个空段落本身就是末尾空行，不再重复补一行。
  bool _needsTrailingBlankRow(List<int> visibleBlocks) {
    if (widget.readOnly || visibleBlocks.isEmpty) {
      return false;
    }
    final BlockNode last = widget.controller.document.blockAt(
      visibleBlocks.last,
    );
    return !(last is TextBlockNode && last.plainText.isEmpty);
  }

  /// 正文末尾的空行：始终在所有内容之后保留一行可点击的空白段落。
  Widget _buildTrailingBlankRow(ThemeData theme) {
    final TextStyle style =
        (widget.textStyle ?? theme.textTheme.bodyLarge ?? const TextStyle())
            .copyWith(height: 1.45);
    final double lineHeight = (style.fontSize ?? 16) * (style.height ?? 1.45);
    return NotemarkHoverRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(
        key: const ValueKey<String>('rich-editor-trailing-blank'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.readOnly ? null : _appendTrailingParagraph,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const SizedBox(width: _gutterWidth),
              Expanded(child: SizedBox(height: lineHeight)),
            ],
          ),
        ),
      ),
    );
  }

  /// 落点是否在所有正文块的下方（末尾空行之外的那片留白）。
  ///
  /// 末尾空行只占一行高度，它下面直到视口底部的空白点下去应该和点空行
  /// 一样落进末尾新行，而不是把光标拽回最后一段文本的末尾。
  bool _isBelowLastBlock(Offset globalPosition) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (blocks.isEmpty) {
      return false;
    }
    final BlockNode last = blocks.last;
    final BuildContext? blockContext = _blockKeys[last.id]?.currentContext;
    final RenderBox? box = blockContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final double bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
      return globalPosition.dy > bottom + 1;
    }
    _ensureBlockGeometry();
    if (_blockTops.isEmpty || _blockHeights.isEmpty) {
      return false;
    }
    final RenderBox? viewport =
        _selectionViewport.currentContext?.findRenderObject() as RenderBox?;
    final double viewportTop = viewport != null && viewport.hasSize
        ? viewport.localToGlobal(Offset.zero).dy
        : 0;
    final double scrollOffset = _scroll.hasClients
        ? _scroll.position.pixels
        : 0;
    final double contentY =
        globalPosition.dy - viewportTop + scrollOffset - _editorTopPadding;
    final int lastIndex = _blockTops.length - 1;
    return contentY > _blockTops[lastIndex] + _blockHeights[lastIndex] + 1;
  }

  /// 点击末尾空行时真正插入一个空段落，并把光标交给它。
  void _appendTrailingParagraph() {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    final int last = blocks.length - 1;
    if (last < 0) {
      return;
    }
    // 最后一行本身已经是空段落时它就是末尾空行：直接把光标放进去，
    // 不再追加第二行空段落，否则每点一次空白就长一行。
    final BlockNode lastBlock = blocks[last];
    if (lastBlock is TextBlockNode && lastBlock.plainText.isEmpty) {
      _setCaret(last, 0);
      _focusBlock(last, 0);
      return;
    }
    widget.controller.insertParagraphAfter(last);
    final int target = last + 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      unawaited(_navigateEditorBlock(target, 0, 0));
    });
  }

  /// 编辑区点击：落在行间留白、行首槽位或列表上下留白时，
  /// 按最近的文字位置聚焦邻近的行，而不是让点击落空。
  ///
  /// 无论落点最终怎么解析，这里都保证「点一下一定有反馈」：文本块自己拿到
  /// 光标，落在不可编辑块（表格、图片等）本体里的点击交给块内控件，块内控件
  /// 没接管时再按纵向最近的可编辑行兜底。之前的实现遇到后者直接返回，
  /// 表现为「点了没反应、光标换不出来」。
  ///
  /// 只读只限制写入：落点解析与焦点转交照常执行，唯一跳过的是会写文档的
  /// 「在末尾追加空段落」。
  void _handleEditorTapUp(TapUpDetails details) {
    // 落在正文下方那片留白（末尾空行的下面直到视口底部）时与点末尾空行
    // 同一个行为：光标进入末尾新行，而不是被拽回最后一段文本的末尾。
    // 追加空段落会写文档，只读态只把光标落到最后一段末尾。
    if (_isBelowLastBlock(details.globalPosition)) {
      if (widget.readOnly) {
        _focusLastEditableBlock();
        return;
      }
      _appendTrailingParagraph();
      return;
    }
    final DocumentPosition? position = _positionAt(details.globalPosition);
    if (position == null) {
      _focusNearestEditable(details.globalPosition);
      return;
    }
    final BlockNode block = widget.controller.document.blockAt(
      position.blockIndex,
    );
    if (_focusNodes.containsKey(block.id)) {
      _setCaret(position.blockIndex, position.offset);
      _focusBlock(position.blockIndex, position.offset);
      return;
    }
    // 非文本块只在上下内边距（行间留白）上转交焦点，
    // 块本体里的点击仍交给块内控件，避免表格、图片的空白处抢走光标。
    final double gap = _blockVerticalGap(block);
    final RenderBox? box =
        _blockKeys[block.id]?.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final double localY = box.globalToLocal(details.globalPosition).dy;
      if (localY > gap && localY < box.size.height - gap) {
        // 块内控件（表格单元格、图片）自己会处理点击；只有当它确实没有把焦点
        // 交给任何输入框时，才兜底聚焦最近的行——否则点表格里的空白处会完全
        // 没有反应。
        if (_editorHasFocus) {
          return;
        }
      }
    }
    _focusNeighborOfBlock(position.blockIndex, details.globalPosition);
  }

  /// 点击点在某个块内、但该块本身不可编辑（表格、图片等）时，
  /// 按点击落在块的上下半区，把焦点交给相邻的可编辑行。
  void _focusNeighborOfBlock(int blockIndex, Offset globalPosition) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    bool preferNext = true;
    final BuildContext? blockContext =
        _blockKeys[blocks[blockIndex].id]?.currentContext;
    final RenderBox? box = blockContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      preferNext = box.globalToLocal(globalPosition).dy >= box.size.height / 2;
    }
    final List<int> downwards = <int>[
      for (int i = blockIndex + 1; i < blocks.length; i++) i,
    ];
    final List<int> upwards = <int>[
      for (int i = blockIndex - 1; i >= 0; i--) i,
    ];
    final List<int> candidates = preferNext
        ? <int>[...downwards, ...upwards]
        : <int>[...upwards, ...downwards];
    for (final int index in candidates) {
      if (!_isFocusableBlock(blocks[index])) {
        continue;
      }
      final int offset = preferNext || blocks[index] is! TextBlockNode
          ? 0
          : (blocks[index] as TextBlockNode).plainText.length;
      _setCaret(index, offset);
      _focusBlock(index, offset);
      return;
    }
  }

  /// 把光标落到最后一处可编辑块的末尾。
  ///
  /// 正文下方那片留白在编辑态点下去会追加空段落，只读态不能写文档，
  /// 只把光标落到最末一段文字末尾，保证点一下仍有反馈。
  void _focusLastEditableBlock() {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    for (int index = blocks.length - 1; index >= 0; index--) {
      if (!_isFocusableBlock(blocks[index])) {
        continue;
      }
      final BlockNode block = blocks[index];
      final int offset = block is TextBlockNode
          ? block.plainText.length
          : (block as CodeBlockNode).code.length;
      _setCaret(index, offset);
      _focusBlock(index, offset);
      return;
    }
  }

  /// 点击点不在任何块内（列表上下留白）时，找到纵向最近的块再聚焦。
  void _focusNearestEditable(Offset globalPosition) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    int target = -1;
    double best = double.infinity;
    bool nearestBelow = true;
    for (int index = 0; index < blocks.length; index++) {
      final BuildContext? blockContext =
          _blockKeys[blocks[index].id]?.currentContext;
      final RenderBox? box = blockContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) {
        continue;
      }
      final Offset topLeft = box.localToGlobal(Offset.zero);
      final Rect rect = topLeft & box.size;
      final double distance;
      bool below = true;
      if (globalPosition.dy < rect.top) {
        distance = rect.top - globalPosition.dy;
        below = false;
      } else if (globalPosition.dy > rect.bottom) {
        distance = globalPosition.dy - rect.bottom;
      } else {
        distance = 0;
        below = globalPosition.dy > rect.center.dy;
      }
      if (distance < best) {
        best = distance;
        target = index;
        nearestBelow = below;
      }
    }
    if (target < 0) {
      return;
    }
    final BlockNode block = blocks[target];
    if (_isFocusableBlock(block)) {
      final int offset = nearestBelow
          ? (block is TextBlockNode ? block.plainText.length : 0)
          : 0;
      _setCaret(target, offset);
      _focusBlock(target, offset);
      return;
    }
    _focusNeighborOfBlock(target, globalPosition);
  }

  /// 按下记录拖选起点；移动超过阈值后进入跨块拖选。
  ///
  /// 只读编辑器同样要能拖选复制：只有编辑动作受只读约束，选区本身不受。
  void _handleSelectionPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    _selectionScrollTimer?.cancel();
    _selectionPointerDown = event.position;
    _selectionDragging = false;
    _crossBlockSelection = null;
    // 滚动条与横向拇指不是正文：按住它们拖动只滚动，整个拖选路径都不启动。
    _selectionPointerDownOnScrollbar = _hitTestScrollbar(event.position);
    if (_selectionPointerDownOnScrollbar) {
      _selectionPointerDown = null;
      _selectionPointerDownOnEditable = false;
      return;
    }
    // 只有按下点在真实输入区内，块内拖选才交给 TextField 原生处理；
    // 从正文两侧留白或块间留白按下时由外层接管。
    _selectionPointerDownOnEditable = _hitTestEditable(event.position);
  }

  void _handleSelectionPointerMove(PointerMoveEvent event) {
    _selectionPointerPosition = event.position;
    if (_selectionPointerDownOnScrollbar) return;
    // 表格拖选由表格自己的指针监听处理：这里的跨块文字拖选不要再把
    // 文档选区卷进来，否则同一段拖动会同时出现整表选区和跨块文字选区。
    if (_tablePointerDragging) {
      return;
    }
    final Offset? down = _selectionPointerDown;
    if (down == null) {
      return;
    }
    if (!_selectionDragging) {
      if ((event.position - down).distance < 6) {
        return;
      }
      final DocumentPosition? start = _positionAt(down);
      if (start == null) {
        return;
      }
      final DocumentPosition? current = _positionAt(event.position);
      if (current == null) {
        return;
      }
      // 只有「按下点在真实输入区内、且尚未跨块」时，才把块内拖选交给
      // TextField 原生处理；从正文两侧留白（红框）或块间留白起拖时由这一层
      // 接管，否则空白处拖不出选区。
      if (start.blockIndex == current.blockIndex &&
          _selectionPointerDownOnEditable) {
        return;
      }
      _selectionDragging = true;
      NotemarkDragSession.beginDrag();
      final DocumentPosition anchor = _snapAtomicBlockSelectionEdge(
        start,
        current,
      );
      widget.controller.setSelection(DocumentSelection(anchor, anchor));
      _crossBlockSelection = null;
      _installOwnedDragCopyHandler();
    }
    final DocumentPosition? rawPosition = _positionAt(event.position);
    if (rawPosition == null) {
      return;
    }
    // 容器块（表格、代码块）整块参与选择：端点落在块里时吸附到块靠外的
    // 一侧，鼠标停在块内任意位置，选区都覆盖整块。
    DocumentPosition anchor = widget.controller.selection.anchor;
    DocumentPosition extent = rawPosition;
    anchor = _snapAtomicBlockSelectionEdge(anchor, extent);
    extent = _snapAtomicBlockSelectionEdge(extent, anchor);
    final DocumentSelection selection = DocumentSelection(anchor, extent);
    if (!selection.isCollapsed &&
        selection.start.blockIndex != selection.end.blockIndex) {
      _crossBlockSelection = selection;
    }
    widget.controller.setSelection(selection);
    _autoScrollForSelection(event.position);
  }

  void _handleSelectionPointerUp(PointerEvent event) {
    _selectionScrollTimer?.cancel();
    _selectionScrollTimer = null;
    if (_tablePointerDragging) {
      // 表格拖选的指针抬起可能落在表格外：由编辑区顶层兜底结束，
      // 避免拖拽会话一直挂着、悬停反馈恢复不了。
      _handleTableCellPointerUp();
    }
    final bool ownedDrag = _selectionDragging;
    if (ownedDrag) NotemarkDragSession.endDrag();
    // 抬手后先别急着撤掉全局 Ctrl+C 处理器：焦点请求要到下一帧才真正生效，
    // 用户在抬起身边那一刻同时按下的 Ctrl+C 会落在这段空窗里。等本帧结束、
    // 焦点就位后再撤，处理器自身也只在「编辑器没有输入框持有焦点」时才动手。
    // 只读态随后同样把选区交回输入框，焦点就位，可以随编辑态一起卸载；
    // 常驻会让编辑器失去焦点后仍然抢走 Ctrl+C。
    if (ownedDrag) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _uninstallOwnedDragCopyHandler();
      });
    }
    _selectionPointerDown = null;
    _selectionPointerPosition = null;
    if (ownedDrag) setState(() => _selectionDragging = false);
    _selectionPointerDownOnEditable = false;
    _selectionPointerDownOnScrollbar = false;
    // 从留白/行间起拖的跨块选区由本层维护，全程没有给任何输入框焦点。
    // 抬头后把焦点与本地段原生选区交回输入框，用户接着就能继续输入，或用
    // 方向键收缩选区。
    if (ownedDrag) _handSelectionToEditable();
  }

  /// 拖选期间接管 Ctrl+C 和 Ctrl+Insert。
  ///
  /// 从留白或行间起拖的跨块选区全程没有输入框持有焦点，快捷键链收不到
  /// 按键。这里在拖选期间挂一个全局按键处理器，不依赖焦点：只要编辑器自己
  /// 没有任何输入框持有焦点（此时没有其他路径会处理这次 Ctrl+C），就由它
  /// 完成复制。鼠标抬起头后焦点交回输入框，处理器随即卸载。
  void _installOwnedDragCopyHandler() {
    if (_ownedDragCopyHandler != null) return;
    _ownedDragCopyHandler = _handleOwnedDragCopy;
    HardwareKeyboard.instance.addHandler(_ownedDragCopyHandler!);
  }

  void _uninstallOwnedDragCopyHandler() {
    final handler = _ownedDragCopyHandler;
    if (handler == null) return;
    HardwareKeyboard.instance.removeHandler(handler);
    _ownedDragCopyHandler = null;
  }

  bool _isCopyKey(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed &&
        !keyboard.isMetaPressed &&
        (event.logicalKey == LogicalKeyboardKey.keyC ||
            event.logicalKey == LogicalKeyboardKey.insert);
  }

  bool _handleOwnedDragCopy(KeyEvent event) {
    if (event is! KeyDownEvent || !_isCopyKey(event)) return false;
    // 持焦的输入框（含表格）有自己的快捷键路径，不能写两次剪贴板。
    if (_editorHasFocus) return false;
    if (_effectiveSelection.isCollapsed) return _copyTableSelectionText();
    unawaited(_copySelection());
    return true;
  }

  /// 把当前文档选区落到承载末端的那一个输入框：焦点交给它，并把本段在
  /// 选区里的那一段写进输入框自己的选区（原生选中态）。
  ///
  /// 跨块选区不可能全部放进单个 TextField，完整文本由编辑器统一复制；
  /// 输入框自己的选区只用来继续输入、方向键收缩与双击选词等原生交互。
  ///
  /// 只读只禁写入：选区交回输入框不改变文档，但能让方向键收缩、双击选词、
  /// 常驻复制快捷键与编辑态保持同一套行为。
  void _handSelectionToEditable() {
    final DocumentSelection selection = widget.controller.selection;
    if (selection.isCollapsed) return;
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (blocks.isEmpty) return;
    int index = selection.caret.blockIndex.clamp(0, blocks.length - 1);
    // 末端落在不可编辑块（表格、图片等）时，向两侧找最近可编辑块。
    int? focusable;
    for (int distance = 0; distance < blocks.length; distance++) {
      for (final int candidate in <int>[index - distance, index + distance]) {
        if (candidate < 0 || candidate >= blocks.length) continue;
        if (_isFocusableBlock(blocks[candidate])) {
          focusable = candidate;
          break;
        }
      }
      if (focusable != null) break;
    }
    if (focusable == null) return;
    final BlockNode block = blocks[focusable];
    final _BlockSelection? local = _documentSelectionFor(block);
    if (local == null) return;
    final TextEditingController? fieldController = _textControllers[block.id];
    final FocusNode? node = _focusNodes[block.id];
    if (fieldController == null || node == null) return;
    final int from = local.from.clamp(0, fieldController.text.length);
    final int to = local.to.clamp(0, fieldController.text.length);
    _applyingFromDocument = true;
    fieldController.selection = TextSelection(
      baseOffset: from,
      extentOffset: to,
    );
    _applyingFromDocument = false;
    node.requestFocus();
  }

  void _autoScrollForSelection(Offset globalPosition) {
    _selectionPointerPosition = globalPosition;
    _selectionScrollTimer ??= Timer.periodic(const Duration(milliseconds: 16), (
      _,
    ) {
      if (!mounted || !_selectionDragging || !_scroll.hasClients) {
        _selectionScrollTimer?.cancel();
        _selectionScrollTimer = null;
        return;
      }
      final box =
          _selectionViewport.currentContext?.findRenderObject() as RenderBox?;
      final point = _selectionPointerPosition;
      if (box == null || point == null) return;
      final local = box.globalToLocal(point);
      final delta = local.dy < 36
          ? -12.0
          : local.dy > box.size.height - 36
          ? 12.0
          : 0.0;
      if (delta == 0) return;
      final offset = (_scroll.offset + delta).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      if (offset == _scroll.offset) return;
      _scroll.jumpTo(offset);
      // 跳转只更新滚动偏移，块的真实位置要等下一帧重排才生效；因此在本帧末尾
      // 重算一次落点，让选区跟上新出现的块，快速拖到底部时中间不会漏选。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_selectionDragging) return;
        final position = _positionAt(point);
        if (position == null) return;
        DocumentPosition anchor = widget.controller.selection.anchor;
        DocumentPosition extent = position;
        anchor = _snapAtomicBlockSelectionEdge(anchor, extent);
        extent = _snapAtomicBlockSelectionEdge(extent, anchor);
        final DocumentSelection selection = DocumentSelection(anchor, extent);
        if (!selection.isCollapsed &&
            selection.start.blockIndex != selection.end.blockIndex) {
          _crossBlockSelection = selection;
        }
        widget.controller.setSelection(selection);
      });
    });
  }

  /// 容器块作为整体参与选择：端点落在块内时吸附到块靠外的一侧。
  ///
  /// 表格与代码块都是自带背景与边框的容器，按字符级把选中色铺进去会与容器
  /// 底色叠成两层、块内留白还留白；整体参与后鼠标停在块内任意位置，选区都
  /// 覆盖整块，复制也拿到整块内容。
  ///
  /// [other] 是选区的另一端：端点排在它前面取块首、排在它后面取块尾。
  /// 这样从下往上与从上往下拖到同一位置得到同一个块级选区，不按命中位置拆开。
  DocumentPosition _snapAtomicBlockSelectionEdge(
    DocumentPosition edge,
    DocumentPosition other,
  ) {
    final BlockNode block = widget.controller.document.blockAt(edge.blockIndex);
    if (block is! TableBlockNode && block is! CodeBlockNode) return edge;
    final int order = _compareDocumentPosition(edge, other);
    if (order == 0) return edge;
    return DocumentPosition(
      edge.blockIndex,
      order > 0 ? block.plainText.length : 0,
    );
  }

  /// 两个文档位置的先后：负数表示 [a] 在前，正数表示在后。
  int _compareDocumentPosition(DocumentPosition a, DocumentPosition b) {
    if (a.blockIndex != b.blockIndex) {
      return a.blockIndex < b.blockIndex ? -1 : 1;
    }
    return a.offset.compareTo(b.offset);
  }

  /// 坐标命中测试：把屏幕坐标换算成文档位置。
  ///
  /// 命中函数是选择是否流畅的唯一入口，必须同时满足：
  ///
  /// 1. 连续：正文列两侧的留白把横向夹到该行行首/行尾，而不是退化成整块的
  ///    块首/块尾；块间留白落到上下相邻行；分割线、图片这类原子块按上下半
  ///    穿透到相邻文字块。端点不会卡在原子块里来回跳。
  /// 2. 单调：块按列表顺序覆盖连续的纵向区间，同一纵向位置从上往下扫时文档
  ///    偏移不递减，整条拖选不会回跳。
  ///
  /// 视口内的块用真实排版命中；视口外或已被列表回收的块按缓存的块高累加
  /// 定位，只依赖文档几何，长文档拖到远处不会因为拿不到 RenderBox 而中断。
  DocumentPosition? _positionAt(Offset globalPosition) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (blocks.isEmpty) {
      return null;
    }
    // 一、已挂载的块：用真实渲染矩形命中，最精确。
    final List<int> mounted = _mountedBlockIndices.isEmpty
        ? <int>[for (int i = 0; i < blocks.length; i++) i]
        : _mountedBlockIndices;
    for (final int index in mounted) {
      if (index < 0 || index >= blocks.length) {
        continue;
      }
      final BlockNode block = blocks[index];
      final BuildContext? blockContext = _blockKeys[block.id]?.currentContext;
      if (blockContext == null) {
        continue;
      }
      final RenderBox? box = blockContext.findRenderObject() as RenderBox?;
      // 被列表保活但已经滚出视口的块，其渲染对象可能尚未重新布局，
      // 取到的是非有限的变换（globalToLocal 得到 NaN）。NaN 与数字比较
      // 恒为 false，会骗过下面的纵向范围判断，把一个远在上方的块当成
      // 命中点，进而把拖选锚点定到错误的位置——长文档里向上反向拖选时
      // 就表现为方向反了。这类块必须直接跳过，交给视口外的几何定位。
      if (box == null || !box.hasSize || !box.attached) {
        continue;
      }
      if (!box.size.width.isFinite || !box.size.height.isFinite) {
        continue;
      }
      // 保活但未重新布局的块，transform 里可能是 NaN：globalToLocal 会
      // 直接返回 (0,0)，仅看 local 的有限性拦不住。先看它换算到全局的
      // 原位是否有限。
      final Offset boxOrigin = box.localToGlobal(Offset.zero);
      if (!boxOrigin.dx.isFinite || !boxOrigin.dy.isFinite) {
        continue;
      }
      final Offset local = box.globalToLocal(globalPosition);
      if (!local.dx.isFinite || !local.dy.isFinite) {
        continue;
      }
      if (local.dy < 0 || local.dy >= box.size.height) {
        continue;
      }
      final DocumentPosition? position = _positionInBlock(
        blockContext,
        block,
        index,
        box,
        globalPosition,
      );
      if (position != null) {
        return position;
      }
    }
    // 二、视口外：按累计块高定位，不依赖 RenderBox。
    return _positionOutsideViewport(globalPosition);
  }

  /// 刷新已挂载块索引；每帧末尾调用一次。
  void _refreshMountedBlocks() {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    final List<int> mounted = <int>[];
    for (int index = 0; index < blocks.length; index++) {
      if (_blockKeys[blocks[index].id]?.currentContext != null) {
        mounted.add(index);
      }
    }
    _mountedBlockIndices = mounted;
  }

  /// 本帧末尾刷新一次已挂载块索引（重复调用只生效一次）。
  void _scheduleMountedRefresh() {
    if (_mountedRefreshScheduled) return;
    _mountedRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mountedRefreshScheduled = false;
      if (!mounted) return;
      _refreshMountedBlocks();
    });
  }

  /// 落点在某个块的纵向范围内时的精确命中。
  ///
  /// 文本块优先用输入区：横向落在正文列外（两侧留白）时把 x 夹到输入区左右
  /// 边界，落点自然变成该行行首/行尾；纵向落在块内留白时夹到首/末行。
  DocumentPosition? _positionInBlock(
    BuildContext blockContext,
    BlockNode block,
    int index,
    RenderBox box,
    Offset globalPosition,
  ) {
    final Offset local = box.globalToLocal(globalPosition);
    if (block is! TextBlockNode) {
      // 代码块与表格内部有真实输入区：按落点映射到块内字符位置。
      final DocumentPosition? inside = _nonTextBlockPositionAt(
        blockContext as Element,
        block,
        index,
        globalPosition,
      );
      if (inside != null) {
        return inside;
      }
      if (block is DividerBlockNode ||
          block is ImageBlockNode ||
          block is FileBlockNode ||
          block is EmbedBlockNode) {
        // 原子块不参与文字选择：按上下半穿透到相邻文字块，端点连续通过。
        return _neighborTextBlockPosition(
          index,
          below: local.dy > box.size.height / 2,
        );
      }
      final int length = _blockTextLength(block);
      return DocumentPosition(
        index,
        local.dy > box.size.height / 2 ? length : 0,
      );
    }
    final RenderEditable? editable = _renderEditableIn(blockContext);
    if (editable != null && editable.hasSize) {
      final Rect rect = _editableRect(editable);
      final double dx = globalPosition.dx
          .clamp(rect.left, rect.right)
          .toDouble();
      final double dy = globalPosition.dy
          .clamp(rect.top, rect.bottom)
          .toDouble();
      final TextPosition position = editable.getPositionForPoint(
        Offset(dx, dy),
      );
      return DocumentPosition(
        index,
        position.offset.clamp(0, _blockTextLength(block)),
      );
    }
    final TextPainter painter = _blockTextPainter(
      block,
      box.size.width - _gutterWidth,
    );
    final TextPosition position = painter.getPositionForOffset(
      Offset(
        (local.dx - _gutterWidth).clamp(0, painter.width).toDouble(),
        local.dy.clamp(0, painter.height).toDouble(),
      ),
    );
    return DocumentPosition(
      index,
      position.offset.clamp(0, _blockTextLength(block)),
    );
  }

  int _blockTextLength(BlockNode block) => block is TextBlockNode
      ? InlineNodes.plainText(block.inlines).length
      : block.plainText.length;

  /// 原子块穿透：返回它之前或之后最近一个可编辑的可见块边界位置。
  ///
  /// [below] 为真取之后的块首，否则取之前的块尾；跳过中间其它原子块与
  /// 折叠隐藏的块，保证同一纵向落点对应唯一、单调的文档位置。
  DocumentPosition _neighborTextBlockPosition(
    int index, {
    required bool below,
  }) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (below) {
      for (int i = index + 1; i < blocks.length; i++) {
        final BlockNode candidate = blocks[i];
        if (candidate is TextBlockNode || candidate is CodeBlockNode) {
          return DocumentPosition(i, 0);
        }
      }
      return DocumentPosition(index, 0);
    }
    for (int i = index - 1; i >= 0; i--) {
      final BlockNode candidate = blocks[i];
      if (candidate is TextBlockNode || candidate is CodeBlockNode) {
        return DocumentPosition(i, _blockTextLength(candidate));
      }
    }
    return DocumentPosition(index, 0);
  }

  /// 视口外或已回收块的命中：按缓存的块高累加定位。
  ///
  /// 几何只依赖块顺序与块高，累加后的 top 单调，落点不会在块之间回跳；
  /// 块内偏移按该块高度的比例换算，块滚回视口后由真实排版校准。
  /// 被折叠的 toggle 子块不在列表里，高度计 0，落点自动归到可见块。
  DocumentPosition _positionOutsideViewport(Offset globalPosition) {
    _ensureBlockGeometry();
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    final int count = blocks.length;
    final RenderBox? viewport =
        _selectionViewport.currentContext?.findRenderObject() as RenderBox?;
    final double viewportTop = viewport != null && viewport.hasSize
        ? viewport.localToGlobal(Offset.zero).dy
        : 0;
    final double scrollOffset = _scroll.hasClients
        ? _scroll.position.pixels
        : 0;
    final double contentY =
        globalPosition.dy - viewportTop + scrollOffset - _editorTopPadding;
    if (contentY <= 0) {
      return _firstEditablePosition();
    }
    if (contentY >= _blockTops[count - 1] + _blockHeights[count - 1]) {
      return _lastEditablePosition();
    }
    // 二分找块：top 单调递增。
    int lo = 0;
    int hi = count - 1;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (contentY < _blockTops[mid] + _blockHeights[mid]) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    // 折叠区域高度为 0，落点可能停在隐藏块上：归到最近的可见块。
    int index = lo;
    while (index < count && _blockHeights[index] <= 0) {
      index++;
    }
    if (index >= count) {
      index = lo;
      while (index >= 0 && _blockHeights[index] <= 0) {
        index--;
      }
      if (index < 0) {
        return _lastEditablePosition();
      }
    }
    final BlockNode block = blocks[index];
    final double height = _blockHeights[index];
    final double ratio = height <= 0
        ? 0
        : ((contentY - _blockTops[index]) / height).clamp(0.0, 1.0).toDouble();
    if (block is TextBlockNode || block is CodeBlockNode) {
      final int length = _blockTextLength(block);
      return DocumentPosition(index, (length * ratio).round());
    }
    return DocumentPosition(index, ratio >= 0.5 ? _blockTextLength(block) : 0);
  }

  /// 该块当前是否在列表里（折叠的 toggle 子块不在）。
  bool _isVisibleBlockIndex(int index) {
    if (index < 0 || index >= _blockTops.length) return false;
    return _blockHeights[index] > 0;
  }

  DocumentPosition _firstEditablePosition() {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    for (int i = 0; i < blocks.length; i++) {
      final BlockNode block = blocks[i];
      if (_isVisibleBlockIndex(i) &&
          (block is TextBlockNode || block is CodeBlockNode)) {
        return DocumentPosition(i, 0);
      }
    }
    return DocumentPosition.zero;
  }

  DocumentPosition _lastEditablePosition() {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    for (int i = blocks.length - 1; i >= 0; i--) {
      final BlockNode block = blocks[i];
      if (_isVisibleBlockIndex(i) &&
          (block is TextBlockNode || block is CodeBlockNode)) {
        return DocumentPosition(i, _blockTextLength(block));
      }
    }
    return DocumentPosition.zero;
  }

  /// 重建文档几何：每块相对正文顶部的 top 与高度。
  ///
  /// 高度优先用实测缓存；从未进入视口的块按文本长度估算。累加 top 单调，
  /// 是长文档命中不依赖 live RenderBox 的前提。折叠隐藏的块高度计 0，
  /// 几何与真实列表保持一致，落点不会整体偏移。
  void _ensureBlockGeometry() {
    if (!_geometryDirty) {
      return;
    }
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    final int count = blocks.length;
    if (count == 0) {
      _blockTops = const <double>[];
      _blockHeights = const <double>[];
      _geometryDirty = false;
      return;
    }
    final Set<int> visible = _visibleEditorBlocks().toSet();
    final List<double> tops = List<double>.filled(count, 0);
    final List<double> heights = List<double>.filled(count, 0);
    double cursor = 0;
    for (int i = 0; i < count; i++) {
      final BlockNode block = blocks[i];
      tops[i] = cursor;
      if (!visible.contains(i)) {
        continue;
      }
      final double height =
          _blockHeightCache[block.id] ?? _estimatedBlockHeight(block);
      heights[i] = height;
      cursor += height;
    }
    _blockTops = tops;
    _blockHeights = heights;
    _geometryDirty = false;
  }

  /// 未实测块的高度估算：按字号与正文宽度粗算行数。
  ///
  /// 只用于视口外定位，精度要求低；误差只影响一次性跳跃的落点，块滚回
  /// 视口后会以真实高度覆盖并重算。
  double _estimatedBlockHeight(BlockNode block) {
    final double gap = 2 * _blockVerticalGap(block);
    if (block is DividerBlockNode) {
      return 21 + gap;
    }
    if (block is CodeBlockNode) {
      final int lines = block.code.isEmpty
          ? 1
          : '\n'.allMatches(block.code).length + 1;
      return lines * 22.0 + 32 + gap;
    }
    if (block is TableBlockNode) {
      final int rows = block.table.rowCount < 1 ? 1 : block.table.rowCount;
      return rows * 48.0 + gap;
    }
    if (block is! TextBlockNode) {
      return 160 + gap;
    }
    final TextStyle style = _styleFor(
      block,
      Theme.of(context),
      widget.textStyle,
    );
    final double fontSize = style.fontSize ?? 16;
    final double lineHeight = fontSize * (style.height ?? 1.45);
    final double textWidth = (_contentWidth - _gutterWidth)
        .clamp(1.0, 4000.0)
        .toDouble();
    final double charWidth = math.max(1.0, fontSize * 0.55);
    final int perLine = math.max(1, (textWidth / charWidth).floor());
    final int length = _blockTextLength(block);
    final int lines = math.max(1, (length / perLine).ceil());
    return lines * lineHeight + gap;
  }

  /// 记录一块的实测高度；变化时把几何标脏。
  void _captureBlockHeight(String blockId) {
    final RenderBox? box =
        _blockKeys[blockId]?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.size.height.isFinite) {
      return;
    }
    if (box.size.height <= 0) {
      return;
    }
    final double? previous = _blockHeightCache[blockId];
    if (previous == null || (previous - box.size.height).abs() > 0.5) {
      _blockHeightCache[blockId] = box.size.height;
      _geometryDirty = true;
    }
  }

  /// 块内横向拇指的渲染对象：代码块这类自己滚的输入区把拇指矩形登记进来，
  /// 「按住滚动条只滚动、不选字」才能按真实位置判定。
  final Map<String, GlobalKey> _blockThumbKeys = <String, GlobalKey>{};

  /// 登记（或取回）某个块内横向拇指的渲染对象。
  GlobalKey _blockThumbKeyFor(String blockId) =>
      _blockThumbKeys.putIfAbsent(blockId, GlobalKey.new);

  /// 落点是否落在滚动条上（编辑区纵向滚动条或块内横向拇指）。
  ///
  /// 滚动条画在内容之上，不属于文字排版：按在它上面拖动只是滚动，不该拖出
  /// 正文或表格选区。纵向条贴在编辑区右缘、宽度 [AppScrollbar.thickness]；
  /// 块内横向拇指按各自滚动区的真实矩形判定。
  bool _hitTestScrollbar(Offset globalPosition) {
    for (final GlobalKey<NotemarkTableOverflowState> key
        in _tableOverflowKeys.values) {
      final NotemarkTableOverflowState? overflow = key.currentState;
      if (overflow != null && overflow.hitTestsScrollbar(globalPosition)) {
        return true;
      }
    }
    for (final GlobalKey key in _blockThumbKeys.values) {
      final RenderObject? object = key.currentContext?.findRenderObject();
      if (object is! RenderBox || !object.attached || !object.hasSize) {
        continue;
      }
      final Offset origin = object.localToGlobal(Offset.zero);
      if (!origin.dx.isFinite || !origin.dy.isFinite) continue;
      final Offset local = object.globalToLocal(globalPosition);
      if (!local.dx.isFinite || !local.dy.isFinite) continue;
      if (local.dx >= 0 &&
          local.dx <= object.size.width &&
          local.dy >= 0 &&
          local.dy <= object.size.height) {
        return true;
      }
    }
    final RenderObject? viewport = _selectionViewport.currentContext
        ?.findRenderObject();
    if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
      final Offset origin = viewport.localToGlobal(Offset.zero);
      if (origin.dx.isFinite && origin.dy.isFinite) {
        final Offset local = viewport.globalToLocal(globalPosition);
        if (local.dx.isFinite &&
            local.dy.isFinite &&
            local.dy >= 0 &&
            local.dy <= viewport.size.height &&
            local.dx >= viewport.size.width - AppScrollbar.thickness &&
            local.dx <= viewport.size.width) {
          return true;
        }
      }
    }
    return false;
  }

  /// 落点是否落在某个真实输入区内。
  ///
  /// 只有落下点在这里，块内拖选才交给 TextField 原生处理；从正文两侧留白
  /// 或块间留白按下时由外层接管，否则空白处拖不出选区。代码块与表格单元格
  /// 内部同样是真实输入区，按各自 RenderEditable 的矩形判断。滚动条落在
  /// 输入区之上时不算：按住滚动条拖动只能滚动，不能选字。
  bool _hitTestEditable(Offset globalPosition) {
    if (_hitTestScrollbar(globalPosition)) return false;
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    final List<int> mounted = _mountedBlockIndices.isEmpty
        ? <int>[for (int i = 0; i < blocks.length; i++) i]
        : _mountedBlockIndices;
    for (final int index in mounted) {
      if (index < 0 || index >= blocks.length) {
        continue;
      }
      final BlockNode block = blocks[index];
      final BuildContext? blockContext = _blockKeys[block.id]?.currentContext;
      if (blockContext == null) {
        continue;
      }
      final RenderBox? box = blockContext.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) {
        continue;
      }
      if (!box.size.width.isFinite || !box.size.height.isFinite) {
        continue;
      }
      final Offset boxOrigin = box.localToGlobal(Offset.zero);
      if (!boxOrigin.dx.isFinite || !boxOrigin.dy.isFinite) {
        continue;
      }
      final Offset local = box.globalToLocal(globalPosition);
      if (!local.dx.isFinite || !local.dy.isFinite) {
        continue;
      }
      if (local.dy < 0 || local.dy >= box.size.height) {
        continue;
      }
      bool hit = false;
      void visit(RenderObject child) {
        if (hit) return;
        if (child is RenderEditable &&
            _editableContains(child, globalPosition)) {
          hit = true;
          return;
        }
        child.visitChildren(visit);
      }

      box.visitChildren(visit);
      return hit;
    }
    return false;
  }

  /// 非文本块（代码块、表格）内的落点定位。
  ///
  /// 这些块内部是真实输入区（代码块一个、表格每格一个），按输入区自己的命中
  /// 测试把落点换算成块内字符偏移：代码块直接取偏移，表格先由输入区的键认回
  /// 行列、再加上该格在块纯文本里的起点。返回 null 表示落点不在任何输入区上，
  /// 交给调用方按块上下半回退。
  DocumentPosition? _nonTextBlockPositionAt(
    Element blockElement,
    BlockNode block,
    int index,
    Offset globalPosition,
  ) {
    DocumentPosition? found;
    void visit(Element element) {
      if (found != null) return;
      final RenderEditable? editable = element.widget is TextField
          ? _firstRenderEditableOf(element)
          : null;
      if (editable != null && _editableContains(editable, globalPosition)) {
        final int offset = editable.getPositionForPoint(globalPosition).offset;
        if (block is CodeBlockNode) {
          found = DocumentPosition(index, offset.clamp(0, block.code.length));
        } else if (block is TableBlockNode) {
          final (int, int)? cell = _cellOfField(element);
          final (int, int)? range = cell == null
              ? null
              : block.cellRanges[cell];
          if (range != null) {
            final int length = range.$2 - range.$1;
            found = DocumentPosition(
              index,
              range.$1 + offset.clamp(0, length < 0 ? 0 : length),
            );
          }
        }
        if (found != null) return;
      }
      element.visitChildElements(visit);
    }

    blockElement.visitChildElements(visit);
    return found;
  }

  /// 单元格输入区的行列：键由 `_buildTableCell` 按 `行-列-块标识` 生成。
  (int, int)? _cellOfField(Element element) {
    final Key? key = element.widget.key;
    if (key is! ValueKey<String>) return null;
    const String prefix = 'table-cell-field-';
    if (!key.value.startsWith(prefix)) return null;
    final List<String> parts = key.value.substring(prefix.length).split('-');
    if (parts.length < 2) return null;
    final int? row = int.tryParse(parts[0]);
    final int? column = int.tryParse(parts[1]);
    if (row == null || column == null) return null;
    return (row, column);
  }

  /// 取控件子树里的第一个输入区渲染对象。
  RenderEditable? _firstRenderEditableOf(Element element) {
    RenderEditable? result;
    void visit(RenderObject child) {
      if (result != null) return;
      if (child is RenderEditable) {
        result = child;
        return;
      }
      child.visitChildren(visit);
    }

    element.renderObject?.visitChildren(visit);
    return result;
  }

  /// 落点是否在该输入区的可见矩形内（两者都按根坐标换算）。
  bool _editableContains(RenderEditable editable, Offset globalPosition) =>
      _editableRect(editable).contains(globalPosition);

  /// 输入区的可见矩形（根坐标）。
  Rect _editableRect(RenderEditable editable) {
    if (!editable.hasSize || !editable.attached) return Rect.zero;
    final Matrix4 transform = editable.getTransformTo(null);
    final Offset topLeft = MatrixUtils.transformPoint(transform, Offset.zero);
    final Offset bottomRight = MatrixUtils.transformPoint(
      transform,
      editable.size.bottomRight(Offset.zero),
    );
    if (!topLeft.dx.isFinite ||
        !topLeft.dy.isFinite ||
        !bottomRight.dx.isFinite ||
        !bottomRight.dy.isFinite) {
      return Rect.zero;
    }
    return Rect.fromPoints(topLeft, bottomRight);
  }

  /// 全局落点换算成指定块内的字符偏移；输入区不可用时返回 0。
  ///
  /// 落点在本块上下内边距里时取最近的行（上方取块首、下方取块尾），
  /// 而不是一律回到块首——否则点在靠后的位置时光标会被拽到块开头。
  int _offsetAtInBlock(String blockId, Offset globalPosition) {
    final BuildContext? blockContext = _blockKeys[blockId]?.currentContext;
    if (blockContext == null) {
      return 0;
    }
    final RenderEditable? editable = _renderEditableIn(blockContext);
    if (editable == null || !editable.hasSize) {
      return 0;
    }
    final Rect rect = _editableRect(editable);
    if (globalPosition.dy < rect.top) {
      return 0;
    }
    if (globalPosition.dy > rect.bottom) {
      return editable
          .getPositionForPoint(Offset(globalPosition.dx, rect.bottom))
          .offset;
    }
    return editable.getPositionForPoint(globalPosition).offset;
  }

  /// 在块子树中查找可编辑区域的渲染对象，用其真实排版结果做命中测试。
  RenderEditable? _renderEditableIn(BuildContext context) {
    RenderEditable? result;
    void visit(RenderObject child) {
      if (result != null) {
        return;
      }
      if (child is RenderEditable) {
        result = child;
        return;
      }
      child.visitChildren(visit);
    }

    context.findRenderObject()?.visitChildren(visit);
    return result;
  }

  TextPainter _blockTextPainter(TextBlockNode block, double maxWidth) {
    final TextStyle style =
        widget.textStyle ??
        Theme.of(context).textTheme.bodyMedium ??
        const TextStyle(fontSize: 14);
    final TextPainter painter = TextPainter(
      text: TextSpan(text: block.plainText, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth.isFinite && maxWidth > 0 ? maxWidth : 600);
    return painter;
  }

  GlobalKey _blockKeyFor(String id) =>
      _blockKeys.putIfAbsent(id, GlobalKey.new);

  GlobalKey _blockHandleKeyFor(String id) =>
      _blockHandleKeys.putIfAbsent(id, GlobalKey.new);

  /// 文本块首行的高度，用于把行首方块对齐到首行中线。
  ///
  /// 行首槽位按 [CrossAxisAlignment.start] 起排，16 高的方块比首行矮时
  /// 会停在行的上沿；调用方据此补出垂直偏移。非文本块没有正文行高，
  /// 返回方块自身高度，保持原来的顶对齐。
  double _firstLineHeight(ThemeData theme, BlockNode block) {
    if (block is! TextBlockNode) return _blockHandleExtent;
    final TextStyle style = _styleFor(block, theme, widget.textStyle);
    return AppSelectionGeometry.lineHeightOf(
      style,
      MediaQuery.textScalerOf(context),
    );
  }

  /// 块之间的垂直留白：列表中相邻项贴近，普通块之间留出紧凑段落感。
  double _blockVerticalGap(BlockNode block) {
    if (block.type.isList) {
      return 2;
    }
    if (block.type == BlockType.heading1 ||
        block.type == BlockType.heading2 ||
        block.type == BlockType.heading3) {
      return 5;
    }
    return 3;
  }

  Widget _buildBlock(BuildContext context, ThemeData theme, int index) {
    final BlockNode block = widget.controller.document.blockAt(index);
    // 每块布局后记录实测高度，供视口外命中与长文档几何使用；已挂载块索引
    // 每帧只刷新一次，命中测试不逐块扫全文。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _captureBlockHeight(block.id);
    });
    _scheduleMountedRefresh();
    final _BlockSelection? selection = _documentSelectionFor(block);
    final Widget content = switch (block) {
      TextBlockNode() => _buildTextBlock(theme, block, index),
      CodeBlockNode() => _buildCodeBlock(
        theme,
        block,
        // 整块被覆盖时才由容器铺满底色；只选中一部分时交给字符级叠加层，
        // 不会整块变色。
        selected: selection?.coversWhole ?? false,
      ),
      TableBlockNode() => _DragHoverGuard(
        selectionPressed: () => _selectionPointerDown != null,
        child: _buildTableBlock(
          theme,
          block,
          // 表格作为整体参与文档选区：只要选区碰到表格就整表选中，不按行列
          // 或格子拆分。
          inDocumentSelection: selection != null,
        ),
      ),
      ImageBlockNode() => _buildImageBlock(theme, block),
      DividerBlockNode() => _buildDividerBlock(theme, block),
      FileBlockNode() => _buildFileBlock(theme, block),
      EmbedBlockNode() => _placeholder(
        theme,
        'link',
        block.title ?? '嵌入',
        block.url,
      ),
      _ => Text(block.plainText, style: widget.textStyle),
    };
    final double firstLineHeight = _firstLineHeight(theme, block);
    final double handleBarHeight = firstLineHeight + _blockHandleBarExtra;
    // 图片块：竖条拉满整张图片的高度；其余块竖条按首行行高略长、居中于首行。
    final bool stretchHandle = block is ImageBlockNode;
    final Widget row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (stretchHandle)
          const SizedBox(width: _gutterWidth)
        else
          // 行首竖条：占左侧留白，纵向居中于首行；不参与正文对齐。
          SizedBox(
            width: _gutterWidth,
            height: firstLineHeight,
            child: ValueListenableBuilder<int?>(
              valueListenable: _hoveredBlockIndex,
              builder:
                  (BuildContext context, int? hovered, Widget? child) =>
                      _buildBlockHandle(
                        theme,
                        index,
                        blockId: block.id,
                        active:
                            hovered == index || _blockMenuBlockId == block.id,
                        slotHeight: firstLineHeight,
                        barHeight: handleBarHeight,
                      ),
            ),
          ),
        Expanded(
          child: _withDocumentSelection(
            theme,
            block,
            selection,
            _withComments(theme, block, content),
          ),
        ),
      ],
    );
    return NotemarkHoverRegion(
      // 整块（含行间留白与行首槽位）保持文本光标：文字行之间移动时
      // 不再在 I 形光标与箭头之间闪烁。行首方块的点击手势会覆盖这块
      // 区域自己的手形光标。
      cursor: SystemMouseCursors.text,
      onEnter: (_) => _setHoveredBlock(index),
      onExit: (_) => _setHoveredBlock(null),
      child: KeyedSubtree(
        key: _blockKeyFor(block.id),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: _blockVerticalGap(block)),
          child: stretchHandle
              // 竖条叠在左侧留白上，上下贴齐块（即图片）高度。
              ? Stack(
                  children: <Widget>[
                    row,
                    if (!widget.readOnly)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: _gutterWidth,
                        child: ValueListenableBuilder<int?>(
                          valueListenable: _hoveredBlockIndex,
                          builder:
                              (
                                BuildContext context,
                                int? hovered,
                                Widget? child,
                              ) => _buildBlockHandle(
                                theme,
                                index,
                                blockId: block.id,
                                active:
                                    hovered == index ||
                                    _blockMenuBlockId == block.id,
                                stretch: true,
                              ),
                        ),
                      ),
                  ],
                )
              : row,
        ),
      ),
    );
  }

  /// 行首竖条手柄：单击打开该行的操作菜单。
  ///
  /// 文本块竖条垂直居中于首行、比行高略长；图片块竖条拉满整张图片的高度。
  /// 宽度固定，颜色固定为次级文字色；静止时隐藏，悬停到该行时显现。
  Widget _buildBlockHandle(
    ThemeData theme,
    int index, {
    required String blockId,
    required bool active,
    double? slotHeight,
    double? barHeight,
    bool stretch = false,
  }) {
    if (widget.readOnly) {
      return stretch
          ? const SizedBox.shrink()
          : SizedBox(width: _gutterWidth, height: slotHeight);
    }
    final Color markColor = theme.colorScheme.onSurfaceVariant;
    final Widget bar = _BlockHandleMark(
      color: markColor,
      height: stretch ? double.infinity : barHeight!,
    );
    final Widget content = SizedBox(
      key: _blockHandleKeyFor(blockId),
      width: _gutterWidth,
      height: stretch ? null : slotHeight,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(left: _blockHandleLeftInset),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 120),
            opacity: active ? 1 : 0,
            // 文本块竖条比首行略高：OverflowBox 让它上下溢出而不撑高行。
            child: stretch
                ? bar
                : OverflowBox(
                    alignment: Alignment.centerLeft,
                    minHeight: barHeight,
                    maxHeight: barHeight,
                    child: bar,
                  ),
          ),
        ),
      ),
    );
    return Tooltip(
      message: '行操作',
      child: NotemarkHoverRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: ValueKey<String>('rich-editor-block-handle-$blockId'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (TapUpDetails details) => unawaited(_openBlockMenu(blockId)),
          child: content,
        ),
      ),
    );
  }

  /// 文档级跨块选区在本块上的可见选区。
  ///
  /// 每个块是独立的 TextField，只会绘制自己内部的选区；跨块拖选时文档选区虽然
  /// 完整，块与块之间的部分却没有任何绘制。这里按文档选区把本块该显示的部分
  /// 补上，几何与原生选区保持一致（实心矩形、同一选区色），让跨块与块内的
  /// 观感连成一片。
  ///
  /// 底色用不透明的选区实色而非半透明色：叠加层与容器块底色在重叠处仍是
  /// 同一个颜色，不会因为叠了两层而深一块浅一块。
  ///
  /// 图片、附件、分割线不参与文字选择，直接跳过：选区从它们身上「穿过」，
  /// 不画任何底色。
  Widget _withDocumentSelection(
    ThemeData theme,
    BlockNode block,
    _BlockSelection? selection,
    Widget child,
  ) {
    if (block is ImageBlockNode ||
        block is FileBlockNode ||
        block is EmbedBlockNode ||
        block is DividerBlockNode ||
        block is TableBlockNode) {
      return child;
    }
    final Color color = AppSelectionStyle.blockSurfaceFill(context);
    final bool emptyText =
        block is TextBlockNode && InlineNodes.plainText(block.inlines).isEmpty;
    final String fallbackText = block is TextBlockNode
        ? InlineNodes.plainText(block.inlines)
        : block.plainText;
    final TextStyle fallbackStyle = block is TextBlockNode
        ? _styleFor(block, theme, widget.textStyle)
        : const TextStyle(
            fontFamily: 'Consolas',
            fontFamilyFallback: <String>['Courier New'],
            fontSize: 14,
          );
    // 叠加层始终是同一类叶节点：无选区时传空范围，块自身只画字形级底色。
    // 不能在有无选区之间换控件类型或换槽位结构：叠加层入树的那一帧会
    // 改变输入框的渲染子树，原生拖选手势当场中断。
    final Widget overlay = _DocumentSelectionOverlay(
      // 无选区时不带键：折叠状态不画任何底色，也与「这块在选区内」区分开。
      key: selection == null
          ? null
          : ValueKey<String>('document-selection-${block.id}'),
      resolveEditable: () {
        final BuildContext? blockContext = _blockKeyFor(
          block.id,
        ).currentContext;
        if (blockContext == null) return null;
        return _renderEditableIn(blockContext);
      },
      fallbackText: fallbackText,
      fallbackStyle: fallbackStyle,
      textDirection: Directionality.of(context),
      start: selection?.from ?? 0,
      end: selection?.to ?? 0,
      color: color,
      // 空块夹在选区中间时用一行高度表示「这一行也在选区内」：高度与
      // 有字时的行盒同源，不会比相邻行明显更高或更矮。
      emptyLineHeight: selection != null && emptyText
          ? AppSelectionGeometry.lineHeightOf(
              fallbackStyle,
              MediaQuery.textScalerOf(context),
            )
          : null,
    );
    // 选区画在字形下层，与原生选区一致：字形不被叠加色渲染，选中文字保持
    // 完整对比度。容器块（表格）自己把整块底色画在内容里，不经过这里。
    // 不参与命中：点击与拖选仍落到上层控件。
    return Stack(
      children: <Widget>[
        Positioned.fill(child: IgnorePointer(child: overlay)),
        child,
      ],
    );
  }

  /// 文档级选区落在 [block] 上的部分；不在选区里时为 null。
  ///
  /// 块内与跨块共用同一套文档选区与同一个叠加层：本块负责画自己那一段，
  /// 块与块之间没有输入区负责的部分也由这里补上，整条选区看起来是连续的。
  _BlockSelection? _documentSelectionFor(BlockNode block) {
    final DocumentSelection selection = widget.controller.selection;
    if (selection.isCollapsed) return null;
    final int index = widget.controller.document.indexOfBlockId(block.id);
    if (index < 0) return null;
    if (index < selection.start.blockIndex ||
        index > selection.end.blockIndex) {
      return null;
    }
    final bool isFirst = index == selection.start.blockIndex;
    final bool isLast = index == selection.end.blockIndex;
    final int length = block is TextBlockNode
        ? InlineNodes.plainText(block.inlines).length
        : block.plainText.length;
    final int from = isFirst ? selection.start.offset : 0;
    final int to = isLast ? selection.end.offset : length;
    // 整块都被文档选区覆盖（从头到尾）时，容器块可以直接铺满整块底色；
    // 只有部分被覆盖时保持原样，避免整块误导性地变色。
    final bool coversWhole = from <= 0 && to >= length;
    return _BlockSelection(from: from, to: to, coversWhole: coversWhole);
  }

  void _setHoveredBlock(int? index) {
    if (_hoveredBlockIndex.value == index) return;
    // 只通知行首方块重建：悬停是纯视觉状态，不能牵连整页输入框重建，
    // 否则鼠标在行间移动时当前输入框会被反复刷新。
    _hoveredBlockIndex.value = index;
  }

  /// 代码块/表格等控件的删除按钮，悬停在当前块时显示。
  Widget _blockDeleteButton(String blockId, {String tooltip = '删除'}) {
    if (widget.readOnly) return const SizedBox.shrink();
    final int index = widget.controller.document.indexOfBlockId(blockId);
    if (index < 0) return const SizedBox.shrink();
    return IconButton(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 24, height: 24),
      onPressed: () => _runToolAction(
        () => widget.controller.executeCommand(
          DeleteBlockCommand(blockIndex: index),
        ),
      ),
      icon: const LucideIcon('trash-2', size: 14),
    );
  }

  /// 滚动时清除块悬停，避免高亮停留在滚动前的块上。
  void _clearHoveredBlockOnScroll() {
    if (_hoveredBlockIndex.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _hoveredBlockIndex.value != null) {
        _hoveredBlockIndex.value = null;
      }
    });
  }

  /// 记下一条块完成布局后的实际高度；返回是否已经安排了重建。
  ///
  /// 只有总高会变时才重建：高度台账有新增实测值（基线冻结前）或已测块的
  /// 高度再次变化。滚动中新块陆续被测到、但它们的估值本来就是本批基线时，
  /// 总高不变，不重建，避免滚动中每帧重排。
  bool _recordEditorExtent(String key, double extent) {
    final bool known = _extents.extentOf(key) != null;
    if (!_extents.record(key, extent)) return false;
    if (known || _extents.baselineExtent == null) {
      _scheduleExtentRebuild();
      return true;
    }
    return false;
  }

  /// 合并成每帧最多一次重建，让新高度真正下发给稳定 extent sliver。
  void _scheduleExtentRebuild() {
    if (_extentRebuildScheduled) return;
    _extentRebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _extentRebuildScheduled = false;
      if (!mounted) return;
      setState(() {});
    });
  }

  /// 登记本次构建的块键顺序，并取出整批块的估算总高。
  ///
  /// 整批换成另一批（换文档、内容整段替换）时旧实测与基线不再代表当前这屏，
  /// 一并丢弃，免得总高按上一批的高度估算。
  double _commitExtent(List<String> keys) {
    final List<String> previous = _extentKeys;
    if (previous.isNotEmpty &&
        keys.isNotEmpty &&
        !keys.any((String key) => previous.contains(key))) {
      _extents.clear();
    }
    _extentKeys = keys;
    return _extents.estimatedTotalFor(keys);
  }

  /// 从渲染树里找单元格输入框的 [RenderEditable]。
  RenderEditable? _findRenderEditable(RenderObject root) {
    RenderEditable? found;
    void visit(RenderObject node) {
      if (found != null) return;
      if (node is RenderEditable) {
        found = node;
        return;
      }
      node.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  /// 排队一次表格行高重测：按单元格实际的 RenderEditable 算出所需高度，
  /// 回填行高。只在实测行高发生变化时才重建，避免每帧循环。
  void _queueTableRowMeasure(String blockId) {
    if (_tableRowMeasureQueued.contains(blockId)) return;
    _tableRowMeasureQueued.add(blockId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tableRowMeasureQueued.remove(blockId);
      if (!mounted) return;
      final BlockNode? node = widget.controller.document.blockById(blockId);
      if (node is! TableBlockNode) return;
      final TableModel table = node.table;
      final Map<int, double> floors = <int, double>{};
      for (int row = 0; row < table.rowCount; row++) {
        double? needed;
        for (int column = 0; column < table.columnCount; column++) {
          final TableCell cell = table.cellAt(row, column);
          // 跨行格的高度由布局侧的合并逻辑处理，这里只管单行格。
          if (cell.hidden || table.isCovered(row, column) || cell.rowSpan > 1) {
            continue;
          }
          final BuildContext? cellContext =
              _tableCellKeys['$blockId:$row:$column']?.currentContext;
          final RenderObject? box = cellContext?.findRenderObject();
          if (box is! RenderBox || !box.hasSize) continue;
          final RenderEditable? editable = _findRenderEditable(box);
          if (editable == null) continue;
          // getMaxIntrinsicHeight 内部已扣除光标余量，这里传内容宽。
          final double height =
              editable.getMaxIntrinsicHeight(box.size.width - 20) + 16;
          needed = needed == null ? height : math.max(needed, height);
        }
        if (needed == null) continue;
        floors[row] = needed;
      }
      final Map<int, double>? previous = _tableRowFloors[blockId];
      bool changed = previous == null || previous.length != floors.length;
      if (!changed) {
        for (final MapEntry<int, double> entry in floors.entries) {
          final double? old = previous[entry.key];
          if (old == null || (entry.value - old).abs() > 0.5) {
            changed = true;
            break;
          }
        }
      }
      if (!changed) return;
      setState(() => _tableRowFloors[blockId] = floors);
    });
  }

  /// 块下方挂载批注卡片；无批注时直接返回原内容。
  Widget _withComments(ThemeData theme, BlockNode block, Widget content) {
    final List<CommentModel> comments = widget.controller.document
        .commentsForBlock(block.id);
    if (comments.isEmpty) {
      return content;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        content,
        for (final CommentModel comment in comments)
          _commentCard(theme, comment),
      ],
    );
  }

  Widget _commentCard(ThemeData theme, CommentModel comment) {
    final bool resolved = comment.resolved;
    final Color accent = resolved
        ? theme.colorScheme.outline
        : theme.colorScheme.tertiary;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Container(
        padding: const EdgeInsets.only(left: 8, right: 2, top: 4, bottom: 4),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: resolved ? 0.05 : 0.10),
          borderRadius: BorderRadius.circular(6),
          border: Border(left: BorderSide(color: accent, width: 3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: LucideIcon(
                resolved ? 'circle-check' : 'message-square',
                size: 13,
                color: accent,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '${comment.author}：${comment.body}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: resolved ? theme.colorScheme.onSurfaceVariant : null,
                ),
              ),
            ),
            if (!widget.readOnly) ...<Widget>[
              IconButton(
                tooltip: resolved ? '重新打开' : '标记已解决',
                iconSize: 14,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
                onPressed: () =>
                    widget.controller.setCommentResolved(comment.id, !resolved),
                icon: LucideIcon(resolved ? 'undo' : 'check'),
              ),
              IconButton(
                tooltip: '删除批注',
                iconSize: 14,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
                onPressed: () => widget.controller.deleteComment(comment.id),
                icon: const LucideIcon('x'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTextBlock(ThemeData theme, TextBlockNode block, int index) {
    final TextEditingController controller = _textControllerFor(
      block.id,
      block.plainText,
    );
    final FocusNode focusNode = _focusNodeFor(block.id);
    final int number =
        ListNumbering.numbersByBlockId(widget.controller.document)[block.id] ??
        0;
    final bool checked = block.attributes.checked;
    final TextStyle base = _styleFor(block, theme, widget.textStyle);
    final Widget field = _editorField(
      focusNode: focusNode,
      child: Focus(
        onKeyEvent: (FocusNode node, KeyEvent event) =>
            _handleKey(event, block, controller),
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          readOnly: widget.readOnly,
          maxLines: null,
          minLines: 1,
          style: base,
          // 原生取框口径随平台变化（原生默认 includeLineSpacingMiddle，首末行
          // 与中间行高度不同）。统一成「行内最高 run」后，叠加层按同一口径取
          // 框再归并成整行，选区行高与只读视图完全一致。
          selectionHeightStyle: AppSelectionGeometry.heightStyle,
          selectionWidthStyle: AppSelectionGeometry.widthStyle,
          // 右键「粘贴」与 Ctrl+V 走同一条管道，才能识别外部的 HTML/Markdown/文件。
          contextMenuBuilder: _contextMenu,
          textAlign: switch (block.attributes.alignment) {
            BlockAlignment.center => TextAlign.center,
            BlockAlignment.right => TextAlign.right,
            BlockAlignment.justify => TextAlign.justify,
            BlockAlignment.left => TextAlign.start,
          },
          decoration: InputDecoration(
            isCollapsed: true,
            contentPadding: EdgeInsets.zero,
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            errorBorder: InputBorder.none,
            focusedErrorBorder: InputBorder.none,
            hintText: index == 0 && block.isEmptyText
                ? widget.placeholder
                : null,
            hintStyle: base.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
          ),
          // 连击（双击/三击）与拖选后的首次点击也必须同步：框架默认只在
          // 「独立的一次点击」时回调 onTap，连点或拖选后点空白时它不触发，
          // 文档选区就没机会跟上输入框的落点——表现为点了没反应、光标换不出来。
          onTapAlwaysCalled: true,
          onTap: () {
            // 同步光标与选区：用户拖选后 controller 必须拿到完整范围，
            // 否则工具栏（加粗/高亮等）会因选区被判定为折叠而无法作用于已选文本。
            final int base = controller.selection.baseOffset < 0
                ? controller.text.length
                : controller.selection.baseOffset;
            final int extent = controller.selection.extentOffset < 0
                ? base
                : controller.selection.extentOffset;
            final int safeBase = base.clamp(0, controller.text.length);
            final int safeExtent = extent.clamp(0, controller.text.length);
            if (safeBase == safeExtent) {
              _setCaret(index, safeBase);
            } else {
              widget.controller.setSelection(
                DocumentSelection(
                  DocumentPosition(index, safeBase),
                  DocumentPosition(index, safeExtent),
                ),
              );
            }
          },
          onChanged: (String value) {
            final TextRange composing = controller.value.composing;
            widget.controller.composing =
                composing.isValid && !composing.isCollapsed;
            // 跨块选区上的输入要与普通选区一致：先删掉整段选中内容，再把这次
            // 键入的文本插到起步位置。输入框原生只会替换末端块里的局部选区，
            // 不先接管的话，其余被选中的行会留在原处。
            final DocumentSelection before =
                _crossBlockSelection ?? widget.controller.selection;
            if (!before.isCollapsed &&
                before.start.blockIndex != before.end.blockIndex) {
              final int current = widget.controller.document.indexOfBlockId(
                block.id,
              );
              final String oldText =
                  current >= 0 &&
                      widget.controller.document.blockAt(current)
                          is TextBlockNode
                  ? (widget.controller.document.blockAt(current)
                            as TextBlockNode)
                        .plainText
                  : '';
              final String inserted = _insertedTextBetween(oldText, value);
              // 输入框自己的选区变化可能已把文档选区收缩成末端单块；先把
              // 拖选时记下的完整范围放回去，再执行文档级删除。
              widget.controller.setSelection(before);
              widget.controller.deleteSelection();
              _crossBlockSelection = null;
              if (inserted.isNotEmpty) {
                widget.controller.pastePlainText(inserted);
              }
              return;
            }
            final int base = controller.selection.baseOffset < 0
                ? 0
                : controller.selection.baseOffset;
            final int extent = controller.selection.extentOffset < 0
                ? 0
                : controller.selection.extentOffset;
            // 先静默同步光标与选区，再写入文本：避免中途触发重建把输入法组合串覆盖掉。
            widget.controller.setSelectionSilently(
              DocumentSelection(
                DocumentPosition(index, base),
                DocumentPosition(index, extent),
              ),
            );
            widget.controller.applyTextEdit(block.id, value, caretOffset: base);
            if (widget.controller.isComposing) {
              return;
            }
            // 光标位置由控制器决定：分段、内联语法改写都会重新计算落点，
            // 这里不再按旧块索引强行回写，否则行首回车后光标会被拽进下一块。
          },
        ),
      ),
    );

    // 序号与项目符号属于这一行：文档选区从块首开始时，它们也铺上同一个
    // 选中底色，看起来就是「整行连序号一起被选中」。可编辑编辑器里序号是
    // 独立控件，不参与字符选区，靠这一层补齐视觉。
    final _BlockSelection? lineSelection = _documentSelectionFor(block);
    final bool markerSelected =
        lineSelection != null && lineSelection.from <= 0;
    final Widget prefixed = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (block.type == BlockType.toggle)
          SizedBox(
            width: 26,
            height: 28,
            child: IconButton(
              padding: EdgeInsets.zero,
              tooltip:
                  (_toggleOverrides[block.id] ?? block.attributes.collapsed)
                  ? '展开'
                  : '折叠',
              onPressed: () => _toggleBlock(block),
              icon: LucideIcon(
                (_toggleOverrides[block.id] ?? block.attributes.collapsed)
                    ? 'chevron-right'
                    : 'chevron-down',
                size: 18,
              ),
            ),
          )
        else if (block.type == BlockType.todoList)
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 6),
            child: Checkbox(
              value: checked,
              visualDensity: VisualDensity.compact,
              onChanged: widget.readOnly
                  ? null
                  : (bool? value) {
                      _setCaret(index, 0);
                      widget.controller.setTodoChecked(value == true);
                    },
            ),
          )
        else if (block.type == BlockType.bulletedList)
          _selectedMarker(
            context,
            markerSelected,
            blockId: block.id,
            Padding(
              // 只留右侧间距：项目符号与正文用同一套样式，行盒高度本来就与
              // 输入区一致；再补上边距会让序号槽的选中色块比正文高出一截。
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                '•',
                style: base.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          )
        else if (block.type == BlockType.numberedList)
          _selectedMarker(
            context,
            markerSelected,
            blockId: block.id,
            Padding(
              // 与项目符号同理：序号与正文共用行盒高度，不额外补上边距。
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                '$number.',
                style: base.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ),
        Expanded(
          child: _linkHoverField(
            block.inlines.any((InlineNode node) => node.formula) &&
                    !focusNode.hasFocus &&
                    !_inlineSourceBlocks.contains(block.id)
                ? _formulaTextPreview(block, index, base, controller)
                : field,
            block,
            index,
          ),
        ),
      ],
    );

    final double indent = block.attributes.indent * 20;
    if (block.type == BlockType.quote) {
      return Padding(
        padding: EdgeInsets.only(left: indent),
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: theme.colorScheme.primary.withValues(alpha: 0.5),
                width: 3,
              ),
            ),
          ),
          padding: const EdgeInsets.only(left: 12),
          child: prefixed,
        ),
      );
    }
    if (block.type == BlockType.callout) {
      final Widget callout = Container(
        decoration: BoxDecoration(
          color: _calloutColor(
            theme,
            block.attributes.calloutVariant,
          ).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: _calloutColor(
              theme,
              block.attributes.calloutVariant,
            ).withValues(alpha: 0.4),
          ),
        ),
        padding: const EdgeInsets.all(10),
        child: prefixed,
      );
      return Padding(
        padding: EdgeInsets.only(left: indent),
        // 提示框的边框与内边距不属于输入框，点击这里也要明确把焦点交回
        // 本行，避免出现「点了提示框却一直没有光标」的卡住感。
        //
        // 落点按输入区自己的排版换算，不再固定回到块首：点在提示框右侧空白
        // 或靠后的位置时，光标应当停在落点所在的那一行，而不是被拽到块开头。
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: widget.readOnly
              ? null
              : (PointerDownEvent event) {
                  if (_focusNodes[block.id]?.hasFocus == true) {
                    return;
                  }
                  final int offset = _offsetAtInBlock(block.id, event.position);
                  _setCaret(index, offset);
                  _focusBlock(index, offset);
                },
          child: callout,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(left: indent),
      child: prefixed,
    );
  }

  /// 序号/项目符号的选中底色：与正文同一层颜色，只在选区确实覆盖块首时铺。
  Widget _selectedMarker(
    BuildContext context,
    bool selected,
    Widget child, {
    required String blockId,
  }) {
    if (!selected) {
      return child;
    }
    return DecoratedBox(
      key: ValueKey<String>('rich-editor-marker-selection-$blockId'),
      decoration: BoxDecoration(
        color: AppSelectionStyle.blockSurfaceFill(context),
      ),
      child: child,
    );
  }

  TextStyle _styleFor(TextBlockNode block, ThemeData theme, TextStyle? base) {
    final TextStyle style =
        base ?? theme.textTheme.bodyLarge ?? const TextStyle();
    // 统一行高，保持紧凑的阅读节奏；标题逐级收紧。
    final TextStyle result = switch (block.type) {
      BlockType.heading1 => style.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        height: 1.3,
        letterSpacing: -0.6,
      ),
      BlockType.heading2 => style.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        height: 1.3,
        letterSpacing: -0.4,
      ),
      BlockType.heading3 => style.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        height: 1.35,
        letterSpacing: -0.2,
      ),
      BlockType.quote => style.copyWith(
        fontStyle: FontStyle.italic,
        height: 1.45,
      ),
      BlockType.todoList => style.copyWith(
        height: 1.45,
        decoration: block.attributes.checked
            ? TextDecoration.lineThrough
            : null,
        color: block.attributes.checked
            ? theme.colorScheme.onSurfaceVariant
            : null,
      ),
      _ => style.copyWith(height: 1.45),
    };
    return result.copyWith(
      color: block.attributes.textColor == null
          ? null
          : Color(block.attributes.textColor!),
      backgroundColor: block.attributes.backgroundColor == null
          ? null
          : Color(block.attributes.backgroundColor!),
      fontSize: block.attributes.fontSize,
      fontWeight: block.attributes.fontWeight == null
          ? null
          : FontWeight.values[((block.attributes.fontWeight! / 100).round() - 1)
                .clamp(0, 8)],
      height: block.attributes.lineHeight,
    );
  }

  Color _calloutColor(ThemeData theme, String variant) => switch (variant) {
    'warning' || 'caution' => theme.colorScheme.tertiary,
    'danger' => theme.colorScheme.error,
    'success' => Colors.green,
    'tip' || 'note' => theme.colorScheme.secondary,
    _ => theme.colorScheme.primary,
  };

  Widget _buildCodeBlock(
    ThemeData theme,
    CodeBlockNode block, {
    required bool selected,
  }) => buildRichCodeBlock(theme, block, selected: selected);

  Widget _buildTableBlock(
    ThemeData theme,
    TableBlockNode block, {
    required bool inDocumentSelection,
  }) {
    final ({String blockId, int row, int column})? start = _tableStart;
    final ({String blockId, int row, int column})? end = _tableEnd;
    final bool hasRange =
        start != null &&
        end != null &&
        start.blockId == block.id &&
        end.blockId == block.id;
    final int top = hasRange ? math.min(start.row, end.row) : -1;
    final int bottom = hasRange ? math.max(start.row, end.row) : -1;
    final int left = hasRange ? math.min(start.column, end.column) : -1;
    final int right = hasRange ? math.max(start.column, end.column) : -1;
    final splitTarget = hasRange ? start : _focusedTableCell(block);
    final bool canSplit =
        splitTarget != null &&
        block.table.cellAt(splitTarget.row, splitTarget.column).merged;
    return AnimatedContainer(
      key: _tableBlockKeyFor(block.id),
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        // 表格与正文一起被拖选时整张表换成一整块选中色：工具条、行操作
        // 按钮与格子之间的留白一起变色，不再按命中的行列或单元格分开。
        color: inDocumentSelection
            ? AppSelectionStyle.blockSurfaceFill(context)
            : null,
        // 边框宽度恒定：`Border` 的描边会算进容器的内边距，选中前后改变
        // 宽度会让表格内部内容与整页跟着挪零点几像素。加粗的选中描边改用
        // 前景装饰绘制，不参与布局。
        border: Border.all(
          color: inDocumentSelection
              ? AppSelectionStyle.blockBorder(context)
              : theme.colorScheme.outlineVariant,
          width: 0.6,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      foregroundDecoration: BoxDecoration(
        // 加粗的选中描边画在前景层，不参与布局：`Border` 的描边会算进容器的
        // 内边距，选中前后改变宽度会让表格内容与整页跟着挪零点几像素。
        // 未选中时保留同宽透明描边，控件树结构在选中前后不变，表格子树不会
        // 因为多出／少掉一层装饰而重建。
        border: Border.all(
          color: inDocumentSelection
              ? AppSelectionStyle.blockBorder(context)
              : const Color(0x00000000),
          width: 1.2,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.all(6),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                TextButton.icon(
                  onPressed: widget.readOnly
                      ? null
                      : () => widget.controller.insertRow(
                          block.id,
                          block.table.rowCount,
                        ),
                  icon: const LucideIcon('plus', size: 14),
                  label: const Text('行'),
                ),
                TextButton.icon(
                  onPressed: widget.readOnly
                      ? null
                      : () => widget.controller.insertColumn(
                          block.id,
                          block.table.columnCount,
                        ),
                  icon: const LucideIcon('plus', size: 14),
                  label: const Text('列'),
                ),
                TextButton.icon(
                  onPressed: widget.readOnly || block.table.rowCount <= 1
                      ? null
                      : () => widget.controller.deleteRow(
                          block.id,
                          block.table.rowCount - 1,
                        ),
                  icon: const LucideIcon('minus', size: 14),
                  label: const Text('末行'),
                ),
                TextButton.icon(
                  onPressed: widget.readOnly || block.table.columnCount <= 1
                      ? null
                      : () => widget.controller.deleteColumn(
                          block.id,
                          block.table.columnCount - 1,
                        ),
                  icon: const LucideIcon('minus', size: 14),
                  label: const Text('末列'),
                ),
                TextButton.icon(
                  onPressed: widget.readOnly || !hasRange
                      ? null
                      : () => _mergeTableSelection(block),
                  icon: const LucideIcon('git-branch', size: 14),
                  label: const Text('合并'),
                ),
                TextButton.icon(
                  onPressed: widget.readOnly || !canSplit
                      ? null
                      : () => _splitTableCell(
                          block,
                          splitTarget.row,
                          splitTarget.column,
                        ),
                  icon: const LucideIcon('columns-3', size: 14),
                  label: const Text('拆分'),
                ),
                if (!widget.readOnly)
                  _blockDeleteButton(block.id, tooltip: '删除表格'),
              ],
            ),
          ),
          if (_tableNotice?.blockId == block.id)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
              child: Text(
                _tableNotice!.message,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double availableWidth =
                  constraints.maxWidth.isFinite && constraints.maxWidth > 0
                  ? math.max(1, constraints.maxWidth - 1.2)
                  : 640;
              // 表格文字与正文同字号：取正文基准样式（即正文 textStyle），
              // 而不是界面用的 bodySmall，否则表格不随「正文字体大小」变化。
              final TextStyle cellStyle =
                  (widget.textStyle ??
                          theme.textTheme.bodyLarge ??
                          const TextStyle())
                      .copyWith(height: 1.35);
              final TextScaler textScaler = MediaQuery.textScalerOf(context);
              final NotemarkTableLayout layout = NotemarkTableLayout.measure(
                table: block.table,
                availableWidth: availableWidth,
                styleForRow: (int row) => row < block.table.headerRows
                    ? cellStyle.copyWith(fontWeight: FontWeight.w600)
                    : cellStyle,
                textScaler: textScaler,
                textDirection: Directionality.of(context),
                // 单元格是 TextField，排版比只读 Text 多留一点光标余量；测行高
                // 按扣除后的宽度量，才不会在宽度卡线处少算一行把字裁掉。
                cellTextWidthReserve:
                    NotemarkTableLayout.textFieldCaretReserve,
                // 上次按单元格实际排版量出的行高下限。
                rowHeightFloors:
                    _tableRowFloors[block.id] ?? const <int, double>{},
              );
              // 布局后按实际输入控件再量一次，回填行高，避免临界处少算一行。
              _queueTableRowMeasure(block.id);
              return Listener(
                onPointerDown: (PointerDownEvent event) =>
                    _handleTableCellPointerDown(block.id, event),
                onPointerMove: (PointerMoveEvent event) =>
                    _handleTableCellPointerMove(block.id, event),
                onPointerUp: (_) => _handleTableCellPointerUp(),
                onPointerCancel: (_) => _handleTableCellPointerUp(),
                child: KeyedSubtree(
                  key: ValueKey<String>('editor-table-scroll-${block.id}'),
                  child: NotemarkTableOverflow(
                    key: _tableOverflowKeyFor(block.id),
                    viewportWidth: availableWidth,
                    contentWidth: layout.totalWidth,
                    contentHeight: layout.totalHeight,
                    dragHandleKey: ValueKey<String>(
                      'editor-table-thumb-${block.id}',
                    ),
                    child: SizedBox(
                      width: layout.totalWidth,
                      height: layout.totalHeight,
                      child: Stack(
                        children: <Widget>[
                          for (int row = 0; row < block.table.rowCount; row++)
                            for (
                              int column = 0;
                              column < block.table.columnCount;
                              column++
                            )
                              if (!block.table.cellAt(row, column).hidden &&
                                  !block.table.isCovered(row, column))
                                Positioned.fromRect(
                                  rect: layout.cellRect(
                                    row,
                                    column,
                                    block.table.cellAt(row, column),
                                  ),
                                  child: _buildTableCell(
                                    theme,
                                    block,
                                    row,
                                    column,
                                    block.table.cellAt(row, column),
                                    style: row < block.table.headerRows
                                        ? cellStyle.copyWith(
                                            fontWeight: FontWeight.w600,
                                          )
                                        : cellStyle,
                                    // 整张表在文档选区里时容器已经铺了整块选中色，
                                    // 单元格不再各自叠色。
                                    blockSelected: inDocumentSelection,
                                    // 单元格自身的点选范围（合并/拆分用），与
                                    // 文档选区无关。
                                    selected:
                                        hasRange &&
                                        row >= top &&
                                        row <= bottom &&
                                        column >= left &&
                                        column <= right,
                                  ),
                                ),
                          // 行列选区的边界：矩形外圈围一道实线，把选中的行列
                          // 与相邻的格分开，与外部拖入时的整表描边同一手感。
                          if (hasRange)
                            Positioned.fromRect(
                              // 按行列线取矩形：范围端点可能落在合并格的
                              // 覆盖格里，按格取会让边框缩回锚点格。
                              rect: Rect.fromLTRB(
                                layout.columnTops[left],
                                layout.rowTops[top],
                                layout.columnTops[right + 1],
                                layout.rowTops[bottom + 1],
                              ),
                              child: IgnorePointer(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: AppSelectionStyle.rangeBorder(
                                        context,
                                      ),
                                      width: 1.2,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTableCell(
    ThemeData theme,
    TableBlockNode block,
    int row,
    int column,
    TableCell cell, {
    required TextStyle style,
    required bool selected,
    required bool blockSelected,
  }) {
    final bool header = row < block.table.headerRows;
    final int columnSpan = cell.colSpan.clamp(
      1,
      block.table.columnCount - column,
    );
    final int rowSpan = cell.rowSpan.clamp(1, block.table.rowCount - row);
    final BlockAlignment alignment = column < block.table.columnAligns.length
        ? block.table.columnAligns[column]
        : BlockAlignment.left;
    final TextAlign textAlign = switch (alignment) {
      BlockAlignment.center => TextAlign.center,
      BlockAlignment.right => TextAlign.right,
      BlockAlignment.justify => TextAlign.justify,
      BlockAlignment.left => TextAlign.left,
    };
    // 整块选中时整张表是一个颜色，单元格（含表头格）都透明，露出容器底色。
    final Color? background = blockSelected
        ? null
        : selected
        ? AppSelectionStyle.cellBackground(context)
        : header
        ? theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6)
        : cell.backgroundColor != null
        ? Color(cell.backgroundColor!)
        : null;
    final focusNode = _cellFocusNodeFor(block.id, row, column);
    return KeyedSubtree(
      key: _tableCellKeyFor(block.id, row, column),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.readOnly
            ? null
            : () {
                // 点单元格内边距也要把输入光标交给这一格；点到文字时
                // 由 TextField 自己处理，两者都只是定位输入位置。
                focusNode.requestFocus();
                if (_hasTableSelection) setState(_clearTableSelection);
              },
        child: Container(
          key: ValueKey<String>('table-cell-${block.id}-$row-$column'),
          decoration: BoxDecoration(
            color: background,
            // 只画内部格线，最外一圈交给表格块外框；合并格按合并后的
            // 范围判断是否需要内部边线。
            border: Border(
              right: column + columnSpan < block.table.columnCount
                  ? BorderSide(
                      color: theme.colorScheme.outlineVariant,
                      width: 0.6,
                    )
                  : BorderSide.none,
              bottom: row + rowSpan < block.table.rowCount
                  ? BorderSide(
                      color: theme.colorScheme.outlineVariant,
                      width: 0.6,
                    )
                  : BorderSide.none,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          alignment: Alignment.centerLeft,
          // 单元格不显示内部滚动条：行高已按内容撑开，滚动条只会干扰表格阅读。
          child: ScrollConfiguration(
            behavior: const _CellScrollBehavior(),
            child: _editorField(
              focusNode: focusNode,
              // 单元格没有跨块叠加层，选区色得由输入框自己画：整棵编辑树把原生
              // 选区压成透明，这里在格内恢复成与正文同一层的不透明选区实色。
              child: TextSelectionTheme(
                data: TextSelectionThemeData(
                  selectionColor: AppSelectionStyle.blockSurfaceFill(context),
                  selectionHandleColor: AppSelectionStyle.cellBackground(
                    context,
                  ),
                ),
                child: TextField(
                  key: ValueKey<String>(
                    'table-cell-field-$row-$column-${block.id}',
                  ),
                  controller: _cellControllerFor(
                    block.id,
                    row,
                    column,
                    cell.text,
                  ),
                  focusNode: focusNode,
                  readOnly: widget.readOnly,
                  maxLines: null,
                  minLines: 1,
                  style: style,
                  textAlign: textAlign,
                  // 单元格也按整行口径取框：表格作为整体选中时不按格拆分，
                  // 但单元格自己的字形选区不能与整行高对不上。
                  selectionHeightStyle: AppSelectionGeometry.heightStyle,
                  selectionWidthStyle: AppSelectionGeometry.widthStyle,
                  // 按在格子上到抬起之间不画插入符：按下只定起点，字体光标
                  // 不该在落点先闪一下；拖选期间一直按住，整张表的格都收着。
                  cursorColor:
                      _tablePointerHeld && _tablePointerBlockId == block.id
                      ? Colors.transparent
                      : null,
                  // 格内点选与拖选交给输入框自己：单击落到具体字符位置，
                  // 拖动在本格内按字符选择；跨到邻格的那一段由表格层接手续上。
                  // 跨格拖选期间由表格层独占选区：输入框不再回写自己的落点，
                  // 否则跨出去之后锚点格被算成折叠选区，输入光标又冒出来。
                  enableInteractiveSelection:
                      !_tableDragOwnsSelection ||
                      _tablePointerBlockId != block.id,
                  contextMenuBuilder: _contextMenu,
                  decoration: const InputDecoration(
                    isCollapsed: true,
                    contentPadding: EdgeInsets.zero,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    focusedErrorBorder: InputBorder.none,
                    hintText: '单元格',
                  ),
                  onChanged: (String value) => widget.controller
                      .setTableCellText(block.id, row, column, value),
                  onTap: widget.readOnly
                      ? null
                      : () {
                          // 单击回到输入态：清掉上一次拖拽留下的行列选区，
                          // 「合并」按钮随之回到不可用，避免误合并旧范围。
                          if (_hasTableSelection) {
                            setState(_clearTableSelection);
                          }
                        },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  GlobalKey _tableCellKeyFor(String blockId, int row, int column) =>
      _tableCellKeys.putIfAbsent('$blockId:$row:$column', GlobalKey.new);

  GlobalKey<NotemarkTableOverflowState> _tableOverflowKeyFor(String blockId) =>
      _tableOverflowKeys.putIfAbsent(
        blockId,
        () => GlobalKey<NotemarkTableOverflowState>(),
      );

  GlobalKey _tableBlockKeyFor(String blockId) =>
      _tableBlockKeys.putIfAbsent(blockId, GlobalKey.new);

  void _revealTableCellInViewport(String blockId, int row, int column) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final BuildContext? cellContext =
          _tableCellKeys['$blockId:$row:$column']?.currentContext;
      final RenderObject? cellObject = cellContext?.findRenderObject();
      final NotemarkTableOverflowState? overflow =
          _tableOverflowKeys[blockId]?.currentState;
      if (cellObject is! RenderBox ||
          !cellObject.attached ||
          !cellObject.hasSize ||
          overflow == null) {
        return;
      }
      overflow.revealGlobalRect(
        cellObject.localToGlobal(Offset.zero) & cellObject.size,
      );
    });
  }

  /// 表格单元格拖选：记录起点，移动超过阈值后把矩形范围写进合并选区。
  ///
  /// 只读只禁写入：矩形范围本身只是选择态，「合并」按钮在只读态已置灰。
  /// 这里不做只读短路，只读与编辑的拖选手感才一致。
  void _handleTableCellPointerDown(String blockId, PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) {
      return;
    }
    final ({int row, int column})? cell = _tableCellAt(blockId, event.position);
    if (cell == null) {
      return;
    }
    _tablePointerBlockId = blockId;
    _tablePointerAnchor = cell;
    _tablePointerDown = event.position;
    _tablePointerDragging = false;
    // 按下压在字形排版之外（格子内边距、字上下行距）时，输入框拿不到这次
    // 按下，格内拖选不会自己开始；记下落点的字符位置，由表格层按字符扩选。
    final RenderEditable? editable = _tableCellEditable(
      blockId,
      cell.row,
      cell.column,
    );
    _tableCellDragFromTable =
        editable == null || !_editableContains(editable, event.position);
    _tableCellDragAnchorOffset = _tableCellDragFromTable
        ? _tableCellTextOffset(blockId, cell.row, cell.column, event.position)
        : null;
    if (!_tablePointerHeld) {
      setState(() {
        _tablePointerHeld = true;
      });
    }
  }

  /// 某格输入区里的渲染对象；该格当前没有排版时返回 null。
  RenderEditable? _tableCellEditable(String blockId, int row, int column) {
    final BuildContext? context =
        _tableCellKeys['$blockId:$row:$column']?.currentContext;
    if (context == null) return null;
    return _firstRenderEditableOf(context as Element);
  }

  /// 落点在某格文本里的字符偏移；该格没有输入区排版时按行距夹到最近一行。
  int _tableCellTextOffset(
    String blockId,
    int row,
    int column,
    Offset globalPosition,
  ) {
    final TextEditingController? controller =
        _cellControllers['$blockId:$row:$column'];
    final int length = controller?.text.length ?? 0;
    final RenderEditable? editable = _tableCellEditable(blockId, row, column);
    if (editable == null || !editable.hasSize) return 0;
    final int offset = editable.getPositionForPoint(globalPosition).offset;
    return offset.clamp(0, length);
  }

  /// 把格内拖选写进这一格的字符选区：锚点取自按下，末端跟随指针。
  ///
  /// 只处理「按下没压到字形」的那一段：压到字形的格内拖选由输入框自己完成，
  /// 表格层不重复写，否则两边会互相把选区改回去。
  void _applyTableCellTextSelection(
    String blockId,
    ({int row, int column}) cell,
    Offset globalPosition,
  ) {
    final int? anchorOffset = _tableCellDragAnchorOffset;
    if (anchorOffset == null) return;
    final TextEditingController? controller =
        _cellControllers['$blockId:${cell.row}:${cell.column}'];
    if (controller == null) return;
    final int length = controller.text.length;
    final int focusOffset = _tableCellTextOffset(
      blockId,
      cell.row,
      cell.column,
      globalPosition,
    ).clamp(0, length);
    final TextSelection selection = TextSelection(
      baseOffset: anchorOffset.clamp(0, length),
      extentOffset: focusOffset,
    );
    if (controller.selection != selection) {
      controller.selection = selection;
    }
  }

  void _handleTableCellPointerMove(String blockId, PointerMoveEvent event) {
    final Offset? down = _tablePointerDown;
    final ({int row, int column})? anchor = _tablePointerAnchor;
    if (_tablePointerBlockId != blockId || down == null || anchor == null) {
      return;
    }
    final ({int row, int column})? current = _tableCellAt(
      blockId,
      event.position,
    );
    if (current == null) {
      return;
    }
    if (!_tablePointerDragging) {
      if ((event.position - down).distance < 6) {
        return;
      }
      _tablePointerDragging = true;
      NotemarkDragSession.beginDrag();
    }
    final bool sameCell =
        current.row == anchor.row && current.column == anchor.column;
    if (sameCell) {
      // 单格内拖动：这一段是字符选区，整格底色与整格范围都退回去，
      // 否则一次格内选字会把整格涂成选区色，看起来像选中效果消失。
      _clearOtherTableCells(blockId, keep: anchor);
      // 按下没压到字形时输入框没有接管这次拖动，由表格层按字符扩选。
      if (_tableCellDragFromTable) {
        _applyTableCellTextSelection(blockId, anchor, event.position);
      }
      final bool hadRange = _tableStart != null || _tableEnd != null;
      if (hadRange || _tableDragOwnsSelection) {
        setState(() {
          // 回到格内就交还选区主动权：输入框的拖选要能继续跟着指针。
          _tableDragOwnsSelection = false;
          if (hadRange) {
            _tableStart = null;
            _tableEnd = null;
            _tableNotice = null;
          }
        });
      }
      return;
    }
    // 换来格之后这一段就是整格范围：拖选覆盖到哪些格就整格选中哪些格，
    // 不再按字符在端点格上截半格，铺色与复制同源。
    if (_tableStart?.blockId == blockId &&
        _tableStart?.row == anchor.row &&
        _tableStart?.column == anchor.column &&
        _tableEnd?.row == current.row &&
        _tableEnd?.column == current.column) {
      return;
    }
    final bool enteringCrossCell = !_tableDragOwnsSelection;
    if (enteringCrossCell) {
      // 跨格选择一开始，焦点收到起点格：正文或别的块上的输入光标随焦点
      // 离开而消失，起点格自己的选区是展开的，也不会再画插入符。
      _cellFocusNodeFor(blockId, anchor.row, anchor.column).requestFocus();
    }
    _applyTableRangeSelection(blockId, anchor, current);
    setState(() {
      _tableDragOwnsSelection = true;
      _tableStart = (blockId: blockId, row: anchor.row, column: anchor.column);
      _tableEnd = (blockId: blockId, row: current.row, column: current.column);
      _tableNotice = null;
    });
    if (enteringCrossCell) {
      // 刚挂上焦点的输入框会把无效选区归一化：下一帧再把范围写一次，
      // 保证整片格停在展开选区上。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_tableDragOwnsSelection) return;
        final ({String blockId, int row, int column})? start = _tableStart;
        final ({String blockId, int row, int column})? end = _tableEnd;
        if (start == null || end == null) return;
        _applyTableRangeSelection(
          start.blockId,
          (row: start.row, column: start.column),
          (row: end.row, column: end.column),
        );
      });
    }
  }

  /// 收起同一张表里除 [keep] 之外各格的字符选区：把选区交还给单格拖选的输入框。
  void _clearOtherTableCells(
    String blockId, {
    required ({int row, int column}) keep,
  }) {
    final BlockNode? block = widget.controller.document.blockById(blockId);
    if (block is! TableBlockNode) return;
    for (int row = 0; row < block.table.rowCount; row++) {
      for (int column = 0; column < block.table.columnCount; column++) {
        if (row == keep.row && column == keep.column) continue;
        final TextEditingController? controller =
            _cellControllers['$blockId:$row:$column'];
        if (controller == null || controller.selection.isCollapsed) continue;
        controller.selection = TextSelection.collapsed(
          offset: controller.selection.start,
        );
      }
    }
  }

  void _handleTableCellPointerUp() {
    // 按下与抬起之间没有拖动的一段就是单击：表格选区在这一刻收起。只读态
    // 的单元格没有输入框接替焦点，不收起的话行列高亮会一直挂在表上。
    final bool tapped = _tablePointerBlockId != null && !_tablePointerDragging;
    if (_tablePointerDragging) {
      NotemarkDragSession.endDrag();
    }
    _tablePointerBlockId = null;
    _tablePointerAnchor = null;
    _tablePointerDown = null;
    _tablePointerDragging = false;
    _tableCellDragFromTable = false;
    _tableCellDragAnchorOffset = null;
    final bool wasHeld = _tablePointerHeld;
    final bool releaseOwnership = !tapped && _tableDragOwnsSelection;
    if (wasHeld || releaseOwnership) {
      // 抬起：插入符恢复可见（光标落在落点），交互式选区也还给单元格。
      setState(() {
        _tablePointerHeld = false;
        if (releaseOwnership) _tableDragOwnsSelection = false;
      });
    }
    if (tapped && _hasTableSelection) {
      setState(_clearTableSelection);
    }
  }

  /// 表格选区是否成立（行列范围或格内字符选区任一存在）。
  bool get _hasTableSelection => _tableStart != null || _tableEnd != null;

  /// 收起表格选区：行列范围与各格的字符选区一起收回。
  ///
  /// 持焦格的折叠光标保留：单击之后光标就落在它身上，不能顺手擦掉。
  void _clearTableSelection({bool keepFocused = true}) {
    _tableStart = null;
    _tableEnd = null;
    _tableDragOwnsSelection = false;
    _tablePointerHeld = false;
    _tableNotice = null;
    for (final MapEntry<String, TextEditingController> entry
        in _cellControllers.entries) {
      if (keepFocused && (_cellFocusNodes[entry.key]?.hasFocus ?? false)) {
        continue;
      }
      if (entry.value.selection.isCollapsed) continue;
      entry.value.selection = TextSelection.collapsed(
        offset: entry.value.selection.start,
      );
    }
  }

  /// 应用范围内任意位置按下：表格选区按落点判断是否收起。
  void _handleGlobalPointerDown(PointerDownEvent event) {
    _dismissTableSelectionAt(event.position);
  }

  /// 落点不在当前选区所属表格内时收起选区。
  ///
  /// 判定按整张表格容器的矩形，表格工具条与格子内边距都算「表内」：收起
  /// 选区之后用户还要能点「合并」「拆分」，点在表格自己身上不能让选区先消失。
  void _dismissTableSelectionAt(Offset globalPosition) {
    if (!_hasTableSelection || _tableSelectionContains(globalPosition)) {
      return;
    }
    setState(_clearTableSelection);
  }

  /// 把表格的行列拖选落成各格的整格选区。
  ///
  /// 拖选覆盖到的格一律整格展开：范围外的格收回折叠。格与格之间选不选字符
  /// 由行列矩形决定，不在端点格上按落点截半格，铺色与复制因此完全一致。
  void _applyTableRangeSelection(
    String blockId,
    ({int row, int column}) anchor,
    ({int row, int column}) focus,
  ) {
    final BlockNode? block = widget.controller.document.blockById(blockId);
    if (block is! TableBlockNode) return;
    final TableRange range = block.table.range(
      anchor.row,
      anchor.column,
      focus.row,
      focus.column,
    );
    for (int row = 0; row < block.table.rowCount; row++) {
      for (int column = 0; column < block.table.columnCount; column++) {
        if (block.table.cellAt(row, column).hidden ||
            block.table.isCovered(row, column)) {
          continue;
        }
        final TextEditingController? controller =
            _cellControllers['$blockId:$row:$column'];
        if (controller == null) continue;
        final int length = controller.text.length;
        final TextSelection selection = range.contains(row, column)
            ? TextSelection(baseOffset: 0, extentOffset: length)
            : const TextSelection.collapsed(offset: 0);
        if (controller.selection != selection) {
          controller.selection = selection;
        }
      }
    }
  }

  /// 当前表格选区的纯文本：只含拖选矩形的格，行内制表符、行间换行。
  ///
  /// 与铺色同一份行列矩形：拖着看到哪几格，复制到的就是哪几格。
  String? _tableSelectionClipboardText() {
    final String? blockId = _tableStart?.blockId ?? _tableEnd?.blockId;
    if (blockId == null) return null;
    final BlockNode? block = widget.controller.document.blockById(blockId);
    if (block is! TableBlockNode) return null;
    final ({String blockId, int row, int column})? start = _tableStart;
    final ({String blockId, int row, int column})? end = _tableEnd;
    if (start == null || end == null) return null;
    return block.table.rangeText(
      block.table.range(start.row, start.column, end.row, end.column),
    );
  }

  /// 当前表格选区的 HTML：只含拖选矩形的格，保留表头语义。
  String? _tableSelectionClipboardHtml() {
    final String? blockId = _tableStart?.blockId ?? _tableEnd?.blockId;
    if (blockId == null) return null;
    final BlockNode? block = widget.controller.document.blockById(blockId);
    if (block is! TableBlockNode) return null;
    final ({String blockId, int row, int column})? start = _tableStart;
    final ({String blockId, int row, int column})? end = _tableEnd;
    if (start == null || end == null) return null;
    return HtmlTableCodec.encode(
      block.table.sliceRange(
        block.table.range(start.row, start.column, end.row, end.column),
      ),
    );
  }

  /// 复制跨格选区；没有跨格选区时交回输入框处理。
  ///
  /// 有富剪贴板通道时 HTML 与纯文本走同一次写入：外部应用能粘贴出带表头的
  /// 表格，纯文本目标与粘回本应用时至少保留行列结构。
  bool _copyTableSelectionText() {
    final String? text = _tableSelectionClipboardText();
    if (text == null || text.isEmpty) return false;
    final String? html = _tableSelectionClipboardHtml();
    final Future<void> Function(String html, String text)? writer =
        widget.onWriteRichClipboard;
    if (writer != null && html != null) {
      unawaited(
        writer(html, text).catchError((Object _) async {
          await Clipboard.setData(ClipboardData(text: text));
        }),
      );
    } else {
      unawaited(Clipboard.setData(ClipboardData(text: text)));
    }
    return true;
  }

  /// 单元格按键：表格选区存在时 Ctrl+C 走表格统一拼接。
  KeyEventResult _handleTableCellKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_hasTableSelection &&
        event.logicalKey == LogicalKeyboardKey.keyX &&
        HardwareKeyboard.instance.isControlPressed) {
      // 原生剪切只能删除焦点格，不能把跨格选区截断成一格。
      return KeyEventResult.handled;
    }
    return _isCopyKey(event) && _copyTableSelectionText()
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  bool _tableSelectionContains(Offset globalPosition) {
    final String? blockId = _tableStart?.blockId ?? _tableEnd?.blockId;
    if (blockId == null) return false;
    final RenderBox? box =
        _tableBlockKeys[blockId]?.currentContext?.findRenderObject()
            as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) {
      return false;
    }
    final Offset local = box.globalToLocal(globalPosition);
    return local.dx >= 0 &&
        local.dy >= 0 &&
        local.dx <= box.size.width &&
        local.dy <= box.size.height;
  }

  /// 落点命中的可见表格单元格；合并区域只返回锚点单元格。
  ({int row, int column})? _tableCellAt(String blockId, Offset globalPosition) {
    final BlockNode? block = widget.controller.document.blockById(blockId);
    if (block is! TableBlockNode) {
      return null;
    }
    for (int r = 0; r < block.table.rowCount; r++) {
      for (int c = 0; c < block.table.columnCount; c++) {
        if (block.table.cellAt(r, c).hidden || block.table.isCovered(r, c)) {
          continue;
        }
        final RenderBox? box =
            _tableCellKeys['$blockId:$r:$c']?.currentContext?.findRenderObject()
                as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) {
          continue;
        }
        final Offset local = box.globalToLocal(globalPosition);
        if (local.dx >= 0 &&
            local.dy >= 0 &&
            local.dx <= box.size.width &&
            local.dy <= box.size.height) {
          return (row: r, column: c);
        }
      }
    }
    return null;
  }

  ({String blockId, int row, int column})? _focusedTableCell(
    TableBlockNode block,
  ) {
    for (int row = 0; row < block.table.rowCount; row++) {
      for (int column = 0; column < block.table.columnCount; column++) {
        if (_cellFocusNodes['${block.id}:$row:$column']?.hasFocus ?? false) {
          return (blockId: block.id, row: row, column: column);
        }
      }
    }
    return null;
  }

  void _mergeTableSelection(TableBlockNode block) {
    final ({String blockId, int row, int column})? start = _tableStart;
    final ({String blockId, int row, int column})? end = _tableEnd;
    if (start == null ||
        end == null ||
        start.blockId != block.id ||
        end.blockId != block.id) {
      return;
    }
    final String? error = widget.controller.mergeTableCells(
      block.id,
      startRow: start.row,
      startColumn: start.column,
      endRow: end.row,
      endColumn: end.column,
    );
    setState(() {
      _tableNotice = error == null ? null : (blockId: block.id, message: error);
      if (error == null) _clearTableSelection();
    });
  }

  void _splitTableCell(TableBlockNode block, int row, int column) {
    final String? error = widget.controller.splitTableCell(
      block.id,
      row: row,
      column: column,
    );
    setState(() {
      _tableNotice = error == null ? null : (blockId: block.id, message: error);
      if (error == null) _clearTableSelection();
    });
  }

  Widget _buildImageBlock(ThemeData theme, ImageBlockNode block) {
    final String rawSource = block.source.trim();
    final String source =
        widget.imageSourceResolver?.call(rawSource) ?? rawSource;
    final Widget fallback = _mediaCard(
      theme,
      icon: const LucideIcon('image'),
      title: block.alt?.isNotEmpty == true ? block.alt! : '图片',
      subtitle: rawSource.isEmpty ? '未设置图片来源' : rawSource,
      onOpen: rawSource.isEmpty || widget.onOpenFile == null
          ? null
          : () => widget.onOpenFile!(rawSource),
      openLabel: '查看',
    );
    return _ResizableImage(
      block: block,
      readOnly: widget.readOnly,
      selected: _selectedImageId == block.id,
      contentBuilder: (double width, double availableWidth) =>
          _buildImageContent(
            theme,
            block,
            source,
            fallback,
            width,
            availableWidth,
          ),
      onSelect: () => setState(() => _selectedImageId = block.id),
      onCopy: () => unawaited(
        _copyImageBlock(
          block: block,
          rawSource: rawSource,
          resolvedSource: source,
        ),
      ),
      onDeselect: () {
        if (_selectedImageId == block.id) {
          setState(() => _selectedImageId = null);
        }
      },
      onWidth: (double width) => widget.controller.executeCommand(
        UpdateImageBlockCommand(blockId: block.id, width: width),
      ),
      onAlignment: (BlockAlignment alignment) =>
          widget.controller.executeCommand(
            UpdateImageBlockCommand(blockId: block.id, alignment: alignment),
          ),
      onDelete: () {
        final int index = widget.controller.document.indexOfBlockId(block.id);
        if (index < 0) return;
        widget.controller.executeCommand(DeleteBlockCommand(blockIndex: index));
      },
    );
  }

  /// 复制图片到剪贴板：优先以富文本形式写入 data URI 图片，让外部应用
  /// （Word、浏览器等）粘贴出图片；读不到本地文件时退回复制来源文本。
  Future<void> _copyImageBlock({
    required ImageBlockNode block,
    required String rawSource,
    required String resolvedSource,
  }) async {
    final File? file = ImageSources.isSvg(resolvedSource)
        ? null
        : ImageSources.localFile(resolvedSource);
    if (file != null) {
      try {
        final bytes = await file.readAsBytes();
        final String mime = _imageMimeType(resolvedSource);
        final String alt = (block.alt ?? '')
            .replaceAll('&', '&amp;')
            .replaceAll('"', '&quot;')
            .replaceAll('<', '&lt;');
        final String html =
            '<img src="data:$mime;base64,${base64Encode(bytes)}" alt="$alt">';
        final Future<void> Function(String html, String text)? writer =
            widget.onWriteRichClipboard;
        if (writer != null) {
          await writer(html, rawSource);
        } else {
          await Clipboard.setData(ClipboardData(text: rawSource));
        }
        return;
      } on Object {
        // 落到下面的纯文本兜底。
      }
    }
    await Clipboard.setData(ClipboardData(text: rawSource));
  }

  static String _imageMimeType(String source) {
    final String lower = source.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    return 'image/png';
  }

  Widget _buildImageContent(
    ThemeData theme,
    ImageBlockNode block,
    String source,
    Widget fallback,
    double width,
    double availableWidth,
  ) {
    final ImageProvider<Object>? provider = ImageSources.provider(source);
    if (provider == null) {
      return fallback;
    }
    // 固定解码尺寸：宽度拖拽时只改变布局，不反复重建图片解码器，避免闪烁。
    final int cacheWidth = (availableWidth * 2).clamp(320, 2400).toInt();
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image(
        image: ResizeImage.resizeIfNeeded(cacheWidth, null, provider),
        width: width,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
            fallback,
      ),
    );
  }

  Widget _buildFileBlock(ThemeData theme, FileBlockNode block) {
    final String meta = <String>[
      if (block.byteSize != null) _formatBytes(block.byteSize!),
      if (block.mimeType != null && block.mimeType!.isNotEmpty) block.mimeType!,
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: <Widget>[
          LucideIcon(
            attachmentIconName(block.name, mimeType: block.mimeType),
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(block.name, style: theme.textTheme.labelLarge),
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                if (block.path.isNotEmpty)
                  Text(
                    block.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (widget.onOpenFile != null && block.path.isNotEmpty)
            TextButton(
              onPressed: () => widget.onOpenFile!(block.path),
              child: const Text('打开'),
            ),
        ],
      ),
    );
  }

  Widget _mediaCard(
    ThemeData theme, {
    required Widget icon,
    required String title,
    required String subtitle,
    VoidCallback? onOpen,
    String openLabel = '打开',
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: <Widget>[
          icon,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: theme.textTheme.labelLarge),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (onOpen != null)
            TextButton(onPressed: onOpen, child: Text(openLabel)),
        ],
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes B';
    }
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Widget _buildDividerBlock(ThemeData theme, DividerBlockNode block) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Divider(
        color: block.color != null
            ? Color(block.color!)
            : theme.colorScheme.outlineVariant,
      ),
    );
  }

  Widget _placeholder(
    ThemeData theme,
    String icon,
    String title,
    String source,
  ) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: <Widget>[
          LucideIcon(icon, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: theme.textTheme.labelLarge),
                if (source.isNotEmpty)
                  Text(
                    source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 两次文本之间真正新增的那一段。
  ///
  /// 跨块选区落在输入框里时只有末端那一段是原生选区，输入框自己会用它做替换；
  /// 这里按「旧块文本 → 输入框新值」求差，得到用户实际键入的内容，再交给文档
  /// 级删除与插入，让跨块选区和普通选区得到同一个结果。
  String _insertedTextBetween(String before, String after) {
    int prefix = 0;
    final int limit = before.length < after.length
        ? before.length
        : after.length;
    while (prefix < limit && before[prefix] == after[prefix]) {
      prefix++;
    }
    int suffix = 0;
    while (suffix < limit - prefix &&
        before[before.length - 1 - suffix] ==
            after[after.length - 1 - suffix]) {
      suffix++;
    }
    return after.substring(prefix, after.length - suffix);
  }

  KeyEventResult _handleKey(
    KeyEvent event,
    BlockNode block,
    TextEditingController controller,
  ) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (widget.controller.isComposing) {
      return KeyEventResult.ignored;
    }
    final KeyEventResult? across = _handleArrowAcrossBlocks(
      event,
      block,
      controller,
    );
    if (across != null) {
      return across;
    }
    if (_readOnly &&
        (event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.delete ||
            event.logicalKey == LogicalKeyboardKey.tab &&
                !HardwareKeyboard.instance.isControlPressed &&
                !HardwareKeyboard.instance.isAltPressed &&
                !HardwareKeyboard.instance.isMetaPressed)) {
      return KeyEventResult.handled;
    }
    final DocumentSelection currentSelection =
        _crossBlockSelection ?? widget.controller.selection;
    if ((event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.delete) &&
        !currentSelection.isCollapsed &&
        currentSelection.start.blockIndex != currentSelection.end.blockIndex) {
      // 跨块选区必须整段删除。每个块各是一个输入框，原生退格只看到末端那一块
      // 的局部选区，会把「选中了好几行」删成「只删了最后一行」；这里改走文档级
      // 删除，与同一块内的选区行为一致。
      widget.controller.setSelection(currentSelection);
      widget.controller.deleteSelection();
      _crossBlockSelection = null;
      final int target = widget.controller.selection.caret.blockIndex;
      final int offset = widget.controller.selection.caret.offset;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _focusBlock(target, offset),
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      final TextSelection selection = controller.selection;
      if (selection.isCollapsed && selection.baseOffset == 0) {
        final int index = widget.controller.document.indexOfBlockId(block.id);
        _setCaret(index, 0);
        widget.controller.deleteBackward();
        final int target = widget.controller.selection.caret.blockIndex;
        final int offset = widget.controller.selection.caret.offset;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _focusBlock(target, offset),
        );
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.keyA &&
        HardwareKeyboard.instance.isControlPressed) {
      // 两级全选：先选中当前块全文，再按一次扩展到整篇。必须在 Focus.onKeyEvent
      // 里接管——块内 TextField 自带的 SelectAll 会把选区锁在单块内。
      _selectAllIncremental();
      return KeyEventResult.handled;
    }
    if (_isCopyKey(event)) {
      // 块级编辑器里每个块是独立 TextField，原生复制只拿到当前块的选区，
      // 跨块拖选会被截断。文档选区跨块时统一走文档级复制，拿到用户真正看到
      // 的那一段；单块选区交回原生处理，保留 EditableText 自己的富文本复制。
      final DocumentSelection selection = _effectiveSelection;
      if (!selection.isCollapsed &&
          selection.start.blockIndex != selection.end.blockIndex) {
        unawaited(_copySelection());
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      FocusScope.of(context).unfocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      // Ctrl/Alt/Meta+Tab 留给外壳的标签切换与系统窗口切换，不能在正文里
      // 被当成缩进吃掉。
      if (HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isAltPressed ||
          HardwareKeyboard.instance.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      _handleTabKey(
        block,
        controller,
        outdent: HardwareKeyboard.instance.isShiftPressed,
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 方向键跨块：每个块是独立输入框，原生方向键走到块边界就停住。
  ///
  /// 左右在块首/块尾处交给相邻可编辑块；上下在当前块的首行/末行处跨块，
  /// 并用当前光标所在的横向位置换算目标块字符偏移，列不会跳。带 Shift 时
  /// 保留锚点，只把末端移过去，选区跨块延伸。其余情形返回 null，交回原生
  /// 处理（块内逐字移动、Ctrl/Alt 加方向键的词级与外壳动作都不截断）。
  KeyEventResult? _handleArrowAcrossBlocks(
    KeyEvent event,
    BlockNode block,
    TextEditingController controller,
  ) {
    final TextSelection selection = controller.selection;
    if (!selection.isValid) {
      return null;
    }
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return null;
    }
    final int index = widget.controller.document.indexOfBlockId(block.id);
    if (index < 0) {
      return null;
    }
    final bool shift = HardwareKeyboard.instance.isShiftPressed;
    final int textLength = controller.text.length;
    final LogicalKeyboardKey key = event.logicalKey;
    if (selection.isCollapsed && key == LogicalKeyboardKey.arrowLeft) {
      if (selection.extentOffset <= 0) {
        return _stepCaretAcrossBlock(index, -1, shift: shift);
      }
      return null;
    }
    if (selection.isCollapsed && key == LogicalKeyboardKey.arrowRight) {
      if (selection.extentOffset >= textLength) {
        return _stepCaretAcrossBlock(index, 1, shift: shift);
      }
      return null;
    }
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return null;
    }
    final int extent = selection.extentOffset.clamp(0, textLength);
    final Rect? caret = _caretRectInBlock(block, extent);
    final RenderEditable? editable = _editableOfBlock(block);
    if (caret == null || editable == null || !editable.hasSize) {
      return null;
    }
    final Rect editableRect = _editableRect(editable);
    final bool up = key == LogicalKeyboardKey.arrowUp;
    // 只在首行（上）或末行（下）跨块，块内其余行交回原生。
    if (up && caret.top > editableRect.top + 1) {
      return null;
    }
    if (!up && caret.bottom < editableRect.bottom - 1) {
      return null;
    }
    final int target = _neighborFocusableIndex(index, up ? -1 : 1);
    if (target < 0) {
      return null;
    }
    final int offset = _offsetAtColumn(
      widget.controller.document.blockAt(target),
      caret.left,
      fromBottom: up,
    );
    return _moveCaretToBlock(target, offset, shift: shift);
  }

  /// 相邻的可编辑块下标；中间隔着表格、图片这类不可编辑块时跳过去。
  int _neighborFocusableIndex(int index, int direction) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    for (
      int i = index + direction;
      i >= 0 && i < blocks.length;
      i += direction
    ) {
      if (_isFocusableBlock(blocks[i])) {
        return i;
      }
    }
    return -1;
  }

  /// 该块的输入区渲染对象；不可编辑块返回 null。
  RenderEditable? _editableOfBlock(BlockNode block) {
    final BuildContext? blockContext = _blockKeys[block.id]?.currentContext;
    if (blockContext == null) {
      return null;
    }
    return _renderEditableIn(blockContext);
  }

  /// 块内某个字符位置的光标矩形（根坐标）。
  Rect? _caretRectInBlock(BlockNode block, int offset) {
    final RenderEditable? editable = _editableOfBlock(block);
    if (editable == null || !editable.hasSize) {
      return null;
    }
    final int safe = offset.clamp(0, _blockTextLength(block));
    final Rect local = editable.getLocalRectForCaret(
      TextPosition(offset: safe),
    );
    return MatrixUtils.transformRect(editable.getTransformTo(null), local);
  }

  /// 用横向坐标（根坐标）在 [block] 的对应行上换算字符偏移。
  int _offsetAtColumn(
    BlockNode block,
    double globalDx, {
    required bool fromBottom,
  }) {
    final RenderEditable? editable = _editableOfBlock(block);
    if (editable == null || !editable.hasSize) {
      return fromBottom ? _blockTextLength(block) : 0;
    }
    final Rect rect = _editableRect(editable);
    final double dx = globalDx.clamp(rect.left, rect.right).toDouble();
    final double dy = fromBottom ? rect.bottom - 1 : rect.top + 1;
    return editable
        .getPositionForPoint(Offset(dx, dy))
        .offset
        .clamp(0, _blockTextLength(block));
  }

  /// 左右方向在块边界处跨到相邻块：向前取块尾，向后取块首。
  KeyEventResult? _stepCaretAcrossBlock(
    int index,
    int direction, {
    required bool shift,
  }) {
    final int target = _neighborFocusableIndex(index, direction);
    if (target < 0) {
      return null;
    }
    final BlockNode block = widget.controller.document.blockAt(target);
    final int offset = direction < 0 ? _blockTextLength(block) : 0;
    return _moveCaretToBlock(target, offset, shift: shift);
  }

  /// 把光标（或选区末端）移到 [blockIndex] 的 [offset]。
  ///
  /// 不带 Shift 时是折叠光标：文档选区与输入框自己的选区一起落到目标块。
  /// 带 Shift 时保留文档选区的锚点，只移动末端；跨块选区无法放进单个输入框，
  /// 输入框只拿到末端所在块的那一段。
  KeyEventResult _moveCaretToBlock(
    int blockIndex,
    int offset, {
    required bool shift,
  }) {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (blockIndex < 0 || blockIndex >= blocks.length) {
      return KeyEventResult.ignored;
    }
    final BlockNode block = blocks[blockIndex];
    final FocusNode? node = _focusNodes[block.id];
    if (node == null) {
      return KeyEventResult.ignored;
    }
    if (!shift) {
      _setCaret(blockIndex, offset);
      _focusBlock(blockIndex, offset);
      setState(() {});
      return KeyEventResult.handled;
    }
    final DocumentSelection current = widget.controller.selection;
    widget.controller.setSelection(
      DocumentSelection(current.anchor, DocumentPosition(blockIndex, offset)),
    );
    final TextEditingController? field = _textControllers[block.id];
    if (field != null) {
      _applyingFromDocument = true;
      field.selection = TextSelection(
        baseOffset: offset.clamp(0, field.text.length),
        extentOffset: offset.clamp(0, field.text.length),
      );
      _applyingFromDocument = false;
    }
    node.requestFocus();
    setState(() {});
    return KeyEventResult.handled;
  }

  /// Tab 缩进：正文各行按 Tab 与工具栏「增加缩进」完全一致——提升块级缩进，
  /// Shift+Tab 走「减少缩进」。代码块没有块级缩进属性，块内 Tab 仍在光标处
  /// 插入两个空格、Shift+Tab 反向删除，代码内容不会被整体右移。
  /// Tab 不再把焦点移出编辑器。
  void _handleTabKey(
    BlockNode block,
    TextEditingController controller, {
    required bool outdent,
  }) {
    final int index = widget.controller.document.indexOfBlockId(block.id);
    if (index < 0) {
      return;
    }
    // 正文（列表、引用、提示框、折叠行、标题与段落）一律改块级缩进：Tab 与
    // 「增加缩进」是同一个动作，不再按块类型分成两种结果。
    if (block is TextBlockNode) {
      final TextSelection selection = controller.selection;
      final int offset = selection.extentOffset < 0
          ? controller.text.length
          : selection.extentOffset;
      widget.controller.setSelection(
        DocumentSelection.collapsed(
          DocumentPosition(index, offset.clamp(0, controller.text.length)),
        ),
      );
      widget.controller.indent(outdent ? -1 : 1);
      return;
    }
    final String text = controller.text;
    final TextSelection selection = controller.selection;
    final int start = selection.start < 0
        ? text.length
        : selection.start.clamp(0, text.length);
    final int end = selection.end < 0
        ? start
        : selection.end.clamp(start, text.length);
    if (outdent) {
      if (start == 0) return;
      final int lineStart = text.lastIndexOf('\n', start - 1) + 1;
      int removable = 0;
      while (removable < 2 &&
          lineStart + removable < start &&
          text[lineStart + removable] == ' ') {
        removable++;
      }
      if (removable == 0) {
        return;
      }
      final String next = text.replaceRange(
        lineStart,
        lineStart + removable,
        '',
      );
      _applyTabEdit(block, controller, next, start - removable);
      return;
    }
    final String next = text.replaceRange(start, end, '  ');
    _applyTabEdit(block, controller, next, start + 2);
  }

  void _applyTabEdit(
    BlockNode block,
    TextEditingController controller,
    String text,
    int caret,
  ) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret),
    );
    widget.controller.applyTextEdit(block.id, text, caretOffset: caret);
  }

  /// 两级全选：先选中当前块全文，再按一次扩展到整篇。
  ///
  /// 不调用 `_focusBlock`：它会把块内光标重置到块首，刚选好的范围会立刻被覆盖。
  /// 选区同步给对应块的 TextEditingController，让下一次按键从正确位置继续。
  void _selectAllIncremental() {
    widget.controller.selectAllIncremental();
    final DocumentSelection selection = widget.controller.selection;
    // 只有单块选区能由一个输入框如实表达。跨块时若把输入框选区改小，
    // 它的 selectionListener 会把这个小范围静默写回控制器，整篇选区当场丢失；
    // 因此跨块只标记「由文档同步」，不动输入框选区。
    if (selection.start.blockIndex != selection.end.blockIndex) {
      setState(() {});
      return;
    }
    final String blockId = widget.controller.document
        .blockAt(selection.start.blockIndex)
        .id;
    final TextEditingController? field = _textControllers[blockId];
    if (field != null) {
      _applyingFromDocument = true;
      field.selection = TextSelection(
        baseOffset: selection.start.offset,
        extentOffset: selection.end.offset,
      );
      _applyingFromDocument = false;
    }
    setState(() {});
  }

  /// 全选整篇：菜单「全选」用，点击一次即整篇选中。同步逻辑与
  /// [_selectAllIncremental] 相同——跨块只标记文档同步，单块才写输入框选区。
  void _selectAllWholeDocument() {
    widget.controller.selectAllDocument();
    final DocumentSelection selection = widget.controller.selection;
    if (selection.start.blockIndex != selection.end.blockIndex) {
      setState(() {});
      return;
    }
    final String blockId = widget.controller.document
        .blockAt(selection.start.blockIndex)
        .id;
    final TextEditingController? field = _textControllers[blockId];
    if (field != null) {
      _applyingFromDocument = true;
      field.selection = TextSelection(
        baseOffset: selection.start.offset,
        extentOffset: selection.end.offset,
      );
      _applyingFromDocument = false;
    }
    setState(() {});
  }

  void _setCaret(int blockIndex, int offset) {
    _crossBlockSelection = null;
    widget.controller.setSelection(
      DocumentSelection.collapsed(DocumentPosition(blockIndex, offset)),
    );
  }

  void _focusBlock(int blockIndex, int offset) {
    if (!mounted) {
      return;
    }
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (blockIndex < 0 || blockIndex >= blocks.length) {
      return;
    }
    BlockNode block = blocks[blockIndex];
    FocusNode? node = _focusNodes[block.id];
    if (node == null) {
      // 目标块不可编辑时向后找最近的可编辑块，找不到再向前。
      int target = -1;
      for (int index = blockIndex + 1; index < blocks.length; index++) {
        if (_isFocusableBlock(blocks[index])) {
          target = index;
          break;
        }
      }
      if (target < 0) {
        for (int index = blockIndex - 1; index >= 0; index--) {
          if (_isFocusableBlock(blocks[index])) {
            target = index;
            break;
          }
        }
      }
      if (target < 0) {
        return;
      }
      block = blocks[target];
      node = _focusNodes[block.id];
      if (node == null) {
        return;
      }
      offset = 0;
    }
    final TextEditingController? controller = _textControllers[block.id];
    if (controller != null) {
      final int safeOffset = offset.clamp(0, controller.text.length);
      controller.selection = TextSelection.collapsed(offset: safeOffset);
    }
    node.requestFocus();
  }

  bool _isFocusableBlock(BlockNode block) =>
      (block is TextBlockNode || block is CodeBlockNode) &&
      _focusNodes.containsKey(block.id);

  /// 块类型按钮的文字标签：一律两个字，切换类型时按钮宽度不跳动。
  String _blockTypeLabel(BlockType type) => switch (type) {
    BlockType.heading1 => '一级',
    BlockType.heading2 => '二级',
    BlockType.heading3 => '三级',
    BlockType.bulletedList => '列表',
    BlockType.numberedList => '有序',
    BlockType.todoList => '待办',
    BlockType.quote => '引用',
    BlockType.callout => '提示',
    BlockType.toggle => '折叠',
    BlockType.codeBlock => '代码',
    BlockType.formula => '公式',
    BlockType.mermaid => '图表',
    BlockType.table => '表格',
    BlockType.divider => '分割',
    BlockType.image => '图片',
    BlockType.file => '文件',
    BlockType.embed => '嵌入',
    _ => '正文',
  };

  /// 块类型入口只列正文与三级标题，其余块级能力在各自入口里提供。
  static const List<BlockType> _blockTypeChoices = <BlockType>[
    BlockType.paragraph,
    BlockType.heading1,
    BlockType.heading2,
    BlockType.heading3,
  ];
}

/// 行首标记：一根极细的圆角竖条。
///
/// 只有竖条本身，不带外层底色方块、描边或阴影；整体明暗由外层透明度控制。
/// 竖条垂直居中于首行，宽度固定，颜色由调用方给定（固定为次级文字色）。
class _BlockHandleMark extends StatelessWidget {
  const _BlockHandleMark({required this.color, required this.height});

  /// 竖条的颜色。
  final Color color;

  /// 竖条的高度。
  final double height;

  /// 竖条的宽度。
  static const double barWidth = 2.0;

  @override
  Widget build(BuildContext context) {
    // 一根两端全圆角的竖条，不带任何外层包裹与阴影。
    return Container(
      width: barWidth,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(barWidth / 2),
      ),
    );
  }
}

/// 文档级跨块选区在本块上的绘制。
///
/// 直接读取块内 [RenderEditable] 的真实排版结果取字形矩形，不另起一个
/// [TextPainter] 重新排版：块里混有行内代码（等宽字体）、粗体与不同字号时，
/// 用统一样式重排会得到不同的换行点与字宽，高亮就会和真实文字错位、末行整行
/// 丢失。读取真实几何后，跨块部分与块内原生选区在视觉上连成一条，看不出接缝。
///
/// 块不是输入框（例如内联公式预览）时回退到纯文本排版。
///
/// 只画不接管命中；图片与附件不走这里（它们不参与文字选择）。
class _DocumentSelectionOverlay extends LeafRenderObjectWidget {
  const _DocumentSelectionOverlay({
    super.key,
    required this.resolveEditable,
    required this.fallbackText,
    required this.fallbackStyle,
    required this.textDirection,
    required this.start,
    required this.end,
    required this.color,
    this.emptyLineHeight,
  });

  /// 取本块真实排版的输入区；块没有输入区时返回 null，改用纯文本排版。
  final RenderEditable? Function() resolveEditable;
  final String fallbackText;
  final TextStyle fallbackStyle;
  final TextDirection textDirection;
  final int start;
  final int end;
  final Color color;

  /// 空块夹在选区中间时的反馈条高度；null 表示不画。
  final double? emptyLineHeight;

  @override
  _RenderDocumentSelectionOverlay createRenderObject(BuildContext context) {
    return _RenderDocumentSelectionOverlay(
      resolveEditable: resolveEditable,
      fallbackText: fallbackText,
      fallbackStyle: fallbackStyle,
      textDirection: textDirection,
      start: start,
      end: end,
      color: color,
      emptyLineHeight: emptyLineHeight,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDocumentSelectionOverlay renderObject,
  ) {
    renderObject.update(
      resolveEditable: resolveEditable,
      fallbackText: fallbackText,
      fallbackStyle: fallbackStyle,
      textDirection: textDirection,
      start: start,
      end: end,
      color: color,
      emptyLineHeight: emptyLineHeight,
    );
  }
}

class _RenderDocumentSelectionOverlay extends RenderBox {
  _RenderDocumentSelectionOverlay({
    required RenderEditable? Function() resolveEditable,
    required String fallbackText,
    required TextStyle fallbackStyle,
    required TextDirection textDirection,
    required int start,
    required int end,
    required Color color,
    required double? emptyLineHeight,
    // 具名参数不能以下划线开头，字段无法直接用初始化形参，这里逐个赋值。
    // ignore: prefer_initializing_formals
  }) : _resolveEditable = resolveEditable,
       // ignore: prefer_initializing_formals
       _fallbackText = fallbackText,
       // ignore: prefer_initializing_formals
       _fallbackStyle = fallbackStyle,
       // ignore: prefer_initializing_formals
       _textDirection = textDirection,
       // ignore: prefer_initializing_formals
       _start = start,
       // ignore: prefer_initializing_formals
       _end = end,
       // ignore: prefer_initializing_formals
       _color = color,
       // ignore: prefer_initializing_formals
       _emptyLineHeight = emptyLineHeight;

  RenderEditable? Function() _resolveEditable;
  String _fallbackText;
  TextStyle _fallbackStyle;
  TextDirection _textDirection;
  int _start;
  int _end;
  Color _color;
  double? _emptyLineHeight;

  void update({
    required RenderEditable? Function() resolveEditable,
    required String fallbackText,
    required TextStyle fallbackStyle,
    required TextDirection textDirection,
    required int start,
    required int end,
    required Color color,
    required double? emptyLineHeight,
  }) {
    _resolveEditable = resolveEditable;
    _fallbackText = fallbackText;
    _fallbackStyle = fallbackStyle;
    _textDirection = textDirection;
    _start = start;
    _end = end;
    _color = color;
    _emptyLineHeight = emptyLineHeight;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    final double width = constraints.hasBoundedWidth ? constraints.maxWidth : 0;
    final double height = constraints.hasBoundedHeight
        ? constraints.maxHeight
        : 0;
    size = constraints.constrain(Size(width, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final double? emptyLineHeight = _emptyLineHeight;
    if (_start >= _end) {
      // 空块夹在选区中间时也要有反馈，否则跨块选中会在这里断一截：
      // 用一条首行高度的实色条表示「这一行也在选区内」。
      if (emptyLineHeight == null || emptyLineHeight <= 0) return;
      context.canvas.drawRect(
        Offset(offset.dx, offset.dy) &
            Size(size.width, math.min(emptyLineHeight, size.height)),
        Paint()..color = _color,
      );
      return;
    }
    final RenderEditable? editable = _resolveEditable();
    if (editable != null && editable.hasSize) {
      // 与只读视图同一几何口径：行内所有字体元素共用整行高度，相邻行上下
      // 相接。输入框自身的取框口径随平台变化（原生默认 includeLineSpacing
      // Middle，首末行与中间行高度不同），这里显式按行盒取框，不受它影响。
      final List<Rect> rects = AppSelectionGeometry.lineRects(
        editable.getBoxesForSelection(
          TextSelection(baseOffset: _start, extentOffset: _end),
        ),
      );
      if (rects.isEmpty) return;
      final Offset origin =
          editable.localToGlobal(Offset.zero) - localToGlobal(Offset.zero);
      // 输入区会裁剪超出自己边界的内容，选区也跟着裁，不溢出到相邻块。
      final Rect clip = (origin & editable.size).shift(offset);
      final Paint paint = Paint()..color = _color;
      context.canvas.save();
      context.canvas.clipRect(clip);
      for (final Rect rect in rects) {
        context.canvas.drawRect(rect.shift(origin + offset), paint);
      }
      context.canvas.restore();
      return;
    }
    // 块内还没有输入区可读（首帧尚未完成构建）时先按纯文本兜底，
    // 等本帧结束后再重画一次，改用真实几何。
    _paintFallback(context.canvas, offset);
    if (attached) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (attached) markNeedsPaint();
      });
    }
  }

  /// 没有输入区可读时的兜底：按纯文本排版取字形矩形。
  void _paintFallback(Canvas canvas, Offset offset) {
    final int safeStart = _start.clamp(0, _fallbackText.length);
    final int safeEnd = _end.clamp(safeStart, _fallbackText.length);
    if (safeStart >= safeEnd || size.width <= 0 || size.height <= 0) return;
    final TextPainter painter = TextPainter(
      text: TextSpan(text: _fallbackText, style: _fallbackStyle),
      textDirection: _textDirection,
    )..layout(maxWidth: size.width);
    final Paint paint = Paint()..color = _color;
    // 兜底排版同样按整行口径取框，与输入区可用后的结果一致，不会先窄后宽。
    for (final Rect rect in AppSelectionGeometry.lineRects(
      painter.getBoxesForSelection(
        TextSelection(baseOffset: safeStart, extentOffset: safeEnd),
        boxHeightStyle: AppSelectionGeometry.heightStyle,
        boxWidthStyle: AppSelectionGeometry.widthStyle,
      ),
    )) {
      canvas.drawRect(rect.shift(offset), paint);
    }
    painter.dispose();
  }
}

/// 文档级跨块选区落在某个块上的那一段（块内字符偏移区间）。
class _BlockSelection {
  const _BlockSelection({
    required this.from,
    required this.to,
    required this.coversWhole,
  });

  final int from;
  final int to;

  /// 选区是否覆盖了该块的完整内容（从头到尾）。
  final bool coversWhole;

  bool get isEmpty => from >= to;

  @override
  bool operator ==(Object other) =>
      other is _BlockSelection &&
      other.from == from &&
      other.to == to &&
      other.coversWhole == coversWhole;

  @override
  int get hashCode => Object.hash(from, to, coversWhole);
}

/// 表格单元格的滚动行为：保留滚动能力，但不绘制内部滚动条。
///
/// 多行 [TextField] 在桌面平台会按 [ScrollConfiguration] 包一层滚动条；
/// 单元格行高已随内容撑开，这一层滚动条只会在长内容时闪出，干扰表格阅读。
class _CellScrollBehavior extends ScrollBehavior {
  const _CellScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}

/// 支持富文本渲染的文本控制器。
///
/// 重写 [buildTextSpan]，按文档中的 [InlineNode.marks] 生成带样式的
/// [TextSpan]，使加粗、斜体、删除线、行内代码、高亮、链接等在编辑区
/// 即时可见（Obsidian 式「输入即预览」），而非等到离开编辑态才呈现。
class _RichTextEditingController extends TextEditingController {
  _RichTextEditingController({required String initialText})
    : super(text: initialText);

  /// 当前块在文档中的索引；返回 -1 表示块已不存在。
  int Function()? blockIdResolver;

  /// 当前块的内联节点列表。
  List<InlineNode> Function()? inlinesResolver;

  /// 当前块的基准文本样式。
  TextStyle Function()? baseStyleResolver;

  /// 指针悬停的链接范围；命中本块时对应文字铺一层浅底。
  EditorLinkRange? Function()? hoveredLinkResolver;
  String? Function()? codeLanguageResolver;
  String Function()? findQueryResolver;
  String? _lastCodeText;
  String? _lastCodeLanguage;
  TextStyle? _lastCodeStyle;
  bool? _lastCodeDark;
  TextSpan? _lastCodeSpan;

  /// 选区变化回调。
  void Function()? selectionListener;

  @override
  void notifyListeners() {
    super.notifyListeners();
    selectionListener?.call();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final List<InlineNode> inlines =
        inlinesResolver?.call() ?? const <InlineNode>[];
    final TextStyle base = (style ?? DefaultTextStyle.of(context).style).merge(
      baseStyleResolver?.call(),
    );
    final String? language = codeLanguageResolver?.call();
    if (language != null) {
      final bool dark = Theme.of(context).brightness == Brightness.dark;
      if (_lastCodeText != text ||
          _lastCodeLanguage != language ||
          _lastCodeStyle != base ||
          _lastCodeDark != dark) {
        _lastCodeText = text;
        _lastCodeLanguage = language;
        _lastCodeStyle = base;
        _lastCodeDark = dark;
        _lastCodeSpan = highlightCode(text, language, base, dark: dark);
      }
      return _lastCodeSpan!;
    }
    if (inlines.isEmpty) {
      return _highlightFind(TextSpan(text: text, style: base), context);
    }

    // 以 TextField 实际文本为准，只渲染已提交且与文档一致的前缀；
    // 输入法组合或尚未提交的尾随字符以纯文本补齐，避免整体退回纯文本。
    final String plain = inlines.map((InlineNode n) => n.text).join();
    final int limit = plain.length < text.length ? plain.length : text.length;
    int common = 0;
    while (common < limit && plain[common] == text[common]) {
      common++;
    }
    if (common == 0) {
      return TextSpan(text: text, style: base);
    }

    final List<InlineSpan> spans = <InlineSpan>[];
    final EditorLinkRange? hovered = hoveredLinkResolver?.call();
    final int blockIndex = blockIdResolver?.call() ?? -1;
    int nodeOffset = 0;
    for (final InlineNode node in InlineNodes.slice(inlines, 0, common)) {
      if (node.text.isEmpty) {
        continue;
      }
      TextStyle nodeStyle = _styleForNode(node, base, context);
      // 悬停高亮只覆盖指针真正停在的那条链接；与只读视图的链接悬停反馈一致。
      if (hovered != null &&
          hovered.blockIndex == blockIndex &&
          hovered.start < nodeOffset + node.text.length &&
          hovered.end > nodeOffset) {
        nodeStyle = nodeStyle.copyWith(
          backgroundColor: linkHoverHighlightColor(Theme.of(context)),
        );
      }
      spans.add(TextSpan(text: node.text, style: nodeStyle));
      nodeOffset += node.text.length;
    }
    if (common < text.length) {
      spans.add(TextSpan(text: text.substring(common), style: base));
    }
    return _highlightFind(TextSpan(style: base, children: spans), context);
  }

  TextSpan _highlightFind(TextSpan span, BuildContext context) {
    final String query = findQueryResolver?.call() ?? '';
    if (query.isEmpty) return span;
    final List<InlineSpan> result = <InlineSpan>[];
    final String value = span.text ?? '';
    int cursor = 0;
    for (final RegExpMatch match in RegExp(
      RegExp.escape(query),
      caseSensitive: false,
    ).allMatches(value)) {
      if (match.start > cursor) {
        result.add(TextSpan(text: value.substring(cursor, match.start)));
      }
      result.add(
        TextSpan(
          text: value.substring(match.start, match.end),
          style: TextStyle(
            backgroundColor: Theme.of(context).colorScheme.primary
                .withValues(alpha: .28),
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < value.length) {
      result.add(TextSpan(text: value.substring(cursor)));
    }
    for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
      result.add(child is TextSpan ? _highlightFind(child, context) : child);
    }
    return TextSpan(style: span.style, children: result);
  }

  /// 把内联标记映射为实际文本样式。
  TextStyle _styleForNode(
    InlineNode node,
    TextStyle base,
    BuildContext context,
  ) {
    final ThemeData theme = Theme.of(context);
    TextStyle style = base;
    if (node.marks.contains(InlineMark.bold)) {
      style = style.copyWith(fontWeight: FontWeight.w700);
    }
    if (node.marks.contains(InlineMark.italic)) {
      style = style.copyWith(fontStyle: FontStyle.italic);
    }
    if (node.marks.contains(InlineMark.underline)) {
      style = style.copyWith(decoration: TextDecoration.underline);
    }
    if (node.marks.contains(InlineMark.strikethrough)) {
      style = style.copyWith(
        decoration: (style.decoration == TextDecoration.underline)
            ? TextDecoration.combine(<TextDecoration>[
                TextDecoration.underline,
                TextDecoration.lineThrough,
              ])
            : TextDecoration.lineThrough,
      );
    }
    if (node.marks.contains(InlineMark.code)) {
      style = inlineCodeTextStyle(theme, style);
    }
    if (node.marks.contains(InlineMark.highlight)) {
      style = style.copyWith(
        backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.25),
      );
    }
    if (node.textColor != null || node.marks.contains(InlineMark.textColor)) {
      style = style.copyWith(
        color: node.textColor == null
            ? theme.colorScheme.primary
            : Color(node.textColor!),
      );
    }
    if (node.backgroundColor != null) {
      style = style.copyWith(backgroundColor: Color(node.backgroundColor!));
    }
    if (node.marks.contains(InlineMark.superscript)) {
      // Noto Sans SC 没有 sups/subs OpenType 特性，只靠 FontFeature 会变成
      // 与正文同高的小字，看起来和下标没有区别。上/下标改用带这两组特性的
      // Segoe UI 排版拉丁字符与数字，中文按系统回退；字号同步缩小，保证
      // 即使字体没有特性也能看出上下标差异。
      style = style.copyWith(
        fontFamily: 'Segoe UI',
        fontSize: (style.fontSize ?? 14) * .78,
        fontFeatures: const <FontFeature>[FontFeature('sups')],
      );
    } else if (node.marks.contains(InlineMark.subscript)) {
      style = style.copyWith(
        fontFamily: 'Segoe UI',
        fontSize: (style.fontSize ?? 14) * .78,
        fontFeatures: const <FontFeature>[FontFeature('subs')],
      );
    }
    if (node.formula) {
      style = style.copyWith(
        fontStyle: FontStyle.italic,
        color: theme.colorScheme.secondary,
      );
    }
    final String? link = node.link;
    if (link != null && link.isNotEmpty) {
      style = style.copyWith(
        color: theme.colorScheme.primary,
        decoration: TextDecoration.underline,
      );
    }
    return style;
  }
}

/// 图片选中手势组：点击该组以外的区域取消图片选中。
const String _imageSelectionGroup = 'notemark-editor-image-selection';

/// 图片档位：按图片原始尺寸的比例缩放（小 25%、中 75%、大 125%）。
const List<({String label, double scale})> _imagePresets =
    <({String label, double scale})>[
      (label: '小', scale: 0.25),
      (label: '中', scale: 0.75),
      (label: '大', scale: 1.25),
    ];

/// 图片块局部状态组件。
///
/// 宽度拖拽只重建本组件，不触发编辑器级 setState；松手时提交一次宽度命令。
/// 展示宽度为「文档宽度」按可用内容区收敛后的结果：档位按图片原始尺寸换算成
/// 绝对宽度写入文档，超出内容区时贴合内容区显示，不产生横向溢出。
class _ResizableImage extends StatefulWidget {
  const _ResizableImage({
    required this.block,
    required this.readOnly,
    required this.selected,
    required this.contentBuilder,
    required this.onSelect,
    required this.onDeselect,
    required this.onWidth,
    required this.onAlignment,
    required this.onCopy,
    required this.onDelete,
  });

  final ImageBlockNode block;
  final bool readOnly;
  final bool selected;
  final Widget Function(double width, double availableWidth) contentBuilder;
  final VoidCallback onSelect;
  final VoidCallback onDeselect;
  final ValueChanged<double> onWidth;
  final ValueChanged<BlockAlignment> onAlignment;
  final VoidCallback onCopy;
  final VoidCallback? onDelete;

  @override
  State<_ResizableImage> createState() => _ResizableImageState();
}

class _ResizableImageState extends State<_ResizableImage> {
  /// 拖拽中的预览宽度；为空时回退到文档宽度或图片原始宽度。
  double? _previewWidth;
  double? _dragStartWidth;

  /// 图片自身像素宽度；档位换算与默认展示宽度的基准。
  double? _intrinsicWidth;

  /// 原图宽度是否仍在测量中；测量完成前不开放百分比档位。
  bool _intrinsicPending = false;

  /// 原图宽度是否已确认读不到；此时档位退化为按内容区宽度换算。
  bool _intrinsicFailed = false;

  ImageStream? _intrinsicStream;
  ImageStreamListener? _intrinsicListener;

  @override
  void initState() {
    super.initState();
    _resolveIntrinsicWidth();
  }

  @override
  void dispose() {
    _removeIntrinsicListener();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _ResizableImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.block.id != widget.block.id ||
        oldWidget.block.source != widget.block.source) {
      _previewWidth = null;
      _resolveIntrinsicWidth();
    }
    if (oldWidget.block.id != widget.block.id ||
        (_dragStartWidth == null &&
            oldWidget.block.width != widget.block.width)) {
      _previewWidth = null;
    }
  }

  void _removeIntrinsicListener() {
    final ImageStream? stream = _intrinsicStream;
    final ImageStreamListener? listener = _intrinsicListener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _intrinsicStream = null;
    _intrinsicListener = null;
    _intrinsicPending = false;
  }

  /// 直接读取常见图片头中的像素宽度，避免首帧按全宽显示后再跳变。
  double? _readLocalImageWidth(File file) {
    try {
      final RandomAccessFile handle = file.openSync();
      final List<int> bytes = handle.readSync(64 * 1024);
      handle.closeSync();
      if (bytes.length >= 24 &&
          bytes[0] == 0x89 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x4E &&
          bytes[3] == 0x47) {
        return ((bytes[16] << 24) |
                (bytes[17] << 16) |
                (bytes[18] << 8) |
                bytes[19])
            .toDouble();
      }
      if (bytes.length >= 10 &&
          bytes[0] == 0x47 &&
          bytes[1] == 0x49 &&
          bytes[2] == 0x46) {
        return (bytes[6] | (bytes[7] << 8)).toDouble();
      }
      if (bytes.length >= 26 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
        return (bytes[18] |
                (bytes[19] << 8) |
                (bytes[20] << 16) |
                (bytes[21] << 24))
            .toDouble();
      }
      if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
        var index = 2;
        while (index + 9 < bytes.length) {
          if (bytes[index] != 0xFF) {
            index++;
            continue;
          }
          final int marker = bytes[index + 1];
          if (marker == 0xD8 ||
              marker == 0xD9 ||
              marker == 0x01 ||
              (marker >= 0xD0 && marker <= 0xD7)) {
            index += 2;
            continue;
          }
          final int length = (bytes[index + 2] << 8) | bytes[index + 3];
          if (length < 2) break;
          final bool isSof =
              (marker >= 0xC0 && marker <= 0xC3) ||
              (marker >= 0xC5 && marker <= 0xC7) ||
              (marker >= 0xC9 && marker <= 0xCB) ||
              (marker >= 0xCD && marker <= 0xCF);
          if (isSof) {
            return ((bytes[index + 7] << 8) | bytes[index + 8]).toDouble();
          }
          index += 2 + length;
        }
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }

  void _resolveIntrinsicWidth() {
    _removeIntrinsicListener();
    _intrinsicWidth = null;
    _intrinsicFailed = false;
    final String source = widget.block.source.trim();
    if (source.isEmpty || ImageSources.isSvg(source)) {
      _intrinsicFailed = true;
      return;
    }
    final File? local = ImageSources.localFile(source);
    if (local != null) {
      final double? localWidth = _readLocalImageWidth(local);
      if (localWidth != null && localWidth > 0) {
        _intrinsicWidth = localWidth;
        return;
      }
    }
    // 远端图片与读不到文件头的本地图片：按原尺寸解码测一次宽度。
    // 必须用未缩放的 provider，否则拿到的是解码降采样后的宽度。
    final ImageProvider<Object>? provider = ImageSources.provider(source);
    if (provider == null) {
      _intrinsicFailed = true;
      return;
    }
    _intrinsicPending = true;
    final ImageStream stream = provider.resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    void cleanup() {
      stream.removeListener(listener);
      if (identical(_intrinsicStream, stream)) {
        _intrinsicStream = null;
        _intrinsicListener = null;
      }
    }

    listener = ImageStreamListener(
      (ImageInfo info, bool synchronous) {
        final double width = info.image.width.toDouble();
        info.dispose();
        cleanup();
        if (!mounted) return;
        void apply() {
          _intrinsicPending = false;
          _intrinsicFailed = width <= 0;
          if (width > 0) _intrinsicWidth = width;
        }

        if (synchronous) {
          apply();
        } else {
          setState(apply);
        }
      },
      onError: (Object error, StackTrace? stackTrace) {
        cleanup();
        if (!mounted) return;
        setState(() {
          _intrinsicPending = false;
          _intrinsicFailed = true;
        });
      },
    );
    _intrinsicStream = stream;
    _intrinsicListener = listener;
    stream.addListener(listener);
  }

  /// 档位换算基准：图片原始像素宽度。
  ///
  /// 原图宽度未知时返回空，调用方不得退化为内容区宽度——那会让百分比看起来
  /// 相对页面尺寸。
  double? _baseWidth() {
    final double? intrinsic = _intrinsicWidth;
    if (intrinsic != null && intrinsic > 0) {
      return intrinsic;
    }
    return null;
  }

  double _clampToAvailable(double value, double availableWidth) {
    final double maxWidth = math.max(
      _NotemarkRichTextEditorState._minImageWidth,
      availableWidth,
    );
    final double candidate = value.isFinite ? value : maxWidth;
    return candidate
        .clamp(_NotemarkRichTextEditorState._minImageWidth, maxWidth)
        .toDouble();
  }

  /// 当前应展示的宽度。
  ///
  /// 未显式设置宽度时按原图宽度展示；原图宽度未知时贴合内容区。
  double _displayWidth(double availableWidth) => _clampToAvailable(
    _previewWidth ?? widget.block.width ?? _baseWidth() ?? availableWidth,
    availableWidth,
  );

  /// 当前宽度相对图片原始尺寸的比例；原图宽度未知时返回空。
  double? _ratio() {
    final double? base = _baseWidth();
    if (base == null) {
      return null;
    }
    final double requested = _previewWidth ?? widget.block.width ?? base;
    return requested / base;
  }

  /// 与当前比例最接近的档位；偏差超过半档时返回空，表示自定义宽度。
  ({String label, double scale})? _matchedPreset() {
    final double? ratio = _ratio();
    if (ratio == null) {
      return null;
    }
    ({String label, double scale})? matched;
    double best = 0.2;
    for (final ({String label, double scale}) preset in _imagePresets) {
      final double delta = (ratio - preset.scale).abs();
      if (delta <= best) {
        best = delta;
        matched = preset;
      }
    }
    return matched;
  }

  void _applyPreset(double preset) {
    final double? base = _baseWidth();
    if (base == null) {
      return;
    }
    // 写入文档的宽度与实际可交互下限保持一致；上限不夹取，超出内容区时只影响展示。
    final double width = math.max(
      _NotemarkRichTextEditorState._minImageWidth,
      base * preset,
    );
    widget.onWidth(width.roundToDouble());
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double availableWidth =
            constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : 560;
        final double width = _displayWidth(availableWidth);
        final Alignment alignment = switch (widget.block.alignment) {
          BlockAlignment.left || BlockAlignment.justify => Alignment.centerLeft,
          BlockAlignment.right => Alignment.centerRight,
          _ => Alignment.center,
        };
        return Container(
          key: ValueKey<String>('image-block-${widget.block.id}'),
          width: availableWidth,
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: TapRegion(
            groupId: _imageSelectionGroup,
            onTapOutside: (PointerDownEvent event) => widget.onDeselect(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.readOnly ? null : widget.onSelect,
              onSecondaryTapDown: widget.readOnly
                  ? null
                  : (TapDownDetails details) {
                      widget.onSelect();
                      _showImageMenu(context, details.globalPosition);
                    },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: availableWidth,
                    child: Align(
                      alignment: alignment,
                      child: SizedBox(
                        width: width,
                        // 图片尚未解码或高度为 0 时仍保留手柄高度，避免手柄落到块外无法命中。
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 16),
                          // 选中态用前景描边标出图片边界：不参与布局，选中前后尺寸不变。
                          child: Container(
                            foregroundDecoration: BoxDecoration(
                              border: Border.all(
                                color: widget.selected
                                    ? Theme.of(context).colorScheme.primary
                                    : const Color(0x00000000),
                                width: 2,
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: <Widget>[
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: _NotemarkRichTextEditorState
                                        ._maxImageHeight,
                                  ),
                                  child: widget.contentBuilder(
                                    width,
                                    availableWidth,
                                  ),
                                ),
                                if (!widget.readOnly)
                                  Positioned(
                                    right:
                                        widget.block.alignment ==
                                            BlockAlignment.right
                                        ? null
                                        : 0,
                                    left:
                                        widget.block.alignment ==
                                            BlockAlignment.right
                                        ? 0
                                        : null,
                                    bottom: 0,
                                    child: _handle(availableWidth),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _handle(double availableWidth) => NotemarkResizeHandle(
    onStart: () {
      // 从当前展示宽度起算，未显式设置宽度的图片不会在按下瞬间跳到内容区宽度。
      _dragStartWidth = _displayWidth(availableWidth);
    },
    onUpdate: (delta) {
      final double factor = switch (widget.block.alignment) {
        BlockAlignment.center => 2.0,
        BlockAlignment.right => -1.0,
        _ => 1.0,
      };
      setState(
        () => _previewWidth = _clampToAvailable(
          (_dragStartWidth ?? availableWidth) + delta * factor,
          availableWidth,
        ),
      );
    },
    onEnd: () {
      final double? width = _previewWidth;
      _dragStartWidth = null;
      if (width != null && width != widget.block.width) widget.onWidth(width);
      if (mounted) setState(() => _previewWidth = null);
    },
    onCancel: () {
      setState(() {
        _previewWidth = null;
        _dragStartWidth = null;
      });
    },
    child: Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary.withValues(alpha: .75),
        borderRadius: BorderRadius.circular(4),
      ),
      child: const Center(
        child: LucideIcon('maximize', size: 10, color: Colors.white),
      ),
    ),
  );

  /// 图片右键上下文菜单：大小档位、对齐与删除。
  ///
  /// 与正文右键共用同一套菜单：当前档位与对齐方式打勾，基准未知时档位置灰而不是
  /// 静默给一个按内容区换算的错值。
  Future<void> _showImageMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    final ({String label, double scale})? matched = _matchedPreset();
    final bool presetsEnabled = !_intrinsicPending && !_intrinsicFailed;
    const List<(String, BlockAlignment)> aligns = <(String, BlockAlignment)>[
      ('左对齐', BlockAlignment.left),
      ('居中', BlockAlignment.center),
      ('右对齐', BlockAlignment.right),
    ];
    final String? result = await _EditorMenuSession.show(
      context,
      globalPosition,
      <_EditorMenuEntry>[
        const _EditorMenuEntry.section('图片大小'),
        for (int i = 0; i < _imagePresets.length; i++)
          _EditorMenuEntry.item(
            value: 'size:$i',
            label: _imagePresets[i].label,
            enabled: presetsEnabled,
            checked: matched == _imagePresets[i],
          ),
        const _EditorMenuEntry.section('对齐'),
        for (final (String label, BlockAlignment align) entry in aligns)
          _EditorMenuEntry.item(
            value: 'align:${entry.$2.wireName}',
            label: entry.$1,
            icon: _imageAlignmentIcon(entry.$2),
            checked: widget.block.alignment == entry.$2,
          ),
        _EditorMenuEntry.item(value: 'copy', label: '复制', icon: 'copy'),
        if (widget.onDelete != null) ...<_EditorMenuEntry>[
          const _EditorMenuEntry.divider(),
          _EditorMenuEntry.item(
            value: 'delete',
            label: '删除图片',
            icon: 'trash-2',
            danger: true,
          ),
        ],
      ],
    );
    if (result == null || !context.mounted) {
      return;
    }
    if (result == 'copy') {
      widget.onCopy();
      return;
    }
    if (result == 'delete') {
      widget.onDelete?.call();
      return;
    }
    if (result.startsWith('size:')) {
      _applyPreset(_imagePresets[int.parse(result.substring(5))].scale);
      return;
    }
    if (result.startsWith('align:')) {
      widget.onAlignment(BlockAlignment.fromWire(result.substring(6)));
    }
  }

  /// 图片对齐图标：正文用 text-align-*，图片没有「两端对齐」，只取三种。
  static String _imageAlignmentIcon(BlockAlignment alignment) =>
      switch (alignment) {
        BlockAlignment.center => 'text-align-center',
        BlockAlignment.right => 'text-align-end',
        _ => 'text-align-start',
      };
}

/// 正文块的高度上报包装：块完成布局后把实际高度交给滚动条台账。
///
/// 只做测量、不改布局：稳定 extent sliver 靠这里的实测值固定内容总高，滚动条
/// 拇指长度才不会因为框架按「已构建子项均值 × 剩余条数」外推而在滚动中反复
/// 伸缩。尺寸变化时只在高度确实不同才上报，避免每帧重复写台账。
class _MeasuredItem extends StatefulWidget {
  const _MeasuredItem({super.key, required this.child, this.onMeasured});

  final Widget child;

  /// 本块完成布局后的实际高度。
  final ValueChanged<double>? onMeasured;

  @override
  State<_MeasuredItem> createState() => _MeasuredItemState();
}

class _MeasuredItemState extends State<_MeasuredItem> {
  double? _reportedHeight;
  bool _reportScheduled = false;

  /// 安排一次帧末上报。
  ///
  /// 不能在 [SizeChangedLayoutNotifier] 的通知里同步读自身尺寸：通知是在
  /// 布局过程中派发的，此时读 [RenderBox.size] 会触发
  /// 「size accessed beyond the scope of resize/layout」断言（表格单元格里的
  /// TextField 尤其容易踩到）。统一放到帧末再取尺寸。
  void _scheduleReport() {
    if (_reportScheduled) return;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted) return;
      final RenderObject? box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      _reportSize(box.size);
    });
  }

  /// 上报自身高度：只在尺寸确实变化时回调，避免每帧重复写台账。
  void _reportSize(Size size) {
    final ValueChanged<double>? onMeasured = widget.onMeasured;
    if (onMeasured == null) return;
    if (size.height <= 0 || size.height == _reportedHeight) return;
    _reportedHeight = size.height;
    onMeasured(size.height);
  }

  @override
  Widget build(BuildContext context) {
    // 用自身 State 的 context 上报：LayoutBuilder 的 builder context 在块被
    // 回收后变成已停用元素，跨帧再取 renderObject 会抛错。
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (SizeChangedLayoutNotification notification) {
        _scheduleReport();
        return true;
      },
      child: SizeChangedLayoutNotifier(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            // 首次布局不触发 SizeChanged，这里补一次上报（高度未变时静默）。
            _scheduleReport();
            return widget.child;
          },
        ),
      ),
    );
  }
}
