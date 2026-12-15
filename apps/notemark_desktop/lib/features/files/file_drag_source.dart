import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nativeapi/nativeapi.dart' show DragOperation;
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show DragOutArea;

final localFileNativeDragEnabledProvider = Provider<bool>((ref) => true);

/// 提供磁盘路径的原生拖出源；拖入由桌面工作区的 [NotemarkFileDropTarget] 接收。
class FileDragSource extends ConsumerWidget {
  const FileDragSource({super.key, required this.path, required this.child});
  final String path;
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(localFileNativeDragEnabledProvider)) return child;
    // 文件不存在时给空列表：拖出源没有数据，按住拖动不会启动原生拖拽。
    final bool exists =
        FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
    return DragOutArea(
      filePaths: exists ? <String>[path] : const <String>[],
      text: exists ? path : null,
      // 拖到资源管理器/其它应用时按复制处理，原文件留在原处。
      operation: DragOperation.copy,
      child: child,
    );
  }
}
