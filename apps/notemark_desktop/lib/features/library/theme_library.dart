import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../infrastructure/custom_font_service.dart';

const String defaultThemeId = 'notemark-v1';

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
      if (profile.id != defaultThemeId) profiles[profile.id] = profile;
    } on FormatException {
      continue;
    }
  }
  return List<NotemarkThemeProfile>.unmodifiable(profiles.values);
}

NotemarkThemeProfile? activeThemeProfileFromSettings(AppSettings settings) {
  final String? id = settings.extra['activeThemeId'] as String?;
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
    if (profile.id == defaultThemeId) {
      throw const FormatException('默认主题不可覆盖，请另存为新主题。');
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
    if (id != defaultThemeId) {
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
    if (id == defaultThemeId) throw const FormatException('默认主题不可删除。');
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
