import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../app/app_text_scale.dart';
import '../../infrastructure/external_link_launcher.dart';
import '../../infrastructure/file_manager_locator.dart';
import '../../infrastructure/local_file_workspace.dart';
import '../../infrastructure/rich_clipboard_writer.dart';
import '../assistant/markdown_link_actions.dart' show notemarkInternalRoute;
import 'local_file_guard.dart';
import 'local_file_providers.dart';
import 'markdown_rich_content_codec.dart';

class LocalFileEditor extends ConsumerStatefulWidget {
  const LocalFileEditor({
    super.key,
    required this.file,
    required this.onOpenSystem,
    this.codec = const DirectMarkdownRichContentCodec(),
    this.active = true,
  });
  final LocalFileBuffer file;
  final Future<void> Function(String) onOpenSystem;

  /// 富文本编辑与 Markdown 文本之间的两向边界。
  final MarkdownRichContentCodec codec;

  /// 本编辑器是否是文件标签里的活动项。
  ///
  /// 页面用 IndexedStack 承载所有已打开的文件，非活动文件的编辑器仍在树上；
  /// 全局撤销与快捷键只应该作用在活动文件上。
  final bool active;

  @override
  ConsumerState<LocalFileEditor> createState() => _LocalFileEditorState();
}

class _LocalFileEditorState extends ConsumerState<LocalFileEditor> {
  /// 源码态的裸文本输入框；纯文本文件也只用它。
  late final TextEditingController _source;
  final _focus = FocusNode();

  /// 编辑区根焦点：没有具体输入框持焦时（预览、刚切过来）由它接住
  /// Ctrl+S / Ctrl+F 这类文件级快捷键。
  final _rootFocus = FocusNode(debugLabel: 'local-file-editor-root');

  /// 源码态的滚动控制器：切模式时保存/还原滚动位置。
  final ScrollController _sourceScroll = ScrollController();

  /// 编辑态的富文本文档控制器；源码与预览两态不需要它。
  NotemarkRichTextController? _rich;

  /// 富文本控制器当前对应的文件路径，换文件时重建控制器。
  String? _richPath;

  /// 富文本控制器最近一次装载或回写的 Markdown，用来判断是否需要重载。
  String? _richSource;

  /// 富文本控制器最近一次产生的文档，用来跳过装载引发的自身通知。
  RichTextDocument? _richLoadedDocument;

  /// 撤销回装载时的文档时，保留原始 Markdown 的空行、标记和换行习惯。
  ({RichTextDocument document, String source})? _original;

  @override
  void initState() {
    super.initState();
    _source = TextEditingController(text: widget.file.text);
    _lastKnownText = widget.file.text;
  }

  @override
  void didUpdateWidget(covariant LocalFileEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path) {
      _disposeRich();
      _source.value = TextEditingValue(text: widget.file.text);
      _lastKnownText = widget.file.text;
      _modeScroll.clear();
      _publishActiveController();
      return;
    }
    // 离开编辑态仍保留撤销栈，但旧的写入动作不能修改预览或源码。
    _rich?.readOnly = widget.file.mode != LocalFileEditorMode.edit;
    if (_source.text != widget.file.text) {
      final selection = _source.selection;
      _source.value = TextEditingValue(
        text: widget.file.text,
        selection: TextSelection(
          baseOffset: selection.baseOffset.clamp(0, widget.file.text.length),
          extentOffset: selection.extentOffset.clamp(
            0,
            widget.file.text.length,
          ),
        ),
      );
    }
    if (oldWidget.file.mode != widget.file.mode) {
      _handleModeChanged(oldWidget.file.mode, widget.file.mode);
    } else if (oldWidget.file.text != widget.file.text) {
      // 同一个模式内正文变了：记下来，切模式时才能算出改动位置。
      _lastKnownText = oldWidget.file.text;
    }
    if (oldWidget.file.mode != widget.file.mode ||
        oldWidget.active != widget.active) {
      _publishActiveController();
    }
  }

  /// 各模式的滚动位置：切走时记下，切回时还回去。
  ///
  /// 源码与预览是两个独立的滚动视图（编辑态由富文本编辑器自己管），不记
  /// 位置的话来回切一次就回到顶部，比对同一段文字非常不方便。
  final Map<LocalFileEditorMode, double> _modeScroll = <LocalFileEditorMode, double>{};
  final ScrollController _previewScroll = ScrollController();

  void _handleModeChanged(
    LocalFileEditorMode from,
    LocalFileEditorMode to,
  ) {
    // 离开当前模式时记下滚动位置。
    switch (from) {
      case LocalFileEditorMode.source:
        if (_sourceScroll.hasClients) {
          _modeScroll[from] = _sourceScroll.offset;
        }
      case LocalFileEditorMode.preview:
        if (_previewScroll.hasClients) {
          _modeScroll[from] = _previewScroll.offset;
        }
      case LocalFileEditorMode.edit:
        break;
    }
    // 切到源码态时把光标定到「刚改过的地方」：另一个模式里改完再切过来，
    // 光标应该就在改动处附近，而不是停在上一次留下的任意位置。
    if (to == LocalFileEditorMode.source) {
      final int offset = _firstDifferenceOffset(
        _lastKnownText ?? _source.text,
        _source.text,
      );
      _source.selection = TextSelection.collapsed(offset: offset);
    }
    // 进入新模式后，它就代表当前的「上一次看到的正文」。
    _lastKnownText = widget.file.text;
    final double? restore = _modeScroll[to];
    if (restore != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ScrollController controller = switch (to) {
          LocalFileEditorMode.source => _sourceScroll,
          LocalFileEditorMode.preview => _previewScroll,
          LocalFileEditorMode.edit => _sourceScroll,
        };
        if (!controller.hasClients) return;
        final double target = restore.clamp(
          controller.position.minScrollExtent,
          controller.position.maxScrollExtent,
        );
        controller.jumpTo(target);
      });
    }
  }

  /// 上一次看到的正文：用来在切到源码态时算出改动位置。
  String? _lastKnownText;

  /// 两段文本的第一个不同位置；完全相同或都为空时返回 0。
  ///
  /// 用作切到源码态时的光标落点：只求「在改动处附近」，不需要精确到字符，
  /// 因此取首个差异即可，也不必做行级 diff。
  static int _firstDifferenceOffset(String before, String after) {
    final int limit = before.length < after.length
        ? before.length
        : after.length;
    for (int i = 0; i < limit; i++) {
      if (before.codeUnitAt(i) != after.codeUnitAt(i)) return i;
    }
    // 前缀相同：差异只可能在尾部（插入或删除），光标落在短的那个长度上。
    return limit;
  }

  /// 把「当前活动文件在编辑态的控制器」登记给窗口层。
  ///
  /// 窗口层的全局撤销只能改用户正在看的那个文件；本地文件页用 IndexedStack
  /// 承载所有文件，不登记就会出现「撤销改了看不见的那个文件」。
  ///
  /// 只有活动编辑器写入，非活动的绝不写：同一帧里所有编辑器都会跑
  /// 这段逻辑，让非活动的也写（哪怕是写 null）会把活动项的登记覆盖掉。
  ///
  /// 登记推迟到帧后：调用点位于 didUpdateWidget / dispose / build，直接写
  /// provider 会在构建期间修改状态。
  void _publishActiveController() {
    final bool active = widget.active;
    // dispose 阶段可能比 provider 晚，提前取出 notifier 与它的存活检查。
    final ActiveLocalFileEditor notifier = ref.read(
      activeLocalFileEditorProvider.notifier,
    );
    _activeNotifier = notifier;
    if (!active) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _clearActiveControllerIfSafe();
        return;
      }
      if (!widget.active) return;
      final NotemarkRichTextController? current =
          widget.file.mode == LocalFileEditorMode.edit ? _rich : null;
      ref.read(activeLocalFileEditorProvider.notifier).set(current);
    });
  }

  /// 清掉登记，但只在 provider 仍存活时做。
  ///
  /// 页面整体销毁时 provider 容器可能先于本组件释放，此时再写状态会抛
  /// [UnmountedRefException]；这种情形下登记随容器一起消失，不需要清。
  void _clearActiveControllerIfSafe() {
    try {
      _activeNotifier?.set(null);
    } on Object {
      // provider 已随容器释放：没有残留登记需要清理。
    }
  }

  /// 销毁时清掉登记；必须在 dispose 之前先把 notifier 拿出来。
  ActiveLocalFileEditor? _activeNotifier;

  @override
  void dispose() {
    // 本编辑器不再存在时不能继续作为窗口层的撤销目标。
    if (widget.active) {
      _clearActiveControllerIfSafe();
    }
    _findQuery.dispose();
    _sourceScroll.dispose();
    _previewScroll.dispose();
    _rootFocus.dispose();
    _source.dispose();
    _focus.dispose();
    _disposeRich();
    super.dispose();
  }

  void _disposeRich() {
    final rich = _rich;
    _rich = null;
    _richPath = null;
    _richSource = null;
    _richLoadedDocument = null;
    _original = null;
    if (rich != null) {
      rich.readOnly = true;
      rich.removeListener(_onRichChanged);
      rich.dispose();
    }
  }

  /// 只有缓冲区的实际正文变动才需要解码，保存状态和焦点变化不影响组字。
  void _ensureRich(LocalFileBuffer file) {
    if (_richPath == file.path && _richSource == file.text) return;
    final document = widget.codec.decodeMarkdown(file.text);
    final NotemarkRichTextController rich;
    if (_rich == null || _richPath != file.path) {
      _disposeRich();
      _rich = rich = NotemarkRichTextController(document: document);
    } else {
      rich = _rich!;
      rich.removeListener(_onRichChanged);
      rich.loadDocument(document);
    }
    _richPath = file.path;
    _richSource = file.text;
    _richLoadedDocument = rich.document;
    _original = (document: rich.document, source: file.text);
    rich.addListener(_onRichChanged);
    // 控制器可能刚重建（换文件或撤销到装载态）：重建后要重新登记，
    // 否则窗口层拿到的还是已经释放的旧控制器。
    _publishActiveController();
  }

  // 输入与撤销可能发生在同一帧，widget.file 此时还没收到前一次回写。
  void _writeBuffer(String text) {
    final path = widget.file.path;
    final current = ref
        .read(localFilesControllerProvider)
        .files
        .where((file) => file.path == path)
        .firstOrNull;
    if (current != null &&
        current.mode == widget.file.mode &&
        current.text != text) {
      ref.read(localFilesControllerProvider.notifier).edit(path, text);
    }
  }

  /// 富文本内容变化时编码回 Markdown，并写回缓冲区。
  void _onRichChanged() {
    final rich = _rich;
    if (rich == null) return;
    final document = rich.document;
    if (identical(document, _richLoadedDocument)) return;
    _richLoadedDocument = document;
    if (widget.file.mode != LocalFileEditorMode.edit) return;
    final original = _original;
    final String source =
        original != null && identical(document, original.document)
        ? original.source
        : widget.codec.encodeMarkdown(document);
    _richSource = source;
    _writeBuffer(source);
  }

  /// 网址交给系统浏览器，站内链接进应用内路由，锚点在本文件内滚动。
  Future<void> _openLink(Uri uri) async {
    if (uri.hasFragment &&
        (uri.scheme.isEmpty || uri.host.isEmpty && uri.path.isEmpty)) {
      await _scrollToAnchor(uri.fragment);
      return;
    }
    if (uri.scheme == 'notemark') {
      await _openInApp(uri);
      return;
    }
    final String scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https' && scheme != 'mailto') return;
    try {
      await ExternalLinkLauncher().open(uri);
    } catch (error) {
      _hint('打开链接失败：$error');
    }
  }

  /// 站内链接（`notemark://`）交给应用路由打开对应笔记或知识库。
  Future<void> _openInApp(Uri uri) async {
    final String? route = notemarkInternalRoute(uri);
    if (route == null) {
      _hint('无法识别的站内链接：$uri');
      return;
    }
    if (!mounted) return;
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router == null) {
      _hint('无法在当前界面打开笔记或知识库。');
      return;
    }
    router.go(route);
  }

  /// 预览的锚点容器：标题按 slug 定位，跳转时滚到标题所在位置。
  ///
  /// 正文变化时清空：上一份文本的标题位置对当前文本没有意义。
  final Map<String, GlobalKey> _anchorKeys = <String, GlobalKey>{};
  String? _anchorSource;

  GlobalKey _anchorKeyFor(String slug) {
    if (_anchorSource != widget.file.text) {
      _anchorSource = widget.file.text;
      _anchorKeys.clear();
    }
    return _anchorKeys.putIfAbsent(slug, GlobalKey.new);
  }

  /// 跳到本文件内的某个标题。
  ///
  /// Markdown 里 `[文字](#标题)` 是纯文本锚点，不指向磁盘上的文件；按标题
  /// 内容生成的 slug 命中对应的渲染块并滚动过去，找不到时提示。
  Future<void> _scrollToAnchor(String fragment) async {
    final String target = _normalizeAnchor(fragment);
    if (target.isEmpty) return;
    if (widget.file.mode != LocalFileEditorMode.preview) {
      ref
          .read(localFilesControllerProvider.notifier)
          .setMode(widget.file.path, LocalFileEditorMode.preview);
      // 切到预览后要等一帧标题才挂上 key。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final GlobalKey? key = _anchorKeys[target];
    final BuildContext? anchorContext = key?.currentContext;
    if (anchorContext == null || !anchorContext.mounted) {
      _hint('未找到标题：$fragment');
      return;
    }
    final Duration duration = AppMotion.of(context, AppDuration.fast);
    await Scrollable.ensureVisible(
      anchorContext,
      duration: duration,
      curve: AppDuration.easeStandard,
      alignment: 0.02,
    );
  }

  /// 锚点归一化：去掉前导 `#`、URL 解码、小写，与 slug 规则一致。
  static String _normalizeAnchor(String value) {
    String text = value.trim();
    if (text.startsWith('#')) text = text.substring(1);
    try {
      text = Uri.decodeComponent(text);
    } on ArgumentError {
      // 保留原值。
    } on FormatException {
      // 保留原值。
    }
    return text.toLowerCase().replaceAll(RegExp(r'\s+'), '-');
  }

  /// 把 Markdown 里的来源解析成实际地址。
  ///
  /// 预览和编辑均按当前文件所在目录展开相对路径：空来源保持为空，
  /// `file:` 转成文件路径，其他带 URI scheme 的来源与绝对路径原样保留；其余
  /// 相对路径先 URL 解码，再与文件目录拼接并归一化。
  String _resolveRelative(String documentPath, String value) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri != null && uri.scheme.toLowerCase() == 'file') {
      try {
        return uri.toFilePath(windows: Platform.isWindows);
      } on UnsupportedError {
        return '';
      } on ArgumentError {
        return '';
      }
    }
    if (p.isAbsolute(trimmed)) return trimmed;
    // 带协议的来源保留原值，不能当成相对路径拼入文件目录。
    if (uri != null && uri.hasScheme) return trimmed;
    String decoded = trimmed;
    try {
      decoded = Uri.decodeComponent(trimmed);
    } on ArgumentError {
      decoded = trimmed;
    } on FormatException {
      decoded = trimmed;
    }
    return p.normalize(p.join(p.dirname(documentPath), decoded));
  }

  /// 图片块来源解析：预览里相对图片按当前文件所在目录展开。
  String _resolveImageSource(String source) =>
      _resolveRelative(widget.file.path, source);

  /// 只有解析得到真实文件的路径才标成可点击文件。
  String? _resolveFileTarget(String raw) {
    final String candidate = _resolveRelative(widget.file.path, raw);
    return candidate.isNotEmpty && File(candidate).existsSync()
        ? candidate
        : null;
  }

  /// 打开 Markdown 里的非网址标记。
  ///
  /// 依次尝试：站内链接进应用内路由；锚点在本文件内滚动；能在同一工作区
  /// 里打开的文字文件直接进编辑器；其余真实存在的文件在文件管理器中定位。
  Future<void> _openTarget(String raw) async {
    final String value = raw.trim();
    if (value.isEmpty) return;
    final Uri? uri = Uri.tryParse(value);
    if (uri != null && uri.scheme == 'notemark') {
      await _openInApp(uri);
      return;
    }
    // 正文里的外链标记也走这里：交给系统浏览器，不当成文件路径。
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https' || uri.scheme == 'mailto')) {
      await _openLink(uri);
      return;
    }
    // 纯锚点（`#标题`）不是磁盘路径，不能交给文件解析。
    if (value.startsWith('#')) {
      await _scrollToAnchor(value);
      return;
    }
    if (uri != null &&
        uri.scheme.isEmpty &&
        uri.path.isEmpty &&
        uri.hasFragment) {
      await _scrollToAnchor(uri.fragment);
      return;
    }
    final String? path = _resolveFileTarget(value);
    if (path == null) {
      _hint('未找到文件：$value');
      return;
    }
    // 工作区内的文字文件在自己的标签里打开；非文字文件与图片只定位。
    if (LocalFileWorkspace.kindFor(path) case final kind
        when kind == LocalFileKind.markdown || kind == LocalFileKind.text) {
      final LocalFileWorkspace? workspace = ref
          .read(localFileWorkspaceProvider)
          .value;
      if (workspace != null && workspace.contains(path)) {
        try {
          await ref.read(localFilesControllerProvider.notifier).open(path);
          return;
        } catch (error) {
          _hint('打开文件失败：$error');
          return;
        }
      }
    }
    try {
      await revealInFileManager(path);
    } catch (error) {
      _hint('在文件管理器中打开失败：$error');
    }
  }

  void _hint(String message) {
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  /// 源码与预览两面的查找条是否展开。编辑态用自己的查找栏，不共用这个。
  bool _finding = false;
  final TextEditingController _findQuery = TextEditingController();

  /// 查找命中总数与当前命中序号（-1 表示还没定位）；仅供状态显示。
  int _findHits = 0;
  int _findIndex = -1;

  void _toggleFind() {
    setState(() {
      _finding = !_finding;
      if (!_finding) {
        _findQuery.clear();
        _findHits = 0;
        _findIndex = -1;
      }
    });
  }

  /// 在当前视图里定位命中：源码态选中该段，预览态滚到它附近。
  ///
  /// 两面都只是「看清命中在哪」，不改文件内容。
  void _findIn(String query, {bool forward = true}) {
    final String needle = query.trim().isEmpty ? '' : query.toLowerCase();
    if (needle.isEmpty) {
      setState(() {
        _findHits = 0;
        _findIndex = -1;
      });
      return;
    }
    final String haystack = widget.file.text.toLowerCase();
    final List<int> hits = <int>[];
    int cursor = haystack.indexOf(needle);
    while (cursor >= 0) {
      hits.add(cursor);
      cursor = haystack.indexOf(needle, cursor + needle.length);
    }
    if (hits.isEmpty) {
      setState(() {
        _findHits = 0;
        _findIndex = -1;
      });
      return;
    }
    int next;
    if (_findIndex < 0 || _findIndex >= hits.length) {
      next = forward ? 0 : hits.length - 1;
    } else {
      next = forward
          ? (_findIndex + 1) % hits.length
          : (_findIndex - 1 + hits.length) % hits.length;
    }
    setState(() {
      _findHits = hits.length;
      _findIndex = next;
    });
    final int start = hits[next];
    final int end = start + needle.length;
    if (widget.file.mode == LocalFileEditorMode.source) {
      _source.selection = TextSelection(baseOffset: start, extentOffset: end);
      _focus.requestFocus();
      return;
    }
    // 预览是只读渲染，没有可写入的选区：靠状态条报告命中序号，
    // 不假装已经把视图滚到命中处。
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final colors = Theme.of(context).colorScheme;
    // 根焦点接住文件级快捷键：预览面没有输入框，不把焦点引进来
    // Ctrl+S / Ctrl+F 就无处可去。
    return Focus(
      focusNode: _rootFocus,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _SaveIntent(),
          SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _FindIntent(),
          SingleActivator(LogicalKeyboardKey.escape): _CloseFindIntent(),
        },
        child: Actions(
          actions: {
            _SaveIntent: CallbackAction<_SaveIntent>(
              onInvoke: (_) {
                unawaited(saveLocalFile(context, ref, file.path));
                return null;
              },
            ),
            _FindIntent: CallbackAction<_FindIntent>(
              onInvoke: (_) {
                _toggleFind();
                return null;
              },
            ),
            _CloseFindIntent: CallbackAction<_CloseFindIntent>(
              onInvoke: (_) {
                if (_finding) _toggleFind();
                return null;
              },
            ),
          },
          child: Column(
          children: [
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: colors.onSurface.withValues(
                      alpha: Theme.of(context).brightness == Brightness.light
                          ? 0.07
                          : 0.06,
                    ),
                  ),
                ),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (file.document.editable &&
                        file.document.kind == LocalFileKind.markdown)
                      for (final mode in LocalFileEditorMode.values)
                        Padding(
                          padding: const EdgeInsets.only(right: AppSpacing.xs),
                          child: TextButton(
                            key: ValueKey('mode-${mode.name}:${file.path}'),
                            style: TextButton.styleFrom(
                              foregroundColor: file.mode == mode
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                              backgroundColor: file.mode == mode
                                  ? colors.primary.withValues(alpha: .09)
                                  : null,
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.md,
                              ),
                              minimumSize: const Size(44, 28),
                            ),
                            onPressed: () => ref
                                .read(localFilesControllerProvider.notifier)
                                .setMode(file.path, mode),
                            child: Text(switch (mode) {
                              LocalFileEditorMode.source => '源码',
                              LocalFileEditorMode.preview => '预览',
                              LocalFileEditorMode.edit => '编辑',
                            }),
                          ),
                        ),
                  ],
                ),
              ),
            ),
            if (_finding && file.mode != LocalFileEditorMode.edit)
              _findBar(file),
            if (file.externalChanged || file.document.recovered)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                color: colors.secondaryContainer.withValues(alpha: .25),
                child: Text(
                  file.externalChanged
                      ? '磁盘文件已变化。保存时请比较版本，或重新载入。'
                      : '已恢复未保存的本地草稿，磁盘文件尚未改写。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            Expanded(child: _body(file)),
            Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: colors.onSurface.withValues(
                      alpha: Theme.of(context).brightness == Brightness.light
                          ? 0.07
                          : 0.06,
                    ),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: file.path,
                      child: Text(
                        file.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (file.document.editable)
                    Flexible(child: _positionIndicator(file))
                  else
                    NotemarkNumeric(
                      '${file.document.byteSize} 字节',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  /// 状态条的位置指示：编辑态与源码态给行/列，预览面没有光标只给字节数。
  Widget _positionIndicator(LocalFileBuffer file) {
    if (file.document.kind == LocalFileKind.markdown) {
      if (file.mode == LocalFileEditorMode.preview) {
        // 预览只读，没有可报告的光标位置；按当前文本字节数给一个稳定信息。
        return _statusText(file, '${utf8.encode(file.text).length} 字节');
      }
      final rich = _rich;
      if (file.mode == LocalFileEditorMode.edit && rich != null) {
        return ListenableBuilder(
          listenable: rich,
          builder: (context, _) => _statusText(file, _richPositionLabel(rich)),
        );
      }
    }
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _source,
      builder: (context, value, _) {
        final offset = value.selection.extentOffset.clamp(0, value.text.length);
        final lines = value.text.substring(0, offset).split('\n');
        return _statusText(
          file,
          '行 ${lines.length}，列 ${lines.last.length + 1}',
        );
      },
    );
  }

  /// 源码与预览两面的查找条。
  ///
  /// 编辑态有自己的查找/替换栏（由富文本编辑器提供），这里只在源码与预览
  /// 两面出现，让这两个模式也能定位文字。
  Widget _findBar(LocalFileBuffer file) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String position = _findHits == 0
        ? '无匹配'
        : '${_findIndex + 1}/$_findHits';
    return Container(
      key: ValueKey('find-bar:${file.path}'),
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: colors.onSurface.withValues(
              alpha: Theme.of(context).brightness == Brightness.light
                  ? 0.07
                  : 0.06,
            ),
          ),
        ),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: NotemarkTextArea(
              key: ValueKey('find-input:${file.path}'),
              controller: _findQuery,
              autofocus: true,
              minLines: 1,
              maxLines: 1,
              textAlignVertical: TextAlignVertical.center,
              style: Theme.of(context).textTheme.bodySmall,
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '在当前文件中查找',
              ),
              onChanged: (String value) {
                _findIndex = -1;
                _findIn(value);
              },
              onSubmitted: (String value) => _findIn(value),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          NotemarkNumeric(position, style: Theme.of(context).textTheme.bodySmall),
          IconButton(
            tooltip: '上一个 (Shift+Enter)',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 26, height: 26),
            onPressed: _findHits == 0
                ? null
                : () => _findIn(_findQuery.text, forward: false),
            icon: const LucideIcon('chevron-up', size: 14),
          ),
          IconButton(
            tooltip: '下一个 (Enter)',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 26, height: 26),
            onPressed: _findHits == 0
                ? null
                : () => _findIn(_findQuery.text),
            icon: const LucideIcon('chevron-down', size: 14),
          ),
          IconButton(
            tooltip: '关闭查找 (Esc)',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 26, height: 26),
            onPressed: _toggleFind,
            icon: const LucideIcon('x', size: 14),
          ),
        ],
      ),
    );
  }

  Widget _statusText(LocalFileBuffer file, String position) => NotemarkNumeric(
    '$position  ·  UTF-8  ·  ${file.document.lineEnding == '\r\n' ? 'CRLF' : 'LF'}${file.dirty ? '  ·  未保存' : ''}',
    style: Theme.of(context).textTheme.bodySmall,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

  /// 富文本选区换算成「行/列」：块按段落计行，块内按换行累加。
  String _richPositionLabel(NotemarkRichTextController rich) {
    final List<BlockNode> blocks = rich.document.blocks.items;
    final DocumentPosition caret = rich.selection.caret;
    int line = 1;
    for (
      int index = 0;
      index < caret.blockIndex && index < blocks.length;
      index++
    ) {
      line += blocks[index].plainText.split('\n').length;
    }
    int column = 1;
    if (caret.blockIndex >= 0 && caret.blockIndex < blocks.length) {
      final String text = blocks[caret.blockIndex].plainText;
      final String head = text.substring(0, caret.offset.clamp(0, text.length));
      final List<String> pieces = head.split('\n');
      line += pieces.length - 1;
      column = pieces.last.length + 1;
    }
    return '行 $line，列 $column';
  }

  Widget _body(LocalFileBuffer file) {
    if (!file.document.editable) {
      return const Center(child: Text('此格式请在系统程序中打开。'));
    }
    // 纯文本文件只有裸文本编辑，不提供 Markdown 预览与富文本编辑。
    if (file.document.kind != LocalFileKind.markdown) return _sourceArea(file);
    switch (file.mode) {
      case LocalFileEditorMode.source:
        return _sourceArea(file);
      case LocalFileEditorMode.preview:
        return _previewArea(file);
      case LocalFileEditorMode.edit:
        return _editArea(file);
    }
  }

  /// 源码态：裸 Markdown 文本直接写回 [LocalFileBuffer.text]。
  Widget _sourceArea(LocalFileBuffer file) {
    // 源码态也是文件正文：字号取「正文字体大小」（保留等宽字体），并复位文字
    // 缩放，不随「非正文字体大小」变化。
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    return AppBodyTextScale(
      child: NotemarkTextArea(
        key: ValueKey('source:${file.path}'),
        controller: _source,
        scrollController: _sourceScroll,
        onChanged: _writeBuffer,
        focusNode: _focus,
        expands: true,
        maxLines: null,
        minLines: null,
        keyboardType: TextInputType.multiline,
        textAlignVertical: TextAlignVertical.top,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: bodyFontSize,
          height: 1.6,
        ),
        contentPadding: const EdgeInsets.all(AppScrollbar.gap),
        decoration: const InputDecoration(
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          hintText: '开始编辑本地文件…',
        ),
      ),
    );
  }

  /// 预览态：与对话正文同一套只读渲染，相对附件按当前文件所在目录解析。
  Widget _previewArea(LocalFileBuffer file) {
    // 预览属于正文：字号取「正文字体大小」，并在树内复位文字缩放，不随
    // 「非正文字体大小」二次放大。
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    final TextStyle bodyStyle =
        (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
          fontSize: bodyFontSize,
          height: 1.6,
        );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(
            right: AppSpacing.sm,
            top: AppSpacing.xxs,
          ),
          child: Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: ValueKey('preview-edit:${file.path}'),
              onPressed: () => ref
                  .read(localFilesControllerProvider.notifier)
                  .setMode(file.path, LocalFileEditorMode.edit),
              icon: const LucideIcon('pencil', size: 14),
              label: const Text('编辑'),
            ),
          ),
        ),
        Expanded(
          child: NotemarkScrollbar(
            controller: _previewScroll,
            child: SingleChildScrollView(
              controller: _previewScroll,
              padding: const EdgeInsets.only(
                left: AppSpacing.lg,
                right: AppScrollbar.gap,
                top: AppSpacing.xs,
                bottom: AppSpacing.xl,
              ),
              // 预览是独立面：选区容器由视图自己建，跨块选中复制与正文一致。
              child: AppBodyTextScale(
                child: NotemarkMarkdownView(
                  key: ValueKey('preview:${file.path}'),
                  markdown: file.text,
                  baseStyle: bodyStyle,
                  placeholder: '文件为空',
                  onOpenLink: (uri) => unawaited(_openLink(uri)),
                  onOpenFile: (target) => unawaited(_openTarget(target)),
                  fileTargetResolver: _resolveFileTarget,
                  imageSourceResolver: _resolveImageSource,
                  headingKeyFor: _anchorKeyFor,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 编辑态：复用富文本编辑器，内容经边界编码后写回 Markdown。
  Widget _editArea(LocalFileBuffer file) {
    _ensureRich(file);
    final rich = _rich;
    if (rich == null) return _sourceArea(file);
    // 编辑态正文同样取「正文字体大小」并复位文字缩放，与文档编辑器一致；
    // 否则会错误地跟随「非正文字体大小」。
    final double bodyFontSize =
        AppBodyFontSize.maybeOf(context) ?? AppSettings.defaultBodyFontSize;
    final TextStyle bodyStyle =
        (Theme.of(context).textTheme.bodyLarge ?? const TextStyle()).copyWith(
          fontSize: bodyFontSize,
          height: 1.7,
        );
    return AppBodyTextScale(
      child: NotemarkRichTextEditor(
        key: ValueKey('edit:${file.path}'),
        controller: rich,
        // 从预览点「编辑」或从源码切过来就直接可打字：用户已经表明要改这个
        // 文件，不该再多点一下正文才拿到光标。
        autofocus: true,
        placeholder: '文件为空',
        textStyle: bodyStyle,
        onOpenFile: (target) => unawaited(_openTarget(target)),
        imageSourceResolver: _resolveImageSource,
        onWriteRichClipboard: (String html, String text) =>
            const RichClipboardWriter().write(html: html, text: text),
      ),
    );
  }
}

class _SaveIntent extends Intent {
  const _SaveIntent();
}

class _FindIntent extends Intent {
  const _FindIntent();
}

class _CloseFindIntent extends Intent {
  const _CloseFindIntent();
}
