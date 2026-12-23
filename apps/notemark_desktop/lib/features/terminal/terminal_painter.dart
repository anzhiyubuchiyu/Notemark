part of 'terminal_view.dart';

/// 等宽字体的单元格尺寸。
class MonoMetrics {
  const MonoMetrics({required this.cellWidth, required this.rowHeight});

  final double cellWidth;
  final double rowHeight;

  factory MonoMetrics.measure(
    TextStyle style,
    double fontSize, [
    TextScaler textScaler = TextScaler.noScaling,
  ]) {
    double widthOf(String text) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      final double width = painter.width;
      painter.dispose();
      return width;
    }

    final double ascii = widthOf('M');
    final double wide = widthOf('中') / 2;
    final double cellWidth = (ascii > wide ? ascii : wide).clamp(4, 30);
    final double scaledFont = textScaler.scale(fontSize);
    return MonoMetrics(
      cellWidth: cellWidth,
      rowHeight: (scaledFont * 1.45).ceilToDouble(),
    );
  }
}

/// 终端配色：默认前景/背景、256 色表与主题里的「终端背景」槽位。
class TerminalPalette {
  const TerminalPalette({
    required this.defaultForeground,
    required this.defaultBackground,
    required this.colors,
  });

  final Color defaultForeground;
  final Color defaultBackground;
  final List<Color> colors;

  factory TerminalPalette.of(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final Color fallbackBackground = dark
        ? AppPalette.darkSunken
        : AppPalette.lightCanvas;
    final Color background =
        context.themeProfile?.color(
          theme.brightness,
          'terminal',
          fallbackBackground,
        ) ??
        fallbackBackground;
    final List<Color> palette = _build256(dark);
    return TerminalPalette(
      defaultForeground: dark ? AppPalette.darkInk : AppPalette.lightInk,
      defaultBackground: background,
      colors: palette,
    );
  }

  static List<Color> _build256(bool dark) {
    const List<int> darkBase = <int>[
      0xFF0C0C0C,
      0xFFC50F1F,
      0xFF13A10E,
      0xFFC19C00,
      0xFF0037DA,
      0xFF881798,
      0xFF3A96DD,
      0xFFCCCCCC,
      0xFF767676,
      0xFFE74856,
      0xFF16C60C,
      0xFFF9F1A5,
      0xFF3B78FF,
      0xFFB4009E,
      0xFF61D6D6,
      0xFFF2F2F2,
    ];
    const List<int> lightBase = <int>[
      0xFF17191D,
      0xFFA80000,
      0xFF0F7B0F,
      0xFF8A6D00,
      0xFF1D4ED8,
      0xFF7A0EA0,
      0xFF0E7490,
      0xFF5F6570,
      0xFF6E7681,
      0xFFC50F1F,
      0xFF13A10E,
      0xFFA16207,
      0xFF0037DA,
      0xFF881798,
      0xFF3A96DD,
      0xFF17191D,
    ];
    final List<Color> colors = <Color>[
      for (final int value in (dark ? darkBase : lightBase)) Color(value),
    ];
    for (final int value in <int>[0x00, 0x5F, 0x87, 0xAF, 0xD7, 0xFF]) {
      for (final int green in <int>[0x00, 0x5F, 0x87, 0xAF, 0xD7, 0xFF]) {
        for (final int blue in <int>[0x00, 0x5F, 0x87, 0xAF, 0xD7, 0xFF]) {
          colors.add(Color.fromARGB(255, value, green, blue));
        }
      }
    }
    for (int index = 0; index < 24; index += 1) {
      final int level = 8 + index * 10;
      colors.add(Color.fromARGB(255, level, level, level));
    }
    return colors;
  }

  Color resolve(int key, Color fallback) {
    if (TerminalColorKey.isPalette(key)) {
      final int index = TerminalColorKey.paletteIndex(key);
      if (index >= 0 && index < colors.length) {
        return colors[index];
      }
      return fallback;
    }
    if (TerminalColorKey.isRgb(key)) {
      return Color(0xFF000000 | TerminalColorKey.rgbValue(key));
    }
    return fallback;
  }

  TextStyle apply({
    required TextStyle base,
    required int foreground,
    required int background,
    required int attributes,
  }) {
    Color fg = resolve(foreground, defaultForeground);
    Color bg = resolve(background, defaultBackground);
    if (attributes & TerminalAttribute.inverse != 0) {
      final Color swapped = fg;
      fg = bg;
      bg = swapped;
    }
    if (attributes & TerminalAttribute.hidden != 0) {
      fg = bg;
    }
    if (attributes & TerminalAttribute.dim != 0) {
      fg = fg.withValues(alpha: 0.62);
    }
    return base.copyWith(
      color: fg,
      fontWeight: attributes & TerminalAttribute.bold != 0
          ? FontWeight.w600
          : FontWeight.w400,
      fontStyle: attributes & TerminalAttribute.italic != 0
          ? FontStyle.italic
          : FontStyle.normal,
      decoration: _decoration(attributes),
      decorationColor: fg,
    );
  }

  TextDecoration _decoration(int attributes) {
    final List<TextDecoration> parts = <TextDecoration>[
      if (attributes & TerminalAttribute.underline != 0)
        TextDecoration.underline,
      if (attributes & TerminalAttribute.strikethrough != 0)
        TextDecoration.lineThrough,
    ];
    if (parts.isEmpty) {
      return TextDecoration.none;
    }
    return TextDecoration.combine(parts);
  }
}

typedef _Cell = ({int row, int column});
typedef _Selection = ({_Cell start, _Cell end});

/// 字形布局按内容与样式复用，缩放或字体变化会创建新的缓存。
class _GlyphCache {
  _GlyphCache(this.style, this.scaler, this.palette)
    : metrics = MonoMetrics.measure(style, style.fontSize!, scaler);

  final TextStyle style;
  final TextScaler scaler;
  final TerminalPalette palette;
  final MonoMetrics metrics;
  final _entries = <(String, TextStyle), TextPainter>{};

  TextPainter _layout(String text, TextStyle style) {
    final key = (text, style);
    final cached = _entries[key];
    if (cached != null) return cached;
    if (_entries.length >= 1024) {
      _entries.remove(_entries.keys.first)!.dispose();
    }
    return _entries[key] = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
  }

  void dispose() {
    for (final painter in _entries.values) {
      painter.dispose();
    }
    _entries.clear();
  }

  void paint(Canvas canvas, String glyph, TextStyle style, Rect slot) {
    if (glyph == ' ' && style.decoration == TextDecoration.none) return;
    // 块元素（█、▀、▄、▌、▐ 等）按单元格几何直接铺满，不交给字体绘制。
    // 字体的大块字形通常带侧边距，逐字绘制会在相邻单元格之间留下细缝；
    // 原生终端会把它们画成连续色块。
    final int? rune = glyph.runes.length == 1 ? glyph.runes.first : null;
    final Color? color = style.color;
    if (rune != null &&
        color != null &&
        _paintBlockElement(canvas, rune, color, slot)) {
      return;
    }
    final painter = _layout(glyph, style);
    final double y = slot.top + (slot.height - painter.height) / 2;
    if (painter.width > slot.width + 0.01 ||
        style.fontStyle == FontStyle.italic) {
      canvas.save();
      canvas.clipRect(slot);
      canvas.translate(slot.left, y);
      if (painter.width > slot.width) {
        canvas.scale(slot.width / painter.width, 1);
      }
      painter.paint(canvas, Offset.zero);
      canvas.restore();
    } else {
      painter.paint(canvas, Offset(slot.center.dx - painter.width / 2, y));
    }
  }

  /// 绘制 Unicode 块元素。返回 false 表示该字形不是块元素，继续走字体渲染。
  bool _paintBlockElement(Canvas canvas, int rune, Color color, Rect slot) {
    // 关闭抗锯齿：相邻单元格的色块在分数像素边界上叠加时不会因半透明边缘
    // 叠出灰色细缝。
    final Paint paint = Paint()
      ..color = color
      ..isAntiAlias = false;
    Rect rect;
    switch (rune) {
      case 0x2588: // FULL BLOCK
        canvas.drawRect(slot, paint);
        return true;
      case 0x2580: // UPPER HALF BLOCK
        rect = Rect.fromLTWH(slot.left, slot.top, slot.width, slot.height / 2);
        break;
      case 0x2584: // LOWER HALF BLOCK
        rect = Rect.fromLTWH(
          slot.left,
          slot.top + slot.height / 2,
          slot.width,
          slot.height / 2,
        );
        break;
      case 0x258C: // LEFT HALF BLOCK
        rect = Rect.fromLTWH(slot.left, slot.top, slot.width / 2, slot.height);
        break;
      case 0x2590: // RIGHT HALF BLOCK
        rect = Rect.fromLTWH(
          slot.left + slot.width / 2,
          slot.top,
          slot.width / 2,
          slot.height,
        );
        break;
      case 0x2594: // UPPER ONE EIGHTH BLOCK
        rect = Rect.fromLTWH(slot.left, slot.top, slot.width, slot.height / 8);
        break;
      case 0x2595: // RIGHT ONE EIGHTH BLOCK
        rect = Rect.fromLTWH(
          slot.left + slot.width * 7 / 8,
          slot.top,
          slot.width / 8,
          slot.height,
        );
        break;
      case 0x2596: // QUADRANT LOWER LEFT
        _paintQuadrants(canvas, paint, slot, lowerLeft: true);
        return true;
      case 0x2597: // QUADRANT LOWER RIGHT
        _paintQuadrants(canvas, paint, slot, lowerRight: true);
        return true;
      case 0x2598: // QUADRANT UPPER LEFT
        _paintQuadrants(canvas, paint, slot, upperLeft: true);
        return true;
      case 0x2599: // QUADRANT UPPER LEFT AND LOWER LEFT AND LOWER RIGHT
        _paintQuadrants(
          canvas,
          paint,
          slot,
          upperLeft: true,
          lowerLeft: true,
          lowerRight: true,
        );
        return true;
      case 0x259A: // QUADRANT UPPER LEFT AND LOWER RIGHT
        _paintQuadrants(canvas, paint, slot, upperLeft: true, lowerRight: true);
        return true;
      case 0x259B: // QUADRANT UPPER LEFT AND UPPER RIGHT AND LOWER LEFT
        _paintQuadrants(
          canvas,
          paint,
          slot,
          upperLeft: true,
          upperRight: true,
          lowerLeft: true,
        );
        return true;
      case 0x259C: // QUADRANT UPPER LEFT AND UPPER RIGHT AND LOWER RIGHT
        _paintQuadrants(
          canvas,
          paint,
          slot,
          upperLeft: true,
          upperRight: true,
          lowerRight: true,
        );
        return true;
      case 0x259D: // QUADRANT UPPER RIGHT
        _paintQuadrants(canvas, paint, slot, upperRight: true);
        return true;
      case 0x259E: // QUADRANT UPPER RIGHT AND LOWER LEFT
        _paintQuadrants(canvas, paint, slot, upperRight: true, lowerLeft: true);
        return true;
      case 0x259F: // QUADRANT UPPER RIGHT AND LOWER LEFT AND LOWER RIGHT
        _paintQuadrants(
          canvas,
          paint,
          slot,
          upperRight: true,
          lowerLeft: true,
          lowerRight: true,
        );
        return true;
      default:
        if (rune >= 0x2581 && rune <= 0x2587) {
          // LOWER ONE EIGHTH ... SEVEN EIGHTHS BLOCK
          final double height = slot.height * (rune - 0x2580) / 8;
          rect = Rect.fromLTWH(
            slot.left,
            slot.top + slot.height - height,
            slot.width,
            height,
          );
        } else if (rune >= 0x2589 && rune <= 0x258F) {
          // LEFT SEVEN EIGHTHS ... ONE EIGHTH BLOCK
          final double width = slot.width * (0x2590 - rune) / 8;
          rect = Rect.fromLTWH(slot.left, slot.top, width, slot.height);
        } else {
          return false;
        }
    }
    canvas.drawRect(rect, paint);
    return true;
  }

  /// 象限块（U+2596–U+259F）按单元格四等分绘制，与相邻块元素共用边界。
  void _paintQuadrants(
    Canvas canvas,
    Paint paint,
    Rect slot, {
    bool upperLeft = false,
    bool upperRight = false,
    bool lowerLeft = false,
    bool lowerRight = false,
  }) {
    final double halfWidth = slot.width / 2;
    final double halfHeight = slot.height / 2;
    if (upperLeft) {
      canvas.drawRect(
        Rect.fromLTWH(slot.left, slot.top, halfWidth, halfHeight),
        paint,
      );
    }
    if (upperRight) {
      canvas.drawRect(
        Rect.fromLTWH(slot.left + halfWidth, slot.top, halfWidth, halfHeight),
        paint,
      );
    }
    if (lowerLeft) {
      canvas.drawRect(
        Rect.fromLTWH(slot.left, slot.top + halfHeight, halfWidth, halfHeight),
        paint,
      );
    }
    if (lowerRight) {
      canvas.drawRect(
        Rect.fromLTWH(
          slot.left + halfWidth,
          slot.top + halfHeight,
          halfWidth,
          halfHeight,
        ),
        paint,
      );
    }
  }
}

class _RowPainter extends CustomPainter {
  const _RowPainter(this.line, this.glyphs, this.hovered);
  final TerminalLine line;
  final _GlyphCache glyphs;
  final Uri? hovered;

  @override
  void paint(Canvas canvas, Size size) {
    final palette = glyphs.palette;
    final width = glyphs.metrics.cellWidth;
    // 单元格底色直接铺满整格；关闭抗锯齿，避免相邻色块在分数像素边界叠出细缝。
    final paint = Paint()..isAntiAlias = false;
    (int, int, int)? last;
    late TextStyle style;
    Color? background;
    for (int col = 0; col < line.columns && col * width < size.width;) {
      final cells = line.widthAt(col) == 2 ? 2 : 1;
      final fg = line.foregroundAt(col);
      final bg = line.backgroundAt(col);
      final link = line.linkAt(col);
      final attrs =
          line.attributesAt(col) |
          (link == null ? 0 : TerminalAttribute.underline);
      final key = (fg, bg, attrs);
      if (last != key) {
        last = key;
        style = palette.apply(
          base: glyphs.style,
          foreground: fg,
          background: bg,
          attributes: attrs,
        );
        background = attrs & TerminalAttribute.inverse != 0
            ? palette.resolve(fg, palette.defaultForeground)
            : TerminalColorKey.isDefault(bg)
            ? null
            : palette.resolve(bg, palette.defaultBackground);
      }
      final slot = Rect.fromLTWH(col * width, 0, cells * width, size.height);
      if (background != null) canvas.drawRect(slot, paint..color = background);
      if (link != null && hovered == link) {
        canvas.drawRect(
          slot,
          paint..color = palette.defaultForeground.withValues(alpha: 0.15),
        );
      }
      if (line.runeAt(col) != 0 || style.decoration != TextDecoration.none) {
        glyphs.paint(canvas, line.glyphAt(col), style, slot);
      }
      col += cells;
    }
  }

  @override
  bool shouldRepaint(_RowPainter old) =>
      glyphs != old.glyphs ||
      hovered != old.hovered ||
      !line.sameCells(old.line);
}

typedef _Anchor = ({_Cell cell, bool floating});

/// 组字文本、插入点与平台候选窗口共用同一个布局结果。
class _Preedit {
  _Preedit(this.anchor, this.caret, this.glyphs);
  final _Anchor anchor;
  final Rect caret;
  final List<(String, Rect, bool)> glyphs;

  factory _Preedit.layout(
    _Anchor anchor,
    TextEditingValue? value,
    Size size,
    MonoMetrics metrics,
    double scroll,
  ) {
    final w = metrics.cellWidth;
    final h = metrics.rowHeight;
    final top = anchor.cell.row * h - scroll;
    final floating =
        anchor.floating || top < -0.5 || top + h > size.height + 0.5;
    final x = floating
        ? 0.0
        : (anchor.cell.column * w).clamp(0.0, math.max(0.0, size.width - w));
    final y = floating ? math.max(0.0, size.height - h) : top;
    final glyphs = <(String, Rect, bool)>[];
    double caret = 0;
    if (value != null) {
      final range = value.composing;
      final selection = value.selection;
      final extent = selection.isValid
          ? selection.extentOffset.clamp(range.start, range.end)
          : range.end;
      int offset = range.start;
      double dx = 0;
      for (final cluster in range.textInside(value.text).characters) {
        final width = terminalRuneWidth(cluster.runes.first).clamp(1, 2) * w;
        final end = offset + cluster.length;
        glyphs.add((
          cluster,
          Rect.fromLTWH(dx, y, width, h),
          selection.isValid &&
              !selection.isCollapsed &&
              selection.start < end &&
              selection.end > offset,
        ));
        dx += width;
        offset = end;
        if (offset <= extent) caret = dx;
      }
    }
    // 靠近右边界时移动预览，确保正在编辑的字符和插入点都可见。
    final left = math.min(x.toDouble(), math.max(0.0, size.width - w) - caret);
    return _Preedit(
      (cell: anchor.cell, floating: floating),
      Rect.fromLTWH(left + caret, y, w, h),
      [
        for (final (text, rect, selected) in glyphs)
          (text, rect.shift(Offset(left, 0)), selected),
      ],
    );
  }
}

class _OverlayPainter extends CustomPainter {
  const _OverlayPainter({
    required this.cache,
    required this.selection,
    required this.scroll,
    required this.cursor,
    required this.ime,
    required this.style,
    required this.highlight,
  });

  final _GlyphCache cache;
  final _Selection? selection;
  final double scroll;
  final Rect? cursor;
  final _Preedit? ime;
  final TerminalCursorStyle style;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final w = cache.metrics.cellWidth;
    final h = cache.metrics.rowHeight;
    final paint = Paint();
    final range = selection;
    if (range != null) {
      paint.color = highlight.withValues(alpha: 0.24);
      for (
        int row = math.max(range.start.row, (scroll / h).floor());
        row <= range.end.row && row * h - scroll < size.height;
        row++
      ) {
        final left = row == range.start.row ? range.start.column * w : 0.0;
        final right = row == range.end.row
            ? (range.end.column + 1) * w
            : size.width;
        canvas.drawRect(
          Rect.fromLTWH(left, row * h - scroll, right - left, h),
          paint,
        );
      }
    }
    final fg = cache.palette.defaultForeground;
    final preview = ime;
    if (preview != null) {
      final caret = preview.caret;
      final base = cache.palette.defaultBackground;
      if (preview.anchor.floating) {
        canvas.drawRect(
          Rect.fromLTWH(0, caret.top, size.width, h),
          paint
            ..color = Color.alphaBlend(highlight.withValues(alpha: 0.12), base),
        );
      }
      final style = cache.style.copyWith(
        color: fg,
        decoration: TextDecoration.underline,
      );
      for (final (glyph, rect, selected) in preview.glyphs) {
        if (rect.right <= 0 || rect.left >= size.width) continue;
        canvas.drawRect(
          rect,
          paint
            ..color = selected
                ? Color.alphaBlend(highlight.withValues(alpha: 0.32), base)
                : base,
        );
        cache.paint(canvas, glyph, style, rect);
      }
      canvas.drawRect(
        Rect.fromLTWH(caret.left, caret.top, 1.6, h),
        paint..color = fg,
      );
    } else if (cursor case final rect?) {
      final shape = style.shape;
      paint.color = shape == TerminalCursorShape.block
          ? fg.withValues(alpha: 0.46)
          : fg;
      canvas.drawRect(switch (shape) {
        TerminalCursorShape.block => rect,
        TerminalCursorShape.bar => Rect.fromLTWH(rect.left, rect.top, 1.6, h),
        TerminalCursorShape.underline => Rect.fromLTWH(
          rect.left,
          rect.bottom - 2,
          rect.width,
          2,
        ),
      }, paint);
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) =>
      cache != old.cache ||
      selection != old.selection ||
      scroll != old.scroll ||
      cursor != old.cursor ||
      ime != old.ime ||
      style != old.style ||
      highlight != old.highlight;
}
