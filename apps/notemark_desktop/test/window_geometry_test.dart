import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/window_geometry.dart';
import 'package:path/path.dart' as p;

void main() {
  test('窗口几何 JSON 往返与最小尺寸收敛', () {
    const WindowGeometry geometry = WindowGeometry(
      x: 120,
      y: 80,
      width: 1400,
      height: 900,
      maximized: true,
    );
    final WindowGeometry decoded = WindowGeometry.fromJson(
      jsonDecode(jsonEncode(geometry.toJson())) as Map<String, dynamic>,
    );
    expect(decoded.x, 120);
    expect(decoded.y, 80);
    expect(decoded.width, 1400);
    expect(decoded.maximized, isTrue);
    expect(decoded.isValid, isTrue);

    const WindowGeometry small = WindowGeometry(
      x: 0,
      y: 0,
      width: 300,
      height: 200,
    );
    expect(small.isValid, isFalse);
    final WindowGeometry normalized = small.normalized();
    expect(normalized.width, WindowGeometry.minWidth);
    expect(normalized.height, WindowGeometry.minHeight);
  });

  test('窗口几何按当前显示器校验可见性', () {
    const List<Rect> screens = <Rect>[
      Rect.fromLTWH(0, 0, 1707, 1019),
      // 主屏左侧的副屏：负坐标是合法可见位置。
      Rect.fromLTWH(-1920, 0, 1920, 1080),
    ];

    expect(
      const WindowGeometry(x: 120, y: 80, width: 1200, height: 800)
          .isVisibleOn(screens),
      isTrue,
    );
    expect(
      const WindowGeometry(x: -1500, y: 100, width: 1200, height: 800)
          .isVisibleOn(screens),
      isTrue,
    );
    // Windows 给隐藏窗口的停放坐标按 DPI 换算后会落在所有显示器之外，
    // 这种记录不能再被恢复。
    expect(
      const WindowGeometry(
        x: -21333.333333333332,
        y: -21333.333333333332,
        width: 960,
        height: 620,
      ).isVisibleOn(screens),
      isFalse,
    );
    expect(
      const WindowGeometry(x: 2500, y: 1200, width: 960, height: 620)
          .isVisibleOn(screens),
      isFalse,
    );
  });

  test('窗口几何读写与损坏文件回退', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_window_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上句柄释放偶有滞后。
      }
    });
    final File file = File(p.join(root.path, 'window-geometry.json'));
    final WindowGeometryStore store = WindowGeometryStore(file);

    expect(await store.load(), isNull);
    await store.save(
      const WindowGeometry(x: 10, y: 20, width: 1200, height: 800),
    );
    final WindowGeometry? loaded = await store.load();
    expect(loaded?.x, 10);
    expect(loaded?.y, 20);
    expect(loaded?.width, 1200);
    expect(loaded?.maximized, isFalse);

    // 按当前显示器校验：可见时正常返回，完全在屏幕外时丢弃。
    expect(
      (await store.load(
        screens: const <Rect>[Rect.fromLTWH(0, 0, 1707, 1019)],
      ))
          ?.x,
      10,
    );
    expect(
      await store.load(
        screens: const <Rect>[Rect.fromLTWH(3000, 3000, 800, 600)],
      ),
      isNull,
    );

    await file.writeAsString('不是 JSON');
    expect(await store.load(), isNull);
  });

  group('最大化/窗口化尺寸记忆', () {
    test('最大化期间触发的保存不应覆盖窗口化尺寸', () async {
      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_window_',
      );
      addTearDown(() {
        try {
          if (root.existsSync()) {
            root.deleteSync(recursive: true);
          }
        } on FileSystemException {
          // Windows 上句柄释放偶有滞后。
        }
      });
      final WindowGeometryStore store = WindowGeometryStore(
        File(p.join(root.path, 'window-geometry.json')),
      );

      // 窗口化尺寸（用户真实期望恢复的尺寸）。
      const WindowGeometry windowed = WindowGeometry(
        x: 100,
        y: 80,
        width: 1200,
        height: 800,
        maximized: false,
      );
      await store.save(windowed);

      // 进入最大化后，主窗口 bounds 是全屏尺寸（此处模拟 1920x1080 全屏）。
      // 最大化的 resize 事件会触发一次几何保存。
      await store.saveCurrent(
        x: 0,
        y: 0,
        width: 1920,
        height: 1080,
        maximized: true,
      );

      // 用户从最大化还原为窗口化。此时窗口会恢复到全屏前的尺寸
      // （1200x800），随后触发还原事件的保存。
      // 但某些平台上 unmaximize 事件可能早于尺寸恢复，或 resize 事件
      // 与 maximize 标志交错，导致保存的仍是全屏尺寸。
      //
      // 关键断言：最大化期间保存的几何不能把窗口化尺寸替换为全屏尺寸。
      final WindowGeometry? during = await store.load();
      expect(during!.maximized, isTrue);
      expect(
        during.width,
        windowed.width,
        reason: '最大化时不应把全屏尺寸写入窗口化尺寸字段',
      );
      expect(during.height, windowed.height);

      // 还原后的保存仍应保留原窗口化尺寸。
      await store.saveCurrent(
        x: 100,
        y: 80,
        width: 1200,
        height: 800,
        maximized: false,
      );
      final WindowGeometry? restored = await store.load();
      expect(restored!.maximized, isFalse);
      expect(restored.width, 1200);
      expect(restored.height, 800);
    });

    test('首次启动即最大化时退化为默认窗口化尺寸', () async {
      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_window_',
      );
      addTearDown(() {
        try {
          if (root.existsSync()) {
            root.deleteSync(recursive: true);
          }
        } on FileSystemException {
          // Windows 上句柄释放偶有滞后。
        }
      });
      final WindowGeometryStore store = WindowGeometryStore(
        File(p.join(root.path, 'window-geometry.json')),
      );

      await store.saveCurrent(
        x: 0,
        y: 0,
        width: 1920,
        height: 1080,
        maximized: true,
      );
      final WindowGeometry? loaded = await store.load();
      expect(loaded!.maximized, isTrue);
      expect(loaded.width, WindowGeometry.defaultWidth);
      expect(loaded.height, WindowGeometry.defaultHeight);
    });

    test('最大化保存不继承屏幕外的旧位置', () async {
      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_window_',
      );
      addTearDown(() {
        try {
          if (root.existsSync()) {
            root.deleteSync(recursive: true);
          }
        } on FileSystemException {
          // Windows 上句柄释放偶有滞后。
        }
      });
      final WindowGeometryStore store = WindowGeometryStore(
        File(p.join(root.path, 'window-geometry.json')),
      );
      const List<Rect> screens = <Rect>[Rect.fromLTWH(0, 0, 1707, 1019)];

      await store.save(
        const WindowGeometry(
          x: -21333.333333333332,
          y: -21333.333333333332,
          width: 960,
          height: 620,
        ),
      );
      await store.saveCurrent(
        x: 0,
        y: 0,
        width: 1707,
        height: 1019,
        maximized: true,
        screens: screens,
      );

      final WindowGeometry? loaded = await store.load(screens: screens);
      expect(loaded, isNotNull);
      expect(loaded!.maximized, isTrue);
      expect(loaded.x, 0);
      expect(loaded.y, 0);
      expect(loaded.isVisibleOn(screens), isTrue);
    });
  });
}
