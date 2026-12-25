import 'package:material_ui/material_ui.dart';

import 'tokens.dart';
import 'theme_profile.dart';

/// 全局主题：桌面应用视觉体系。
///
/// 使用随应用提供的中文字体、紧凑控件、细边框与分层表面。
abstract final class NotemarkTheme {
  static const Color seedColor = AppPalette.lightAccent;

  static const String displayFont =
      'packages/notemark_design_system/NotoSansSC';
  static const String bodyFont = displayFont;
  // 大标题优先使用系统衬线字体，缺字时回退到随包中文字体。
  static const String editorialFont = 'SimSun';
  static const List<String> editorialFallback = <String>[
    'Songti SC',
    'Georgia',
    displayFont,
    ...displayFallback,
  ];
  static const String monoFont = 'Cascadia Mono';

  static const List<String> displayFallback = <String>[
    'Plus Jakarta Sans',
    'Inter',
    'Geist',
    'MiSans',
    'PingFang SC',
    'HarmonyOS Sans SC',
    'Noto Sans SC',
    'Noto Sans CJK SC',
    'Microsoft YaHei UI',
    'sans-serif',
  ];
  static const List<String> bodyFallback = displayFallback;

  /// 等宽字体栈：终端、路径与代码片段共用。
  ///
  /// 末尾补上 [displayFont]（包内字体的真实家族名是
  /// `packages/notemark_design_system/NotoSansSC`，写成 `Noto Sans SC` 不会命中），
  /// 终端输出里的中文与全角符号才不会落到缺字形的等宽字体上显示成方框；
  /// ASCII 仍由前面的等宽字体现。
  static const List<String> monoFallback = <String>[
    'JetBrains Mono',
    'Consolas',
    'SF Mono',
    'Menlo',
    'DejaVu Sans Mono',
    'Microsoft YaHei UI',
    displayFont,
    'monospace',
  ];

  static ThemeData light({
    Color seed = seedColor,
    String? fontFamily,
    NotemarkThemeProfile? profile,
  }) => _build(Brightness.light, fontFamily, seed, profile);

  static ThemeData dark({
    Color seed = seedColor,
    String? fontFamily,
    NotemarkThemeProfile? profile,
  }) => _build(Brightness.dark, fontFamily, seed, profile);

  static ThemeData _build(
    Brightness brightness,
    String? customFont,
    Color seed,
    NotemarkThemeProfile? profile,
  ) {
    final bool isLight = brightness == Brightness.light;
    final String? profileFont = profile?.text('typography', 'fontFamilyName');
    final String resolvedFont =
        customFont ??
        (profileFont == 'NotoSansSC' || profileFont == null
            ? bodyFont
            : profileFont);
    ColorScheme scheme = isLight
        ? AppPalette.lightScheme()
        : AppPalette.darkScheme();
    if (seed != seedColor) {
      scheme = scheme.copyWith(
        primary: seed,
        primaryContainer: seed.withValues(alpha: 0.12),
        secondary: seed,
      );
    }
    scheme = profile?.scheme(brightness, scheme) ?? scheme;
    final Color canvas =
        profile?.color(
          brightness,
          'background',
          isLight ? AppPalette.lightCanvas : AppPalette.darkCanvas,
        ) ??
        (isLight ? AppPalette.lightCanvas : AppPalette.darkCanvas);
    final Color chrome =
        profile?.color(brightness, 'chrome', canvas) ??
        (isLight ? AppPalette.lightChrome : AppPalette.darkChrome);
    final Color defaultPressed = profile == null && seed == seedColor
        ? (isLight
              ? AppPalette.lightAccentPressed
              : AppPalette.darkAccentPressed)
        : Color.alphaBlend(
            scheme.onSurface.withValues(alpha: 0.1),
            scheme.primary,
          );
    final Color pressed =
        profile?.color(brightness, 'brandHover', defaultPressed) ??
        defaultPressed;
    final TextTheme textTheme = _profileTextTheme(_textTheme(scheme), profile);
    final List<BoxShadow> cardShadow = isLight
        ? AppElevation.card
        : const <BoxShadow>[];
    final List<BoxShadow> popoverShadow = isLight
        ? AppElevation.popover
        : const <BoxShadow>[];
    final List<BoxShadow> cardHoverShadow = isLight
        ? AppElevation.cardHover
        : const <BoxShadow>[];

    final RoundedRectangleBorder controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(
        profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
      ),
    );

    final ThemeData base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: resolvedFont,
      fontFamilyFallback: bodyFallback,
    );

    final TextTheme body = textTheme.apply(fontFamily: resolvedFont);
    TextStyle? heading(TextStyle? style) => style?.copyWith(
      fontFamily: resolvedFont,
      fontFamilyFallback: displayFallback,
    );
    final TextTheme themed = body.copyWith(
      displayLarge: heading(body.displayLarge),
      displayMedium: heading(body.displayMedium),
      displaySmall: heading(body.displaySmall),
      headlineLarge: heading(body.headlineLarge),
      headlineMedium: heading(body.headlineMedium),
      headlineSmall: heading(body.headlineSmall),
    );

    // 桌面端不保留 Material 的水波纹：状态反馈交给底色与描边的过渡。
    final InteractiveInkFeatureFactory splash = NoSplash.splashFactory;
    // 按钮的状态色（悬停、按下、选中、禁用）统一走缓动，不瞬切。
    const Duration buttonAnimation = AppDuration.fast;

    return base.copyWith(
      scaffoldBackgroundColor: canvas,
      canvasColor: canvas,
      shadowColor: scheme.shadow,
      splashFactory: splash,
      hoverColor: scheme.onSurface.withValues(alpha: isLight ? 0.035 : 0.055),
      highlightColor: scheme.onSurface.withValues(alpha: 0.05),
      focusColor: scheme.primary.withValues(alpha: 0.12),
      visualDensity: VisualDensity.compact,
      textTheme: themed,
      primaryTextTheme: themed,
      iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 18),
      primaryIconTheme: IconThemeData(color: scheme.primary, size: 18),

      // ── 分隔线：极弱中性细线，不占额外间距 ───────────────────────────
      dividerTheme: DividerThemeData(
        color: scheme.onSurface.withValues(alpha: isLight ? 0.07 : 0.06),
        thickness: 1,
        space: 1,
      ),

      // ── 文本选择：强调色半透明选区 ──────────────────────────────────
      //
      // 深浅主题分开定不透明度：浅底上强调色对比本来就低，需要更实的底色才
      // 看得清；深底上强调色很亮，同样的比例会过分抢眼、盖住文字。
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: scheme.primary,
        selectionColor: scheme.primary.withValues(alpha: isLight ? 0.23 : 0.25),
        selectionHandleColor: scheme.primary,
      ),

      // ── 输入框：边框主导，聚焦时边框变强调色 ────────────────────────
      //
      // 不使用全局 fill：编辑器内的段落 TextField 只关掉了 border，
      // 若主题层开启 filled，每个段落都会变成一块灰色填充。
      inputDecorationTheme: InputDecorationTheme(
        filled: false,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        hoverColor: Colors.transparent,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
          borderSide: BorderSide(color: scheme.error, width: 1.5),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        hintStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.callout,
          height: 1.5,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
        labelStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.footnote,
          height: 1.5,
          color: scheme.onSurfaceVariant,
        ),
        floatingLabelStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.footnote,
          fontWeight: FontWeight.w500,
          color: scheme.primary,
        ),
        prefixIconColor: scheme.onSurfaceVariant,
        suffixIconColor: scheme.onSurfaceVariant,
      ),

      // ── 按钮：紧凑主操作与描边次操作 ───────────────────────────────
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          animationDuration: buttonAnimation,
          backgroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: isLight ? 0.08 : 0.12);
            }
            if (states.contains(WidgetState.pressed)) {
              return pressed;
            }
            return scheme.primary;
          }),
          foregroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.35);
            }
            return scheme.onPrimary;
          }),
          overlayColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.pressed)) {
              return Colors.transparent;
            }
            if (states.contains(WidgetState.focused)) {
              return scheme.onPrimary.withValues(alpha: 0.16);
            }
            if (states.contains(WidgetState.hovered)) {
              return pressed.withValues(alpha: 0.5);
            }
            return null;
          }),
          elevation: const WidgetStatePropertyAll<double>(0),
          minimumSize: const WidgetStatePropertyAll<Size>(
            Size(0, AppControlHeight.regular),
          ),
          padding: const WidgetStatePropertyAll<EdgeInsets>(
            EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          ),
          shape: WidgetStatePropertyAll<OutlinedBorder>(controlShape),
          textStyle: WidgetStatePropertyAll<TextStyle>(
            _buttonText(scheme).copyWith(
              fontFamily: resolvedFont,
              fontSize: profile?.number(
                'styles',
                'buttonFontSize',
                AppTextSize.callout,
              ),
            ),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          animationDuration: buttonAnimation,
          foregroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.32);
            }
            // 次按钮更淡：默认用次要文字色，把强调色留给主按钮。
            return scheme.onSurfaceVariant;
          }),
          backgroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.pressed)) {
              return scheme.onSurface.withValues(alpha: 0.08);
            }
            if (states.contains(WidgetState.hovered)) {
              return scheme.onSurface.withValues(alpha: 0.04);
            }
            return null;
          }),
          side: WidgetStateProperty.resolveWith<BorderSide?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.7),
              );
            }
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: scheme.primary);
            }
            if (states.contains(WidgetState.hovered)) {
              return BorderSide(color: scheme.outline);
            }
            return BorderSide(color: scheme.outlineVariant);
          }),
          minimumSize: const WidgetStatePropertyAll<Size>(
            Size(0, AppControlHeight.regular),
          ),
          padding: const WidgetStatePropertyAll<EdgeInsets>(
            EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          ),
          shape: WidgetStatePropertyAll<OutlinedBorder>(controlShape),
          textStyle: WidgetStatePropertyAll<TextStyle>(
            _buttonText(scheme).copyWith(
              fontFamily: resolvedFont,
              fontSize: profile?.number(
                'styles',
                'buttonFontSize',
                AppTextSize.callout,
              ),
            ),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          animationDuration: buttonAnimation,
          foregroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.32);
            }
            // 次按钮更淡：默认次要文字色，悬停/按住用中性底色，不抢主按钮。
            return scheme.onSurfaceVariant;
          }),
          backgroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.pressed)) {
              return scheme.onSurface.withValues(alpha: 0.09);
            }
            if (states.contains(WidgetState.hovered)) {
              return scheme.onSurface.withValues(alpha: 0.05);
            }
            return null;
          }),
          minimumSize: const WidgetStatePropertyAll<Size>(
            Size(0, AppControlHeight.small + 2),
          ),
          padding: const WidgetStatePropertyAll<EdgeInsets>(
            EdgeInsets.symmetric(horizontal: AppSpacing.md),
          ),
          shape: WidgetStatePropertyAll<OutlinedBorder>(controlShape),
          textStyle: WidgetStatePropertyAll<TextStyle>(
            _buttonText(scheme).copyWith(
              fontFamily: resolvedFont,
              fontSize: profile?.number(
                'styles',
                'buttonFontSize',
                AppTextSize.callout,
              ),
            ),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          animationDuration: buttonAnimation,
          foregroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.3);
            }
            if (states.contains(WidgetState.selected)) {
              return scheme.primary;
            }
            return scheme.onSurfaceVariant;
          }),
          backgroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.selected)) {
              return scheme.primary.withValues(alpha: 0.1);
            }
            return Colors.transparent;
          }),
          overlayColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.pressed)) {
              return scheme.onSurface.withValues(alpha: 0.1);
            }
            if (states.contains(WidgetState.focused)) {
              return scheme.primary.withValues(alpha: 0.14);
            }
            if (states.contains(WidgetState.hovered)) {
              return scheme.onSurface.withValues(alpha: 0.06);
            }
            return null;
          }),
          iconSize: const WidgetStatePropertyAll<double>(17),
          minimumSize: const WidgetStatePropertyAll<Size>(Size(30, 30)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const WidgetStatePropertyAll<EdgeInsets>(
            EdgeInsets.all(AppSpacing.xs + 1),
          ),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                profile?.number('radii', 'control', AppRadius.md) ??
                    AppRadius.md,
              ),
            ),
          ),
        ),
      ),

      // ── 卡片：靠表面明度差立住层级，浅色仅留极弱收边 ────────────────────
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: scheme.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'card', AppRadius.lg) ?? AppRadius.lg,
          ),
          side: BorderSide(
            color: isLight
                ? scheme.onSurface.withValues(alpha: 0.06)
                : Colors.transparent,
          ),
        ),
      ),

      // ── 对话框：居中浮层，标题走显示字体 ────────────────────────────
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        elevation: 7,
        shadowColor: scheme.shadow.withValues(alpha: isLight ? 0.2 : 0.5),
        barrierColor: scheme.scrim.withValues(alpha: isLight ? 0.28 : 0.55),
        insetPadding: const EdgeInsets.all(AppSpacing.xxl),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'panel', AppRadius.xl) ?? AppRadius.xl,
          ),
        ),
        titleTextStyle: themed.headlineSmall,
        contentTextStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.body,
          height: 1.65,
          color: scheme.onSurfaceVariant,
        ),
      ),
      // 表面令牌供自定义组件按亮度取用。
      // ── 菜单：带阴影的浮层 ──────────────────────────────────────────
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shadowColor: isLight ? const Color(0x33000000) : Colors.black,
        textStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.footnote,
          height: 1.5,
          color: scheme.onSurface,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
        ),
      ),

      // ── 提示：深底浅字，小圆角 ──────────────────────────────────────
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 420),
        decoration: BoxDecoration(
          color: scheme.inverseSurface.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'compact', AppRadius.xs) ?? AppRadius.xs,
          ),
          boxShadow: isLight ? AppElevation.popover : null,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 5,
        ),
        textStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.footnote,
          height: 1.35,
          color: scheme.onInverseSurface,
        ),
      ),

      // ── 消息条：浮起于底部 ──────────────────────────────────────────
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isLight
            ? scheme.inverseSurface
            : scheme.surfaceContainerLowest,
        contentTextStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.callout,
          height: 1.5,
          color: isLight ? scheme.onInverseSurface : scheme.onSurface,
        ),
        actionTextColor: isLight ? scheme.inversePrimary : scheme.primary,
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        insetPadding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          0,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
        ),
      ),

      // ── 滚动条：贴在内容块最外缘，与内容保持留白 ──────────────────
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll<double>(AppScrollbar.thickness),
        radius: AppScrollbar.radius,
        thumbColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          final double alpha = states.contains(WidgetState.hovered)
              ? 0.42
              : 0.2;
          return scheme.onSurface.withValues(alpha: alpha);
        }),
        trackColor: const WidgetStatePropertyAll<Color?>(Colors.transparent),
        // 交叉轴留白为 0：拇指外缘与滚动区外缘重合；主轴留白避免拇指顶到两端。
        // 内容与该外缘的距离由滚动区自己的内边距给到（至少 AppScrollbar.gap）。
        crossAxisMargin: AppScrollbar.edgeInset,
        mainAxisMargin: AppScrollbar.endMargin,
      ),

      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        circularTrackColor: scheme.primary.withValues(alpha: 0.14),
        linearTrackColor: scheme.primary.withValues(alpha: 0.14),
        linearMinHeight: 3,
      ),

      listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        selectedColor: scheme.primary,
        selectedTileColor: scheme.primary.withValues(alpha: 0.09),
        dense: true,
        minVerticalPadding: AppSpacing.sm,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'small', AppRadius.sm) ?? AppRadius.sm,
          ),
        ),
      ),

      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.xl),
          ),
        ),
      ),

      // ── 分段控件：容器底色 + 选中块 ─────────────────────────────────
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          animationDuration: buttonAnimation,
          backgroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.selected)) {
              return isLight
                  ? scheme.surfaceContainerLowest
                  : scheme.surfaceContainerHigh;
            }
            return Colors.transparent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.32);
            }
            if (states.contains(WidgetState.selected)) {
              return scheme.onSurface;
            }
            return scheme.onSurfaceVariant;
          }),
          overlayColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.hovered)) {
              return scheme.onSurface.withValues(alpha: 0.04);
            }
            return null;
          }),
          side: WidgetStatePropertyAll<BorderSide>(
            BorderSide(
              color: scheme.onSurface.withValues(alpha: isLight ? 0.07 : 0.06),
            ),
          ),
          minimumSize: const WidgetStatePropertyAll<Size>(
            Size(0, AppControlHeight.segment),
          ),
          padding: const WidgetStatePropertyAll<EdgeInsets>(
            EdgeInsets.symmetric(horizontal: AppSpacing.md),
          ),
          textStyle: WidgetStatePropertyAll<TextStyle>(
            TextStyle(
              fontFamily: resolvedFont,
              fontFamilyFallback: bodyFallback,
              fontSize: AppTextSize.callout,
              fontWeight: FontWeight.w500,
              letterSpacing: 0,
            ),
          ),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                profile?.number('radii', 'compact', AppRadius.xs) ??
                    AppRadius.xs,
              ),
            ),
          ),
        ),
      ),

      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          return states.contains(WidgetState.selected)
              ? scheme.onPrimary
              : null;
        }),
        trackColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.selected)) {
            return scheme.primary;
          }
          return scheme.surfaceContainerHighest;
        }),
        trackOutlineColor: const WidgetStatePropertyAll<Color?>(
          Colors.transparent,
        ),
      ),

      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: BorderSide(color: scheme.outline, width: 1.4),
        fillColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          return states.contains(WidgetState.selected)
              ? scheme.primary
              : Colors.transparent;
        }),
        checkColor: WidgetStatePropertyAll<Color>(scheme.onPrimary),
        visualDensity: VisualDensity.compact,
      ),

      sliderTheme: SliderThemeData(
        activeTrackColor: scheme.primary,
        inactiveTrackColor: scheme.outlineVariant,
        thumbColor: Colors.white,
        overlayColor: scheme.primary.withValues(alpha: 0.12),
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: 7,
          elevation: 1,
        ),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),

      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        side: BorderSide(
          color: isLight
              ? scheme.onSurface.withValues(alpha: 0.07)
              : Colors.transparent,
        ),
        labelStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.footnote,
          color: scheme.onSurface,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 0,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            profile?.number('radii', 'control', AppRadius.md) ?? AppRadius.md,
          ),
        ),
        deleteIconColor: scheme.onSurfaceVariant,
      ),

      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll<Color>(
            scheme.surfaceContainerLowest,
          ),
          surfaceTintColor: const WidgetStatePropertyAll<Color>(
            Colors.transparent,
          ),
          elevation: const WidgetStatePropertyAll<double>(8),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                profile?.number('radii', 'control', AppRadius.md) ??
                    AppRadius.md,
              ),
            ),
          ),
          padding: const WidgetStatePropertyAll<EdgeInsets>(
            EdgeInsets.symmetric(vertical: AppSpacing.xs),
          ),
        ),
      ),

      // ── 标签栏：扁平下划线风格，与工作台/文件标签条视觉统一 ─────────────
      tabBarTheme: TabBarThemeData(
        dividerColor: scheme.outlineVariant,
        indicatorColor: scheme.primary,
        indicatorSize: TabBarIndicatorSize.label,
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        labelStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.body,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: TextStyle(
          fontFamily: resolvedFont,
          fontFamilyFallback: bodyFallback,
          fontSize: AppTextSize.body,
        ),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.hovered)) {
            return scheme.onSurface.withValues(alpha: isLight ? 0.04 : 0.06);
          }
          return null;
        }),
      ),

      // 表面令牌供自定义组件按亮度取用。
      extensions: <ThemeExtension<dynamic>>[
        ?profile,
        NotemarkSurfaces(
          chrome: chrome,
          canvas: canvas,
          raised: scheme.surfaceContainerLowest,
          subtle: scheme.surfaceContainerLow,
          sunken: scheme.surfaceContainerHighest,
          line: scheme.outlineVariant,
          selection:
              profile?.color(
                brightness,
                'selection',
                scheme.primaryContainer,
              ) ??
              scheme.primaryContainer,
          onSelection:
              profile?.color(brightness, 'onSelection', scheme.primary) ??
              scheme.primary,
          cardShadow: cardShadow,
          cardHoverShadow: cardHoverShadow,
          popoverShadow: popoverShadow,
          railSelected: scheme.primary.withValues(
            alpha: isLight ? 0.105 : 0.16,
          ),
        ),
      ],
    );
  }

  static TextTheme _profileTextTheme(
    TextTheme base,
    NotemarkThemeProfile? profile,
  ) {
    if (profile == null) return base;
    TextStyle? size(TextStyle? style, String key) => style?.copyWith(
      fontSize: profile.number('styles', key, style.fontSize ?? 14),
    );
    return base.copyWith(
      headlineSmall: size(base.headlineSmall, 'headlineSmallSize'),
      titleLarge: size(base.titleLarge, 'titleLargeSize'),
      titleMedium: size(base.titleMedium, 'titleMediumSize'),
      bodyMedium: size(base.bodyMedium, 'bodyMediumSize'),
      bodySmall: size(base.bodySmall, 'bodySmallSize'),
      labelLarge: size(base.labelLarge, 'labelLargeSize'),
      labelMedium: size(base.labelMedium, 'labelMediumSize'),
      labelSmall: size(base.labelSmall, 'labelSmallSize'),
    );
  }

  static TextStyle _buttonText(ColorScheme scheme) {
    return TextStyle(
      fontFamily: bodyFont,
      fontFamilyFallback: bodyFallback,
      fontSize: AppTextSize.callout,
      fontWeight: FontWeight.w500,
      letterSpacing: 0,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      color: scheme.onSurface,
    );
  }

  static TextTheme _textTheme(ColorScheme scheme) {
    // 中文标题与正文保持零字距。
    TextStyle display(
      double size, {
      double height = 1.2,
      FontWeight weight = FontWeight.w600,
      double tracking = 0,
    }) {
      return TextStyle(
        fontFamily: displayFont,
        fontFamilyFallback: displayFallback,
        fontSize: size,
        height: height,
        fontWeight: weight,
        letterSpacing: tracking,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        color: scheme.onSurface,
      );
    }

    TextStyle sans(
      double size, {
      FontWeight weight = FontWeight.w400,
      double height = 1.65,
      double tracking = 0,
    }) {
      return TextStyle(
        fontFamily: bodyFont,
        fontFamilyFallback: bodyFallback,
        fontSize: size,
        height: height,
        fontWeight: weight,
        letterSpacing: tracking,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        color: scheme.onSurface,
      );
    }

    return TextTheme(
      displayLarge: display(AppTextSize.display, height: 1.2, tracking: -0.6),
      displayMedium: display(AppTextSize.display, height: 1.2, tracking: -0.6),
      displaySmall: display(AppTextSize.pageTitle, height: 1.28, tracking: -0.3),
      headlineLarge: display(AppTextSize.pageTitle, height: 1.28, tracking: -0.3),
      headlineMedium: display(AppTextSize.pageTitle, height: 1.28, tracking: -0.3),
      headlineSmall: display(AppTextSize.pageTitle, height: 1.28, tracking: -0.3),
      titleLarge: sans(
        AppTextSize.sectionTitle,
        weight: FontWeight.w600,
        height: 1.4,
      ),
      titleMedium: sans(
        AppTextSize.cardTitle,
        weight: FontWeight.w500,
        height: 1.4,
      ),
      titleSmall: sans(AppTextSize.body, weight: FontWeight.w500, height: 1.4),
      bodyLarge: sans(AppTextSize.body, height: 1.5),
      bodyMedium: sans(AppTextSize.body, height: 1.5),
      bodySmall: sans(AppTextSize.callout, height: 1.5),
      labelLarge: sans(
        AppTextSize.callout,
        weight: FontWeight.w500,
        height: 1.4,
      ),
      labelMedium: sans(
        AppTextSize.footnote,
        weight: FontWeight.w500,
        height: 1.4,
      ),
      labelSmall: sans(
        AppTextSize.footnote,
        weight: FontWeight.w500,
        height: 1.4,
      ),
    ).apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);
  }
}

/// 表面令牌：供自定义组件按当前亮度取到与主题一致的材质与阴影。
///
/// 这些值随主题构建，避免组件内重复判断亮度。
@immutable
class NotemarkSurfaces extends ThemeExtension<NotemarkSurfaces> {
  const NotemarkSurfaces({
    required this.chrome,
    required this.canvas,
    required this.raised,
    required this.subtle,
    required this.sunken,
    required this.line,
    required this.selection,
    required this.onSelection,
    required this.cardShadow,
    required this.cardHoverShadow,
    required this.popoverShadow,
    this.railSelected,
  });

  /// 侧栏、工具栏与状态栏底色。
  final Color chrome;

  /// 内容画布底色。
  final Color canvas;

  /// 抬升表面：卡片、列表容器。
  final Color raised;

  /// 次级表面：卡片内部的窄条、列表内嵌区块。
  final Color subtle;

  /// 下沉表面：分组容器、分段控件底。
  final Color sunken;

  /// 分隔线颜色。
  final Color line;

  /// 选中项背景。
  final Color selection;

  /// 选中态上的前景色。
  final Color onSelection;

  /// 活动栏选中项底色：品牌色浅淡叠层，与列表行的选中底同源。
  ///
  /// 用表面色差一档做选中时，图标条本身很窄，选中与悬停几乎看不出来；
  /// 改由品牌色叠层后，选中项在深浅主题下都明确可见。
  final Color? railSelected;

  final List<BoxShadow> cardShadow;

  /// 可交互卡片悬停时的阴影。
  final List<BoxShadow> cardHoverShadow;
  final List<BoxShadow> popoverShadow;

  @override
  NotemarkSurfaces copyWith({
    Color? chrome,
    Color? canvas,
    Color? raised,
    Color? subtle,
    Color? sunken,
    Color? line,
    Color? selection,
    Color? onSelection,
    List<BoxShadow>? cardShadow,
    List<BoxShadow>? cardHoverShadow,
    List<BoxShadow>? popoverShadow,
    Color? railSelected,
  }) {
    return NotemarkSurfaces(
      chrome: chrome ?? this.chrome,
      canvas: canvas ?? this.canvas,
      raised: raised ?? this.raised,
      subtle: subtle ?? this.subtle,
      sunken: sunken ?? this.sunken,
      line: line ?? this.line,
      selection: selection ?? this.selection,
      onSelection: onSelection ?? this.onSelection,
      cardShadow: cardShadow ?? this.cardShadow,
      cardHoverShadow: cardHoverShadow ?? this.cardHoverShadow,
      popoverShadow: popoverShadow ?? this.popoverShadow,
      railSelected: railSelected ?? this.railSelected,
    );
  }

  @override
  NotemarkSurfaces lerp(ThemeExtension<NotemarkSurfaces>? other, double t) {
    if (other is! NotemarkSurfaces) {
      return this;
    }
    return NotemarkSurfaces(
      chrome: Color.lerp(chrome, other.chrome, t) ?? chrome,
      canvas: Color.lerp(canvas, other.canvas, t) ?? canvas,
      raised: Color.lerp(raised, other.raised, t) ?? raised,
      subtle: Color.lerp(subtle, other.subtle, t) ?? subtle,
      sunken: Color.lerp(sunken, other.sunken, t) ?? sunken,
      line: Color.lerp(line, other.line, t) ?? line,
      selection: Color.lerp(selection, other.selection, t) ?? selection,
      onSelection: Color.lerp(onSelection, other.onSelection, t) ?? onSelection,
      railSelected:
          Color.lerp(railSelected, other.railSelected, t) ??
          (t < 0.5 ? railSelected : other.railSelected),
      cardShadow: t < 0.5 ? cardShadow : other.cardShadow,
      cardHoverShadow: t < 0.5 ? cardHoverShadow : other.cardHoverShadow,
      popoverShadow: t < 0.5 ? popoverShadow : other.popoverShadow,
    );
  }
}

/// 便捷访问：`context.surfaces`。
extension NotemarkSurfacesX on BuildContext {
  NotemarkSurfaces get surfaces {
    final NotemarkSurfaces? extension = Theme.of(this)
        .extension<NotemarkSurfaces>();
    if (extension != null) {
      return extension;
    }
    final ColorScheme scheme = Theme.of(this).colorScheme;
    return NotemarkSurfaces(
      chrome: scheme.surfaceContainer,
      canvas: scheme.surface,
      raised: scheme.surfaceContainerLowest,
      subtle: scheme.surfaceContainerLow,
      sunken: scheme.surfaceContainerHighest,
      line: scheme.outlineVariant,
      selection: scheme.primary,
      onSelection: scheme.onPrimary,
      cardShadow: const <BoxShadow>[],
      cardHoverShadow: const <BoxShadow>[],
      popoverShadow: const <BoxShadow>[],
      railSelected: scheme.surfaceContainerHighest,
    );
  }
}
