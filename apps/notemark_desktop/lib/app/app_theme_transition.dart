import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 全窗口主题过渡：保留当前画面，在新主题上淡出；页面状态和交互持续保留。
///
/// 主题只应用一次，过渡帧由合成层处理，自定义绘制与弹层共享同一次切换。
class AppThemeTransition extends StatefulWidget {
  const AppThemeTransition({
    super.key,
    required this.theme,
    required this.child,
  });

  final ThemeData theme;
  final Widget child;

  @override
  State<AppThemeTransition> createState() => _AppThemeTransitionState();
}

class _AppThemeTransitionState extends State<AppThemeTransition>
    with SingleTickerProviderStateMixin {
  final GlobalKey _boundaryKey = GlobalKey();
  late ThemeData _theme = widget.theme;
  ui.Image? _snapshot;
  Size? _viewSize;
  double _pixelRatio = 1;
  bool _reduced = false;
  int _revision = 0;

  /// 拖动期间是否把悬停反馈压成静止态。
  ///
  /// 本层自己会套一层 [Theme] 承载过渡主题，应用根的 [NotemarkDragScope]
  /// 在外面那层主题里做的抑制会被这一层整棵盖掉。这里跟随拖拽会话，把同一份
  /// 抑制主题叠在过渡主题上，页面实际使用的主题才在拖动期间没有悬停反馈；
  /// 只切主题数据，不增删控件，正在进行的拖动手势不被打断。
  bool _suppressingHover = NotemarkDragSession.isSuppressing;
  late final VoidCallback _dragUnsubscribe;

  late final AnimationController _controller;
  late final Animation<double> _opacity = _controller
      .drive(CurveTween(curve: AppDuration.easeStandard))
      .drive(Tween<double>(begin: 1, end: 0));

  @override
  void initState() {
    super.initState();
    _dragUnsubscribe = NotemarkDragSession.addListener(_onDragSessionChanged);
    _controller = AnimationController(
      vsync: this,
      duration: AppDuration.slow,
      value: 1,
    )..addStatusListener(_onAnimationStatus);
  }

  void _onDragSessionChanged() {
    if (!mounted) return;
    final bool suppressing = NotemarkDragSession.isSuppressing;
    if (suppressing == _suppressingHover) return;
    setState(() => _suppressingHover = suppressing);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Size size = MediaQuery.sizeOf(context);
    _pixelRatio = MediaQuery.devicePixelRatioOf(context);
    _reduced = AppMotion.reduced(context);
    if (_reduced || (_viewSize != null && _viewSize != size)) {
      _applyImmediately();
    }
    _viewSize = size;
  }

  @override
  void didUpdateWidget(covariant AppThemeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.theme == widget.theme) return;
    if (_reduced) {
      _applyImmediately();
      return;
    }
    if (_theme == widget.theme) {
      ++_revision;
      if (_snapshot != null) _controller.forward();
      return;
    }
    final int revision = ++_revision;
    _controller.stop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _revision) return;
      unawaited(_captureAndSwitch(revision));
    });
  }

  Future<void> _captureAndSwitch(int revision) async {
    final RenderRepaintBoundary? boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    ui.Image? image;
    try {
      if (boundary != null && boundary.hasSize && !boundary.size.isEmpty) {
        image = await boundary.toImage(pixelRatio: _pixelRatio);
      }
    } catch (_) {
      // 画面尚不可读取时直接应用主题，保持主题设置与界面一致。
    }
    if (!mounted || revision != _revision) {
      image?.dispose();
      return;
    }
    setState(() {
      if (image == null) {
        _applyImmediately();
      } else {
        _releaseSnapshot();
        _snapshot = image;
        _theme = widget.theme;
        _controller.forward(from: 0);
      }
    });
  }

  void _applyImmediately() {
    ++_revision;
    _controller.stop();
    _theme = widget.theme;
    _releaseSnapshot();
  }

  void _releaseSnapshot() {
    final ui.Image? previous = _snapshot;
    _snapshot = null;
    if (previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _snapshot != null) {
      setState(_releaseSnapshot);
    }
  }

  @override
  void dispose() {
    ++_revision;
    _dragUnsubscribe();
    _controller.dispose();
    _snapshot?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 拖动期间叠上悬停抑制主题：本层在应用根内部，外层主题的抑制会被这里
    // 覆盖掉，两份数据必须一致，页面实际使用的主题才没有悬停反馈。
    final ThemeData contentTheme = _suppressingHover
        ? notemarkHoverFreeTheme(_theme)
        : _theme;
    return RepaintBoundary(
      key: _boundaryKey,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Theme(data: contentTheme, child: widget.child),
          if (_snapshot != null)
            Positioned.fill(
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: FadeTransition(
                    key: const ValueKey<String>('app-theme-transition-overlay'),
                    opacity: _opacity,
                    child: RawImage(
                      image: _snapshot,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
