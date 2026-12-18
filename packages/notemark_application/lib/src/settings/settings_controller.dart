import 'dart:async';

import 'package:riverpod/riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

import '../providers.dart';

/// 启动阶段已从磁盘读取的设置；供首帧直接使用，避免异步加载造成主题闪变。
final Provider<AppSettings?> initialAppSettingsProvider =
    Provider<AppSettings?>((Ref ref) => null);

/// 设置控制器：加载并持久化全局设置。
class SettingsController extends AsyncNotifier<AppSettings> {
  @override
  FutureOr<AppSettings> build() {
    final AppSettings? initial = ref.watch(initialAppSettingsProvider);
    if (initial != null) {
      return initial;
    }
    final AppDependencies dependencies = ref.watch(appDependenciesProvider);
    return dependencies.settings.load();
  }

  Future<void> saveSettings(AppSettings settings) async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final AppSettings next = settings.copyWith(
      updatedMs: dependencies.clock.nowMs(),
    );
    await dependencies.settings.save(next);
    state = AsyncData(next);
  }

  Future<void> setThemePreference(ThemePreference preference) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    await saveSettings(current.copyWith(themePreference: preference));
  }

  Future<void> setCloseToTray(bool value) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    await saveSettings(current.copyWith(closeToTray: value));
  }

  Future<void> setNotificationsEnabled(bool value) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    await saveSettings(current.copyWith(notificationsEnabled: value));
  }

  /// 切换正文保存方式：切换页面时保存 / 手动保存。
  Future<void> setSaveMode(SaveMode mode) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    await saveSettings(current.copyWith(saveMode: mode));
  }

  /// 保存正文字号：作用于 Markdown 编辑器正文与 AI 消息正文。
  Future<void> setBodyFontSize(double value) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    await saveSettings(
      current.copyWith(
        bodyFontSize: value
            .clamp(AppSettings.minBodyFontSize, AppSettings.maxBodyFontSize)
            .toDouble(),
      ),
    );
  }

  /// 保存非正文字号：作用于除正文以外的界面文字。
  Future<void> setUiFontSize(double value) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    await saveSettings(
      current.copyWith(
        uiFontSize: value
            .clamp(AppSettings.minUiFontSize, AppSettings.maxUiFontSize)
            .toDouble(),
      ),
    );
  }

  Future<void> setCustomFontPath(String? path) async {
    final AppSettings? current = state.value;
    if (current == null) {
      return;
    }
    final Map<String, dynamic> extra = Map<String, dynamic>.of(current.extra);
    final String trimmed = path?.trim() ?? '';
    if (trimmed.isEmpty) {
      extra.remove('customFontPath');
    } else {
      extra['customFontPath'] = trimmed;
    }
    await saveSettings(current.copyWith(extra: extra));
  }
}

final AsyncNotifierProvider<SettingsController, AppSettings>
appSettingsProvider = AsyncNotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
);
