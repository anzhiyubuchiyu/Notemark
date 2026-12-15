/// 内联颜色与 HTML/CSS 色值之间的转换。
abstract final class InlineColorCodec {
  static String encode(int argb) {
    final String rgb = (argb & 0xffffff).toRadixString(16).padLeft(6, '0');
    final int alpha = (argb >> 24) & 0xff;
    return alpha == 255
        ? '#$rgb'
        : '#$rgb${alpha.toRadixString(16).padLeft(2, '0')}';
  }

  static int? decode(String? value) {
    if (value == null) return null;
    final String color = value.trim().toLowerCase();
    if (color.startsWith('#')) {
      String hex = color.substring(1);
      if (hex.length == 3 || hex.length == 4) {
        hex = hex.split('').map((String digit) => '$digit$digit').join();
      }
      if (hex.length != 6 && hex.length != 8) return null;
      final int? parsed = int.tryParse(hex, radix: 16);
      if (parsed == null) return null;
      return hex.length == 6
          ? 0xff000000 | parsed
          : ((parsed & 0xff) << 24) | (parsed >> 8);
    }
    final RegExpMatch? rgb = RegExp(
      r'^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([\d.]+))?\s*\)$',
    ).firstMatch(color);
    if (rgb == null) return null;
    final int red = int.parse(rgb.group(1)!).clamp(0, 255);
    final int green = int.parse(rgb.group(2)!).clamp(0, 255);
    final int blue = int.parse(rgb.group(3)!).clamp(0, 255);
    final int alpha =
        ((double.tryParse(rgb.group(4) ?? '1') ?? 1).clamp(0.0, 1.0) * 255)
            .round();
    return (alpha << 24) | (red << 16) | (green << 8) | blue;
  }

  static int? fromStyle(String style, String property) => decode(
    RegExp(
      '(?:^|;)\\s*$property\\s*:\\s*([^;]+)',
      caseSensitive: false,
    ).firstMatch(style)?.group(1),
  );
}
