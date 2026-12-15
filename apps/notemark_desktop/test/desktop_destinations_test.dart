import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/shell/desktop_destinations.dart';
import 'package:notemark_desktop/features/workbench/workbench_page_registry.dart';

void main() {
  test('固定入口由一个注册表提供，二级工具归属明确', () {
    final all = DesktopDestinations.all;
    for (final destination in all) {
      expect(
        LucideIcons.contains(destination.icon),
        isTrue,
        reason: destination.label,
      );
    }
    expect(all.map((item) => item.route).toSet(), hasLength(all.length));
    expect(DesktopDestinations.primary, hasLength(11));
    // 新建标签菜单只列需要临时开成标签的页面：活动栏一级入口、
    // 数据空间、设置与主题库都已有常驻入口，不在这里重复。
    expect(WorkbenchPageRegistry.newTabRoutes, <String>[
      AppRoutes.dashboard,
      AppRoutes.search,
      AppRoutes.recentNotes,
      AppRoutes.tagsManage,
      AppRoutes.links,
      AppRoutes.noteGraph,
      AppRoutes.attachments,
      AppRoutes.trash,
      AppRoutes.assistantMemoryGraph,
      AppRoutes.recentMessages,
      AppRoutes.dataTransfer,
    ]);
    for (final route in <String>[
      AppRoutes.noteGraph,
      AppRoutes.tagsManage,
      AppRoutes.recentNotes,
    ]) {
      expect(DesktopDestinations.sectionFor(route), AppRoutes.documents);
      expect(
        DesktopDestinations.primary.any((item) => item.route == route),
        isFalse,
      );
    }
    expect(
      DesktopDestinations.primary.any((item) => item.route == AppRoutes.notes),
      isTrue,
    );
    expect(DesktopDestinations.sectionFor(AppRoutes.notes), AppRoutes.notes);
    expect(
      DesktopDestinations.sectionFor(AppRoutes.document('note-1')),
      AppRoutes.documents,
    );
    expect(
      DesktopDestinations.sectionFor(AppRoutes.library),
      AppRoutes.settings,
    );
    expect(
      DesktopDestinations.sectionFor(AppRoutes.dataTransfer),
      AppRoutes.spaces,
    );
    final DesktopDestination terminal = DesktopDestinations.forPath(
      AppRoutes.terminal,
    )!;
    expect(terminal.label, '终端');
    expect(terminal.icon, 'terminal');
    expect(terminal.kind, WorkbenchTabKind.terminal);
    expect(terminal.matches('ssh'), isTrue);
    expect(
      DesktopDestinations.sectionFor(AppRoutes.terminal),
      AppRoutes.terminal,
    );
    expect(WorkbenchTabKind.fromPath('/terminal'), WorkbenchTabKind.terminal);
  });

  test('旧名称仍能找到收敛后的入口', () {
    expect(DesktopDestinations.forPath(AppRoutes.notes)!.matches('笔记'), isTrue);
    expect(
      DesktopDestinations.forPath(AppRoutes.documents)!.matches('知识库'),
      isTrue,
    );
    expect(
      DesktopDestinations.forPath(AppRoutes.recentNotes)!.matches('最近笔记'),
      isTrue,
    );
    expect(DesktopDestinations.forPath(AppRoutes.library)!.label, '主题库');
    expect(DesktopDestinations.forPath(AppRoutes.library)!.icon, 'palette');
  });
}
