import 'package:material_ui/material_ui.dart';

/// 响应式配置：随容器宽度调整字号与间距。
class ResponsiveConfig {
  const ResponsiveConfig({
    required this.fontSize,
    required this.smallFontSize,
    required this.nodePadding,
    required this.nodeGap,
    required this.layerGap,
  });

  factory ResponsiveConfig.forWidth(double width) {
    if (width < 480) {
      return const ResponsiveConfig(
        fontSize: 12,
        smallFontSize: 10,
        nodePadding: 10,
        nodeGap: 18,
        layerGap: 36,
      );
    }
    if (width < 840) {
      return const ResponsiveConfig(
        fontSize: 13,
        smallFontSize: 11,
        nodePadding: 12,
        nodeGap: 24,
        layerGap: 48,
      );
    }
    return const ResponsiveConfig(
      fontSize: 14,
      smallFontSize: 12,
      nodePadding: 14,
      nodeGap: 32,
      layerGap: 60,
    );
  }

  final double fontSize;
  final double smallFontSize;
  final double nodePadding;
  final double nodeGap;
  final double layerGap;
}

/// Mermaid 渲染主题：由编辑器主题派生。
class MermaidStyleConfig {
  const MermaidStyleConfig({
    required this.primary,
    required this.secondary,
    required this.tertiary,
    required this.surface,
    required this.surfaceAlt,
    required this.outline,
    required this.text,
    required this.muted,
    required this.background,
    required this.palette,
    required this.responsive,
    required this.dark,
  });

  factory MermaidStyleConfig.fromTheme(
    ThemeData theme, {
    double maxWidth = 800,
  }) {
    final ColorScheme scheme = theme.colorScheme;
    return MermaidStyleConfig(
      primary: scheme.primary,
      secondary: scheme.secondary,
      tertiary: scheme.tertiary,
      surface: scheme.surfaceContainerLow,
      surfaceAlt: scheme.surfaceContainerHighest,
      outline: scheme.outlineVariant,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      background: scheme.surface,
      palette: <Color>[
        scheme.primary,
        scheme.tertiary,
        scheme.secondary,
        const Color(0xFFF59E0B),
        const Color(0xFF10B981),
        const Color(0xFFEF4444),
        const Color(0xFF8B5CF6),
        const Color(0xFF06B6D4),
      ],
      responsive: ResponsiveConfig.forWidth(maxWidth),
      dark: theme.brightness == Brightness.dark,
    );
  }

  final Color primary;
  final Color secondary;
  final Color tertiary;
  final Color surface;
  final Color surfaceAlt;
  final Color outline;
  final Color text;
  final Color muted;
  final Color background;
  final List<Color> palette;
  final ResponsiveConfig responsive;
  final bool dark;

  TextStyle get titleStyle => TextStyle(
    fontSize: responsive.fontSize + 4,
    fontWeight: FontWeight.w700,
    color: text,
  );
  TextStyle get labelStyle =>
      TextStyle(fontSize: responsive.fontSize, color: text);
  TextStyle get smallStyle =>
      TextStyle(fontSize: responsive.smallFontSize, color: muted);

  Color paletteAt(int index) => palette[index % palette.length];
}
