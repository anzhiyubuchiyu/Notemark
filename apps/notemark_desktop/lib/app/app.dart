import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../features/library/theme_library.dart';
import '../infrastructure/custom_font_service.dart';
import '../shared/desktop_window_frame.dart';
import 'app_root_scope.dart';
import 'app_text_scale.dart';
import 'router.dart';

class NotemarkApp extends ConsumerStatefulWidget {
  const NotemarkApp({super.key});

  @override
  ConsumerState<NotemarkApp> createState() => _NotemarkAppState();
}

class _NotemarkAppState extends ConsumerState<NotemarkApp> {
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;
  String? _fontFamily;
  NotemarkThemeProfile? _profile;
  String? _profileSource;

  @override
  Widget build(BuildContext context) {
    final AsyncValue<AppSettings> settingsValue = ref.watch(
      appSettingsProvider,
    );
    final AppSettings settings =
        settingsValue.value ??
        ref.watch(initialAppSettingsProvider) ??
        const AppSettings();
    final ThemeMode themeMode = switch (settings.themePreference) {
      ThemePreference.light => ThemeMode.light,
      ThemePreference.dark => ThemeMode.dark,
      ThemePreference.system => ThemeMode.system,
    };
    final String? fontFamily = CustomFontService.instance.family;
    final NotemarkThemeProfile? profile = ref.watch(activeThemeProfileProvider);
    final String? source = identical(_profile, profile)
        ? _profileSource
        : profile?.encode();
    _profile = profile;
    if (_lightTheme == null ||
        _fontFamily != fontFamily ||
        _profileSource != source) {
      _fontFamily = fontFamily;
      _profileSource = source;
      _lightTheme = NotemarkTheme.light(
        fontFamily: fontFamily,
        profile: profile,
      );
      _darkTheme = NotemarkTheme.dark(fontFamily: fontFamily, profile: profile);
    }
    return MaterialApp.router(
      title: 'Notemark',
      debugShowCheckedModeBanner: false,
      // 桌面端默认会为每个纵向滚动视图自动加一层滚动条，与显式
      // NotemarkScrollbar 叠加后出现两条拇指；应用根统一关闭自动滚动条。
      theme: _lightTheme,
      darkTheme: _darkTheme,
      themeMode: themeMode,
      themeAnimationDuration: Duration.zero,
      locale: settings.locale == 'enUS'
          ? const Locale('en', 'US')
          : const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: appRouter,
      // 整棵应用包一层指针广播：点击任何地方都会通知已注册的选区单元
      // （表格选区、输入光标等）判断自己是否该让位。
      builder: (BuildContext context, Widget? child) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: NotemarkPointerSignal.instance.dispatchDown,
        child: NotemarkRootScope(
          child: AppUiTextScale(
            uiFontSize: settings.uiFontSize,
            child: AppBodyFontSize(
              bodyFontSize: settings.bodyFontSize,
              child: NotemarkInterfaceScale(
                child: DesktopWindowFrame(
                  router: appRouter,
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
