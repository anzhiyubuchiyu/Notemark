import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  final Map<String, dynamic> fixture =
      jsonDecode(File('test/fixtures/desktop_theme.json').readAsStringSync())
          as Map<String, dynamic>;
  Color color(String value) => Color(
    int.parse(
      value.length == 7 ? 'FF${value.substring(1)}' : value.substring(1),
      radix: 16,
    ),
  );

  test('等宽字体栈包含真实存在的中文字体家族名', () {
    // 包内字体在引擎里的家族名带 `packages/<包名>/` 前缀，写成裸的
    // `Noto Sans SC` 不会命中，中文会落到缺字形的等宽字体上显示成方框。
    expect(NotemarkTheme.monoFallback, contains(NotemarkTheme.displayFont));
    expect(NotemarkTheme.displayFont, startsWith('packages/'));
    expect(NotemarkTheme.monoFallback, isNot(contains('Noto Sans SC')));
    // 等宽字体仍排在中文之前，ASCII 不会变成全角宽度。
    final int mono = NotemarkTheme.monoFallback.indexOf('Consolas');
    final int cjk = NotemarkTheme.monoFallback.indexOf(
      NotemarkTheme.displayFont,
    );
    expect(mono, greaterThanOrEqualTo(0));
    expect(mono, lessThan(cjk));
  });

  for (final Brightness brightness in Brightness.values) {
    test('${brightness.name}桌面主题与主题调色板一致', () {
      final ThemeData theme = brightness == Brightness.light
          ? NotemarkTheme.light()
          : NotemarkTheme.dark();
      final OutlineInputBorder inputBorder =
          theme.inputDecorationTheme.border! as OutlineInputBorder;
      expect(
        inputBorder.borderRadius,
        BorderRadius.circular((fixture['radii']['control'] as num).toDouble()),
      );
      expect(
        theme.iconButtonTheme.style?.tapTargetSize,
        MaterialTapTargetSize.shrinkWrap,
      );
      final Map<String, dynamic> expected =
          fixture['colors'][brightness.name] as Map<String, dynamic>;
      final Map<String, Color> actual = <String, Color>{
        'background': theme.scaffoldBackgroundColor,
        'surface': theme.colorScheme.surface,
        'surfaceSubtle': theme.colorScheme.surfaceContainerLow,
        'surfaceSunken': theme.colorScheme.surfaceContainerHighest,
        'border': theme.colorScheme.outlineVariant,
        'borderStrong': theme.colorScheme.outline,
        'text': theme.colorScheme.onSurface,
        'textSecondary': theme.colorScheme.onSurfaceVariant,
        'brand': theme.colorScheme.primary,
        'brandSoft': theme.colorScheme.primaryContainer,
        'onBrand': theme.colorScheme.onPrimary,
        'danger': theme.colorScheme.error,
      };
      for (final MapEntry<String, Color> entry in actual.entries) {
        expect(
          entry.value,
          color(expected[entry.key] as String),
          reason: entry.key,
        );
      }
    });
  }

  test('框架尺寸与主题令牌一致', () {
    final Map<String, dynamic> sizes = fixture['sizes'] as Map<String, dynamic>;
    final Map<String, double> actual = <String, double>{
      'titleBarHeight': AppControlHeight.titleBar,
      'activityBarWidth': AppLayout.sidebarCollapsed,
      'expandedActivityBarWidth': AppLayout.sidebarExpanded,
      'statusBarHeight': AppControlHeight.statusBar,
      'controlHeight': AppControlHeight.regular,
      'listSearchHeight': AppControlHeight.listSearch,
      'listFilterHeight': AppControlHeight.chip,
      'iconButton': AppControlHeight.iconButton,
      'workspaceTabHeight': AppControlHeight.tabStrip,
      'workspaceTabPillHeight': AppControlHeight.tabPill,
      'listPanelWidth': AppLayout.listPanel,
      'listPanelMinWidth': AppLayout.listPanelMin,
      'listPanelMaxWidth': AppLayout.listPanelMax,
      'editorMinWidth': AppLayout.editorMin,
      'editorContentMaxWidth': AppLayout.editorContentMax,
      'editorToolbarHeight': AppControlHeight.toolbar,
    };
    for (final MapEntry<String, double> entry in actual.entries) {
      expect(entry.value, sizes[entry.key], reason: entry.key);
    }
    expect(AppRadius.workspaceTab, fixture['radii']['workspaceTab']);
    expect(AppDuration.fast.inMilliseconds, fixture['durations']['fast']);
    expect(AppDuration.normal.inMilliseconds, fixture['durations']['normal']);
    expect(AppDuration.slow.inMilliseconds, fixture['durations']['slow']);
  });

  test('中文字体与字号层级采用主题默认值', () {
    final ThemeData theme = NotemarkTheme.light();
    final Map<String, dynamic> sizes =
        fixture['styles'] as Map<String, dynamic>;
    expect(
      theme.textTheme.bodyMedium?.fontFamily,
      endsWith(fixture['typography']['fontFamilyName'] as String),
    );
    expect(theme.textTheme.headlineSmall?.fontSize, sizes['headlineSmallSize']);
    expect(theme.textTheme.titleLarge?.fontSize, sizes['titleLargeSize']);
    expect(theme.textTheme.titleMedium?.fontSize, sizes['titleMediumSize']);
    expect(theme.textTheme.bodyMedium?.fontSize, sizes['bodyMediumSize']);
    expect(theme.textTheme.bodySmall?.fontSize, sizes['bodySmallSize']);
    expect(theme.textTheme.labelLarge?.fontSize, sizes['labelLargeSize']);
    expect(theme.textTheme.labelMedium?.fontSize, sizes['labelMediumSize']);
    expect(theme.textTheme.labelSmall?.fontSize, sizes['labelSmallSize']);
  });
}
