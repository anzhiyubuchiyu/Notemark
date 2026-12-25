import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../features/assistant/active_editor_bridge.dart';
import '../infrastructure/main_window.dart';

import '../features/workbench/unsaved_document_guard.dart';
import 'about_notemark_dialog.dart';
import '../features/search/search_page.dart';
import '../features/settings/settings_page.dart';
import '../features/workbench/workbench_controller.dart';
import '../features/workbench/workbench_layout_templates_dialog.dart';
import '../features/shell/desktop_activity_bar.dart';
import '../features/files/files_page.dart';

/// 二级导航面板的展开状态，供标题栏按钮与外壳共用。
///
/// 展开与否由活动栏控制器持有并持久化；收起后面板不再占位，
/// 编辑区向左占满整行。
class DesktopSidebarController extends Notifier<bool> {
  @override
  bool build() => ref.watch(desktopActivityBarProvider).panelVisible;

  void toggle() => ref.read(desktopActivityBarProvider.notifier).togglePanel();
}

final desktopSidebarExpandedProvider =
    NotifierProvider<DesktopSidebarController, bool>(
      DesktopSidebarController.new,
    );

/// 原生标题栏只在 Windows 隐藏，其他平台保留系统窗口装饰。
final desktopWindowFrameVisibleProvider = Provider<bool>(
  (Ref ref) => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
);

/// 窗口操作与原生插件分离，界面测试不必创建或激活真实窗口。
abstract class DesktopWindowController extends ChangeNotifier {
  bool get focused;
  bool get maximized;
  bool get alwaysOnTop;

  Future<void> startDragging();
  Future<void> minimize();
  Future<void> toggleMaximize();
  Future<void> toggleAlwaysOnTop();
  Future<void> close();
}

final desktopWindowControllerProvider = Provider<DesktopWindowController>((
  Ref ref,
) {
  final _NativeDesktopWindowController controller =
      _NativeDesktopWindowController();
  ref.onDispose(controller.dispose);
  return controller;
});

class _NativeDesktopWindowController extends DesktopWindowController {
  _NativeDesktopWindowController() {
    _listener = MainWindow.instance.addListener(_handleWindowEvent);
    _readWindowState();
  }

  bool _disposed = false;
  bool _focused = true;
  bool _maximized = false;
  bool _alwaysOnTop = false;
  ListenerId? _listener;

  @override
  bool get focused => _focused;
  @override
  bool get maximized => _maximized;
  @override
  bool get alwaysOnTop => _alwaysOnTop;

  void _readWindowState() {
    if (!MainWindow.instance.available) return;
    final bool focused = MainWindow.instance.isFocused;
    final bool maximized = MainWindow.instance.isMaximized;
    final bool alwaysOnTop = MainWindow.instance.isAlwaysOnTop;
    if (_disposed) return;
    _focused = focused;
    _maximized = maximized;
    _alwaysOnTop = alwaysOnTop;
    notifyListeners();
  }

  void _handleWindowEvent(WindowEvent event) {
    switch (event) {
      case WindowFocusedEvent():
        _focused = true;
        notifyListeners();
      case WindowBlurredEvent():
        _focused = false;
        // 失焦后指针位置不变也不再派发悬停事件：通知浮层让位，避免残留。
        NotemarkWindowSignal.instance.dispatchBlur();
        notifyListeners();
      case WindowMaximizedEvent():
        _maximized = true;
        notifyListeners();
      case WindowRestoredEvent():
        _maximized = MainWindow.instance.isMaximized;
        notifyListeners();
      default:
        break;
    }
  }

  @override
  Future<void> startDragging() async => MainWindow.instance.startDragging();
  @override
  Future<void> minimize() async => MainWindow.instance.minimize();

  @override
  Future<void> toggleMaximize() async {
    if (MainWindow.instance.isMaximized) {
      MainWindow.instance.unmaximize();
      _maximized = false;
    } else {
      MainWindow.instance.maximize();
      _maximized = true;
    }
    if (!_disposed) notifyListeners();
  }

  @override
  Future<void> toggleAlwaysOnTop() async {
    final bool value = !MainWindow.instance.isAlwaysOnTop;
    MainWindow.instance.isAlwaysOnTop = value;
    _alwaysOnTop = value;
    if (!_disposed) notifyListeners();
  }

  /// close 会进入统一的未保存确认流程。
  @override
  Future<void> close() async => MainWindow.instance.close();

  @override
  void dispose() {
    _disposed = true;
    MainWindow.instance.removeListener(_listener);
    super.dispose();
  }
}

/// 主工作台使用的 34dip 自绘标题栏。
class DesktopWindowFrame extends ConsumerStatefulWidget {
  const DesktopWindowFrame({
    super.key,
    required this.router,
    required this.child,
    this.title,
  });

  static const double titleBarHeight = 34;
  final GoRouter router;
  final Widget child;
  final String? title;

  @override
  ConsumerState<DesktopWindowFrame> createState() => _DesktopWindowFrameState();
}

class _DesktopWindowFrameState extends ConsumerState<DesktopWindowFrame> {
  final List<String> _history = <String>[];
  int _historyIndex = 0;
  bool _menuOpen = false;
  BuildContext? _editingContext;
  FocusNode? _editingFocus;

  @override
  void initState() {
    super.initState();
    _history.add(widget.router.routeInformationProvider.value.uri.toString());
    widget.router.routeInformationProvider.addListener(_routeChanged);
    FocusManager.instance.addListener(_rememberEditorFocus);
  }

  @override
  void didUpdateWidget(covariant DesktopWindowFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.router != widget.router) {
      oldWidget.router.routeInformationProvider.removeListener(_routeChanged);
      _history
        ..clear()
        ..add(widget.router.routeInformationProvider.value.uri.toString());
      _historyIndex = 0;
      widget.router.routeInformationProvider.addListener(_routeChanged);
    }
  }

  @override
  void dispose() {
    widget.router.routeInformationProvider.removeListener(_routeChanged);
    FocusManager.instance.removeListener(_rememberEditorFocus);
    super.dispose();
  }

  void _routeChanged() {
    final String path = widget.router.routeInformationProvider.value.uri
        .toString();
    if (_history[_historyIndex] == path || !mounted) return;
    setState(() {
      _history.removeRange(_historyIndex + 1, _history.length);
      _history.add(path);
      _historyIndex = _history.length - 1;
      _editingContext = null;
      _editingFocus = null;
    });
  }

  void _navigateHistory(int offset) {
    final int target = _historyIndex + offset;
    if (target < 0 || target >= _history.length) return;
    setState(() => _historyIndex = target);
    widget.router.go(_history[target]);
  }

  void _rememberEditorFocus() {
    if (_menuOpen) return;
    final FocusNode? focus = FocusManager.instance.primaryFocus;
    final BuildContext? target = focus?.context;
    if (target == null ||
        !target.mounted ||
        target.findAncestorWidgetOfExactType<_TitleBarRegion>() != null) {
      return;
    }
    if (target.findAncestorWidgetOfExactType<EditableText>() != null ||
        target.findAncestorWidgetOfExactType<NotemarkRichTextEditor>() !=
            null) {
      _editingContext = target;
      _editingFocus = focus;
    }
  }

  /// 当前活动富文本编辑器控制器。
  ///
  /// 本地文件页优先：它用 IndexedStack 承载所有已打开文件，非活动文件的编辑器
  /// 仍在树上，「最后一次编辑焦点」可能是已经切走的那个文件；只有活动文件登记
  /// 的控制器才是用户正在看的文档。其次是最后一次编辑焦点，最后是活动文档在
  /// activeEditorBridge 里登记的控制器。
  NotemarkRichTextController? _activeRichController() {
    final NotemarkRichTextController? local = ref.read(
      activeLocalFileEditorProvider,
    );
    if (local != null) return local;
    final BuildContext? context = _editingContext;
    if (context != null && context.mounted) {
      final NotemarkRichTextController? controller = context
          .findAncestorWidgetOfExactType<NotemarkRichTextEditor>()
          ?.controller;
      if (controller != null) return controller;
    }
    final WorkbenchSession? session = ref.read(workbenchTabsProvider);
    final String? documentId = _activeDocumentId(session);
    final String? spaceId = ref
        .read(activeSpaceSessionProvider)
        .value
        ?.space
        .id;
    if (documentId != null && spaceId != null) {
      return activeEditorBridge.controllerFor(spaceId, documentId);
    }
    return null;
  }

  /// 全局撤销/重做：只有没有真实文本输入框持焦时才接手。
  ///
  /// 正文块、表格单元格自己的输入框会先在内层处理；查找框、标题框这类输入框
  /// 持焦时这里直接放行，让它们原生撤销。没有光标（焦点不在文本输入框）时，
  /// 这里把 Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y 转发给当前活动编辑器。
  KeyEventResult _handleGlobalEditingKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed || keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    final bool isUndo = key == LogicalKeyboardKey.keyZ && !keyboard.isShiftPressed;
    final bool isRedo =
        (key == LogicalKeyboardKey.keyZ && keyboard.isShiftPressed) ||
        key == LogicalKeyboardKey.keyY;
    if (!isUndo && !isRedo) return KeyEventResult.ignored;
    final BuildContext? focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null &&
        focusContext.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final NotemarkRichTextController? rich = _activeRichController();
    if (rich == null || rich.readOnly) return KeyEventResult.ignored;
    final bool changed = isUndo ? rich.undo() : rich.redo();
    if (!changed) return KeyEventResult.ignored;
    _editingFocus?.requestFocus();
    return KeyEventResult.handled;
  }

  BuildContext? get _navigationContext =>
      widget.router.routerDelegate.navigatorKey.currentContext;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (failure) {
      final BuildContext? target = _navigationContext;
      if (!mounted || target == null || !target.mounted) return;
      ScaffoldMessenger.maybeOf(
        target,
      )?.showSnackBar(SnackBar(content: Text('$failure')));
    }
  }

  void _go(String path) => widget.router.go(path);

  Future<void> _newDocument() async {
    final ContentEntity content = await ref
        .read(documentsProvider.notifier)
        .createDocument();
    if (mounted) _go(AppRoutes.document(content.id));
  }

  String? _activeDocumentId(WorkbenchSession? session) {
    final WorkbenchTab? tab = session?.activeColumn?.activeTab;
    return tab == null ? null : documentIdForTab(tab);
  }

  Future<void> _saveDocument(String id) async {
    final bool saved = await ref
        .read(documentEditorProvider(id).notifier)
        .save();
    if (!saved) {
      final String? error = ref.read(documentEditorProvider(id)).value?.error;
      throw StateError(error ?? '未能保存，请重试。');
    }
  }

  Future<void> _closeTab(WorkbenchTab tab) async {
    final BuildContext? target = _navigationContext;
    if (target == null || !target.mounted) return;
    if (!await confirmClosingDocuments(target, ref, <WorkbenchTab>[tab])) {
      return;
    }
    if (!mounted) return;
    ref.read(workbenchTabsProvider.notifier).closeTab(tab.id);
    releaseClosedDocumentEditors(ref, <WorkbenchTab>[tab]);
  }

  /// 关闭除指定标签外的其余标签。
  Future<void> _closeOtherTabs(WorkbenchTab keep) async {
    final WorkbenchSession session = ref.read(workbenchTabsProvider);
    final List<WorkbenchTab> others = <WorkbenchTab>[
      for (final WorkbenchColumn column in session.columns)
        for (final WorkbenchTab tab in column.tabs)
          if (tab.id != keep.id) tab,
    ];
    if (others.isEmpty) return;
    final BuildContext? target = _navigationContext;
    if (target == null || !target.mounted) return;
    if (!await confirmClosingDocuments(target, ref, others)) return;
    if (!mounted) return;
    final WorkbenchTabsController controller = ref.read(
      workbenchTabsProvider.notifier,
    );
    for (final WorkbenchTab tab in others) {
      controller.closeTab(tab.id);
    }
    releaseClosedDocumentEditors(ref, others);
  }

  /// 展示键盘快捷键。
  void _showShortcuts() {
    final BuildContext? target = _navigationContext;
    if (target == null) return;
    showNotemarkDialog<void>(
      context: target,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('键盘快捷键'),
        content: NotemarkScrollbar(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(right: AppScrollbar.gap),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _ShortcutRow('全局搜索', 'Ctrl+Shift+F'),
                _ShortcutRow('新建文档', 'Ctrl+N'),
                _ShortcutRow('保存', 'Ctrl+S'),

                _ShortcutRow('撤销', 'Ctrl+Z'),
                _ShortcutRow('重做', 'Ctrl+Y'),
                _ShortcutRow('剪切', 'Ctrl+X'),
                _ShortcutRow('复制', 'Ctrl+C'),
                _ShortcutRow('粘贴', 'Ctrl+V'),
                _ShortcutRow('全选', 'Ctrl+A'),
                _ShortcutRow('查找（编辑器内）', 'Ctrl+F'),
                _ShortcutRow('命令面板', 'Ctrl+K'),
                _ShortcutRow('关闭标签', 'Ctrl+W'),
                _ShortcutRow('重新打开关闭标签', 'Ctrl+Shift+T'),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 退出应用。
  Future<void> _quitApplication() async {
    final bool confirmed =
        await confirmClosingDocuments(_navigationContext!, ref, <WorkbenchTab>[
          for (final WorkbenchColumn column
              in ref.read(workbenchTabsProvider).columns)
            ...column.tabs,
        ], closeLocalFiles: false);
    if (!confirmed) return;
    WorkbenchShutdownCoordinator.instance.markConfirmedForNextPersist();
    try {
      await ref.read(desktopWindowControllerProvider).close();
    } finally {
      WorkbenchShutdownCoordinator.instance.clearConfirmedForNextPersist();
    }
  }

  VoidCallback? _editingAction<T extends Intent>(
    T intent,
    SingleActivator shortcut,
  ) {
    final BuildContext? target = _editingContext;
    if (target == null || !target.mounted) return null;
    VoidCallback? callback;
    target.visitAncestorElements((Element element) {
      final Widget ancestor = element.widget;
      if (ancestor is CallbackShortcuts &&
          ancestor.bindings[shortcut] != null) {
        callback = ancestor.bindings[shortcut];
        return false;
      }
      return true;
    });
    if (callback != null) {
      return () {
        _editingFocus?.requestFocus();
        callback!();
      };
    }
    final Action<T>? action = Actions.maybeFind<T>(target);
    if (action == null || !action.isEnabled(intent)) return null;
    return () {
      if (!target.mounted) return;
      _editingFocus?.requestFocus();
      Actions.maybeInvoke(target, intent);
    };
  }

  MenuItemButton _item(
    String label,
    VoidCallback? action, {
    Widget? icon,
    String? shortcut,
  }) {
    return MenuItemButton(
      onPressed: action,
      leadingIcon: icon == null
          ? null
          : IconTheme(data: const IconThemeData(size: 16), child: icon),
      trailingIcon: shortcut == null
          ? null
          : Text(
              shortcut,
              style: TextStyle(
                fontFamily: NotemarkTheme.monoFont,
                fontFamilyFallback: NotemarkTheme.monoFallback,
                fontSize: AppTextSize.footnote,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
      child: Text(label),
    );
  }

  /// 标题栏菜单。
  ///
  /// 显示用短名以容纳标题栏宽度，「X菜单」作为工具提示与无障碍标签。
  SubmenuButton _menu(String label, List<Widget> entries) {
    final String semantic = '$label菜单';
    return SubmenuButton(
      onOpen: () {
        _rememberEditorFocus();
        _menuOpen = true;
        setState(() {});
      },
      onClose: () => _menuOpen = false,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, DesktopWindowFrame.titleBarHeight),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const RoundedRectangleBorder(),
        textStyle: Theme.of(
          context,
        ).textTheme.labelLarge?.copyWith(fontSize: AppTextSize.body),
      ),
      menuChildren: entries,
      child: Semantics(label: semantic, child: Text(label)),
    );
  }

  /// 主题切换：在浅色与深色之间直接切换，不回到「跟随系统」。
  Future<void> _toggleBrightness() async {
    final AppSettings? current = ref.read(appSettingsProvider).value;
    final Brightness active =
        current?.themePreference == ThemePreference.dark ||
            (current?.themePreference != ThemePreference.light &&
                Theme.of(context).brightness == Brightness.dark)
        ? Brightness.dark
        : Brightness.light;
    await ref
        .read(appSettingsProvider.notifier)
        .setThemePreference(
          active == Brightness.dark
              ? ThemePreference.light
              : ThemePreference.dark,
        );
  }

  /// 打开设置模态；`/settings` 路由仍可独立访问。
  void _openSettings([SettingsSection section = SettingsSection.appearance]) {
    final BuildContext? target = _navigationContext;
    if (target == null || !target.mounted) return;
    unawaited(showNotemarkSettingsDialog(target, section: section));
  }

  void _openSearch() {
    final BuildContext? target = _navigationContext;
    if (target == null || !target.mounted) return;
    unawaited(showNotemarkSearchDialog(target));
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(desktopWindowFrameVisibleProvider)) return widget.child;
    final DesktopWindowController window = ref.watch(
      desktopWindowControllerProvider,
    );
    final WorkbenchSession? session = ref.watch(workbenchTabsProvider);
    final WorkbenchTab? activeTab = session?.activeColumn?.activeTab;
    final String? documentId = _activeDocumentId(session);
    final DocumentEditorState? editor = documentId == null
        ? null
        : ref.watch(documentEditorProvider(documentId)).value;
    final bool hasSpace = ref.watch(activeSpaceSessionProvider).value != null;
    final bool sidebarExpanded = ref.watch(desktopSidebarExpandedProvider);
    final NotemarkRichTextController? rich = _activeRichController();
    final bool isLocalFile = activeTab?.kind == WorkbenchTabKind.files;
    final LocalFileBuffer? localFile = isLocalFile
        ? ref.watch(localFilesControllerProvider).active
        : null;
    final VoidCallback? save =
        localFile?.dirty == true && localFile?.saving != true
        ? () => unawaited(
            _run(() async {
              final BuildContext? target = _navigationContext;
              if (target != null && target.mounted) {
                await saveActiveLocalFile(target, ref);
              }
            }),
          )
        : documentId != null &&
              editor?.dirty == true &&
              editor?.saving != true &&
              editor?.recoveryDraft == null
        ? () => unawaited(_run(() => _saveDocument(documentId)))
        : null;
    VoidCallback? undo;
    if (rich != null && !rich.readOnly && rich.canUndo) {
      undo =
          _editingAction(
            const UndoTextIntent(SelectionChangedCause.toolbar),
            const SingleActivator(LogicalKeyboardKey.keyZ, control: true),
          ) ??
          () => unawaited(_run(() async { rich.undo(); }));
    }
    VoidCallback? redo;
    if (rich != null && !rich.readOnly && rich.canRedo) {
      redo =
          _editingAction(
            const RedoTextIntent(SelectionChangedCause.toolbar),
            const SingleActivator(LogicalKeyboardKey.keyY, control: true),
          ) ??
          () => unawaited(_run(() async { rich.redo(); }));
    }
    final VoidCallback? cut = rich?.readOnly == true
        ? null
        : _editingAction(
            const CopySelectionTextIntent.cut(SelectionChangedCause.toolbar),
            const SingleActivator(LogicalKeyboardKey.keyX, control: true),
          );
    final VoidCallback? copy = _editingAction(
      CopySelectionTextIntent.copy,
      const SingleActivator(LogicalKeyboardKey.keyC, control: true),
    );
    final VoidCallback? paste = rich?.readOnly == true
        ? null
        : _editingAction(
            const PasteTextIntent(SelectionChangedCause.toolbar),
            const SingleActivator(LogicalKeyboardKey.keyV, control: true),
          );
    final VoidCallback? selectAll = _editingAction(
      const SelectAllTextIntent(SelectionChangedCause.toolbar),
      const SingleActivator(LogicalKeyboardKey.keyA, control: true),
    );

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleGlobalEditingKey,
      child: Overlay.wrap(
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          if (hasSpace)
            const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
                unawaited(_run(_newDocument)),
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): ?save,
          if (_historyIndex > 0)
            const SingleActivator(
              LogicalKeyboardKey.arrowLeft,
              alt: true,
            ): () =>
                _navigateHistory(-1),
          if (_historyIndex + 1 < _history.length)
            const SingleActivator(
              LogicalKeyboardKey.arrowRight,
              alt: true,
            ): () =>
                _navigateHistory(1),
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ListenableBuilder(
              listenable: window,
              builder: (BuildContext context, Widget? child) {
                final ThemeData theme = Theme.of(context);
                final bool dark = theme.brightness == Brightness.dark;
                final Color fallbackBackground = window.focused
                    ? (dark ? AppPalette.darkTitleBar : AppPalette.lightTitleBar)
                    : (dark
                          ? AppPalette.darkTitleBarInactive
                          : AppPalette.lightTitleBarInactive);
                final Color background =
                    context.themeProfile?.color(
                      theme.brightness,
                      window.focused ? 'titleBar' : 'titleBarInactive',
                      fallbackBackground,
                    ) ??
                    fallbackBackground;
                return _TitleBarRegion(
                  child: Material(
                    key: const ValueKey<String>('desktop-title-bar'),
                    color: background,
                    // 窗口获得/失去焦点时标题栏底色渐变，不瞬切。
                    animationDuration: AppMotion.of(context, AppDuration.fast),
                    child: SizedBox(
                      height: DesktopWindowFrame.titleBarHeight,
                      child: Listener(
                        onPointerDown: (_) => _rememberEditorFocus(),
                        child: Row(
                          children: <Widget>[
                            _WindowButton(
                              icon: NotemarkIconSwap(
                                name: sidebarExpanded
                                    ? 'panel-left-close'
                                    : 'panel-left',
                                size: 16,
                              ),
                              tooltip: sidebarExpanded ? '收起列表面板' : '展开列表面板',
                              width: 40,
                              onPressed: ref
                                  .read(desktopSidebarExpandedProvider.notifier)
                                  .toggle,
                            ),
                            _WindowButton(
                              icon: const LucideIcon('arrow-left'),
                              tooltip: '后退',
                              width: 28,
                              onPressed: _historyIndex > 0
                                  ? () => _navigateHistory(-1)
                                  : null,
                            ),
                            _WindowButton(
                              icon: const LucideIcon('arrow-right'),
                              tooltip: '前进',
                              width: 28,
                              onPressed: _historyIndex + 1 < _history.length
                                  ? () => _navigateHistory(1)
                                  : null,
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            MenuBar(
                              style: const MenuStyle(
                                padding:
                                    WidgetStatePropertyAll<EdgeInsetsGeometry>(
                                      EdgeInsets.zero,
                                    ),
                                backgroundColor: WidgetStatePropertyAll<Color>(
                                  Colors.transparent,
                                ),
                                elevation: WidgetStatePropertyAll<double>(0),
                              ),
                              children: <Widget>[
                                _menu('文件', <Widget>[
                                  _item(
                                    '新建文档',
                                    hasSpace
                                        ? () => unawaited(_run(_newDocument))
                                        : null,
                                    icon: const LucideIcon('file-plus'),
                                    shortcut: 'Ctrl+N',
                                  ),
                                  _item(
                                    '全部保存',
                                    save,
                                    icon: const LucideIcon('save'),
                                    shortcut: 'Ctrl+S',
                                  ),

                                  if (activeTab != null) ...<Widget>[
                                    _item(
                                      '关闭标签',
                                      () => unawaited(
                                        _run(() => _closeTab(activeTab)),
                                      ),
                                      icon: const LucideIcon('x'),
                                    ),
                                    _item(
                                      '关闭其他',
                                      () => unawaited(
                                        _run(() => _closeOtherTabs(activeTab)),
                                      ),
                                      icon: const LucideIcon('minus'),
                                    ),
                                  ],
                                ]),
                                _menu('数据', <Widget>[
                                  _item(
                                    '数据空间',
                                    () => _go(AppRoutes.spaces),
                                    icon: const LucideIcon('database'),
                                  ),
                                  _item(
                                    '数据导入导出',
                                    () => _go(AppRoutes.dataTransfer),
                                    icon: const LucideIcon('download'),
                                  ),
                                ]),
                                _menu('编辑', <Widget>[
                                  _item(
                                    '撤销',
                                    undo,
                                    icon: const LucideIcon('undo'),
                                    shortcut: 'Ctrl+Z',
                                  ),
                                  _item(
                                    '重做',
                                    redo,
                                    icon: const LucideIcon('redo'),
                                    shortcut: 'Ctrl+Y',
                                  ),
                                  const Divider(),
                                  _item(
                                    '剪切',
                                    cut,
                                    icon: const LucideIcon('scissors'),
                                    shortcut: 'Ctrl+X',
                                  ),
                                  _item(
                                    '复制',
                                    copy,
                                    icon: const LucideIcon('copy'),
                                    shortcut: 'Ctrl+C',
                                  ),
                                  _item(
                                    '粘贴',
                                    paste,
                                    icon: const LucideIcon('clipboard-list'),
                                    shortcut: 'Ctrl+V',
                                  ),
                                  _item('全选', selectAll, shortcut: 'Ctrl+A'),
                                ]),
                                _menu('对话', <Widget>[
                                  _item(
                                    'AGENT',
                                    () => _go(AppRoutes.conversations),
                                    icon: const LucideIcon('message-circle'),
                                  ),
                                ]),
                                _menu('视图', <Widget>[
                                  _item(
                                    '搜索',
                                    _openSearch,
                                    icon: const LucideIcon('search'),
                                    shortcut: 'Ctrl+F',
                                  ),
                                  _item(
                                    '关系图谱',
                                    () => _go(AppRoutes.noteGraph),
                                    icon: const LucideIcon('workflow'),
                                  ),
                                  const Divider(),
                                  _item(
                                    '设置',
                                    () => _openSettings(),
                                    icon: const LucideIcon('settings'),
                                  ),
                                  _item('布局模板', () {
                                    final BuildContext? target =
                                        _navigationContext;
                                    if (target != null) {
                                      unawaited(
                                        showWorkbenchLayoutTemplatesDialog(
                                          target,
                                        ),
                                      );
                                    }
                                  }),
                                ]),
                                _menu('窗口', <Widget>[
                                  _item(
                                    '最小化',
                                    () => unawaited(_run(window.minimize)),
                                    icon: const LucideIcon('minus'),
                                  ),
                                  _item(
                                    window.maximized ? '最大化/还原' : '最大化',
                                    () =>
                                        unawaited(_run(window.toggleMaximize)),
                                    icon: NotemarkIconSwap(
                                      name: window.maximized
                                          ? 'copy'
                                          : 'square',
                                      size: 16,
                                    ),
                                  ),
                                  _item(
                                    window.alwaysOnTop ? '取消置顶' : '窗口置顶',
                                    () => unawaited(
                                      _run(window.toggleAlwaysOnTop),
                                    ),
                                    icon: const LucideIcon('pin'),
                                  ),
                                  const Divider(),
                                  _item(
                                    '关闭窗口',
                                    () => unawaited(_run(window.close)),
                                    icon: const LucideIcon('x'),
                                  ),
                                  _item(
                                    '退出应用',
                                    () => unawaited(_run(_quitApplication)),
                                    icon: const LucideIcon('circle-stop'),
                                  ),
                                ]),
                                _menu('帮助', <Widget>[
                                  _item('关于 Notemark', () {
                                    final BuildContext? target =
                                        _navigationContext;
                                    if (target != null) {
                                      showAboutNotemarkDialog(
                                        target,
                                        version: ref
                                            .read(appDependenciesProvider)
                                            .environment
                                            .appVersion,
                                      );
                                    }
                                  }, icon: const LucideIcon('info')),
                                  const Divider(),
                                  _item(
                                    '键盘快捷键',
                                    () => _showShortcuts(),
                                    icon: const LucideIcon('key-round'),
                                  ),
                                ]),
                              ],
                            ),
                            Expanded(
                              child: GestureDetector(
                                key: const ValueKey<String>(
                                  'desktop-title-drag-region',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onPanStart: (_) =>
                                    unawaited(_run(window.startDragging)),
                                onDoubleTap: () =>
                                    unawaited(_run(window.toggleMaximize)),
                                child: SizedBox.expand(
                                  child: widget.title == null
                                      ? null
                                      : Center(
                                          child: Text(
                                            widget.title!,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          ),
                                        ),
                                ),
                              ),
                            ),
                            _WindowButton(
                              key: const ValueKey<String>(
                                'desktop-title-search',
                              ),
                              icon: const LucideIcon('search'),
                              tooltip: '搜索',
                              onPressed: _openSearch,
                            ),
                            _WindowButton(
                              key: const ValueKey<String>(
                                'desktop-title-brightness',
                              ),
                              icon: NotemarkIconSwap(
                                name:
                                    Theme.of(context).brightness ==
                                        Brightness.dark
                                    ? 'sun'
                                    : 'moon',
                                size: 16,
                                rotate: true,
                              ),
                              tooltip:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? '切换到浅色'
                                  : '切换到深色',
                              onPressed: () => unawaited(_toggleBrightness()),
                            ),
                            _WindowButton(
                              icon: const LucideIcon('minus'),
                              tooltip: '最小化',
                              onPressed: () => unawaited(_run(window.minimize)),
                            ),
                            _WindowButton(
                              icon: NotemarkIconSwap(
                                name: window.maximized ? 'copy' : 'square',
                                size: 16,
                              ),
                              tooltip: window.maximized ? '还原窗口' : '最大化',
                              onPressed: () =>
                                  unawaited(_run(window.toggleMaximize)),
                            ),
                            _WindowButton(
                              icon: const LucideIcon('x'),
                              tooltip: '关闭窗口',
                              close: true,
                              onPressed: () => unawaited(_run(window.close)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            Expanded(child: widget.child),
          ],
        ),
      ),
      ),
    );
  }
}

class _TitleBarRegion extends StatelessWidget {
  const _TitleBarRegion({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

/// 快捷键条目。
class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow(this.label, this.keys);

  /// 功能名称。
  final String label;

  /// 按键组合。
  final String keys;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
          NotemarkNumeric(
            keys,
            style: theme.textTheme.labelSmall?.copyWith(
              fontFamily: NotemarkTheme.monoFont,
              fontFamilyFallback: NotemarkTheme.monoFallback,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _WindowButton extends StatelessWidget {
  const _WindowButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.width = 46,
    this.close = false,
  });
  final Widget icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double width;
  final bool close;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color foreground = scheme.onSurfaceVariant;
    return SizedBox(
      width: width,
      height: DesktopWindowFrame.titleBarHeight,
      child: IconButton(
        onPressed: onPressed,
        tooltip: tooltip,
        icon: IconTheme(data: const IconThemeData(size: 16), child: icon),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        style: ButtonStyle(
          // 悬停与按下底色按统一快档时长过渡，关闭按钮的红色悬停不瞬切。
          animationDuration: AppMotion.of(context, AppDuration.fast),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(),
          ),
          foregroundColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.disabled)) {
              return foreground.withValues(alpha: 0.3);
            }
            if (close && states.contains(WidgetState.hovered)) {
              return Colors.white;
            }
            return foreground;
          }),
          overlayColor: WidgetStateProperty.resolveWith<Color?>((
            Set<WidgetState> states,
          ) {
            if (close && states.contains(WidgetState.hovered)) {
              return const Color(0xFFC42B1C);
            }
            if (states.contains(WidgetState.hovered)) {
              return scheme.onSurface.withValues(alpha: 0.06);
            }
            return null;
          }),
        ),
      ),
    );
  }
}
