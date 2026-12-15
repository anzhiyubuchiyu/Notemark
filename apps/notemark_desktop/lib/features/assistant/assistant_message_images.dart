import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_disclosure.dart';

/// 工具图片的内联摘要。折叠时不挂载缩略图，也不解码图片。
class AssistantImageSummary extends StatefulWidget {
  const AssistantImageSummary({
    super.key,
    required this.images,
    this.initiallyExpanded = false,
    this.onExpansionChanged,
    this.detailsBuilder,
    this.style,
  });

  final List<AssistantImage> images;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;
  final WidgetBuilder? detailsBuilder;
  final TextStyle? style;

  @override
  State<AssistantImageSummary> createState() => _AssistantImageSummaryState();
}

class _AssistantImageSummaryState extends State<AssistantImageSummary> {
  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    setState(() => _expanded = !_expanded);
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.images.length;
    if (count == 0) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = '已查看 $count 张图像';
    final style =
        widget.style ?? theme.textTheme.bodyMedium ?? const TextStyle();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectionContainer.disabled(
          child: Semantics(
            expanded: _expanded,
            button: true,
            child: NotemarkInteractive(
              onTap: _toggle,
              builder: (context, state) {
                final color = Color.lerp(
                  scheme.onSurfaceVariant,
                  scheme.onSurface,
                  _expanded || state.focused ? 1 : state.hover,
                )!;
                return Container(
                  constraints: const BoxConstraints(
                    minHeight: AppControlHeight.regular,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(
                      alpha: 0.055 * state.press,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    border: state.focused
                        ? Border.all(
                            color: scheme.primary,
                            strokeAlign: BorderSide.strokeAlignOutside,
                          )
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LucideIcon('image', size: 15, color: color),
                      const SizedBox(width: AppSpacing.xs + 2),
                      Flexible(
                        child: NotemarkFadeSwitcher(
                          duration: AppDuration.fast,
                          child: Text(
                            label,
                            key: ValueKey(count),
                            style: style.copyWith(color: color),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      NotemarkChevron(
                        expanded: _expanded,
                        size: 14,
                        color: color,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        AssistantDisclosure(
          expanded: _expanded,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectionContainer.disabled(
                child: AssistantMessageImages(
                  images: widget.images,
                  thumbWidth: count == 1 ? 248 : 148,
                  thumbHeight: count == 1 ? 158 : 104,
                  borderRadius: AppRadius.lg,
                  padding: const EdgeInsets.only(
                    top: AppSpacing.xs,
                    bottom: AppSpacing.sm,
                  ),
                  framed: true,
                ),
              ),
              if (widget.detailsBuilder != null)
                Builder(builder: widget.detailsBuilder!),
            ],
          ),
        ),
      ],
    );
  }
}

/// 消息内的图片预览：缩略图墙 + 点击放大。
///
/// 用户发送的图片、助手回复携带的图片与最近消息列表共用同一组件，
/// 缩略图尺寸、圆角与对齐由调用方决定；放大对话框固定提供「另存为」。
class AssistantMessageImages extends StatelessWidget {
  const AssistantMessageImages({
    super.key,
    required this.images,
    this.thumbWidth = 180,
    this.thumbHeight = 132,
    this.borderRadius = 8,
    this.framed = false,
    this.alignment = WrapAlignment.start,
    this.padding = const EdgeInsets.only(top: 8),
  });

  final List<AssistantImage> images;
  final double thumbWidth;
  final double thumbHeight;
  final double borderRadius;

  /// 工具输出带预览底色与悬停放大提示。
  final bool framed;
  final WrapAlignment alignment;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: alignment,
      children: <Widget>[
        for (final AssistantImage image in images)
          _AssistantImageThumb(
            image: image,
            width: thumbWidth,
            height: thumbHeight,
            borderRadius: borderRadius,
            framed: framed,
          ),
      ],
    ),
  );
}

/// 单张缩略图：点击打开可缩放的大图，并提供另存为。
///
/// base64 解码结果缓存在 State 里：列表重建或窗口拉伸导致的重新布局不会
/// 重新解码，也不会生成新的图片缓存键，从而避免图片闪烁与重复解码。仅在
/// 图片数据变化时重算。
class _AssistantImageThumb extends StatefulWidget {
  const _AssistantImageThumb({
    required this.image,
    required this.width,
    required this.height,
    required this.borderRadius,
    required this.framed,
  });

  final AssistantImage image;
  final bool framed;
  final double width;
  final double height;
  final double borderRadius;

  @override
  State<_AssistantImageThumb> createState() => _AssistantImageThumbState();
}

class _AssistantImageThumbState extends State<_AssistantImageThumb> {
  Uint8List? _bytes;

  /// 首帧先不解码：base64 解码与图片上屏会和正文抢同一帧，进入会话时先闪一层
  /// 图片、正文随后才出来。解码放到首帧之后，顺序变成「正文 → 图片」。
  bool _decoded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _decode();
        _decoded = true;
      });
    });
  }

  @override
  void didUpdateWidget(covariant _AssistantImageThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_decoded && oldWidget.image.dataBase64 != widget.image.dataBase64) {
      _decode();
    }
  }

  /// 只解码一次：复用同一份 [Uint8List] 实例，使 [Image.memory] 生成的缓存键
  /// 保持稳定，列表重建与窗口拉伸都不会重新解码。数据变化时才重算。
  void _decode() {
    try {
      _bytes = base64Decode(widget.image.dataBase64);
    } on FormatException {
      _bytes = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final Uint8List? bytes = _bytes;
    final width = widget.width;
    final height = widget.height;
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(widget.borderRadius);
    final name = widget.image.name;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final Widget content;
    if (!_decoded) {
      content = const SizedBox.expand();
    } else if (bytes == null || bytes.isEmpty) {
      content = const Center(child: Text('图片数据无效'));
    } else {
      content = Image(
        image: ResizeImage(
          MemoryImage(bytes),
          width: (width * ratio).round(),
          height: (height * ratio).round(),
          policy: ResizeImagePolicy.fit,
        ),
        fit: BoxFit.contain,
        semanticLabel: name,
        errorBuilder: (_, _, _) => const Center(child: Text('图片无法显示')),
      );
    }
    final preview = ClipRRect(
      borderRadius: radius,
      child: SizedBox(width: width, height: height, child: content),
    );
    final enabled = bytes != null && bytes.isNotEmpty;
    return Tooltip(
      message: name.isEmpty ? '放大图片' : name,
      child: !widget.framed
          ? InkWell(
              onTap: enabled ? () => _openViewer(context) : null,
              borderRadius: radius,
              child: preview,
            )
          : NotemarkInteractive(
              enabled: enabled,
              cursor: SystemMouseCursors.zoomIn,
              onTap: () => _openViewer(context),
              builder: (context, state) {
                final hover = state.focused ? 1.0 : state.hover;
                return Transform.scale(
                  scale: 1 - state.press * 0.018,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.04),
                      borderRadius: radius,
                    ),
                    child: Stack(
                      children: [
                        preview,
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: radius,
                              border: Border.all(
                                color: state.focused
                                    ? scheme.primary
                                    : scheme.onSurface.withValues(
                                        alpha: 0.12 + hover * 0.18,
                                      ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: AppSpacing.sm,
                          bottom: AppSpacing.sm,
                          child: Opacity(
                            opacity: hover,
                            child: CircleAvatar(
                              radius: 13,
                              backgroundColor: scheme.surface.withValues(
                                alpha: 0.94,
                              ),
                              child: LucideIcon(
                                'zoom-in',
                                size: 14,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  void _openViewer(BuildContext context) {
    final Uint8List? bytes = _bytes;
    if (bytes == null) return;
    final image = widget.image;
    showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => Dialog(
        child: SizedBox(
          width: 900,
          height: 700,
          child: Column(
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        image.name.isEmpty ? '图片' : image.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '另存为',
                    onPressed: () async {
                      final FileSaveLocation? location = await getSaveLocation(
                        suggestedName: image.name.isEmpty
                            ? 'image.png'
                            : image.name,
                      );
                      if (location == null) return;
                      await XFile.fromData(
                        bytes,
                        mimeType: image.mimeType,
                        name: image.name,
                      ).saveTo(location.path);
                    },
                    icon: const LucideIcon('download'),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const LucideIcon('x'),
                  ),
                ],
              ),
              Expanded(
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5,
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Text('图片无法显示'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
