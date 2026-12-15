import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

class RichTextColorSelection {
  const RichTextColorSelection(this.color);
  final int? color;
}

/// 预设色、HSV 光谱与 RGB/HEX 混色使用同一 ARGB 值。
class RichTextColorPickerDialog extends StatefulWidget {
  const RichTextColorPickerDialog({
    super.key,
    this.initialColor,
    this.background = false,
  });
  final int? initialColor;
  final bool background;

  @override
  State<RichTextColorPickerDialog> createState() =>
      _RichTextColorPickerDialogState();
}

class _RichTextColorPickerDialogState extends State<RichTextColorPickerDialog> {
  late HSVColor _hsv;
  late final TextEditingController _hex;
  late final List<TextEditingController> _rgb;
  String? _error;
  HSVColor? _pendingColor;
  int? _colorFrame;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(Color(widget.initialColor ?? 0xff529cca));
    _hex = TextEditingController();
    _rgb = List<TextEditingController>.generate(
      3,
      (_) => TextEditingController(),
    );
    _sync();
  }

  void _sync() {
    final int value = _hsv.toColor().toARGB32();
    final String hex = value
        .toRadixString(16)
        .padLeft(8, '0')
        .substring(2)
        .toUpperCase();
    if (_hex.text != hex) _hex.text = hex;
    for (int i = 0; i < 3; i++) {
      final String channel = ((value >> (16 - i * 8)) & 255).toString();
      if (_rgb[i].text != channel) _rgb[i].text = channel;
    }
  }

  void _set(HSVColor color) {
    _cancelColorFrame();
    if (_hsv == color && _error == null) return;
    setState(() {
      _hsv = color;
      _error = null;
      _sync();
    });
  }

  void _queueColor(HSVColor color) {
    _pendingColor = color;
    _colorFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _colorFrame = null;
      _flushColor();
    });
  }

  void _flushColor() {
    final HSVColor? color = _pendingColor;
    if (color != null) _set(color);
  }

  void _cancelColorFrame() {
    if (_colorFrame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_colorFrame!);
    }
    _colorFrame = null;
    _pendingColor = null;
  }

  @override
  void dispose() {
    _cancelColorFrame();
    _hex.dispose();
    for (final TextEditingController controller in _rgb) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.background ? '背景颜色' : '文字颜色'),
      content: SizedBox(
        width: 340,
        // 对话框内容是一整块滚动区：贴边一条拇指，右侧留出滚动条间距。
        child: NotemarkScrollbar(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: AppScrollbar.gap),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: <Widget>[
                    for (final int value in const <int>[
                      0xff000000,
                      0xff555555,
                      0xff999999,
                      0xffffffff,
                      0xffef5350,
                      0xffff9800,
                      0xffffc107,
                      0xff66bb6a,
                      0xff26a69a,
                      0xff42a5f5,
                      0xff5c6bc0,
                      0xffab47bc,
                      0xffec407a,
                      0xff8d6e63,
                    ])
                      Semantics(
                        label:
                            '#${value.toRadixString(16).substring(2).toUpperCase()}',
                        button: true,
                        child: InkWell(
                          onTap: () => _set(HSVColor.fromColor(Color(value))),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(value),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: theme.colorScheme.outlineVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                const Text('自定义颜色（混合）'),
                const SizedBox(height: 8),
                SizedBox(
                  height: 146,
                  child: LayoutBuilder(
                    builder:
                        (BuildContext context, BoxConstraints constraints) {
                          void pick(Offset position) => _queueColor(
                            (_pendingColor ?? _hsv)
                                .withSaturation(
                                  (position.dx / constraints.maxWidth).clamp(
                                    0.0,
                                    1.0,
                                  ),
                                )
                                .withValue(
                                  (1 - position.dy / constraints.maxHeight)
                                      .clamp(0.0, 1.0),
                                ),
                          );
                          return GestureDetector(
                            onPanDown: (DragDownDetails details) {
                              NotemarkDragSession.beginDrag();
                              pick(details.localPosition);
                            },
                            onPanUpdate: (DragUpdateDetails details) =>
                                pick(details.localPosition),
                            onPanEnd: (_) {
                              NotemarkDragSession.endDrag();
                              _flushColor();
                            },
                            onPanCancel: () {
                              NotemarkDragSession.endDrag();
                              _flushColor();
                            },
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: _SpectrumPainter(_hsv),
                                size: Size.infinite,
                              ),
                            ),
                          );
                        },
                  ),
                ),
                Slider(
                  value: _hsv.hue,
                  min: 0,
                  max: 360,
                  label: '色相 ${_hsv.hue.round()}',
                  onChangeStart: (_) => NotemarkDragSession.beginDrag(),
                  onChanged: (double value) =>
                      _queueColor((_pendingColor ?? _hsv).withHue(value)),
                  onChangeEnd: (_) {
                    NotemarkDragSession.endDrag();
                    _flushColor();
                  },
                ),
                Row(
                  children: <Widget>[
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: _hsv.toColor(),
                        border: Border.all(
                          color: theme.colorScheme.outlineVariant,
                        ),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _hex,
                        decoration: InputDecoration(
                          labelText: 'HEX',
                          prefixText: '#',
                          errorText: _error,
                        ),
                        onSubmitted: (String input) {
                          final String text = input.trim().replaceFirst(
                            '#',
                            '',
                          );
                          final int? parsed =
                              RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(text)
                              ? int.tryParse(text, radix: 16)
                              : null;
                          if (parsed == null) {
                            setState(() => _error = '请输入六位十六进制颜色');
                            return;
                          }
                          _set(HSVColor.fromColor(Color(0xff000000 | parsed)));
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    for (int i = 0; i < 3; i++)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(right: i < 2 ? 8 : 0),
                          child: TextField(
                            controller: _rgb[i],
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: const <String>['R', 'G', 'B'][i],
                            ),
                            onSubmitted: (_) {
                              final List<int?> values = _rgb
                                  .map(
                                    (TextEditingController controller) =>
                                        int.tryParse(controller.text),
                                  )
                                  .toList();
                              if (values.any(
                                (int? value) =>
                                    value == null || value < 0 || value > 255,
                              )) {
                                setState(() => _error = 'RGB 范围为 0–255');
                                return;
                              }
                              _set(
                                HSVColor.fromColor(
                                  Color.fromARGB(
                                    255,
                                    values[0]!,
                                    values[1]!,
                                    values[2]!,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () =>
              Navigator.pop(context, const RichTextColorSelection(null)),
          child: const Text('默认颜色'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(
            context,
            RichTextColorSelection(_hsv.toColor().toARGB32()),
          ),
          child: const Text('确定'),
        ),
      ],
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  const _SpectrumPainter(this.color);
  final HSVColor color;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()..color = HSVColor.fromAHSV(1, color.hue, 1, 1).toColor(),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          colors: <Color>[Colors.white, Colors.transparent],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Colors.transparent, Colors.black],
        ).createShader(rect),
    );
    final Offset point = Offset(
      color.saturation * size.width,
      (1 - color.value) * size.height,
    );
    canvas.drawCircle(
      point,
      5,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawCircle(
      point,
      5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_SpectrumPainter oldDelegate) =>
      oldDelegate.color != color;
}
