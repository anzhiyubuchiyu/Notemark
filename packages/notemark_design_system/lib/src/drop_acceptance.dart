import 'package:flutter/widgets.dart';

/// 外部文件拖放的接收域。
///
/// 桌面拖放由平台层把事件广播给所有已注册的目标，目标只能按坐标判断自己
/// 是否命中——被 [Offstage] 隐藏、但仍挂在树上的页面（隐藏的工作台标签、
/// 收起的列表面板）因此会照常“命中”并处理拖入的文件：用户在任意页面拖一个
/// 文件进来，都会被某个隐藏的笔记页当成附件导入。
///
/// 这个 InheritedWidget 让保留挂载的容器显式声明“当前这一支是否应当接收
/// 外部拖放”，叶子上的接收区只在这里允许时才向平台注册自己。
class NotemarkDropAcceptance extends InheritedWidget {
  const NotemarkDropAcceptance({
    super.key,
    required this.accepted,
    required super.child,
  });

  /// 当前子树是否应当接收外部文件拖放。
  final bool accepted;

  /// 读取最近的接收域；没有显式声明时视为可接收。
  static bool of(BuildContext context) {
    final NotemarkDropAcceptance? scope = context
        .dependOnInheritedWidgetOfExactType<NotemarkDropAcceptance>();
    return scope?.accepted ?? true;
  }

  @override
  bool updateShouldNotify(NotemarkDropAcceptance oldWidget) =>
      oldWidget.accepted != accepted;
}
