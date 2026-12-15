import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'desktop_destinations.dart';
import 'desktop_navigation_controller.dart';

/// 从当前功能域打开它的二级视图。
class DesktopDestinationMenu extends ConsumerWidget {
  const DesktopDestinationMenu({
    super.key,
    required this.parentRoute,
    required this.tooltip,
  });

  final String parentRoute;
  final String tooltip;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<String>(
    tooltip: tooltip,
    icon: const LucideIcon('layout-grid', size: 18),
    onSelected: (route) {
      ref.read(desktopNavigationSectionProvider.notifier).select(route);
      context.go(route);
    },
    itemBuilder: (_) => <PopupMenuEntry<String>>[
      for (final destination in DesktopDestinations.childrenOf(parentRoute))
        PopupMenuItem<String>(
          value: destination.route,
          child: Row(
            children: <Widget>[
              LucideIcon(destination.icon, size: 16),
              const SizedBox(width: 10),
              Text(destination.label),
            ],
          ),
        ),
    ],
  );
}
