import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' show DisplayManager, Display;
import 'package:nativeapi_flutter/nativeapi_flutter.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:path/path.dart' as p;
import 'package:notemark_design_system/notemark_design_system.dart';

import 'app/app.dart';
import 'bootstrap/app_dependencies.dart';
import 'bootstrap/data_root_resolver.dart';
import 'features/documents/document_draft_store.dart';
import 'features/library/theme_library.dart';
import 'features/workbench/workbench_controller.dart';
import 'features/workbench/workbench_layout_template_store.dart';
import 'features/workbench/workbench_session_store.dart';
import 'infrastructure/custom_font_service.dart';
import 'infrastructure/data_directory_lock.dart';
import 'infrastructure/loopback_single_instance.dart';
import 'infrastructure/main_window.dart';
import 'infrastructure/notification_service.dart';
import 'infrastructure/tray_service.dart';
import 'infrastructure/window_geometry.dart';

DataDirectoryLock? _dataDirectoryLock;

/// debug 构建把框架异常完整追加到数据目录的日志文件。
///
/// 桌面端从快捷方式启动时没有终端可见，红色 ErrorWidget 只显示被截断的
/// 摘要；把完整异常与调用栈写入 `<数据根>/logs/flutter-errors.log`，
/// 便于事后定位。发布构建保持默认处理，不额外落盘。
void _installDebugErrorLog(AppEnvironment environment) {
  if (!environment.isDebug) return;
  final File file = File(
    p.join(environment.dataRoot, 'logs', 'flutter-errors.log'),
  );
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        '\n===== ${DateTime.now().toIso8601String()} =====\n'
        '${details.exceptionAsString()}\n\n'
        '${details.stack ?? ''}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // 日志写入失败不影响原有的错误处理。
    }
  };
}

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final Stopwatch startup = Stopwatch()..start();
  final AppEnvironment environment = resolveEnvironment(arguments);
  _installDebugErrorLog(environment);
  final AppDiagnostics diagnostics = AppDiagnostics();

  await _runMainWindow(environment, diagnostics, arguments, startup);
}

Future<void> _runMainWindow(
  AppEnvironment environment,
  AppDiagnostics diagnostics,
  List<String> arguments,
  Stopwatch startup,
) async {
  final LoopbackSingleInstance singleInstance = LoopbackSingleInstance(
    environment.dataRoot,
  );
  if (!await singleInstance.acquire()) {
    await singleInstance.forward(arguments);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    exit(0);
  }
  // 后续启动只把参数转发给当前实例，并把已有窗口带到前台。
  singleInstance.forwardedArguments.listen((List<String> _) {
    unawaited(_focusExistingWindow());
  });

  try {
    _dataDirectoryLock = await DataDirectoryLock.acquire(environment.dataRoot);
  } catch (error) {
    diagnostics.error(
      '[startup] data directory lock failed',
      context: <String, Object?>{'error': '$error'},
    );
    runApp(_BootstrapFailureApp(message: '$error'));
    return;
  }

  diagnostics.info(
    '[startup] bootstrap begin',
    context: <String, Object?>{
      'version': environment.appVersion,
      'debug': environment.isDebug,
    },
  );

  final AppDependencies dependencies = await createDependencies(
    environment,
    diagnostics,
    aiConfigRoot: resolveAiConfigRoot(arguments),
  );
  final WorkbenchSessionStore sessionStore = WorkbenchSessionStore(
    File(p.join(environment.dataRoot, 'workbench-session.json')),
  );
  final WorkbenchLayoutTemplateStore templateStore =
      WorkbenchLayoutTemplateStore(
        File(p.join(environment.dataRoot, 'layout-templates.json')),
      );
  final WorkbenchSession? initialSession = await sessionStore.loadSession();

  final AppSettings startupSettings = await dependencies.settings.load();
  await _configureWindow(
    environment,
    backgroundColor: _startupWindowBackground(startupSettings),
  );
  Future<bool> onExit() async {
    return WorkbenchShutdownCoordinator.instance.persist();
  }

  final TrayService tray = TrayService(
    dataRoot: environment.dataRoot,
    onBeforeExit: onExit,
  );
  // 先挂窗口生命周期：关闭请求只有在有订阅者时才可拦截，启动后半段也能
  // 被关闭到托盘或未保存确认接住。
  _installWindowLifecycle(dependencies.settings, tray, onExit);
  await tray.install();
  await NotificationService.instance.init();
  await CustomFontService.instance.restore(
    startupSettings.extra['customFontPath'] as String?,
  );

  runApp(
    ProviderScope(
      overrides: [
        initialAppSettingsProvider.overrideWithValue(startupSettings),
        appDependenciesProvider.overrideWithValue(dependencies),
        documentDraftStoreProvider.overrideWithValue(
          FileDocumentDraftStore(Directory(environment.dataRoot)),
        ),
        workbenchInitialSessionProvider.overrideWithValue(initialSession),
        workbenchSessionStoreProvider.overrideWithValue(sessionStore),
        workbenchLayoutTemplateStoreProvider.overrideWithValue(templateStore),
      ],
      child: const NotemarkApp(),
    ),
  );

  // 引用持有，保证进程生命周期内锁与单实例不被回收。
  diagnostics.info(
    '[startup] ready',
    context: <String, Object?>{
      'lockAcquired': _dataDirectoryLock != null,
      'elapsedMs': startup.elapsedMilliseconds,
      'fontLoaded': CustomFontService.instance.family != null,
      'restoredTabs': initialSession?.tabCount ?? 0,
    },
  );
}

Future<void> _focusExistingWindow() async {
  await MainWindow.instance.ensureReady(attempts: 1);
  MainWindow.instance.show();
  MainWindow.instance.focus();
}

/// 首帧前给原生窗口设置与应用主题一致的底色，避免窗口先黑后白。
Color _startupWindowBackground(AppSettings settings) {
  final Brightness brightness = switch (settings.themePreference) {
    ThemePreference.light => Brightness.light,
    ThemePreference.dark => Brightness.dark,
    ThemePreference.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
  };
  final NotemarkThemeProfile? profile = activeThemeProfileFromSettings(
    settings,
  );
  final ThemeData theme = brightness == Brightness.light
      ? NotemarkTheme.light(profile: profile)
      : NotemarkTheme.dark(profile: profile);
  return theme.scaffoldBackgroundColor;
}

Future<void> _configureWindow(
  AppEnvironment environment, {
  String geometryFileName = 'window-geometry.json',
  String title = 'Notemark',
  double defaultWidth = WindowGeometry.defaultWidth,
  double defaultHeight = WindowGeometry.defaultHeight,
  Color? backgroundColor,
}) async {
  try {
    await MainWindow.instance.ensureReady();
    if (!MainWindow.instance.available) return;
    final MainWindow window = MainWindow.instance;
    final WindowGeometryStore store = WindowGeometryStore(
      File(p.join(environment.dataRoot, geometryFileName)),
    );
    // 恢复前先拿到当前显示器工作区：旧的窗口几何可能停在屏幕外（例如
    // 窗口被隐藏或显示器布局变化后保存下来的坐标），必须按现状校验。
    final List<Rect> screenAreas = await _screenWorkAreas();
    final WindowGeometry? saved = await store.load(screens: screenAreas);
    window.minimumSize = const Size(
      WindowGeometry.minWidth,
      WindowGeometry.minHeight,
    );
    window.title = title;
    window.titleBarStyle = Platform.isWindows
        ? TitleBarStyle.hidden
        : TitleBarStyle.normal;
    window.backgroundColor = backgroundColor ?? Colors.transparent;
    window.size = Size(
      saved?.width ?? defaultWidth,
      saved?.height ?? defaultHeight,
    );
    if (saved != null) {
      window.position = Offset(saved.x, saved.y);
      if (saved.maximized) window.maximize();
    } else {
      window.center();
    }
    window.show();
    window.focus();
    if (saved == null) {
      // 首次启动，或旧记录落在屏幕外被丢弃：窗口已经按默认尺寸居中显示，
      // 立刻把实际几何写回，替换掉损坏记录，后续启动不再反复兜底。
      final Rect bounds = window.bounds;
      await store.saveCurrent(
        x: bounds.left,
        y: bounds.top,
        width: bounds.width,
        height: bounds.height,
        maximized: window.isMaximized,
        screens: screenAreas,
      );
    }
    _WindowGeometryListener(store).install();
  } catch (_) {
    // 非桌面环境（测试）忽略窗口配置。
  }
}

/// 当前所有显示器的工作区（逻辑像素）。
///
/// 与窗口 bounds 使用同一套逻辑坐标，可直接判断窗口是否落在可见区域内。
/// 读取失败时返回空列表，交由调用方跳过位置校验。
Future<List<Rect>> _screenWorkAreas() async {
  try {
    final List<Display> displays = DisplayManager.instance.getAll();
    return <Rect>[
      for (final Display display in displays) display.workArea.toRect(),
    ];
  } catch (_) {
    return const <Rect>[];
  }
}

void _installWindowLifecycle(
  AppSettingsRepository settings,
  TrayService tray,
  Future<bool> Function() onExit,
) {
  try {
    _WindowLifecycleListener(settings, tray, onExit).install();
  } catch (_) {
    // 非桌面环境（测试）忽略窗口生命周期。
  }
}

/// 关闭按钮行为：按设置隐藏到托盘或真正退出。
///
/// 原生关闭请求在订阅者回调结束前一直有效：留下窗口必须显式
/// `request.cancel()`，不取消则继续走 runner 的关闭流程（销毁窗口并退出）。
class _WindowLifecycleListener {
  _WindowLifecycleListener(this._settings, this._tray, this._onExit);

  final AppSettingsRepository _settings;
  final TrayService _tray;
  final Future<bool> Function() _onExit;

  bool _closing = false;

  void install() {
    MainWindow.instance.addListener(_handleEvent);
  }

  Future<void> _handleEvent(WindowEvent event) async {
    if (event is! WindowCloseRequestedEvent) return;
    if (_closing) {
      // 上一轮关闭请求还在确认中：先留下窗口，避免连续点击绕过未保存确认。
      event.request.cancel();
      return;
    }
    _closing = true;
    try {
      final AppSettings settings = await _settings.load();
      if (settings.closeToTray) {
        WorkbenchShutdownCoordinator.instance.clearConfirmedForNextPersist();
        if (!_tray.installed) await _tray.install();
        event.request.cancel();
        MainWindow.instance.hide();
        return;
      }
      if (!await _onExit()) {
        event.request.cancel();
        return;
      }
      // 先隐藏窗口给出即时反馈，再放行关闭，避免保存期间出现卡住感。
      MainWindow.instance.hide();
    } finally {
      _closing = false;
    }
  }
}

/// 窗口移动/缩放后防抖保存几何。
class _WindowGeometryListener {
  _WindowGeometryListener(this._store);

  final WindowGeometryStore _store;
  Timer? _timer;

  void install() {
    MainWindow.instance.addListener(_handleEvent);
  }

  void _handleEvent(WindowEvent event) {
    switch (event) {
      case WindowMovedEvent():
      case WindowResizedEvent():
      case WindowMaximizedEvent():
      case WindowRestoredEvent():
        _schedule();
      default:
        break;
    }
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 600), _persist);
  }

  Future<void> _persist() async {
    try {
      final MainWindow window = MainWindow.instance;
      // 窗口隐藏、最小化或停在屏幕外时不落盘：Windows 会给隐藏/最小化
      // 窗口一个远离桌面（如 -32000,-32000）的停放坐标，写入后下次启动
      // 就会把主窗口恢复到屏幕外，看起来像页面没有显示。
      if (!window.isVisible) return;
      if (window.isMinimized) return;
      final Rect bounds = window.bounds;
      final List<Rect> screenAreas = await _screenWorkAreas();
      if (screenAreas.isNotEmpty &&
          !WindowGeometry(
            x: bounds.left,
            y: bounds.top,
            width: bounds.width,
            height: bounds.height,
          ).isVisibleOn(screenAreas)) {
        return;
      }
      await _store.saveCurrent(
        x: bounds.left,
        y: bounds.top,
        width: bounds.width,
        height: bounds.height,
        maximized: window.isMaximized,
        screens: screenAreas,
      );
    } catch (_) {
      // 窗口尚未就绪时忽略。
    }
  }
}

class _BootstrapFailureApp extends StatelessWidget {
  const _BootstrapFailureApp({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      // 与 NotemarkApp 一致：滚动条只由显式 NotemarkScrollbar 绘制。
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const LucideIcon(
                  'circle-alert',
                  size: 48,
                  color: Colors.redAccent,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Notemark 启动失败',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                AppSelectableText(message, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
