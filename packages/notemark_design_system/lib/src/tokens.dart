import 'package:material_ui/material_ui.dart';

/// 设计令牌：间距。
///
/// 以 4 为基础栅格；页面级留白使用 [xl] 与 [xxl]，
/// 让内容与窗口边缘保持明显距离。
abstract final class AppSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;
  static const double huge = 64;
}

/// 设计令牌：圆角。
///
/// 连续圆角分级：[xs] 图标块与小控件、[sm] 输入框与按钮、
/// [md] 列表项与中等面板、[lg] 内容卡片、[xl] 浮层窗口、[pill] 胶囊。
/// [capsule] 专用于悬浮在内容之上的对话输入卡片：单行时约等于高度的一半，
/// 多行展开后仍保持大圆角而不会退化成普通输入框。
abstract final class AppRadius {
  static const double xs = 6;
  static const double sm = 8;
  static const double md = 10;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 20;
  static const double workspaceTab = 11;
  static const double capsule = 24;
  static const double pill = 980;
}

/// 设计令牌：控件高度。
///
/// 列表行固定两档高度，保证跨页面的垂直节奏一致；
/// 框架条各占固定高度，不参与内容滚动。
abstract final class AppControlHeight {
  static const double small = 28;
  static const double regular = 32;
  static const double large = 38;

  /// 紧凑列表行：单行文字 + 小图标。
  static const double listRow = 40;

  /// 常规列表行：标题 + 副标题。
  static const double listRowComfortable = 48;

  static const double titleBar = 34;
  static const double toolbar = 32;
  static const double tabStrip = 48;
  static const double tabPill = 34;
  static const double statusBar = 24;
  static const double iconButton = 30;
  static const double listSearch = 30;
  static const double sidebarRow = 32;

  /// 胶囊筛选与工具栏标签的高度。
  static const double chip = 26;
  static const double segment = 30;
}

/// 设计令牌：滚动内容贴住固定底栏时的渐进渐隐带。
///
/// 对话正文滚到输入区上方时，最后这一段距离内由不透明渐变到全透明，
/// 让输入区悬浮在内容之上而不产生硬边裁切。
abstract final class AppContentFade {
  /// 消息正文底部渐隐带高度：够覆盖输入卡片上方的留白，又不吞掉整段正文。
  static const double conversation = 96;

  /// 输入卡片与正文渐隐带之间保留的呼吸距离。
  static const double gap = AppSpacing.md;
}

/// 设计令牌：滚动条。
///
/// 拇指贴在滚动区的最外缘：[edgeInset] 固定为 0，拇指外缘与滚动区外缘重合，
/// 两端各留 [endMargin] 避免顶到圆角。内容与外缘之间至少留 [gap]：纵向滚动
/// 区的内容右侧、横向滚动区的内容底部，由滚动区自身的内边距给到（列表行自带
/// 的内边距同样计入）。
///
/// 多行文本域内部由 [EditableText] 自带滚动条，盒子会随 `contentPadding`
/// 内缩，因此文本域统一走 `NotemarkTextArea`，以 [gap] 作为内容右侧内边距，
/// 由外层滚动条贴控件外缘绘制。
abstract final class AppScrollbar {
  /// 滚动条拇指宽度（深色与浅色主题同宽）。
  static const double thickness = 7;

  /// 拇指圆角。
  static const Radius radius = Radius.circular(4);

  /// 内容与滚动区外缘之间留出的最小间距。
  static const double gap = AppSpacing.lg;

  /// 拇指两端与滚动区上下边缘的留白，避免顶到圆角。
  static const double endMargin = 14;

  /// 拇指与外缘的距离：0 表示拇指外缘与滚动区外缘重合。
  static const double edgeInset = 0;

  /// 悬浮在滚动区之上的控件（浮层、贴边按钮、徽标）与滚动区外缘的最小距离。
  ///
  /// 拇指贴着外缘绘制，悬浮控件只按 [gap] 之类的通用留白摆放时会与拇指贴在一起；
  /// 这里把「拇指宽度 + 一层正常间距」作为避让距离，控件边缘与拇指内缘之间
  /// 才会留下可辨的空白。
  static const double floatingInset = thickness + AppSpacing.sm;
}

/// 设计令牌：页面容器。
///
/// 内容宽度分三档：宽页面承载工作台与列表，标准页承载检索与待办，
/// 紧凑页承载表单与设置；左右留白随窗口宽度收缩，中间栏永不被挤压。
abstract final class AppLayout {
  static const double wide = 1040;
  static const double standard = 880;
  static const double compact = 820;

  static const double gutterDesktop = AppSpacing.xxxl;
  static const double gutterTablet = AppSpacing.xxl;
  static const double gutterNarrow = AppSpacing.lg + AppSpacing.xs;

  /// 页面上下留白：顶部与页头留出呼吸，底部随滚动内容收尾。
  static const double pageTop = AppSpacing.xxl;
  static const double pageBottom = AppSpacing.xxl;

  /// 窄窗口断点：低于此宽度时左右留白收缩、页头操作换行。
  static const double narrowBreakpoint = 720;
  static const double tabletBreakpoint = 1120;

  /// 侧栏两档宽度：展开承载分组导航，折叠只保留图标。
  static const double sidebarExpanded = 144;
  static const double sidebarCollapsed = 52;

  /// 列表导航面板宽度：默认与拖动范围。
  static const double listPanel = 220;
  static const double listPanelMin = 200;
  static const double listPanelMax = 400;
  static const double assistantPanel = 320;
  static const double assistantPanelMin = 260;

  /// 对话输入卡片的最大宽度：超出后居中收敛，不再随窗口拉成通栏。
  static const double assistantComposer = 768;
  static const double editorMin = 360;
  static const double editorContentMax = 1000;
  static const double editorOutline = 220;
  static const double editorOutlineMin = 180;

  /// 侧边抽屉的默认宽度与最大宽度。
  static const double sheetWidth = 420;
  static const double sheetMaxWidth = 520;

  /// 设置页左侧分区索引的宽度。
  static const double settingsRail = 196;
}

/// 设计令牌：动效时长与曲线。
///
/// 进入用减速曲线，退出约为进入的 65%；时长收敛为三档，
/// 组件内不再出现各自定义的毫秒数。
abstract final class AppDuration {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration normal = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 280);

  /// 时长是否为零：交叉淡入、图标切换这类过渡在零时长下直接换内容。
  static bool isZero(Duration duration) => duration <= Duration.zero;

  /// 减速曲线：快速启动、平缓收束，不产生回弹。
  static const Cubic easeStandard = Cubic(0.22, 0.68, 0.18, 1);

  /// 进入曲线：用于面板与弹层的展开。
  static const Cubic easeEnter = Cubic(0.2, 0, 0, 1);

  /// 离开曲线：时长为进入的 65%。
  static const Cubic easeExit = Cubic(0.4, 0, 1, 1);
}

/// 动效的运行时策略。
///
/// 系统开启「减少动态效果」后统一归零，只保留最终状态；
/// 所有过渡都应经过这里取时长，避免个别动画绕过该设置。
abstract final class AppMotion {
  static bool reduced(BuildContext context) {
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  static Duration of(BuildContext context, Duration duration) {
    return reduced(context) ? Duration.zero : duration;
  }

  /// 退出时长：约为进入时长的 65%，过渡收得比展开快。
  static Duration exitOf(Duration duration) =>
      Duration(microseconds: (duration.inMicroseconds * 0.65).round());

  /// 列表交错进入的步长。
  static const Duration staggerStep = Duration(milliseconds: 16);

  /// 参与交错的最大条数：更长的列表保持同屏直接出现。
  static const int staggerMaxCount = 8;

  /// 单条列表进入的总时长（含延迟）。
  static Duration stagger(BuildContext context, int order) {
    if (reduced(context)) {
      return Duration.zero;
    }
    final int steps = order.clamp(0, staggerMaxCount - 1);
    return AppDuration.fast + staggerStep * steps;
  }

  /// 交错延迟在总时长中的起始比例。
  static double staggerBegin(int order) {
    final int steps = order.clamp(0, staggerMaxCount - 1);
    if (steps == 0) {
      return 0;
    }
    final int total =
        AppDuration.fast.inMilliseconds + staggerStep.inMilliseconds * steps;
    return (staggerStep.inMilliseconds * steps) / total;
  }
}

/// 设计令牌：阴影。
///
/// 浅色依赖两层阴影建立卡片与画布的分离；深色改用表面明度差，
/// 这些值在深色主题下为空列表。
abstract final class AppElevation {
  /// 卡片以细边界和近距离暖灰阴影区分层级。
  static const List<BoxShadow> card = <BoxShadow>[
    BoxShadow(color: Color(0x0B392B1B), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x06392B1B), blurRadius: 12, offset: Offset(0, 4)),
  ];

  /// 可交互卡片悬停：只加一层极浅的外扩，不产生漂浮感。
  static const List<BoxShadow> cardHover = <BoxShadow>[
    BoxShadow(color: Color(0x10392B1B), blurRadius: 4, offset: Offset(0, 2)),
    BoxShadow(color: Color(0x0D392B1B), blurRadius: 14, offset: Offset(0, 4)),
  ];

  /// 浮层：弹出菜单与下拉。
  static const List<BoxShadow> popover = <BoxShadow>[
    BoxShadow(color: Color(0x14392B1B), blurRadius: 8, offset: Offset(0, 2)),
    BoxShadow(color: Color(0x1B392B1B), blurRadius: 36, offset: Offset(0, 14)),
  ];

  /// 侧边抽屉：只向左投射，强调从右侧推入。
  static const List<BoxShadow> sheet = <BoxShadow>[
    BoxShadow(color: Color(0x1F000000), blurRadius: 48, offset: Offset(-16, 0)),
  ];

  /// 模态：对话框。
  static const List<BoxShadow> modal = <BoxShadow>[
    BoxShadow(color: Color(0x40231F1A), blurRadius: 60, offset: Offset(0, 24)),
  ];
}

/// 设计令牌：排版尺寸。
///
/// 正文 14、辅助 13、行标题 15、区块标题 20、页面标题 22。
/// 标题与正文的对比靠字号与字重建立，
/// 不再依赖额外的中间字号。页面报头在 [pageTitle] 之上再提一档（26），
/// 作为每页的开篇标题。
abstract final class AppTextSize {
  /// 首屏标题：工作台大标题与关键数值。
  static const double display = 32;

  /// 页面标题。
  static const double pageTitle = 22;

  /// 页面报头标题：比 [pageTitle] 再提一档，用于每页开篇标题。
  static const double pageHeader = 26;

  /// 区块标题。
  static const double sectionTitle = 20;

  /// 卡片与列表标题。
  static const double cardTitle = 15;

  /// 正文。
  static const double body = 14;

  /// 辅助正文：按钮、标签、元信息。
  static const double callout = 13;

  /// 说明文字：脚注、时间戳、状态栏。低于此字号不再出现。
  static const double footnote = 12;
}

/// 语义色调：用于图标块与状态点。
///
/// 每个色调在浅色与深色下分别取值，保证图标在两种背景上都清晰。
enum AppTone { blue, green, orange, pink, purple, red, teal, indigo, gray }

/// 色调取值表。
abstract final class AppToneColor {
  static Color of(AppTone tone, Brightness brightness) {
    final bool dark = brightness == Brightness.dark;
    return switch (tone) {
      AppTone.blue => dark ? AppPalette.darkAccent : AppPalette.lightAccent,
      AppTone.green => dark ? AppPalette.darkSuccess : AppPalette.lightSuccess,
      AppTone.orange => dark ? AppPalette.darkWarning : AppPalette.lightWarning,
      AppTone.pink => dark ? const Color(0xFFE89AA4) : const Color(0xFFAC5367),
      AppTone.purple => dark ? AppPalette.darkViolet : AppPalette.lightViolet,
      AppTone.red => dark ? AppPalette.darkDanger : AppPalette.lightDanger,
      AppTone.teal => dark ? const Color(0xFF85C4BF) : const Color(0xFF347A77),
      AppTone.indigo =>
        dark ? const Color(0xFF9DACD6) : const Color(0xFF526790),
      AppTone.gray =>
        dark ? AppPalette.darkInkSecondary : AppPalette.lightInkSecondary,
    };
  }
}

/// 视觉主题调色板。
///
/// 低色偏三档中性表面建立前后层级，陶土色仅用于核心激活态与重点强调。
abstract final class AppPalette {
  static const Color lightCanvas = Color(0xFFF4F4F2);
  static const Color lightChrome = Color(0xFFEBEBE8);
  static const Color lightRaised = Color(0xFFFFFFFF);
  static const Color lightSubtle = Color(0xFFF8F8F7);
  static const Color lightSunken = Color(0xFFE6E6E3);
  static const Color lightInk = Color(0xFF1C1B19);
  static const Color lightInkSecondary = Color(0xFF575650);
  static const Color lightInkTertiary = Color(0xFF6E6D66);
  static const Color lightInkDisabled = Color(0xFF94928B);
  static const Color lightLine = Color(0xFFE5E5E1);
  static const Color lightLineStrong = Color(0xFFCFCFC8);
  static const Color lightAccent = Color(0xFFAC4E32);
  static const Color lightAccentPressed = Color(0xFF923A22);
  static const Color lightAccentSoft = Color(0xFFF7E8DF);
  static const Color lightOnAccent = Color(0xFFFFFFFF);
  static const Color lightSuccess = Color(0xFF397157);
  static const Color lightWarning = Color(0xFF93621C);
  static const Color lightDanger = Color(0xFFB74340);
  static const Color lightViolet = Color(0xFF77618D);
  static const Color lightTitleBar = Color(0xFFE6E6E3);
  static const Color lightTitleBarInactive = Color(0xFFEFEFEC);
  static const Color lightSelection = lightAccentSoft;
  static const Color lightOnSelection = lightAccent;

  static const Color darkCanvas = Color(0xFF151514);
  static const Color darkChrome = Color(0xFF10100F);
  static const Color darkRaised = Color(0xFF1E1E1C);
  static const Color darkSubtle = Color(0xFF191917);
  static const Color darkSunken = Color(0xFF121211);
  static const Color darkInk = Color(0xFFF4F4F0);
  static const Color darkInkSecondary = Color(0xFFA8A7A0);
  static const Color darkInkTertiary = Color(0xFF87867F);
  static const Color darkInkDisabled = Color(0xFF6E6D67);
  static const Color darkLine = Color(0xFF2D2D2A);
  static const Color darkLineStrong = Color(0xFF42423D);
  static const Color darkAccent = Color(0xFFEE9876);
  static const Color darkAccentPressed = Color(0xFFF7AC8A);
  static const Color darkAccentSoft = Color(0xFF3B2821);
  static const Color darkOnAccent = Color(0xFF261710);
  static const Color darkSuccess = Color(0xFF8BC6A0);
  static const Color darkWarning = Color(0xFFE6B970);
  static const Color darkDanger = Color(0xFFFA9388);
  static const Color darkViolet = Color(0xFFB5A1CF);
  static const Color darkTitleBar = Color(0xFF0D0D0C);
  static const Color darkTitleBarInactive = Color(0xFF181817);
  static const Color darkSelection = darkAccentSoft;
  static const Color darkOnSelection = darkAccent;

  static ColorScheme lightScheme() {
    return const ColorScheme(
      brightness: Brightness.light,
      primary: lightAccent,
      onPrimary: lightOnAccent,
      primaryContainer: lightAccentSoft,
      onPrimaryContainer: lightAccentPressed,
      secondary: lightInkSecondary,
      onSecondary: Colors.white,
      secondaryContainer: lightSunken,
      onSecondaryContainer: lightInk,
      tertiary: lightWarning,
      onTertiary: Colors.white,
      tertiaryContainer: Color(0xFFFDF2DF),
      onTertiaryContainer: lightWarning,
      error: lightDanger,
      onError: Colors.white,
      errorContainer: Color(0xFFFCE7E9),
      onErrorContainer: lightDanger,
      surface: lightRaised,
      onSurface: lightInk,
      onSurfaceVariant: lightInkSecondary,
      surfaceContainerLowest: lightRaised,
      surfaceContainerLow: lightSubtle,
      surfaceContainer: lightRaised,
      surfaceContainerHigh: lightChrome,
      surfaceContainerHighest: lightSunken,
      outline: lightLineStrong,
      outlineVariant: lightLine,
      inverseSurface: lightInk,
      onInverseSurface: Color(0xFFF5F5F7),
      inversePrimary: darkAccent,
      shadow: Color(0x1F000000),
      scrim: Color(0x40231F1A),
      surfaceTint: Colors.transparent,
    );
  }

  static ColorScheme darkScheme() {
    return const ColorScheme(
      brightness: Brightness.dark,
      primary: darkAccent,
      onPrimary: darkOnAccent,
      primaryContainer: darkAccentSoft,
      onPrimaryContainer: darkAccent,
      secondary: darkInkSecondary,
      onSecondary: darkCanvas,
      secondaryContainer: darkSunken,
      onSecondaryContainer: darkInk,
      tertiary: darkWarning,
      onTertiary: Color(0xFF3A2A00),
      tertiaryContainer: Color(0xFF3D3100),
      onTertiaryContainer: darkWarning,
      error: darkDanger,
      onError: Color(0xFF3D0002),
      errorContainer: Color(0xFF4A0508),
      onErrorContainer: Color(0xFFFFB4AB),
      surface: darkRaised,
      onSurface: darkInk,
      onSurfaceVariant: darkInkSecondary,
      surfaceContainerLowest: darkRaised,
      surfaceContainerLow: darkSubtle,
      surfaceContainer: darkRaised,
      surfaceContainerHigh: darkChrome,
      surfaceContainerHighest: darkSunken,
      outline: darkLineStrong,
      outlineVariant: darkLine,
      inverseSurface: darkInk,
      onInverseSurface: darkCanvas,
      inversePrimary: lightAccent,
      shadow: Colors.black,
      scrim: Color(0x80000000),
      surfaceTint: Colors.transparent,
    );
  }
}
