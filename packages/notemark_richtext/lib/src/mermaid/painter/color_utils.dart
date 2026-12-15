import 'package:material_ui/material_ui.dart' show Color;

/// 解析 Mermaid 颜色：`#f9f`、`#ff99ff`、`rgb(255,0,0)` 与常用颜色名。
Color? parseMermaidColor(String? raw) {
  if (raw == null) {
    return null;
  }
  final String value = raw.trim().toLowerCase();
  if (value.isEmpty) {
    return null;
  }
  if (value.startsWith('#')) {
    final String hex = value.substring(1);
    if (hex.length == 3) {
      final String expanded = hex.split('').map((String c) => '$c$c').join();
      return Color(int.parse('ff$expanded', radix: 16));
    }
    if (hex.length == 6) {
      return Color(int.parse('ff$hex', radix: 16));
    }
    if (hex.length == 8) {
      return Color(int.parse(hex, radix: 16));
    }
    return null;
  }
  final RegExpMatch? rgb = RegExp(
    r'^rgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)$',
  ).firstMatch(value);
  if (rgb != null) {
    return Color.fromARGB(
      255,
      int.parse(rgb.group(1)!),
      int.parse(rgb.group(2)!),
      int.parse(rgb.group(3)!),
    );
  }
  return _namedColors[value];
}

const Map<String, Color> _namedColors = <String, Color>{
  'red': Color(0xFFE53935),
  'blue': Color(0xFF1E88E5),
  'green': Color(0xFF43A047),
  'yellow': Color(0xFFFDD835),
  'orange': Color(0xFFFB8C00),
  'purple': Color(0xFF8E24AA),
  'pink': Color(0xFFD81B60),
  'grey': Color(0xFF757575),
  'gray': Color(0xFF757575),
  'black': Color(0xFF000000),
  'white': Color(0xFFFFFFFF),
};
