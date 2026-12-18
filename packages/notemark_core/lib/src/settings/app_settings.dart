import 'package:meta/meta.dart';

/// 主题偏好。
enum ThemePreference {
  system('system'),
  light('light'),
  dark('dark');

  const ThemePreference(this.wireName);

  final String wireName;

  static ThemePreference fromWire(String? value) {
    for (final preference in ThemePreference.values) {
      if (preference.wireName == value) {
        return preference;
      }
    }
    return ThemePreference.system;
  }
}

/// 正文保存方式：编辑内容何时写入数据库或本地磁盘。
///
/// 笔记、知识库文档与本地文件统一遵循同一设置。
enum SaveMode {
  /// 切换页面时保存：切换标签、关闭标签或退出应用时自动落盘正文。
  onPageSwitch('on-page-switch'),

  /// 手动保存：只有 Ctrl+S 或保存按钮才落盘正文。
  manual('manual');

  const SaveMode(this.wireName);

  final String wireName;

  static SaveMode fromWire(String? value) {
    for (final mode in SaveMode.values) {
      if (mode.wireName == value) {
        return mode;
      }
    }
    return SaveMode.onPageSwitch;
  }
}

/// 全局应用设置。
@immutable
class AppSettings {
  const AppSettings({
    this.themePreference = ThemePreference.system,
    this.locale = 'zh-CN',
    this.closeToTray = false,
    this.notificationsEnabled = true,
    this.saveMode = SaveMode.onPageSwitch,
    this.bodyFontSize = defaultBodyFontSize,
    this.uiFontSize = defaultUiFontSize,
    this.updatedMs = 0,
    this.extra = const <String, dynamic>{},
  });

  /// 正文字号默认值与可选范围：正文 = Markdown 编辑器正文 + AI 消息正文。
  static const double defaultBodyFontSize = 15;
  static const double minBodyFontSize = 12;
  static const double maxBodyFontSize = 24;

  /// 非正文字号默认值与可选范围：默认 14 等于界面原始尺寸（缩放 1.0）。
  static const double defaultUiFontSize = 14;
  static const double minUiFontSize = 12;
  static const double maxUiFontSize = 20;

  final ThemePreference themePreference;
  final String locale;
  final bool closeToTray;
  final bool notificationsEnabled;

  /// 正文保存方式，作用于笔记、知识库文档与本地文件编辑器。
  final SaveMode saveMode;

  /// 正文字号（像素）：编辑器正文与 AI 消息正文的基准字号。
  final double bodyFontSize;

  /// 非正文字号（像素）：除正文外的界面文字基准字号，14 即原始尺寸。
  final double uiFontSize;

  final int updatedMs;
  final Map<String, dynamic> extra;

  AppSettings copyWith({
    ThemePreference? themePreference,
    String? locale,
    bool? closeToTray,
    bool? notificationsEnabled,
    SaveMode? saveMode,
    double? bodyFontSize,
    double? uiFontSize,
    int? updatedMs,
    Map<String, dynamic>? extra,
  }) {
    return AppSettings(
      themePreference: themePreference ?? this.themePreference,
      locale: locale ?? this.locale,
      closeToTray: closeToTray ?? this.closeToTray,
      notificationsEnabled: notificationsEnabled ?? this.notificationsEnabled,
      saveMode: saveMode ?? this.saveMode,
      bodyFontSize: bodyFontSize ?? this.bodyFontSize,
      uiFontSize: uiFontSize ?? this.uiFontSize,
      updatedMs: updatedMs ?? this.updatedMs,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'themePreference': themePreference.wireName,
    'locale': locale,
    'closeToTray': closeToTray,
    'notificationsEnabled': notificationsEnabled,
    'saveMode': saveMode.wireName,
    'bodyFontSize': bodyFontSize,
    'uiFontSize': uiFontSize,
    'updatedMs': updatedMs,
    'extra': extra,
  };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
    themePreference: ThemePreference.fromWire(
      json['themePreference'] as String?,
    ),
    locale: (json['locale'] as String?) ?? 'zh-CN',
    closeToTray: json['closeToTray'] == true,
    notificationsEnabled: json['notificationsEnabled'] != false,
    saveMode: SaveMode.fromWire(
      json['saveMode'] is String ? json['saveMode'] as String : null,
    ),
    bodyFontSize: _fontSize(
      json['bodyFontSize'],
      min: minBodyFontSize,
      max: maxBodyFontSize,
      fallback: defaultBodyFontSize,
    ),
    uiFontSize: _fontSize(
      json['uiFontSize'],
      min: minUiFontSize,
      max: maxUiFontSize,
      fallback: defaultUiFontSize,
    ),
    updatedMs: _int(json['updatedMs']) ?? 0,
    extra: _map(json['extra']),
  );

  static double _fontSize(
    Object? value, {
    required double min,
    required double max,
    required double fallback,
  }) => (_double(value) ?? fallback).clamp(min, max).toDouble();

  static int? _int(Object? value) =>
      value is int ? value : int.tryParse('$value');

  static double? _double(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('$value');

  static Map<String, dynamic> _map(Object? value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map(
        (Object? key, Object? item) =>
            MapEntry<String, dynamic>(key.toString(), item),
      );
    }
    return const <String, dynamic>{};
  }
}

/// 设置仓储。
abstract interface class AppSettingsRepository {
  Future<AppSettings> load();

  Future<void> save(AppSettings settings);
}
