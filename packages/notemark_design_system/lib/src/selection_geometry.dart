import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

/// 文字选区的统一几何口径。
///
/// 选区矩形的「高度」必须由一处决定，否则同一个界面里会出现几种观感：
///
/// - 只读文本（[RenderParagraph]）默认按 [ui.BoxHeightStyle.tight] 逐 run 取框，
///   同一行里的正文、行内代码、上标、粗体会各得到不同高度（实测同一行内
///   14 / 12.25 / 10.92 像素三种），看起来像一排参差的窄条；
/// - 输入框（[RenderEditable]）默认按 [ui.BoxHeightStyle.includeLineSpacingMiddle]
///   取框，首末行与中间行的高度又不同（实测 18.73 / 20.30 像素）。
///
/// 这里统一成一套：先按 [heightStyle] 取「行内最高 run」的框，再把落在同一
/// 视觉行上的框归并成一条整行矩形，并让相邻行严格上下相接（上一行底边等于
/// 下一行顶边）。于是同一行内任何字体元素都是同一个高度，行与行之间没有
/// 缝隙也没有重叠，只读视图与编辑器的选区观感完全一致。
///
/// 宽度方向取 [widthStyle]（tight）：选区只覆盖真正有字的那一段，短行右侧
/// 的空白不跟着变色。
abstract final class AppSelectionGeometry {
  /// 取框高度口径：行内所有 run 共用该行最高 run 的高度。
  static const ui.BoxHeightStyle heightStyle = ui.BoxHeightStyle.max;

  /// 取框宽度口径：每行按实际字宽收紧。
  static const ui.BoxWidthStyle widthStyle = ui.BoxWidthStyle.tight;

  /// 把同一行上的多个框归并成整行矩形。
  ///
  /// 输入必须是按 [heightStyle] / [widthStyle] 取到的框：同一视觉行的框顶边
  /// 相同，可以直接按顶边分组。返回的每条矩形都对齐到行盒，相邻行上下相接。
  ///
  /// 只做几何归一，不改变选区范围：调用方仍按原始字符区间取框。
  static List<Rect> lineRects(List<ui.TextBox> boxes) {
    if (boxes.isEmpty) {
      return const <Rect>[];
    }
    // 顶边相同即同一视觉行；双向文本会让同一行出现左右分离的两段，宽度上
    // 也要合成一条，否则行中间会留出没有底色的缺口。
    final List<({double top, double bottom, double left, double right})> rows =
        <({double top, double bottom, double left, double right})>[];
    for (final ui.TextBox box in boxes) {
      final Rect rect = box.toRect();
      if (!rect.isFinite || rect.isEmpty) {
        continue;
      }
      final int index = rows.indexWhere(
        (({double top, double bottom, double left, double right}) row) =>
            (row.top - rect.top).abs() < 0.5,
      );
      if (index < 0) {
        rows.add((
          top: rect.top,
          bottom: rect.bottom,
          left: rect.left,
          right: rect.right,
        ));
        continue;
      }
      final ({double top, double bottom, double left, double right}) row =
          rows[index];
      rows[index] = (
        top: math.min(row.top, rect.top),
        bottom: math.max(row.bottom, rect.bottom),
        left: math.min(row.left, rect.left),
        right: math.max(row.right, rect.right),
      );
    }
    rows.sort(
      (
        ({double top, double bottom, double left, double right}) a,
        ({double top, double bottom, double left, double right}) b,
      ) => a.top.compareTo(b.top),
    );
    final List<Rect> rects = <Rect>[];
    for (int index = 0; index < rows.length; index++) {
      final ({double top, double bottom, double left, double right}) row =
          rows[index];
      // 行盒底边接到下一行顶边：字形的 tight 底边只覆盖字形本身，行距那一段
      // 若不计入，相邻两行之间就会露出一道细缝。
      final double bottom = index + 1 < rows.length
          ? math.max(row.bottom, rows[index + 1].top)
          : row.bottom;
      final Rect rect = Rect.fromLTRB(row.left, row.top, row.right, bottom);
      if (rect.width <= 0 || rect.height <= 0) {
        continue;
      }
      rects.add(rect);
    }
    return rects;
  }

  /// 按字符区间取整行矩形：只读文本与编辑器共用这一个入口。
  ///
  /// [boxes] 由调用方用 [heightStyle] / [widthStyle] 取得，保证两侧口径一致。
  static List<Rect> rectsForSelection(List<ui.TextBox> boxes) =>
      lineRects(boxes);

  /// 单行行盒高度：没有字形可量（空块、占位）时用它表示「这一行在选区内」。
  ///
  /// 与 [heightStyle] 取到的行盒高度同源：`fontSize × height`。样式未声明
  /// 行高时按编辑器与只读视图共用的 1.45 倍正文行高取值。
  static double lineHeightOf(TextStyle style, TextScaler scaler) {
    final double fontSize = style.fontSize ?? 14;
    return scaler.scale(fontSize) * (style.height ?? 1.45);
  }
}
