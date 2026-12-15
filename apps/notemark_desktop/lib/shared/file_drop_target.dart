import 'package:flutter/widgets.dart';
import 'package:nativeapi_flutter/nativeapi_flutter.dart'
    show DropRegion, DropRegionDropDetails;
import 'package:notemark_design_system/notemark_design_system.dart';

/// 一次拖入里被放下的一个文件。
class NotemarkDroppedFile {
  const NotemarkDroppedFile(this.path);

  /// 磁盘上的绝对路径。
  final String path;
}

/// 拖入被放下的结果。
class NotemarkDropDetails {
  const NotemarkDropDetails({required this.files, this.text});

  final List<NotemarkDroppedFile> files;

  /// 随文件一起拖进来的纯文本；没有时为 null。
  final String? text;
}

/// 外部文件拖入的接收区。
///
/// 在原生 [DropRegion] 之上补一层可见性判断：桌面拖放由平台广播给窗口，隐藏
/// 但仍挂载的页面（后台标签、收起的列表面板）同样会参与命中，于是把文件拖进
/// 应用时会被某个看不见的页面接走。[NotemarkDropAcceptance] 声明当前这一支是否
/// 应当接收，不接受时这里根本不挂 [DropRegion]，窗口层面也就没有可落的目标。
class NotemarkFileDropTarget extends StatelessWidget {
  const NotemarkFileDropTarget({
    super.key,
    required this.child,
    this.onDragEntered,
    this.onDragExited,
    this.onDragDone,
    this.enabled = true,
  });

  final Widget child;
  final ValueChanged<Offset>? onDragEntered;
  final VoidCallback? onDragExited;
  final ValueChanged<NotemarkDropDetails>? onDragDone;

  /// 本区域自身是否接受拖放（例如只读文档）。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final bool accepted = NotemarkDropAcceptance.of(context);
    if (!enabled || !accepted) return child;
    return DropRegion(
      onDragEntered: onDragEntered,
      onDragExited: onDragExited,
      onDropped: (DropRegionDropDetails details) => onDragDone?.call(
        NotemarkDropDetails(
          files: <NotemarkDroppedFile>[
            for (final String path in details.filePaths)
              NotemarkDroppedFile(path),
          ],
          text: details.text,
        ),
      ),
      child: child,
    );
  }
}
