import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Lucide 图标资产名到包内路径的映射。
///
/// 图标来自设计系统 `assets/icons/lucide` 目录下的 Lucide SVG 集合，
/// 命名与资源文件同名（不含扩展名）。
abstract final class LucideIcons {
  static const String _base =
      'packages/notemark_design_system/assets/icons/lucide';

  /// 已登记的图标名。未登记的名称按同名文件回退解析。
  static const Set<String> names = <String>{
    'activity',
    'align-center-horizontal',
    'align-end-horizontal',
    'align-horizontal-justify-center',
    'align-start-horizontal',
    'archive',
    'arrow-down',
    'arrow-left',
    'arrow-right',
    'arrow-up',
    'arrow-up-down',
    'badge',
    'ban',
    'battery',
    'bell',
    'bold',
    'book-open',
    'bot',
    'brain',
    'briefcase-business',
    'brush',
    'bug',
    'calendar',
    'calendar-days',
    'camera',
    'chart-no-axes-combined',
    'check',
    'chevron-down',
    'chevron-left',
    'chevron-right',
    'chevron-up',
    'circle',
    'circle-alert',
    'circle-check',
    'circle-minus',
    'circle-play',
    'circle-plus',
    'circle-stop',
    'circle-x',
    'clipboard-list',
    'clipboard-paste',
    'clock',
    'cloud',
    'cloud-check',
    'cloud-download',
    'cloud-off',
    'cloud-sync',
    'cloud-upload',
    'code',
    'columns-3',
    'contrast',
    'conversation-menu',
    'copy',
    'copy-plus',
    'database',
    'download',
    'edit',
    'ellipsis',
    'ellipsis-vertical',
    'eraser',
    'external-link',
    'eye',
    'eye-off',
    'file',
    'file-archive',
    'file-audio',
    'file-input',
    'file-plus',
    'file-text',
    'file-video',
    'filter',
    'focus',
    'folder',
    'folder-input',
    'folder-open',
    'folder-plus',
    'funnel',
    'git-branch',
    'grip-vertical',
    'globe',
    'hammer',
    'hand',
    'heading',
    'headphones',
    'heart',
    'history',
    'image',
    'image-off',
    'indent-decrease',
    'indent-increase',
    'infinity',
    'info',
    'italic',
    'key-round',
    'layout-grid',
    'library',
    'lightbulb',
    'link',
    'list',
    'list-checks',
    'list-filter',
    'list-ordered',
    'list-tree',
    'loader-circle',
    'lock',
    'lock-open',
    'maximize',
    'menu',
    'message-circle',
    'message-square',
    'mic',
    'minus',
    'monitor',
    'moon',
    'more-horizontal',
    'more-vertical',
    'mouse-pointer-2',
    'network',
    'package',
    'paint-bucket',
    'palette',
    'panel-left',
    'panel-left-close',
    'panel-right',
    'panel-right-close',
    'paperclip',
    'pause',
    'pen-line',
    'pencil',
    'pin',
    'play',
    'plus',
    'printer',
    'puzzle',
    'quote',
    'redo',
    'redo-2',
    'refresh',
    'refresh-ccw',
    'refresh-cw',
    'remove-formatting',
    'rocket',
    'rotate-ccw',
    'router',
    'rows-3',
    'save',
    'scan',
    'scan-qr-code',
    'scissors',
    'scroll-text',
    'search',
    'send',
    'settings',
    'shapes',
    'share',
    'share-2',
    'shield',
    'shield-check',
    'slash',
    'sliders-horizontal',
    'smartphone',
    'smile',
    'sparkles',
    'square',
    'square-function',
    'square-pen',
    'star',
    'strikethrough',
    'sun',
    'table',
    'table-cells-merge',
    'table-cells-split',
    'table-columns-split',
    'table-rows-split',
    'tag',
    'tags',
    'target',
    'terminal',
    'text-align-center',
    'text-align-end',
    'text-align-justify',
    'text-align-start',
    'trash',
    'trash-2',
    'triangle-alert',
    'truck',
    'type',
    'underline',
    'undo',
    'undo-2',
    'unlink',
    'upload',
    'user',
    'user-round',
    'users',
    'users-round',
    'video',
    'wifi',
    'wifi-off',
    'workflow',
    'wrench',
    'x',
    'zap',
    'zoom-in',
    'zoom-out',
  };

  /// 资产路径。
  static String assetPath(String name) => '$_base/$name.svg';

  /// 图标是否已登记。
  static bool contains(String name) => names.contains(name);
}

/// 渲染 Lucide 风格 SVG 图标。
///
/// 资源以 `currentColor` 描边，通过 [SvgPicture.colorFilter] 统一着色，
/// 因此图标随 [IconTheme] 与主题切换即时生效。图标资产缺失时退回中性的
/// 空心圆点，不留下空白格；语义标签默认交由外层控件（按钮文字、工具提示）
/// 承担，需要单独标注时传入 [semanticLabel]。
class LucideIcon extends StatelessWidget {
  const LucideIcon(
    this.name, {
    super.key,
    this.size = 18,
    this.color,
    this.strokeWidth = 1.5,
    this.semanticLabel,
  });

  /// 资产名，不含扩展名。
  final String name;

  /// 逻辑像素边长。
  final double size;

  /// 图标颜色；为 null 时继承当前 [IconThemeData]。
  final Color? color;

  /// 设计意图上的描边宽度。资产本身按 1.5 单位视框描边烘焙，
  /// 此处不改变绘制，只用于同组图标的意图标注。
  final double strokeWidth;

  /// 无障碍标签；为 null 时图标按装饰处理。
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // IconTheme.of 会把缺失的颜色补成固定黑色；局部仅覆盖 size 时不能采用它。
    // 必须订阅 IconTheme 变更，否则 const LucideIcon 在父级 IconTheme 换色时不会重建。
    final Color? explicitIconColor = context
        .dependOnInheritedWidgetOfExactType<IconTheme>()
        ?.data
        .color;
    final Color effective =
        color ??
        explicitIconColor ??
        theme.iconTheme.color ??
        theme.colorScheme.onSurface;
    // 输入框等控件会给图标槽设置最小尺寸，图形本身仍按指定大小居中。
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: size,
        child: SvgPicture.asset(
          LucideIcons.assetPath(name),
          width: size,
          height: size,
          semanticsLabel: semanticLabel,
          excludeFromSemantics: semanticLabel == null,
          colorFilter: ColorFilter.mode(effective, BlendMode.srcIn),
          errorBuilder:
              (BuildContext context, Object error, StackTrace? stackTrace) =>
                  SvgPicture.asset(
                    LucideIcons.assetPath('circle'),
                    width: size,
                    height: size,
                    excludeFromSemantics: true,
                    colorFilter: ColorFilter.mode(
                      effective.withValues(alpha: 0.45),
                      BlendMode.srcIn,
                    ),
                  ),
        ),
      ),
    );
  }
}
