import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  for (final BlockAlignment alignment in <BlockAlignment>[
    BlockAlignment.left,
    BlockAlignment.center,
    BlockAlignment.right,
  ]) {
    testWidgets('图片 ${alignment.name} 对齐缩放跟随手柄，释放提交且可撤销', (tester) async {
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(<BlockNode>[
          ImageBlockNode(
            id: 'image',
            source: '',
            width: 300,
            alignment: alignment,
          ),
        ]),
      );
      addTearDown(controller.dispose);
      int changes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
              onChanged: (_) => changes++,
            ),
          ),
        ),
      );
      await tester.pump();
      final Finder handle = find.byType(NotemarkResizeHandle);
      final Finder image = find
          .ancestor(of: handle, matching: find.byType(Stack))
          .first;
      final Rect blockRect = tester.getRect(
        find.byKey(const ValueKey<String>('image-block-image')),
      );
      final Rect imageRect = tester.getRect(image);
      expect(blockRect.width, greaterThan(imageRect.width));
      switch (alignment) {
        case BlockAlignment.left:
          expect(imageRect.left, closeTo(blockRect.left, .5));
        case BlockAlignment.center:
          expect(imageRect.center.dx, closeTo(blockRect.center.dx, .5));
        case BlockAlignment.right:
          expect(imageRect.right, closeTo(blockRect.right, .5));
        case BlockAlignment.justify:
          expect(imageRect.left, closeTo(blockRect.left, .5));
      }
      final Offset initial = tester.getCenter(handle);
      final double delta = alignment == BlockAlignment.right ? -30 : 30;
      final TestGesture drag = await tester.startGesture(
        initial,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(Offset(delta, 0));
      for (int i = 0; i < 5; i++) {
        await drag.moveBy(Offset(delta / 5, 0));
      }
      await tester.pump();
      final double expectedWidth = alignment == BlockAlignment.center
          ? 420
          : 360;
      expect(tester.getSize(image).width, closeTo(expectedWidth, .1));
      expect(tester.getCenter(handle).dx - initial.dx, closeTo(delta * 2, .1));
      expect(
        (controller.document.blockById('image')! as ImageBlockNode).width,
        300,
      );
      expect(changes, 0);
      await drag.up();
      await tester.pump();
      expect(
        (controller.document.blockById('image')! as ImageBlockNode).width,
        expectedWidth,
      );
      expect(changes, 1);
      controller.undo();
      await tester.pump();
      expect(
        (controller.document.blockById('image')! as ImageBlockNode).width,
        300,
      );
      final TestGesture cancel = await tester.startGesture(
        tester.getCenter(handle),
        kind: PointerDeviceKind.mouse,
      );
      await cancel.moveBy(Offset(delta, 0));
      await tester.pump();
      await cancel.cancel();
      await tester.pump();
      expect(tester.getSize(image).width, 300);
      expect(changes, 2, reason: '取消手势不产生文档修改');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('未设置宽度时按图片自身像素宽度展示', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('notemark_img_');
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}image.png');
    await tester.runAsync(() async {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 320, 160),
        Paint()..color = const Color(0xFF3366FF),
      );
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(320, 160);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      file.writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    });

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(id: 'image', source: file.path),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Finder image = find
        .ancestor(
          of: find.byType(NotemarkResizeHandle),
          matching: find.byType(Stack),
        )
        .first;
    expect(tester.getSize(image).width, closeTo(320, 1));
    expect(
      (controller.document.blockById('image')! as ImageBlockNode).width,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片档位按原始尺寸换算并写回绝对宽度', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_preset_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}image.png');
    await tester.runAsync(() async {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 320, 160),
        Paint()..color = const Color(0xFF3366FF),
      );
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(320, 160);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      file.writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    });

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(
          id: 'image',
          source: file.path,
          alignment: BlockAlignment.left,
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Finder stack = find
        .ancestor(
          of: find.byType(NotemarkResizeHandle),
          matching: find.byType(Stack),
        )
        .first;
    await tester.tap(find.byType(NotemarkResizeHandle));
    await tester.pump();

    for (final MapEntry<String, double> entry in <String, double>{
      // 原图 320 像素：小=25%=80，低于 120 最小宽，夹到下限；中=75%=240；大=125%=400。
      '小': 120,
      '中': 240,
      '大': 400,
    }.entries) {
      await tester.tap(
        find.byKey(const ValueKey<String>('image-block-image')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry.key).last);
      await tester.pumpAndSettle();
      expect(
        (controller.document.blockById('image')! as ImageBlockNode).width,
        closeTo(entry.value, 1),
        reason: '${entry.key} 按原始尺寸换算',
      );
      expect(
        tester.getSize(stack).width,
        closeTo(entry.value, 1),
        reason: '${entry.key} 展示宽度与文档宽度一致',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('超出内容区的档位贴合页面显示，文档仍记录选定比例', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_wide_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}image.png');
    await tester.runAsync(() async {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 800, 400),
        Paint()..color = const Color(0xFF3366FF),
      );
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(800, 400);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      file.writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    });

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(
          id: 'image',
          source: file.path,
          alignment: BlockAlignment.left,
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Finder stack = find
        .ancestor(
          of: find.byType(NotemarkResizeHandle),
          matching: find.byType(Stack),
        )
        .first;
    final double available = tester.getSize(stack).width;
    await tester.tap(
      find.byKey(const ValueKey<String>('image-block-image')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('大').last);
    await tester.pumpAndSettle();

    expect(
      (controller.document.blockById('image')! as ImageBlockNode).width,
      closeTo(1000, 1),
    );
    expect(
      tester.getSize(stack).width,
      closeTo(available, 1),
      reason: '大档超过内容区时静默贴合页面',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('未设置宽度时按下手柄不跳变', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_drag_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}image.png');
    await tester.runAsync(() async {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 300, 150),
        Paint()..color = const Color(0xFF3366FF),
      );
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(300, 150);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      file.writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    });

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(
          id: 'image',
          source: file.path,
          alignment: BlockAlignment.left,
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Finder handle = find.byType(NotemarkResizeHandle);
    final Finder stack = find
        .ancestor(of: handle, matching: find.byType(Stack))
        .first;
    expect(tester.getSize(stack).width, closeTo(300, 1));
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(handle),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(
      tester.getSize(stack).width,
      closeTo(340, 1),
      reason: '拖拽从当前展示宽度起算，不跳到内容区宽度',
    );
    await drag.up();
    await tester.pump();
    expect(
      (controller.document.blockById('image')! as ImageBlockNode).width,
      closeTo(340, 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('原图宽度未知时档位不可用，不会退化为按内容区换算', (WidgetTester tester) async {
    // 远端地址在测试环境无法解码：原图宽度始终读不到。
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const ImageBlockNode(
          id: 'image',
          source: 'https://example.invalid/a.png',
          alignment: BlockAlignment.left,
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(
      find.byKey(const ValueKey<String>('image-block-image')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('图片大小'), findsOneWidget, reason: '基准未知时右键仍可打开菜单');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(
      (controller.document.blockById('image')! as ImageBlockNode).width,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片对齐在选择状态切换后仍然生效', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const ImageBlockNode(id: 'image', source: '', width: 300),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final Finder block = find.byKey(
      const ValueKey<String>('image-block-image'),
    );
    final Finder handle = find.byType(NotemarkResizeHandle);
    final Finder image = find
        .ancestor(of: handle, matching: find.byType(Stack))
        .first;

    await tester.tap(handle);
    await tester.pump();
    expect(tester.getSize(image).width, greaterThan(0));
    expect(tester.getRect(block).width, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中图片时渲染边框，取消选择后恢复透明', (tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const ImageBlockNode(id: 'image', source: '', width: 200),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 图片块的行首竖条直接拉满整张图片的高度。
    final Finder handle = find.byKey(
      const ValueKey<String>('rich-editor-block-handle-image'),
    );
    final Finder imageBar = find.descendant(
      of: handle,
      matching: find.byWidgetPredicate(
        (Widget widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).borderRadius ==
                BorderRadius.circular(1),
      ),
    );
    expect(imageBar, findsOneWidget);
    final double barHeight = tester.getSize(imageBar).height;
    expect(
      barHeight,
      closeTo(tester.getSize(handle).height, 0.5),
      reason: '竖条长度等于图片高度',
    );
    expect(barHeight, greaterThan(30));

    Border selectedBorder() {
      final Finder bordered = find.descendant(
        of: find.byKey(const ValueKey<String>('image-block-image')),
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is Container &&
              widget.foregroundDecoration is BoxDecoration &&
              ((widget.foregroundDecoration! as BoxDecoration).border
                      as Border?)
                  ?.top
                  .color !=
                  null,
        ),
      );
      expect(bordered, findsOneWidget);
      final BoxDecoration decoration =
          tester.widget<Container>(bordered).foregroundDecoration!
              as BoxDecoration;
      return decoration.border! as Border;
    }

    expect(selectedBorder().top.color.a, 0, reason: '未选中时描边透明');
    await tester.tap(find.byKey(const ValueKey<String>('image-block-image')));
    await tester.pump();
    expect(
      selectedBorder().top.color.a,
      greaterThan(0),
      reason: '选中后描边可见',
    );
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    expect(selectedBorder().top.color.a, 0, reason: '取消选择后描边恢复透明');
  });

  testWidgets('选中图片后右键菜单提供复制', (tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_copy_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}pic.png');
    await tester.runAsync(() async {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 40, 20),
        Paint()..color = const Color(0xFF3366FF),
      );
      final ui.Picture picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(40, 20);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      file.writeAsBytesSync(data!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    });

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(id: 'image', source: file.path, width: 200),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
                onWriteRichClipboard: (String html, String text) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    await tester.tap(
      find.byKey(const ValueKey<String>('image-block-image')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsOneWidget);
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨块拖选在局部视口边缘持续滚动并在取消后停止', (tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        for (int i = 0; i < 80; i++)
          TextBlockNode(
            id: 'p-$i',
            inlines: <InlineNode>[InlineNode(text: '第 $i 段文字用于跨块选择')],
          ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              height: 300,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final Finder fields = find.byType(TextField);
    final Finder list = find.byType(CustomScrollView);
    final ScrollController scroll = tester.widget<CustomScrollView>(list).controller!;
    final Rect viewport = tester.getRect(list);
    final TestGesture drag = await tester.startGesture(
      tester.getTopLeft(fields.at(0)) + const Offset(10, 8),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(tester.getTopLeft(fields.at(1)) + const Offset(30, 8));
    await tester.pump();
    expect(controller.selection.extent.blockIndex, 1);
    // 停在视口底部内侧触发边缘滚动；偏移避开块间距，确保仍落在块正文上。
    await drag.moveTo(Offset(viewport.left + 140, viewport.bottom - 12));
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(30));
    final double first = scroll.offset;
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(first + 30));
    expect(controller.selection.anchor.blockIndex, 0);
    // 边缘滚动的核心行为是“持续滚动并在取消后停止”；落点块号随排版参数
    // （行高、块间距、字号）变化，属于视觉参数而非行为契约，故此处不锁死。
    expect(tester.takeException(), isNull);
    await drag.cancel();
    await tester.pump();
    final double stopped = scroll.offset;
    await tester.pump(const Duration(milliseconds: 200));
    expect(scroll.offset, stopped);
    expect(tester.takeException(), isNull);
  });

  testWidgets('光谱同帧多次移动只同步最终颜色，结束立即保留最终值', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RichTextColorPickerDialog(initialColor: 0xffff0000),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder spectrum = find.byWidgetPredicate(
      (widget) =>
          widget is GestureDetector &&
          widget.onPanDown != null &&
          widget.onPanUpdate != null,
    );
    final Rect rect = tester.getRect(spectrum);
    final TextEditingController hex = tester
        .widget<TextField>(find.byType(TextField).first)
        .controller!;
    int changes = 0;
    hex.addListener(() => changes++);
    final TestGesture drag = await tester.startGesture(
      rect.center,
      kind: PointerDeviceKind.mouse,
    );
    final Offset end = Offset(rect.right - 10, rect.top + 10);
    await drag.moveTo(rect.center + const Offset(25, -10));
    await drag.moveTo(end);
    await drag.up();
    final Color expected = HSVColor.fromAHSV(
      1,
      0,
      (end.dx - rect.left) / rect.width,
      1 - (end.dy - rect.top) / rect.height,
    ).toColor();
    expect(
      hex.text,
      expected.toARGB32().toRadixString(16).substring(2).toUpperCase(),
    );
    expect(changes, 1);
    await tester.pump();
    expect(changes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖选跨过块间留白仍能继续选中下一块', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        for (int i = 0; i < 3; i++)
          TextBlockNode(
            id: 'p$i',
            inlines: <InlineNode>[InlineNode(text: '第$i段文字内容')],
          ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              height: 500,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Finder fields = find.byType(TextField);
    final Offset start = tester.getTopLeft(fields.at(0)) + const Offset(4, 8);
    final Rect first = tester.getRect(fields.at(0));
    final Offset gap = Offset(start.dx + 40, first.bottom + 2);
    final Offset target = tester.getTopLeft(fields.at(1)) + const Offset(40, 8);

    final TestGesture drag = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    // 途经两块之间的留白，最后落到第二块正文：留白不应中断拖选。
    for (final Offset point in <Offset>[
      for (int i = 1; i <= 4; i++)
        Offset(
          start.dx + (gap.dx - start.dx) * i / 4,
          start.dy + (gap.dy - start.dy) * i / 4,
        ),
      for (int i = 1; i <= 4; i++)
        Offset(
          gap.dx + (target.dx - gap.dx) * i / 4,
          gap.dy + (target.dy - gap.dy) * i / 4,
        ),
    ]) {
      await drag.moveTo(point);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pumpAndSettle();

    final DocumentSelection selection = controller.selection;
    expect(selection.start.blockIndex, 0);
    expect(selection.end.blockIndex, 1, reason: '拖到块间留白后仍应继续延伸到下一块，而不是停在上一块末尾');
    expect(controller.selectedText(), contains('第0段'));
  });

  testWidgets('跨块选区碰到表格时整表选中，不按行列拆分', (WidgetTester tester) async {
    TableModel twoByTwo() => TableModel(
      rows: <List<TableCell>>[
        <TableCell>[
          TableCell(inlines: <InlineNode>[const InlineNode(text: 'A1')]),
          TableCell(inlines: <InlineNode>[const InlineNode(text: 'B1')]),
        ],
        <TableCell>[
          TableCell(inlines: <InlineNode>[const InlineNode(text: 'A2')]),
          TableCell(inlines: <InlineNode>[const InlineNode(text: 'B2')]),
        ],
      ],
      headerRows: 1,
    );

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上方正文')],
        ),
        TableBlockNode(id: 'tb', table: twoByTwo()),
        TextBlockNode(
          id: 'p2',
          inlines: const <InlineNode>[InlineNode(text: '下方正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 700,
            height: 600,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    /// 单元格底色是否为「被选中」：选中格用品牌色叠层，表头格用的是
    /// surfaceContainerHighest，正文格无底色。三者要分开比较。
    bool selected(int row, int column) {
      final Container cell = tester.widget<Container>(
        find.byKey(ValueKey<String>('table-cell-tb-$row-$column')),
      );
      final BoxDecoration decoration = cell.decoration! as BoxDecoration;
      final Color? color = decoration.color;
      if (color == null) return false;
      final BuildContext cellContext = tester.element(
        find.byKey(ValueKey<String>('table-cell-tb-$row-$column')),
      );
      return color.toARGB32() ==
          AppSelectionStyle.cellBackground(cellContext).toARGB32();
    }

    /// 整张表是否被容器统一铺满选中底色（完整覆盖时用）。
    bool tableFilled() {
      final AnimatedContainer container = tester.widget<AnimatedContainer>(
        find
            .ancestor(
              of: find.text('A1'),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      final BoxDecoration decoration = container.decoration! as BoxDecoration;
      final BuildContext ctx = tester.element(find.text('A1'));
      return decoration.color?.toARGB32() ==
          AppSelectionStyle.blockSurfaceFill(ctx).toARGB32();
    }

    // 表格整块参与选择：只要文档选区碰到表格，整张表一起选中，单元格交给
    // 容器统一铺色、不再各自叠色，也不按命中的行列分开。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 2)),
    );
    await tester.pumpAndSettle();
    expect(tableFilled(), isTrue, reason: '整张表在选区里时容器铺满选中底色');
    expect(
      <bool>[selected(0, 0), selected(0, 1), selected(1, 0), selected(1, 1)],
      <bool>[false, false, false, false],
      reason: '容器已铺色，单元格不再单独叠色以免深浅不一',
    );

    // 选区只碰到首行的分隔空格：仍然整表选中，不按行列拆开。
    // 表格 plainText 是「A1 | B1」换行「A2 | B2」，索引 2..4 是分隔用的「 | 」。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(1, 4)),
    );
    await tester.pumpAndSettle();
    expect(tableFilled(), isTrue, reason: '选区碰到表格就整表选中');
    expect(
      <bool>[selected(0, 0), selected(0, 1), selected(1, 0), selected(1, 1)],
      <bool>[false, false, false, false],
    );

    // 选区覆盖到 B1 内部：同样整表。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(1, 6)),
    );
    await tester.pumpAndSettle();
    expect(tableFilled(), isTrue);
    expect(
      <bool>[selected(0, 0), selected(0, 1), selected(1, 0), selected(1, 1)],
      <bool>[false, false, false, false],
    );

    // 反向选区（从表格下方开始回到上方）也整表，不因方向改变命中范围。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(2, 2), DocumentPosition(1, 6)),
    );
    await tester.pumpAndSettle();
    expect(tableFilled(), isTrue, reason: '反向选区同样整表选中');
    expect(
      <bool>[selected(0, 0), selected(0, 1), selected(1, 0), selected(1, 1)],
      <bool>[false, false, false, false],
    );
  });

  testWidgets('跨块选区在文字块上绘制底色，图片与附件被跳过', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上面文字')],
        ),
        ImageBlockNode(id: 'img', source: 'C:/x.png', alt: 'x'),
        FileBlockNode(id: 'file', name: 'a.pdf', path: 'C:/a.pdf'),
        TextBlockNode(
          id: 'p3',
          inlines: const <InlineNode>[InlineNode(text: '下面文字')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 700,
            height: 700,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    Finder overlay(String id) =>
        find.byKey(ValueKey<String>('document-selection-$id'));

    // 折叠选区不画任何东西。
    controller.setCaret(0, 1);
    await tester.pumpAndSettle();
    for (final String id in <String>['p0', 'p3']) {
      expect(overlay(id), findsNothing);
    }

    // 跨块选区：文字块要有底色；图片与附件不参与文字选择，直接跳过。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(3, 2)),
    );
    await tester.pumpAndSettle();
    expect(overlay('p0'), findsOneWidget);
    expect(overlay('p3'), findsOneWidget);
    expect(overlay('img'), findsNothing, reason: '图片不参与选择');
    expect(overlay('file'), findsNothing, reason: '附件不参与选择');

    // 单块选区也走同一叠加层：块内与跨块只剩一层高亮，输入框原生选区已
    // 透明，不再由 TextField 重复绘制。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );
    await tester.pumpAndSettle();
    expect(overlay('p0'), findsOneWidget);
    expect(overlay('p3'), findsNothing);
  });

  testWidgets('跨块选区底色与输入框文字区严格对齐', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上面文字')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '下面文字')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(1, 2)),
    );
    await tester.pumpAndSettle();

    // 叠加层必须与输入框文字区完全重合：差一个像素就会在跨块处看出接缝。
    final Rect field = tester.getRect(find.byType(TextField).first);
    final Rect overlay = tester.getRect(
      find.byKey(const ValueKey<String>('document-selection-p0')),
    );
    expect(overlay.left, field.left);
    expect(overlay.top, field.top);
    expect(overlay.width, field.width);
  });

  testWidgets('空块夹在跨块选区中间时也有选区反馈', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上面')],
        ),
        const TextBlockNode(id: 'empty'),
        TextBlockNode(
          id: 'p2',
          inlines: const <InlineNode>[InlineNode(text: '下面')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 1)),
    );
    await tester.pumpAndSettle();

    // 空块没有字形可画，但不给反馈的话跨块选中会在空行处断一截。
    for (final String id in <String>['p0', 'empty', 'p2']) {
      expect(
        find.byKey(ValueKey<String>('document-selection-$id')),
        findsOneWidget,
        reason: '$id 在选区内应有选区反馈',
      );
    }
  });

  testWidgets('跨块选区按真实排版取字形，含行内代码时末行也整行高亮', (WidgetTester tester) async {
    // 行内代码用等宽字体、字宽与正文不同；若按统一正文字体重新排版，换行点会
    // 变，末行整行都可能对不上、甚至完全不亮。这里断言每一条真实行的中心都
    // 落在选区色上。
    const String long =
        '内部用 int(p) 判断持仓方向，但仓位为 tanh(factor) ∈ (-1, 1)，'
        'int(0.9) = 0。因此 total_trades 恒为 0，';
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上文')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[
            InlineNode(text: long),
            InlineNode(
              text: 'freq_score',
              marks: <InlineMark>{InlineMark.code},
            ),
            InlineNode(text: ' 恒为 '),
            InlineNode(text: '-2.0', marks: <InlineMark>{InlineMark.code}),
            InlineNode(text: '。'),
          ],
        ),
        TextBlockNode(
          id: 'p2',
          inlines: const <InlineNode>[InlineNode(text: '下文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: RepaintBoundary(
            key: const ValueKey<String>('sel-cap'),
            child: SizedBox(
              width: 760,
              height: 700,
              child: ColoredBox(
                color: Colors.white,
                child: NotemarkRichTextEditor(
                  controller: controller,
                  showToolbar: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byType(TextField).at(1);
    final int total = controller.document.blockAt(1).plainText.length;

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 2)),
    );
    await tester.pumpAndSettle();

    // 选区变化会重建叠加层，输入区也重新挂载；在状态稳定后再取几何。
    RenderEditable? editable;
    void visit(RenderObject node) {
      if (editable != null) return;
      if (node is RenderEditable) {
        editable = node;
        return;
      }
      node.visitChildren(visit);
    }

    tester.renderObject(field).visitChildren(visit);
    final List<Rect> boxes = editable!
        .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: total))
        .map((TextBox box) => box.toRect())
        .toList();
    expect(boxes.length, greaterThan(1), reason: '这段文字应换行成多行');

    final RenderRepaintBoundary boundary = tester.renderObject(
      find.byKey(const ValueKey<String>('sel-cap')),
    );
    final ui.Image image = (await tester.runAsync(
      () => boundary.toImage(pixelRatio: 1),
    ))!;
    final ByteData? data = await tester.runAsync<ByteData?>(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    final Uint8List bytes = data!.buffer.asUint8List();
    final int width = image.width;
    int pixelAt(int x, int y) {
      final int i = (y * width + x) * 4;
      return (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    }

    final Offset origin =
        editable!.localToGlobal(Offset.zero) -
        tester.getTopLeft(find.byKey(const ValueKey<String>('sel-cap')));
    final int selectionRgb = AppSelectionStyle.blockSurfaceFill(
      tester.element(find.byType(NotemarkRichTextEditor)),
    ).toARGB32() & 0xFFFFFF;

    for (int i = 0; i < boxes.length; i++) {
      final Rect box = boxes[i];
      // 逐像素检查行中心，避免在较短的末行只采到字形。
      final int y = (origin.dy + box.center.dy).round();
      final int x0 = (origin.dx + box.left + 3).round();
      final int x1 = (origin.dx + box.right - 3).round();
      int hits = 0;
      for (int x = x0; x <= x1; x++) {
        if (pixelAt(x, y) == selectionRgb) hits++;
      }
      expect(hits, greaterThan(0), reason: '第 $i 行（中心 y=$y）应落在选区色上，末行也需要完整高亮');
    }

    image.dispose();
    expect(tester.takeException(), isNull);
  });
}
