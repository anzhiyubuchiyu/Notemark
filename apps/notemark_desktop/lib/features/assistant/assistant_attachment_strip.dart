import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

/// 附件只占一行，追加时滚到最新一项，删除时保留阅读位置。
class AssistantAttachmentStrip extends StatefulWidget {
  const AssistantAttachmentStrip({
    super.key,
    required this.items,
    required this.directory,
    required this.onRemove,
  });

  final List<AssistantAttachmentReference> items;
  final String directory;
  final ValueChanged<String> onRemove;

  @override
  State<AssistantAttachmentStrip> createState() =>
      _AssistantAttachmentStripState();
}

class _AssistantAttachmentStripState extends State<AssistantAttachmentStrip> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _revealLast();
  }

  @override
  void didUpdateWidget(AssistantAttachmentStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items.length > oldWidget.items.length) _revealLast();
  }

  void _revealLast() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _moveTo(_scroll.position.maxScrollExtent);
    });
  }

  void _moveTo(double target) {
    final end = target.clamp(0.0, _scroll.position.maxScrollExtent);
    if ((end - _scroll.offset).abs() < 0.5) return;
    if (AppMotion.reduced(context)) {
      _scroll.jumpTo(end);
    } else {
      _scroll.animateTo(
        end,
        duration: AppDuration.normal,
        curve: AppDuration.easeStandard,
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 3, 2, 6),
      child: SizedBox(
        height: 50,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final overflow = widget.items.length * 200 - 8 > width;
            final available = width - (overflow ? 56 : 0);
            final perPage = math.max(1, (available / 176).floor());
            final extent = overflow ? available / perPage : 200.0;
            Widget arrow(bool forward) => SizedBox.square(
              dimension: 28,
              child: AnimatedBuilder(
                animation: _scroll,
                builder: (context, _) {
                  final offset = _scroll.hasClients ? _scroll.offset : 0.0;
                  final enabled = forward
                      ? offset + available < widget.items.length * extent - 0.5
                      : offset > 0.5;
                  return IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: forward ? '后一个附件' : '前一个附件',
                    icon: LucideIcon(
                      forward ? 'chevron-right' : 'chevron-left',
                      size: 16,
                    ),
                    onPressed: enabled
                        ? () => _moveTo(
                            _scroll.offset + (forward ? extent : -extent),
                          )
                        : null,
                  );
                },
              ),
            );
            return Row(
              children: [
                if (overflow) arrow(false) else const SizedBox.shrink(),
                Expanded(
                  child: ListView.builder(
                    primary: false,
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    itemExtent: extent,
                    itemCount: widget.items.length,
                    itemBuilder: (context, index) {
                      final item = widget.items[index];
                      return Padding(
                        key: ValueKey(item.id),
                        padding: overflow
                            ? const EdgeInsets.symmetric(horizontal: 4)
                            : const EdgeInsets.only(right: 8),
                        child: _AttachmentTile(
                          attachment: item,
                          file: File(
                            p.join(widget.directory, '${item.id}-${item.name}'),
                          ),
                          onRemove: () => widget.onRemove(item.id),
                        ),
                      );
                    },
                  ),
                ),
                if (overflow) arrow(true) else const SizedBox.shrink(),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile({
    required this.attachment,
    required this.file,
    required this.onRemove,
  });

  final AssistantAttachmentReference attachment;
  final File file;
  final VoidCallback onRemove;

  String get _size {
    final bytes = attachment.byteSize;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  void _preview(BuildContext context) {
    showNotemarkDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: SizedBox(
          width: 900,
          height: 680,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        attachment.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭预览',
                      icon: const LucideIcon('x', size: 16),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  maxScale: 6,
                  child: SizedBox.expand(
                    child: Image.file(
                      file,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) =>
                          const Center(child: Text('无法预览图片')),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final image = attachment.mimeType.startsWith('image/');
    final name = attachment.name;
    final type = p.extension(name).replaceFirst('.', '').toUpperCase();
    final label = image && name == 'pasted.png' ? '剪贴板图片' : name;
    return Material(
      color: context.surfaces.subtle,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: Tooltip(
              message: image ? '预览 $name' : name,
              child: InkWell(
                onTap: image ? () => _preview(context) : null,
                child: Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 36,
                        child: image
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  AppRadius.xs,
                                ),
                                child: Image(
                                  image: ResizeImage(
                                    FileImage(file),
                                    width: 128,
                                    height: 128,
                                    policy: ResizeImagePolicy.fit,
                                  ),
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) => const Center(
                                    child: LucideIcon('image-off', size: 18),
                                  ),
                                ),
                              )
                            : Center(
                                child: LucideIcon(
                                  'file-text',
                                  size: 20,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.2,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                [if (type.isNotEmpty) type, _size].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SizedBox.square(
            dimension: 28,
            child: IconButton(
              tooltip: '移除 $name',
              padding: EdgeInsets.zero,
              onPressed: onRemove,
              icon: LucideIcon('x', size: 14, color: colors.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
