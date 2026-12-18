import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 将无法由单个 EditableText 表达的选区提供给 Windows UI Automation。
///
/// 只在生成语义时读取当前持焦选区的纯文本。选区本身是只读文本范围，
/// 因此复制时插入的换行、制表符也计入范围，不需要反推各段的字形偏移。
/// 不创建输入连接、不请求键盘焦点，也不触发复制。
abstract final class WindowsTextSelectionBridge {
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// 未持焦、选区为空或由输入框提供选区时，selectedText 返回 null。
  static Widget wrap({
    required ValueGetter<String?> selectedText,
    Listenable? changes,
    required Widget child,
  }) => !supported
      ? child
      : _WindowsTextSelection(
          selectedText: selectedText,
          changes: changes,
          child: child,
        );
}

class _WindowsTextSelection extends SingleChildRenderObjectWidget {
  const _WindowsTextSelection({
    required this.selectedText,
    this.changes,
    required super.child,
  });

  final ValueGetter<String?> selectedText;

  /// 不引起组件重建的选区变化。
  final Listenable? changes;

  @override
  _RenderWindowsTextSelection createRenderObject(BuildContext context) =>
      _RenderWindowsTextSelection(this, Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderWindowsTextSelection renderObject,
  ) {
    renderObject.update(this, Directionality.of(context));
  }
}

class _RenderWindowsTextSelection extends RenderProxyBox {
  _RenderWindowsTextSelection(this._source, this._direction);

  _WindowsTextSelection _source;
  TextDirection _direction;
  SemanticsNode? _selection;

  void update(_WindowsTextSelection source, TextDirection direction) {
    if (attached && _source.changes != source.changes) {
      _source.changes?.removeListener(markNeedsSemanticsUpdate);
      source.changes?.addListener(markNeedsSemanticsUpdate);
    }
    _source = source;
    _direction = direction;
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _source.changes?.addListener(markNeedsSemanticsUpdate);
  }

  @override
  void detach() {
    _source.changes?.removeListener(markNeedsSemanticsUpdate);
    super.detach();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..explicitChildNodes = true;
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    final text = _source.selectedText();
    if (text == null || text.isEmpty) {
      _selection = null;
      super.assembleSemanticsNode(node, config, children);
      return;
    }
    // 文本字段在 Windows 上是叶节点。把它与原有子节点并列，保留链接和按钮。
    final selection = _selection ??= SemanticsNode();
    selection
      ..rect = Offset.zero & size
      ..updateWith(
        config: SemanticsConfiguration()
          ..isTextField = true
          ..isReadOnly = true
          ..isFocused = true
          ..isMultiline = text.contains('\n')
          ..textDirection = _direction
          ..value = text
          ..textSelection = TextSelection(
            baseOffset: 0,
            extentOffset: text.length,
          ),
      );
    node.updateWith(
      config: config,
      childrenInInversePaintOrder: [...children, selection],
    );
  }

  @override
  void clearSemantics() {
    super.clearSemantics();
    _selection = null;
  }
}
