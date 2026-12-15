import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

class EditorLinkRange {
  const EditorLinkRange({
    required this.blockIndex,
    required this.start,
    required this.end,
    required this.url,
  });
  final int blockIndex;
  final int start;
  final int end;
  final String url;
}

/// 光标悬停时显示链接地址及原位操作；不会夺走正文焦点。
class LinkHoverRegion extends StatefulWidget {
  const LinkHoverRegion({
    super.key,
    required this.child,
    required this.resolve,
    required this.onOpen,
    required this.onEdit,
    required this.onRemove,
    this.readOnly = false,
    this.onHoverChanged,
  });
  final Widget child;
  final EditorLinkRange? Function(Offset globalPosition) resolve;
  final ValueChanged<EditorLinkRange> onOpen;
  final ValueChanged<EditorLinkRange> onEdit;
  final ValueChanged<EditorLinkRange> onRemove;
  final bool readOnly;

  /// 指针进入/离开一条链接时回调；编辑器用它给链接加一层悬停底色。
  final ValueChanged<EditorLinkRange?>? onHoverChanged;
  @override
  State<LinkHoverRegion> createState() => _LinkHoverRegionState();
}

class _LinkHoverRegionState extends State<LinkHoverRegion> {
  OverlayEntry? _entry;
  Timer? _closeTimer;
  EditorLinkRange? _link;

  void _closeLater() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 220), _close);
  }

  void _close() {
    _closeTimer?.cancel();
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
    if (_link != null) {
      _link = null;
      widget.onHoverChanged?.call(null);
    }
  }

  void _show(PointerHoverEvent event) {
    final EditorLinkRange? link = widget.resolve(event.position);
    if (link == null) {
      _closeLater();
      return;
    }
    _closeTimer?.cancel();
    if (_link?.url == link.url && _link?.start == link.start) return;
    _close();
    _link = link;
    widget.onHoverChanged?.call(link);
    final Size size = MediaQuery.sizeOf(context);
    final double width = (size.width - 24).clamp(120.0, 380.0);
    final Offset anchor = Offset(
      event.position.dx.clamp(
        8.0,
        (size.width - width - 8).clamp(8.0, size.width),
      ),
      event.position.dy + 18,
    );
    _entry = OverlayEntry(
      builder: (BuildContext context) => Positioned(
        left: anchor.dx,
        top: anchor.dy.clamp(8.0, (size.height - 92).clamp(8.0, size.height)),
        width: width,
        child: NotemarkHoverRegion(
          onEnter: (_) => _closeTimer?.cancel(),
          onExit: (_) => _closeLater(),
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(6),
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    link.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    children: <Widget>[
                      TextButton(
                        onPressed: () {
                          _close();
                          widget.onOpen(link);
                        },
                        child: const Text('打开链接'),
                      ),
                      TextButton(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: link.url));
                          _close();
                        },
                        child: const Text('复制'),
                      ),
                      if (!widget.readOnly)
                        TextButton(
                          onPressed: () {
                            _close();
                            widget.onEdit(link);
                          },
                          child: const Text('编辑'),
                        ),
                      if (!widget.readOnly)
                        TextButton(
                          onPressed: () {
                            _close();
                            widget.onRemove(link);
                          },
                          child: const Text('移除'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(_entry!);
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotemarkHoverRegion(
    onHover: _show,
    onExit: (_) => _closeLater(),
    child: widget.child,
  );
}
