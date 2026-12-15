import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect;

/// 主窗口几何：位置、尺寸与最大化状态。
class WindowGeometry {
  const WindowGeometry({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.maximized = false,
  });

  final double x;
  final double y;
  final double width;
  final double height;
  final bool maximized;

  static const double minWidth = 960;
  static const double minHeight = 620;
  static const double defaultWidth = 1320;
  static const double defaultHeight = 860;

  bool get isValid =>
      x.isFinite &&
      y.isFinite &&
      width.isFinite &&
      height.isFinite &&
      width >= minWidth &&
      height >= minHeight;

  /// 窗口是否与任一块屏幕可视区域相交到足以操作的程度。
  ///
  /// 位置合法不代表看得到：Windows 会把隐藏窗口停到屏幕外
  /// （典型是 `(-32000, -32000)`，按 DPI 换算后仍远离所有显示器），
  /// 这种坐标一旦落盘，下次启动就会把窗口恢复到屏幕外，看起来像应用
  /// 没有显示页面。恢复前必须按当前显示器布局校验，完全落在屏幕外就
  /// 丢弃并让窗口重新居中。
  bool isVisibleOn(Iterable<Rect> screens, {double minVisibleEdge = 48}) {
    if (!isValid) return false;
    final Rect window = Rect.fromLTWH(x, y, width, height);
    for (final Rect screen in screens) {
      final Rect intersection = window.intersect(screen);
      if (intersection.width >= minVisibleEdge &&
          intersection.height >= minVisibleEdge) {
        return true;
      }
    }
    return false;
  }

  /// 低于最小尺寸时收敛到下限。
  WindowGeometry normalized() => WindowGeometry(
    x: x,
    y: y,
    width: width < minWidth ? minWidth : width,
    height: height < minHeight ? minHeight : height,
    maximized: maximized,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    'maximized': maximized,
  };

  factory WindowGeometry.fromJson(Map<String, dynamic> json) => WindowGeometry(
    x: (json['x'] as num?)?.toDouble() ?? 0,
    y: (json['y'] as num?)?.toDouble() ?? 0,
    width: (json['width'] as num?)?.toDouble() ?? defaultWidth,
    height: (json['height'] as num?)?.toDouble() ?? defaultHeight,
    maximized: json['maximized'] == true,
  );
}

/// 窗口几何持久化：写入数据根下的 `window-geometry.json`。
class WindowGeometryStore {
  WindowGeometryStore(this.file);

  final File file;

  /// 读取已保存的窗口几何。
  ///
  /// [screens] 给出当前显示器可视区域时，位置完全落在屏幕外的记录会被
  /// 丢弃；调用方据此把窗口重新居中，而不是恢复到看不见的位置。
  Future<WindowGeometry?> load({Iterable<Rect>? screens}) async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final String raw = await file.readAsString();
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final WindowGeometry geometry = WindowGeometry.fromJson(decoded);
      final WindowGeometry candidate = geometry.isValid
          ? geometry
          : geometry.normalized();
      if (screens != null &&
          screens.isNotEmpty &&
          !candidate.isVisibleOn(screens)) {
        return null;
      }
      return candidate;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> save(WindowGeometry geometry) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(geometry.toJson()));
    } on FileSystemException {
      // 窗口几何写入失败不影响主流程。
    }
  }

  /// 按当前窗口状态保存几何。
  ///
  /// [x]/[y]/[width]/[height] 来自主窗口的 bounds。
  ///
  /// 最大化时窗口 bounds 是全屏尺寸，不是用户的窗口化尺寸；
  /// 若直接落盘，从最大化还原后会得到一个与屏幕等大的窗口。
  /// 因此最大化时沿用已保存的窗口化位置与尺寸，只更新 `maximized` 标志。
  Future<void> saveCurrent({
    required double x,
    required double y,
    required double width,
    required double height,
    required bool maximized,
    Iterable<Rect>? screens,
  }) async {
    final WindowGeometry? previous = await load(screens: screens);
    if (maximized) {
      // 最大化时不落盘全屏 bounds，沿用已保存的窗口化位置与尺寸；
      // 若此前从未保存过（首次启动即最大化），退化为默认尺寸，
      // 避免下次还原时得到一个与屏幕等大的窗口。
      await save(
        previous == null
            ? WindowGeometry(
                x: x,
                y: y,
                width: WindowGeometry.defaultWidth,
                height: WindowGeometry.defaultHeight,
                maximized: true,
              )
            : WindowGeometry(
                x: previous.x,
                y: previous.y,
                width: previous.width,
                height: previous.height,
                maximized: true,
              ),
      );
      return;
    }
    await save(
      WindowGeometry(
        x: x,
        y: y,
        width: width,
        height: height,
        maximized: false,
      ),
    );
  }
}
