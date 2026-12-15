import 'package:material_ui/material_ui.dart';
import 'package:notemark_core/notemark_core.dart';

/// 非正文字号缩放：界面文字（标题、列表、按钮、面板、对话框等）整体按
/// [AppSettings.uiFontSize] 缩放，默认 14 即原始尺寸，等价于不做任何缩放。
///
/// 只调整 [MediaQueryData.textScaler]，不改主题字号，避免破坏主题库与自定义配色。
class AppUiTextScale extends StatelessWidget {
  const AppUiTextScale({
    super.key,
    required this.uiFontSize,
    required this.child,
  });

  final double uiFontSize;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (uiFontSize == AppSettings.defaultUiFontSize) {
      return child;
    }
    final MediaQueryData source = MediaQuery.of(context);
    return MediaQuery(
      data: source.copyWith(
        textScaler: TextScaler.linear(
          source.textScaler.scale(1) *
              uiFontSize /
              AppSettings.defaultUiFontSize,
        ),
      ),
      child: child,
    );
  }
}

/// 正文字号作用域：向下暴露「正文字体大小」，正文组件据此把像素字号
/// 精确设到 [bodyFontSize]，不再依赖主题字号推算。
class AppBodyFontSize extends InheritedWidget {
  const AppBodyFontSize({
    super.key,
    required this.bodyFontSize,
    required super.child,
  });

  final double bodyFontSize;

  /// 读取正文字号；未挂载作用域时返回 null，调用方沿用自身默认样式。
  static double? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AppBodyFontSize>()
      ?.bodyFontSize;

  @override
  bool updateShouldNotify(AppBodyFontSize oldWidget) =>
      oldWidget.bodyFontSize != bodyFontSize;
}

/// 正文文本域：正文像素字号由宿主精确指定，树内复位文字缩放，
/// 避免「非正文字体大小」对正文二次放大。
class AppBodyTextScale extends StatelessWidget {
  const AppBodyTextScale({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
    child: child,
  );
}
