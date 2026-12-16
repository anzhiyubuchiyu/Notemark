import 'dart:convert';

import 'package:material_ui/material_ui.dart';

/// 本地主题文件的完整载荷，保留布局、字体与颜色令牌供导出和组件使用。
@immutable
class NotemarkThemeProfile extends ThemeExtension<NotemarkThemeProfile> {
  const NotemarkThemeProfile({
    required this.id,
    required this.name,
    required this.data,
  });

  factory NotemarkThemeProfile.parse(String source) {
    final Object? decoded = jsonDecode(source);
    if (decoded is! Map) throw const FormatException('主题文件必须是 JSON 对象。');
    return NotemarkThemeProfile.fromJson(Map<String, dynamic>.from(decoded));
  }

  factory NotemarkThemeProfile.fromJson(Map<String, dynamic> value) {
    final Object? schema = value['schemaVersion'];
    if (schema != null && schema != 1) {
      throw const FormatException('不支持的主题文件版本。');
    }
    final String id = '${value['id'] ?? ''}'.trim();
    if (id.isEmpty) throw const FormatException('主题缺少 id。');
    final Object? palettes = value['colors'];
    if (palettes is! Map ||
        palettes['light'] is! Map ||
        palettes['dark'] is! Map) {
      throw const FormatException('主题必须包含浅色和深色配色。');
    }
    for (final String mode in <String>['light', 'dark']) {
      final Map<dynamic, dynamic> colors =
          palettes[mode] as Map<dynamic, dynamic>;
      for (final entry in colors.entries) {
        if (entry.value is! String ||
            parseColor(entry.value as String) == null) {
          throw FormatException('主题颜色无效：$mode.${entry.key}');
        }
      }
    }
    final Map<String, dynamic> copied = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(value)) as Map,
    );
    return NotemarkThemeProfile(
      id: id,
      name: '${value['name'] ?? id}',
      data: Map<String, dynamic>.unmodifiable(copied),
    );
  }

  final String id;
  final String name;
  final Map<String, dynamic> data;

  static Color? parseColor(String value) {
    final String hex = value.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(hex)) {
      return null;
    }
    return Color(int.parse(hex.length == 6 ? 'FF$hex' : hex, radix: 16));
  }

  Color color(Brightness brightness, String key, Color fallback) {
    final Map<dynamic, dynamic> palettes =
        data['colors'] as Map<dynamic, dynamic>;
    final Map<dynamic, dynamic> values =
        palettes[brightness == Brightness.light ? 'light' : 'dark']
            as Map<dynamic, dynamic>;
    final Object? raw = values[key];
    return raw is String ? parseColor(raw) ?? fallback : fallback;
  }

  double number(String section, String key, double fallback) {
    final Object? values = data[section];
    final Object? raw = values is Map ? values[key] : null;
    return raw is num && raw.isFinite && raw >= 0 ? raw.toDouble() : fallback;
  }

  String? text(String section, String key) {
    final Object? values = data[section];
    final Object? raw = values is Map ? values[key] : null;
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  ColorScheme scheme(Brightness brightness, ColorScheme base) => base.copyWith(
    primary: color(brightness, 'brand', base.primary),
    onPrimary: color(brightness, 'onBrand', base.onPrimary),
    primaryContainer: color(brightness, 'brandSoft', base.primaryContainer),
    onPrimaryContainer: color(brightness, 'brand', base.onPrimaryContainer),
    secondary: color(brightness, 'brand', base.secondary),
    secondaryContainer: color(brightness, 'brandSoft', base.secondaryContainer),
    onSecondaryContainer: color(brightness, 'brand', base.onSecondaryContainer),
    tertiary: color(brightness, 'violet', base.tertiary),
    surface: color(brightness, 'surface', base.surface),
    surfaceContainerLowest: color(
      brightness,
      'surface',
      base.surfaceContainerLowest,
    ),
    surfaceContainerLow: color(
      brightness,
      'surfaceSubtle',
      base.surfaceContainerLow,
    ),
    surfaceContainer: color(brightness, 'surfaceSubtle', base.surfaceContainer),
    surfaceContainerHigh: color(
      brightness,
      'surfaceSunken',
      base.surfaceContainerHigh,
    ),
    surfaceContainerHighest: color(
      brightness,
      'surfaceSunken',
      base.surfaceContainerHighest,
    ),
    onSurface: color(brightness, 'text', base.onSurface),
    onSurfaceVariant: color(brightness, 'textSecondary', base.onSurfaceVariant),
    outline: color(brightness, 'borderStrong', base.outline),
    outlineVariant: color(brightness, 'border', base.outlineVariant),
    error: color(brightness, 'danger', base.error),
    inversePrimary: color(
      brightness == Brightness.light ? Brightness.dark : Brightness.light,
      'brand',
      base.inversePrimary,
    ),
    inverseSurface: color(brightness, 'text', base.inverseSurface),
    onInverseSurface: color(brightness, 'background', base.onInverseSurface),
    shadow: color(brightness, 'shadow', base.shadow),
    scrim: color(brightness, 'scrim', base.scrim),
  );

  String encode() => const JsonEncoder.withIndent('  ').convert(data);

  @override
  NotemarkThemeProfile copyWith({
    String? id,
    String? name,
    Map<String, dynamic>? data,
  }) => NotemarkThemeProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    data: Map<String, dynamic>.unmodifiable(<String, dynamic>{
      ...(data ?? this.data),
      'id': id ?? this.id,
      'name': name ?? this.name,
    }),
  );

  @override
  NotemarkThemeProfile lerp(covariant NotemarkThemeProfile? other, double t) =>
      other != null && t >= 0.5 ? other : this;
}

extension NotemarkThemeProfileX on BuildContext {
  NotemarkThemeProfile? get themeProfile =>
      Theme.of(this).extension<NotemarkThemeProfile>();
}

/// 界面字号随系统文字缩放与当前主题的字体比例共同生效。
class NotemarkInterfaceScale extends StatelessWidget {
  const NotemarkInterfaceScale({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double scale =
        context.themeProfile?.number('typography', 'fontScale', 1) ?? 1;
    if (scale == 1) return child;
    final MediaQueryData source = MediaQuery.of(context);
    return MediaQuery(
      data: source.copyWith(
        textScaler: TextScaler.linear(source.textScaler.scale(1) * scale),
      ),
      child: child,
    );
  }
}
