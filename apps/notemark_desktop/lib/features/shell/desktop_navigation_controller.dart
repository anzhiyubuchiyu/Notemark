import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

/// 导航上下文记录左侧列表当前入口。
///
/// 内容标签（笔记、知识库文档、会话、终端、远程文件）激活时跟随到它所属的
/// 入口；用户从活动栏或枢纽路由浏览列表时保留手动选择的入口。二级视图与
/// 普通页面不影响这里的值。
class DesktopNavigationController extends Notifier<String> {
  @override
  String build() => AppRoutes.conversations;

  void select(String route) => state = route;
}

final desktopNavigationSectionProvider =
    NotifierProvider<DesktopNavigationController, String>(
      DesktopNavigationController.new,
    );
