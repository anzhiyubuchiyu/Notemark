import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'app_theme_transition.dart';
import 'cursor_hider.dart';

/// 应用根的两层：拖拽悬停隔离在外，主题过渡在内。
///
/// 拖拽隔离依赖 [NotemarkDragScope] 在拖动期间切换到「没有悬停反馈」的主题
/// 数据，它必须包住整个应用（含主题过渡的截图覆盖层），拖选正文划过任何元素时
/// 沿途悬停才不会亮起；[AppThemeTransition] 自带一层 [Theme] 承载过渡主题，
/// 会盖掉外层的主题数据，因此它内部同样按拖拽会话叠加一份抑制主题，两层保持
/// 一致。遮挡与抑制只影响悬停反馈，不改变按下时已经建立的手势链：拖选、拖放
/// 与滚动条拖动照常进行。
class NotemarkRootScope extends StatelessWidget {
  const NotemarkRootScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => NotemarkDragScope(
    child: NotemarkCursorHideLayer(
      controller: NotemarkCursorHider.instance,
      child: AppThemeTransition(theme: Theme.of(context), child: child),
    ),
  );
}