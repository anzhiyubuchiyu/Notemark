import 'package:material_ui/material_ui.dart';

import 'selection_geometry.dart';

/// 只读可选文本的统一入口：与正文、编辑器共用同一取框口径。
///
/// [SelectableText] 内部是一个只读的 [EditableText]，它的选区取框口径跟随
/// 平台默认值（原生默认 `includeLineSpacingMiddle`，首末行与中间行高度不同），
/// 与只读正文（按行盒绘制）和编辑器（显式指定行盒）都不一致，同一界面里
/// 选中后会出现几种行高。这里把 [selectionHeightStyle] / [selectionWidthStyle]
/// 固定成 [AppSelectionGeometry] 的取值，任何使用本组件的文本选中后行高都相同。
///
/// 只暴露常用参数：可选中文本都是展示用途，不需要控制器、滚动物理与自定义
/// 选区控件；需要更复杂的配置时直接用 [SelectableText] 并显式传这两个参数。
class AppSelectableText extends StatelessWidget {
  const AppSelectableText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.textDirection,
  });

  /// 纯文本内容。
  final String data;

  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextDirection? textDirection;

  @override
  Widget build(BuildContext context) {
    return SelectableText(
      data,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      textDirection: textDirection,
      selectionHeightStyle: AppSelectionGeometry.heightStyle,
      selectionWidthStyle: AppSelectionGeometry.widthStyle,
    );
  }
}
