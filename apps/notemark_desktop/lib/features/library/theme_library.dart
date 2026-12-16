import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/custom_font_service.dart';

const String defaultThemeId = 'notemark-v1';
const String defaultThemeName = 'Claude';
const String classicThemeId = 'notemark-classic';
const String _classicName = '经典蓝灰';

/// 内置主题可在首帧同步解析，只持久化选中的 ID。
const classicTheme = NotemarkThemeProfile(
  id: classicThemeId,
  name: _classicName,
  data: <String, dynamic>{
    'schemaVersion': 1,
    'id': classicThemeId,
    'name': _classicName,
    'colors': <String, dynamic>{
      'light': <String, String>{
        'background': '#F6F7FB',
        'surface': '#FFFFFF',
        'surfaceSubtle': '#F8FAFC',
        'surfaceSunken': '#EEF1F6',
        'titleBar': '#E8F0FE',
        'titleBarInactive': '#DDE3E9',
        'border': '#E7EAF0',
        'borderStrong': '#D5DAE3',
        'text': '#1B1F27',
        'textSecondary': '#5B6270',
        'textTertiary': '#949BA8',
        'brand': '#4F46E5',
        'brandHover': '#4338CA',
        'brandSoft': '#EEF0FE',
        'onBrand': '#FFFFFF',
        'success': '#16A34A',
        'warning': '#D97706',
        'danger': '#DC2626',
        'violet': '#8B5CF6',
        'terminal': '#FCFCFD',
        'shadow': '#1F000000',
        'scrim': '#33000000',
        'chrome': '#FBFCFE',
        'selection': '#E9ECFD',
        'onSelection': '#4F46E5',
      },
      'dark': <String, String>{
        'background': '#101216',
        'surface': '#101216',
        'surfaceSubtle': '#0E1015',
        'surfaceSunken': '#0A0C0F',
        'titleBar': '#141617',
        'titleBarInactive': '#292A2D',
        'border': '#23272F',
        'borderStrong': '#333944',
        'text': '#E7E9EF',
        'textSecondary': '#A6ADBB',
        'textTertiary': '#6C7686',
        'brand': '#818CF8',
        'brandHover': '#A5B4FC',
        'brandSoft': '#1A1D2B',
        'onBrand': '#FFFFFFFF',
        'success': '#3FB950',
        'warning': '#E3B341',
        'danger': '#F85149',
        'violet': '#A78BFA',
        'terminal': '#0B0D0E',
        'shadow': '#FF000000',
        'scrim': '#80000000',
        'chrome': '#0C0E12',
        'selection': '#1E2235',
        'onSelection': '#A5B4FC',
      },
    },
  },
);

bool isBuiltInTheme(Object? id) => id == defaultThemeId || id == classicThemeId;

List<NotemarkThemeProfile> themeProfilesFromSettings(AppSettings settings) {
  final Object? entries = settings.extra['themeLibrary'];
  if (entries is! List) return const <NotemarkThemeProfile>[];
  final Map<String, NotemarkThemeProfile> profiles =
      <String, NotemarkThemeProfile>{};
  for (final Object? entry in entries) {
    if (entry is! Map) continue;
    try {
      final NotemarkThemeProfile profile = NotemarkThemeProfile.fromJson(
        Map<String, dynamic>.from(entry),
      );
      if (!isBuiltInTheme(profile.id)) profiles[profile.id] = profile;
    } on FormatException {
      continue;
    }
  }
  return List<NotemarkThemeProfile>.unmodifiable(profiles.values);
}

NotemarkThemeProfile? activeThemeProfileFromSettings(AppSettings settings) {
  final Object? id = settings.extra['activeThemeId'];
  if (id == classicThemeId) return classicTheme;
  if (id == null || id == defaultThemeId) return null;
  for (final NotemarkThemeProfile profile in themeProfilesFromSettings(
    settings,
  )) {
    if (profile.id == id) return profile;
  }
  return null;
}

AppSettings _settingsWithStartupFallback(Ref ref) =>
    ref.watch(appSettingsProvider).value ??
    ref.watch(initialAppSettingsProvider) ??
    const AppSettings();

final activeThemeProfileProvider = Provider<NotemarkThemeProfile?>((Ref ref) {
  return activeThemeProfileFromSettings(_settingsWithStartupFallback(ref));
});

class ThemeLibraryController extends Notifier<List<NotemarkThemeProfile>> {
  @override
  List<NotemarkThemeProfile> build() =>
      themeProfilesFromSettings(_settingsWithStartupFallback(ref));

  Future<void> save(NotemarkThemeProfile profile) async {
    if (isBuiltInTheme(profile.id)) {
      throw const FormatException('内置主题不可覆盖，请另存为新主题。');
    }
    final AppSettings current = ref.read(appSettingsProvider).requireValue;
    final Map<String, NotemarkThemeProfile> profiles =
        <String, NotemarkThemeProfile>{
          for (final profile in state) profile.id: profile,
        };
    profiles[profile.id] = profile;
    final bool active = current.extra['activeThemeId'] == profile.id;
    final Map<String, dynamic> extra = <String, dynamic>{
      ...current.extra,
      'themeLibrary': profiles.values.map((e) => e.data).toList(),
    };
    if (active) {
      await _loadFont(profile);
      _updateFontPath(extra, profile);
    }
    await ref
        .read(appSettingsProvider.notifier)
        .saveSettings(
          current.copyWith(
            extra: extra,
            themePreference: active
                ? _preference(current, profile)
                : current.themePreference,
          ),
        );
    state = List<NotemarkThemeProfile>.unmodifiable(profiles.values);
  }

  Future<void> apply(String id) async {
    NotemarkThemeProfile? selected;
    if (id == classicThemeId) {
      selected = classicTheme;
    } else if (id != defaultThemeId) {
      selected = state.where((e) => e.id == id).firstOrNull;
      if (selected == null) throw const FormatException('主题不存在。');
    }
    await _loadFont(selected);
    final AppSettings current = ref.read(appSettingsProvider).requireValue;
    final Map<String, dynamic> extra = <String, dynamic>{
      ...current.extra,
      'activeThemeId': id,
    };
    _updateFontPath(extra, selected);
    await ref
        .read(appSettingsProvider.notifier)
        .saveSettings(
          current.copyWith(
            extra: extra,
            themePreference: _preference(current, selected),
          ),
        );
  }

  Future<void> _loadFont(NotemarkThemeProfile? profile) async {
    final String? path = profile?.text('typography', 'fontFilePath');
    if (path == null) {
      CustomFontService.instance.clear();
    } else if (!await CustomFontService.instance.loadFromFile(path)) {
      throw const FormatException('字体文件加载失败。');
    }
  }

  void _updateFontPath(
    Map<String, dynamic> extra,
    NotemarkThemeProfile? profile,
  ) {
    final String? path = profile?.text('typography', 'fontFilePath');
    if (path == null) {
      extra.remove('customFontPath');
    } else {
      extra['customFontPath'] = path;
    }
  }

  ThemePreference _preference(
    AppSettings current,
    NotemarkThemeProfile? profile,
  ) => switch (profile?.data['mode']) {
    'light' => ThemePreference.light,
    'dark' => ThemePreference.dark,
    _ => current.themePreference,
  };

  Future<void> remove(String id) async {
    if (isBuiltInTheme(id)) throw const FormatException('内置主题不可删除。');
    if (ref.read(appSettingsProvider).requireValue.extra['activeThemeId'] ==
        id) {
      await apply(defaultThemeId);
    }
    final AppSettings current = ref.read(appSettingsProvider).requireValue;
    await ref
        .read(appSettingsProvider.notifier)
        .saveSettings(
          current.copyWith(
            extra: <String, dynamic>{
              ...current.extra,
              'themeLibrary': state
                  .where((e) => e.id != id)
                  .map((e) => e.data)
                  .toList(),
            },
          ),
        );
  }
}

final themeLibraryProvider =
    NotifierProvider<ThemeLibraryController, List<NotemarkThemeProfile>>(
      ThemeLibraryController.new,
    );
