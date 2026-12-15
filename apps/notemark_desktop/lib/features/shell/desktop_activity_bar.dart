import 'dart:convert';

import 'desktop_destinations.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';

/// 活动栏自定义顺序与二级面板展开状态的持久化键。
abstract final class DesktopActivityBarKeys {
  /// 用户自定义顺序（目的地 id 列表）。
  static const String order = 'desktopActivityBarOrder';

  /// 二级导航面板是否展开；收起时编辑区占满整行。
  static const String panelVisible = 'desktopNavigationPanelVisible';
}

/// 活动栏状态：目的地顺序与二级导航面板的展开状态。
class DesktopActivityBarState {
  const DesktopActivityBarState({
    required this.order,
    required this.panelVisible,
  });

  /// 用户自定义的顺序（目的地 id 列表）。
  final List<String> order;

  /// 二级导航面板是否展开。
  ///
  /// 一级图标始终只显示图标，文字说明走悬停提示；二级面板则可以被收起，
  /// 收起后编辑区向左占满，给内容让出宽度。
  final bool panelVisible;

  DesktopActivityBarState copyWith({List<String>? order, bool? panelVisible}) =>
      DesktopActivityBarState(
        order: order ?? this.order,
        panelVisible: panelVisible ?? this.panelVisible,
      );
}

/// 活动栏控制器：目的地顺序与二级面板展开状态。
class DesktopActivityBarController extends Notifier<DesktopActivityBarState> {
  @override
  DesktopActivityBarState build() {
    // 只在首次构建时读取持久化值；之后由内存状态持有，
    // 避免保存设置时触发重建而回退形态。
    final AppSettings? settings = ref.read(appSettingsProvider).value;
    final Map<String, dynamic> extra =
        settings?.extra ?? const <String, dynamic>{};
    final primary = DesktopDestinations.rail.map((item) => item.route).toSet();
    final order = <String>{
      ...decodeOrder(
        extra[DesktopActivityBarKeys.order],
      ).where(primary.contains),
      ...primary,
    }.toList();
    return DesktopActivityBarState(
      order: order,
      panelVisible: extra[DesktopActivityBarKeys.panelVisible] as bool? ?? true,
    );
  }

  /// 解析持久化的顺序字符串。
  static List<String> decodeOrder(Object? raw) {
    if (raw is! String || raw.isEmpty) return const <String>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return const <String>[];
      return decoded.whereType<String>().toList();
    } catch (_) {
      return const <String>[];
    }
  }

  /// 序列化顺序。
  static String encodeOrder(List<String> order) => jsonEncode(order);

  /// 切换二级导航面板的展开与收起。
  void togglePanel() => setPanelVisible(!state.panelVisible);

  /// 设置二级导航面板是否展开。
  void setPanelVisible(bool visible) {
    if (state.panelVisible == visible) return;
    state = state.copyWith(panelVisible: visible);
    _persist();
  }

  /// 把某个目的地移动到新的位置。
  void reorder(String id, int targetIndex) {
    final List<String> order = List<String>.of(state.order);
    final int current = order.indexOf(id);
    if (current < 0) {
      order.add(id);
    } else {
      order.removeAt(current);
    }
    final int target = targetIndex.clamp(0, order.length);
    order.insert(target, id);
    state = state.copyWith(order: order);
    _persist();
  }

  /// 按用户顺序排列目的地；未登记的条目保持定义顺序。
  List<DesktopDestination> ordered(List<DesktopDestination> entries) {
    if (state.order.isEmpty) return entries;
    final Map<String, DesktopDestination> byId = <String, DesktopDestination>{
      for (final DesktopDestination entry in entries) entry.id: entry,
    };
    final List<DesktopDestination> result = <DesktopDestination>[];
    for (final String id in state.order) {
      final DesktopDestination? entry = byId.remove(id);
      if (entry != null) result.add(entry);
    }
    result.addAll(byId.values);
    return result;
  }

  void _persist() {
    final AppSettings? settings = ref.read(appSettingsProvider).value;
    if (settings == null) return;
    ref
        .read(appSettingsProvider.notifier)
        .saveSettings(
          settings.copyWith(
            extra: <String, dynamic>{
              ...settings.extra,
              DesktopActivityBarKeys.order: encodeOrder(state.order),
              DesktopActivityBarKeys.panelVisible: state.panelVisible,
            },
          ),
        );
  }
}

final desktopActivityBarProvider =
    NotifierProvider<DesktopActivityBarController, DesktopActivityBarState>(
      DesktopActivityBarController.new,
    );
