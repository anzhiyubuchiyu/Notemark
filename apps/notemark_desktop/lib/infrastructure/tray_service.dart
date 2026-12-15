import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart'
    show
        ContextMenuTrigger,
        Image,
        ListenerId,
        Menu,
        MenuEvent,
        MenuItem,
        MenuItemClickedEvent,
        MenuItemType,
        TrayIcon,
        TrayIconEvent,
        TrayIconRightClickedEvent;

import 'main_window.dart';

/// 系统托盘：常驻图标与「显示主窗口 / 退出」菜单。
///
/// 图标、菜单与事件都由 nativeapi 直接管理：托盘点击、右键与菜单项回调注册在
/// 对应的原生对象上。没有原生库（测试环境）时静默降级，应用照常可用。
class TrayService {
  TrayService({required this.dataRoot, this.onBeforeExit});

  final String dataRoot;

  /// 退出前回调，用于保存工作台会话并写入干净退出标记。
  final Future<bool> Function()? onBeforeExit;

  TrayIcon? _icon;
  Menu? _menu;
  MenuItem? _showItem;
  MenuItem? _exitItem;
  ListenerId? _iconListener;
  ListenerId? _showItemListener;
  ListenerId? _exitItemListener;

  bool get installed => _icon != null;

  /// 安装托盘；失败时静默降级（无托盘环境下应用仍可正常使用）。
  Future<void> install() async {
    if (_icon != null) return;
    try {
      final TrayIcon? icon = TrayIcon.create();
      if (icon == null) return;
      final String iconPath = await _ensureIconFile();
      final Image? image = Image.fromFile(iconPath);
      if (image != null) {
        icon.icon = image;
      }
      icon.setTooltip('Notemark');
      icon.setContextMenu(_buildMenu());
      // 菜单只挂上不自动弹出：右键由本服务自己打开，左键直接显示主窗口。
      icon.setContextMenuTrigger(ContextMenuTrigger.none);
      icon.setVisible(true);
      _iconListener = icon.addListener(_handleIconEvent);
      _icon = icon;
    } catch (_) {
      await dispose();
    }
  }

  Menu? _buildMenu() {
    final Menu? menu = Menu.create();
    if (menu == null) return null;
    final MenuItem? show = MenuItem.createWithLabelAndType(
      '显示主窗口',
      MenuItemType.normal,
    );
    final MenuItem? exit = MenuItem.createWithLabelAndType(
      '退出 Notemark',
      MenuItemType.normal,
    );
    _showItemListener = show?.addListener((MenuEvent event) {
      if (event is MenuItemClickedEvent) showWindow();
    });
    _exitItemListener = exit?.addListener((MenuEvent event) {
      if (event is MenuItemClickedEvent) unawaited(_quit());
    });
    if (show != null) menu.addItem(show);
    menu.addSeparator();
    if (exit != null) menu.addItem(exit);
    _menu = menu;
    _showItem = show;
    _exitItem = exit;
    return menu;
  }

  Future<void> dispose() async {
    final TrayIcon? icon = _icon;
    _icon = null;
    if (icon != null) {
      final ListenerId? listener = _iconListener;
      if (listener != null) icon.removeListener(listener);
      icon.setVisible(false);
      icon.dispose();
    }
    _iconListener = null;
    final MenuItem? show = _showItem;
    final ListenerId? showListener = _showItemListener;
    if (show != null && showListener != null) show.removeListener(showListener);
    final MenuItem? exit = _exitItem;
    final ListenerId? exitListener = _exitItemListener;
    if (exit != null && exitListener != null) exit.removeListener(exitListener);
    _showItem = null;
    _exitItem = null;
    _showItemListener = null;
    _exitItemListener = null;
    _menu?.dispose();
    _menu = null;
  }

  void _handleIconEvent(TrayIconEvent event) {
    if (event is TrayIconRightClickedEvent) {
      _icon?.openContextMenu();
      return;
    }
    showWindow();
  }

  Future<String> _ensureIconFile() async {
    final File file = File('$dataRoot/tray_icon.ico');
    if (file.existsSync() && file.lengthSync() > 0) {
      return file.path;
    }
    final ByteData data = await rootBundle.load('assets/tray_icon.ico');
    await file.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return file.path;
  }

  void showWindow() {
    MainWindow.instance.show();
    MainWindow.instance.focus();
  }

  Future<void> _quit() async {
    showWindow();
    if (await onBeforeExit?.call() == false) {
      return;
    }
    // 关闭请求会再经过窗口订阅者：这里已经确认过退出，直接结束进程，
    // 避免「关闭到托盘」的设置把退出拦回去。
    MainWindow.instance.quit();
  }
}
