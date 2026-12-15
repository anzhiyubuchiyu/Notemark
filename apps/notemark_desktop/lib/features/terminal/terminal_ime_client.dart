import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// 终端的输入法接入层。
///
/// 终端的键盘输入与输入法提交共用一条链路：控制键由 [onKeyEvent] 直接翻译成
/// VT 序列，可打印字符与中文由系统输入法提交后交给 [onInsert]。
///
/// 这里直接跟 [TextInput] 建连，而不是放一个隐藏的 `TextField`：单行 TextField
/// 会被框架注入了删除换行的单行过滤器，该过滤器会在输入法刚提交、组字区尚未
/// 收敛时重算组字范围并推回引擎，中文（尤其以空格提交的拼音输入法）因此会被
/// 反复插回组字区，表现为「已经输入了但不显示」。
///
/// 自建客户端必须复刻 [EditableText] 建立连接时的全部协议调用，否则桌面端
/// 拿不到这个可编辑区域，字符会被直接丢弃：
///
///  1. `viewId` 必须指向当前 [FlutterView]，缺省时窗口无法把输入法绑到本视图；
///  2. 必须发送 `setEditableSizeAndTransform`，引擎据此把光标矩形换算到窗口
///     坐标；
///  3. 光标/组字矩形按可编辑区域的局部坐标发送；
///  4. 提交文本取自编辑缓冲区与上次的公共前缀之差，既不重复也不丢字。
class TerminalImeClient extends StatefulWidget {
  const TerminalImeClient({
    super.key,
    required this.focusNode,
    required this.onKeyEvent,
    required this.onInsert,
    required this.onComposing,
    this.autofocus = false,
    this.enabled = true,
    required this.child,
  });

  final FocusNode focusNode;
  final KeyEventResult Function(FocusNode node, KeyEvent event) onKeyEvent;

  /// 输入法提交的文本（中文与粘贴到的可打印字符都走这里）。
  final ValueChanged<String> onInsert;

  /// 保留平台的完整选区与组字范围，两者都使用编辑缓冲区中的偏移。
  final ValueChanged<TextEditingValue?> onComposing;

  final bool autofocus;

  /// 是否可接受输入；终端视图不可见时暂停建连，避免隐藏页面抢走输入法。
  final bool enabled;

  final Widget child;

  @override
  State<TerminalImeClient> createState() => TerminalImeClientState();
}

class TerminalImeClientState extends State<TerminalImeClient>
    with TextInputClient {
  static const TextEditingValue _emptyValue = TextEditingValue(
    text: '',
    selection: TextSelection.collapsed(offset: 0),
  );

  TextInputConnection? _connection;

  /// 输入法编辑缓冲区里已经交给终端的文本。
  ///
  /// 每次提交只写入它与新缓冲区的公共前缀之差，因此不会重复写入，也不会因为
  /// 输入法自己保留缓冲内容而丢字。
  String _delivered = '';

  TextEditingValue _editingValue = _emptyValue;
  bool get isComposing => _editingValue.isComposingRangeValid;

  /// 当前 [FlutterView] 的 id；输入法必须绑定到具体视图。
  int? _viewId;

  /// 上一次发送给引擎的可编辑区域几何，避免每帧重复发消息。
  Size? _sentSize;
  List<double>? _sentTransform;
  Rect? _sentCursorRect;
  TextInputStyle? _sentStyle;

  bool get hasInputConnection => _connection != null && _connection!.attached;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 多视图下每个视图有独立 id；换到另一个视图必须重建连接。
    final int viewId = View.of(context).viewId;
    if (_viewId != viewId) {
      _viewId = viewId;
      _closeConnection();
      if (widget.focusNode.hasFocus && widget.enabled) {
        _openConnection();
      }
    }
  }

  @override
  void didUpdateWidget(covariant TerminalImeClient oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
    if (!widget.enabled || !widget.focusNode.hasFocus) {
      _closeConnection();
    } else if (!hasInputConnection) {
      _openConnection();
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    _closeConnection(notify: false);
    super.dispose();
  }

  /// 让系统输入法重新绑定到本终端（点按终端画面时调用）。
  ///
  /// 焦点已经在本节点上时也要重新建连：切到别的窗口再回来，Windows 侧可能
  /// 已经丢弃了输入上下文，此时只有 close + attach 才能恢复中文组字。
  void ensureInputConnection({bool force = false}) {
    if (!widget.enabled || !widget.focusNode.hasFocus) {
      return;
    }
    if (force) {
      _closeConnection(keepGeometry: true);
    }
    _openConnection();
  }

  /// 把可编辑区域的几何与光标位置交给输入法。
  ///
  /// [size] 与 [transform] 描述可编辑区域（终端画面）在窗口里的位置与尺寸；
  /// [cursorRect] 使用该区域的局部坐标。Windows 端只用 `setMarkedTextRect`
  /// （框架的 `setComposingRect`）来定位候选窗口与组字位置，`setCaretRect`
  /// 在该平台未实现，因此这里一律走 composing 矩形。
  void syncGeometry({
    required Size size,
    required Matrix4 transform,
    required Rect cursorRect,
    TextInputStyle? style,
  }) {
    final TextInputConnection? connection = _connection;
    if (connection == null || !connection.attached) {
      return;
    }
    final List<double> storage = transform.storage;
    if (_sentSize != size || !_sameTransform(_sentTransform, storage)) {
      _sentSize = size;
      _sentTransform = List<double>.of(storage);
      connection.setEditableSizeAndTransform(size, transform);
    }
    if (cursorRect != _sentCursorRect) {
      _sentCursorRect = cursorRect;
      connection.setComposingRect(cursorRect);
    }
    if (style != null && _sentStyle != style) {
      _sentStyle = style;
      connection.updateStyle(style);
    }
  }

  static bool _sameTransform(List<double>? previous, List<double> next) {
    if (previous == null || previous.length != next.length) {
      return false;
    }
    for (int index = 0; index < next.length; index += 1) {
      if (previous[index] != next[index]) {
        return false;
      }
    }
    return true;
  }

  void _onFocusChanged() {
    if (widget.focusNode.hasFocus && widget.enabled) {
      _openConnection();
    } else {
      _closeConnection();
    }
  }

  void _openConnection() {
    if (hasInputConnection) {
      _connection!.show();
      return;
    }
    final TextInputConnection connection = TextInput.attach(
      this,
      TextInputConfiguration(
        viewId: _viewId,
        inputType: TextInputType.text,
        inputAction: TextInputAction.none,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        enableInteractiveSelection: false,
      ),
    );
    _connection = connection;
    // 顺序与 EditableText 建连一致：几何、编辑状态、显示。
    final Size? size = _sentSize;
    final List<double>? transform = _sentTransform;
    if (size != null && transform != null) {
      connection.setEditableSizeAndTransform(size, Matrix4.fromList(transform));
    }
    final Rect? cursor = _sentCursorRect;
    if (cursor != null) {
      connection.setComposingRect(cursor);
    }
    if (_sentStyle case final style?) connection.updateStyle(style);
    connection.setEditingState(_emptyValue);
    connection.show();
    _delivered = '';
  }

  void _closeConnection({bool notify = true, bool keepGeometry = false}) {
    _resetEditing(notify: notify && widget.enabled && mounted);
    final TextInputConnection? connection = _connection;
    _connection = null;
    if (!keepGeometry) {
      _sentSize = null;
      _sentTransform = null;
      _sentCursorRect = null;
      _sentStyle = null;
    }
    if (connection != null && connection.attached) {
      connection.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: (node, event) {
        // Windows 组字开始时范围可以暂时为空。跳过 Flutter 快捷键，
        // 让平台继续处理选词、移动、退格与确认。
        if (isComposing) {
          return KeyEventResult.skipRemainingHandlers;
        }
        return widget.onKeyEvent(node, event);
      },
      child: widget.child,
    );
  }

  // ── TextInputClient ─────────────────────────────────────────────────────

  @override
  TextEditingValue get currentTextEditingValue => _editingValue;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    if (!widget.enabled || !hasInputConnection || value == _editingValue) {
      return;
    }
    final bool wasComposing = isComposing;
    final TextRange composing = value.composing;
    if (composing.isValid && !value.isComposingRangeValid) {
      return;
    }
    _editingValue = value;
    // 组字区之前的文本才是已确定的输入；组字区内还是拼音/候选。
    final String settled = isComposing
        ? value.text.substring(0, composing.start)
        : value.text;

    // 只写入与上次交付内容的公共前缀之后的部分：重复提交、输入法自己
    // 累积缓冲区、以及用户退格导致的截短都不会串字或重发。
    if (settled != _delivered) {
      final int common = _commonPrefixLength(settled, _delivered);
      if (settled.length > common) {
        final String insert = settled.substring(common);
        _delivered = settled;
        widget.onInsert(insert);
      } else {
        // 变短（退格/替换）时同步基准，不向终端补发字符。
        _delivered = settled;
      }
    }

    if (isComposing) {
      widget.onComposing(value);
      return;
    }
    if (wasComposing) {
      widget.onComposing(null);
    }
    // 缓冲区已经全部交付，及时清空，避免输入法缓冲区无限增长。
    if (_delivered.length > 64) {
      _delivered = '';
      _editingValue = _emptyValue;
      final TextInputConnection? connection = _connection;
      if (connection != null && connection.attached) {
        connection.setEditingState(_emptyValue);
      }
    }
  }

  static int _commonPrefixLength(String a, String b) {
    final int limit = a.length < b.length ? a.length : b.length;
    int index = 0;
    while (index < limit && a.codeUnitAt(index) == b.codeUnitAt(index)) {
      index += 1;
    }
    // 若两次替换的字符共用高代理项，不能仅发送低代理项。
    if (index > 0 &&
        index < a.length &&
        a.codeUnitAt(index) & 0xfc00 == 0xdc00) {
      index--;
    }
    return index;
  }

  @override
  void performAction(TextInputAction action) {
    // 回车的 VT 序列由硬件按键翻译，输入法提交动作不重复发送。
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  void _resetEditing({bool notify = true}) {
    final bool active = isComposing;
    _editingValue = _emptyValue;
    _delivered = '';
    if (notify && active) {
      widget.onComposing(null);
    }
  }

  @override
  void connectionClosed() {
    _connection = null;
    _resetEditing();
    // 引擎侧关掉连接后必须重建，否则这一轮之后所有字符都进不来。
    if (!mounted || !widget.enabled || !widget.focusNode.hasFocus) {
      return;
    }
    WidgetsBinding.instance.scheduleFrame();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.enabled && widget.focusNode.hasFocus) {
        _openConnection();
      }
    });
  }

  @override
  void showToolbar() {}

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  void removeTextPlaceholder() {}
}
