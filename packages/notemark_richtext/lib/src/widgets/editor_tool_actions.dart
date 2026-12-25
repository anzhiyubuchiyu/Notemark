part of 'notemark_rich_text_editor.dart';

extension _EditorToolActions on _NotemarkRichTextEditorState {
  /// 块内文本框的菜单（键盘唤出）。
  ///
  /// 指针右键由 [NotemarkSecondaryTapInterceptor] 拦下并交给
  /// [_showEditorContextMenu]，走不到这里；这里只在用户用键盘打开菜单时生效。
  /// 默认菜单的「粘贴」直接调 EditableText 的 pasteText，只把纯文本塞进当前
  /// 文本框：剪贴板里的 HTML 与 Markdown 不会被解析，图片与文件也不会变成对应
  /// 块，与 Ctrl+V 的结果完全不同。这里只把「粘贴」换成和快捷键同一条管道，
  /// 其余按钮（复制、剪切、全选）沿用框架默认。
  Widget _contextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    final List<ContextMenuButtonItem> items =
        editableTextState.contextMenuButtonItems;
    final List<ContextMenuButtonItem> patched = <ContextMenuButtonItem>[
      for (final ContextMenuButtonItem item in items)
        if (item.type == ContextMenuButtonType.paste)
          ContextMenuButtonItem(
            type: ContextMenuButtonType.paste,
            label: item.label,
            onPressed: () {
              editableTextState.hideToolbar();
              unawaited(_pasteFromClipboard());
            },
          )
        else
          item,
    ];
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editableTextState.contextMenuAnchors,
      buttonItems: patched,
    );
  }

  /// 编辑器内的右键菜单。
  ///
  /// 不用框架自带的文本框菜单：模型对次级按键的默认处理会把光标移到落点、
  /// 并把焦点抢到那一个输入框，右键就成了一次隐形的左键点击。菜单改由编辑器
  /// 统一弹出，右键只负责定菜单位置，光标与选区一概不动。
  ///
  /// 菜单收的是「作用在光标此刻所在的东西上」的动作：剪贴板、选区的文字格式、
  /// 当前块的类型与排版、在光标处插入。这三类动作的共同点是必须先有上下文才能
  /// 判断该不该做、有没有东西可做，放在右键里正好是「在哪儿点就在哪儿改」。
  /// 撤销重做、查找、大纲这类不需要上下文的动作留在工具栏。
  Future<void> _showEditorContextMenu(Offset globalPosition) async {
    final session = _documentSession;
    if (!_isCurrent(session)) return;
    // 菜单按「此刻看到的选区」构建：拖选后的文档选区若已被输入框聚焦
    // 收缩，先恢复完整范围，复制与文字格式才不会只作用在末端一行。
    if (_crossBlockSelection != null &&
        widget.controller.selection.isCollapsed) {
      widget.controller.setSelection(_crossBlockSelection!);
      await Future<void>.delayed(Duration.zero);
      if (!mounted || !_isCurrent(session)) return;
    }
    // 点击浮层时表格的失焦逻辑会收起选区，菜单使用打开时的字符快照。
    final cell = _cellHasFocus ? _focusedLocalSurface() : null;
    final range = cell?.controller.selection;
    final tableText = cell == null ? null : _tableSelectionClipboardText();
    final cellText =
        tableText ??
        (range != null && range.isValid
            ? range.textInside(cell!.controller.text)
            : '');
    final document = widget.controller.document;
    final String? action = await _EditorMenuSession.show(
      context,
      globalPosition,
      _editorContextMenuEntries(
        cellHasSelection: cell == null ? null : cellText.isNotEmpty,
        multiCell: tableText != null,
      ),
    );
    if (!_isCurrent(session) || action == null) {
      return;
    }
    if (cell != null) {
      bool sameCell() =>
          _isCurrent(session) &&
          identical(document, widget.controller.document) &&
          identical(cell.controller, _focusedLocalSurface()?.controller);
      if (!sameCell()) return;
      switch (action) {
        case 'copy':
          await Clipboard.setData(ClipboardData(text: cellText));
        case 'cut':
          if (_readOnly ||
              tableText != null ||
              range == null ||
              !range.isValid) {
            return;
          }
          await Clipboard.setData(ClipboardData(text: cellText));
          if (sameCell() && !_readOnly && cell.controller.selection == range) {
            _replaceLocalSelection(cell, '');
          }
        case 'paste':
          await _pasteFromClipboard();
        case 'selectAll':
          _refreshEditorTools(_clearTableSelection);
          cell.controller.selection = TextSelection(
            baseOffset: 0,
            extentOffset: cell.controller.text.length,
          );
      }
      return;
    }
    await _runEditorTool(action);
  }

  /// 右键菜单的条目清单。
  ///
  /// 收进来的只有两类：一类是必须先选中文字才能发挥的（文字格式、批注），另一类
  /// 是本来就该在右键的原地动作（剪贴板、整段操作）。块级与插入类动作不需要选区，
  /// 按约定留在功能栏——它们在光标折叠时就能用，放进右键只是多一次点击。
  List<_EditorMenuEntry> _editorContextMenuEntries({
    bool? cellHasSelection,
    bool multiCell = false,
  }) {
    final bool readOnly = widget.readOnly || widget.controller.readOnly;
    final DocumentSelection selection = _effectiveSelection;
    final bool hasSelection = cellHasSelection ?? !selection.isCollapsed;
    // 右键菜单按「此刻有没有选中文字」区分能力：没有选区时不存在可格式化的
    // 文字，文字格式与批注都不可用，也不读取待生效标记。剪贴板的复制/剪切
    // 同样只在有选中内容时可用。
    final Set<InlineMark> marks = cellHasSelection == null && hasSelection
        ? _selectionMarks(selection)
        : const <InlineMark>{};
    final bool canDeleteBlock = widget.controller.document.blocks.length > 1;
    bool markOn(InlineMark mark) => marks.contains(mark);

    final List<_EditorMenuEntry> entries = <_EditorMenuEntry>[
      if (!readOnly)
        _EditorMenuEntry.item(
          value: 'cut',
          label: '剪切',
          icon: 'scissors',
          shortcut: 'Ctrl+X',
          enabled: hasSelection && !multiCell,
        ),
      _EditorMenuEntry.item(
        value: 'copy',
        label: '复制',
        icon: 'copy',
        shortcut: 'Ctrl+C',
        enabled: hasSelection,
      ),
      if (!readOnly)
        _EditorMenuEntry.item(
          value: 'paste',
          label: '粘贴',
          icon: 'clipboard-paste',
          shortcut: 'Ctrl+V',
        ),
      _EditorMenuEntry.item(
        value: 'selectAll',
        label: '全选',
        shortcut: 'Ctrl+A',
      ),
    ];
    // 只读时菜单到此为止：下面全是改动正文的动作。
    if (readOnly || cellHasSelection != null) return entries;
    entries.addAll(<_EditorMenuEntry>[
      const _EditorMenuEntry.divider(),
      _EditorMenuEntry.item(
        value: 'format',
        label: '文字格式',
        icon: 'type',
        children: <_EditorMenuEntry>[
          _EditorMenuEntry.item(
            value: 'mark:bold',
            enabled: hasSelection,
            label: '加粗',
            icon: 'bold',
            shortcut: 'Ctrl+B',
            checked: markOn(InlineMark.bold),
          ),
          _EditorMenuEntry.item(
            value: 'mark:italic',
            enabled: hasSelection,
            label: '斜体',
            icon: 'italic',
            shortcut: 'Ctrl+I',
            checked: markOn(InlineMark.italic),
          ),
          _EditorMenuEntry.item(
            value: 'mark:underline',
            enabled: hasSelection,
            label: '下划线',
            icon: 'underline',
            shortcut: 'Ctrl+U',
            checked: markOn(InlineMark.underline),
          ),
          _EditorMenuEntry.item(
            value: 'mark:strikethrough',
            enabled: hasSelection,
            label: '删除线',
            icon: 'strikethrough',
            checked: markOn(InlineMark.strikethrough),
          ),
          const _EditorMenuEntry.divider(),
          const _EditorMenuEntry.section('作用于选区'),
          _EditorMenuEntry.item(
            value: 'inlineCode',
            label: '行内代码',
            icon: 'code',
            enabled: hasSelection,
            checked: markOn(InlineMark.code),
          ),
          _EditorMenuEntry.item(
            value: 'highlight',
            label: '高亮',
            icon: 'brush',
            enabled: hasSelection,
            checked: markOn(InlineMark.highlight),
          ),
          _EditorMenuEntry.item(
            value: 'subscript',
            label: '下标',
            enabled: hasSelection,
            checked: markOn(InlineMark.subscript),
          ),
          _EditorMenuEntry.item(
            value: 'superscript',
            label: '上标',
            enabled: hasSelection,
            checked: markOn(InlineMark.superscript),
          ),
          _EditorMenuEntry.item(
            value: 'textColor',
            label: '文字颜色…',
            icon: 'palette',
            enabled: hasSelection,
          ),
          _EditorMenuEntry.item(
            value: 'backgroundColor',
            label: '背景颜色…',
            icon: 'paint-bucket',
            enabled: hasSelection,
          ),
          const _EditorMenuEntry.divider(),
          _EditorMenuEntry.item(
            value: 'clearFormat',
            label: '清除格式',
            icon: 'remove-formatting',
            enabled: hasSelection,
          ),
        ],
      ),
      _EditorMenuEntry.item(
        value: 'comment',
        label: '添加批注…',
        icon: 'message-square',
        enabled: hasSelection,
      ),
      const _EditorMenuEntry.divider(),
      _EditorMenuEntry.item(
        value: 'copyBlock',
        label: '复制本段 Markdown',
        icon: 'file-text',
      ),
      _EditorMenuEntry.item(
        value: 'deleteBlock',
        label: '删除本段',
        icon: 'trash-2',
        danger: true,
        enabled: canDeleteBlock,
      ),
    ]);
    return entries;
  }

  /// 工具栏一级图标按钮。
  ///
  /// [tooltip] 只用于读屏与定位，鼠标悬停不弹文字：工具栏整体套在
  /// [NotemarkQuietTooltips] 里，提示等待时长被拉到不会触发。
  ///
  /// [shortcut] 会拼进读屏标签：工具栏不弹悬停文字，快捷键必须能通过语义树
  /// 拿到，否则它对键盘用户就是不存在的。
  Widget _toolbarButton(
    String icon,
    String tooltip,
    VoidCallback? onPressed, {
    bool active = false,
    String? shortcut,
  }) => Tooltip(
    message: shortcut == null ? tooltip : '$tooltip（$shortcut）',
    triggerMode: TooltipTriggerMode.manual,
    child: SizedBox(
      width: 28,
      height: 28,
      child: IconButton(
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        onPressed: onPressed,
        color: active ? Theme.of(context).colorScheme.primary : null,
        isSelected: active,
        icon: LucideIcon(icon, size: 18),
      ),
    ),
  );

  Future<void> _copySelection() async {
    final controller = widget.controller;
    // 拖选后输入框聚焦可能把文档选区收缩成末端单块；复制必须按用户看到的
    // 完整选区执行，先把记下的跨块范围放回去。
    final DocumentSelection selection = _effectiveSelection;
    if (!selection.isCollapsed && controller.selection != selection) {
      controller.setSelection(selection);
    }
    // 整篇复制时纯文本槽改用 Markdown 源码，与宿主「复制整篇」一致：只读纯文本
    // 的外部软件也能拿到带标题/表格/列表的结构，而不是被打平的段落；HTML 槽仍
    // 写富文本，支持 HTML 的软件照常识别格式。局部选区仍写纯文本。
    // 仅在宿主提供富剪贴板通道时这样做；没有通道的纯文本场景保持原样。
    final String text =
        controller.isWholeDocumentSelected && widget.onWriteRichClipboard != null
        ? controller.toMarkdown()
        : controller.selectedText();
    if (text.isEmpty) return;
    final writer = widget.onWriteRichClipboard;
    if (writer == null) {
      // 没有富剪贴板通道时只写纯文本：不要把内部块载荷 JSON 写进纯文本槽，
      // 否则复制到外部应用会得到一坨 JSON。
      await Clipboard.setData(ClipboardData(text: text));
      return;
    }
    // 只走宿主这一条写入路径：宿主负责把纯文本与 HTML 放进**同一次**剪贴板
    // 事务。分两次写会连续清空剪贴板两次，两次之间留出一个空档，粘贴方
    // 正好在空档读就是「没内容」，表现为复制时灵时不灵。
    try {
      await writer(controller.selectedHtml(), text);
    } catch (_) {
      // 宿主写入失败（通道未注册、剪贴板被占）时退回系统纯文本，
      // 至少保证 Ctrl+C 不是完全没反应。
      await Clipboard.setData(ClipboardData(text: text));
    }
  }

  /// 行首方块的操作菜单：复制该行内容、删除该行。
  ///
  /// 菜单贴着方块手柄的下沿展开：锚点取自手柄的渲染对象，不跟随点击点在方块
  /// 内部的偏移。与正文右键共用同一套菜单，样式与键盘行为一致。
  Future<void> _openBlockMenu(String blockId) async {
    final session = _documentSession;
    if (widget.readOnly) {
      return;
    }
    final RenderBox? handle =
        _blockHandleKeyFor(blockId).currentContext?.findRenderObject()
            as RenderBox?;
    if (handle == null || !handle.attached) {
      return;
    }
    final bool canDelete = widget.controller.document.blocks.length > 1;
    _refreshEditorTools(() => _blockMenuBlockId = blockId);
    final String? action = await _EditorMenuSession.show(
      context,
      handle.localToGlobal(Offset(0, handle.size.height + 2)),
      <_EditorMenuEntry>[
        _EditorMenuEntry.item(
          value: 'copy',
          label: '复制本段 Markdown',
          icon: 'file-text',
        ),
        _EditorMenuEntry.item(
          value: 'delete',
          label: '删除本段',
          icon: 'trash-2',
          danger: true,
          enabled: canDelete,
        ),
      ],
    );
    if (!_isCurrent(session)) {
      return;
    }
    _refreshEditorTools(() => _blockMenuBlockId = null);
    switch (action) {
      case 'copy':
        final int currentIndex = widget.controller.document.indexOfBlockId(
          blockId,
        );
        if (currentIndex >= 0) await _copyBlockContent(currentIndex);
      case 'delete':
        final int currentIndex = widget.controller.document.indexOfBlockId(
          blockId,
        );
        if (currentIndex >= 0) {
          _deleteBlockAt(currentIndex, blockId: blockId);
        }
    }
  }

  /// 把一行的 Markdown 源复制到剪贴板。
  Future<void> _copyBlockContent(int index) async {
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (index < 0 || index >= blocks.length) {
      return;
    }
    final String markdown = const MarkdownCodec()
        .encode(RichTextDocument.of(<BlockNode>[blocks[index]]))
        .trimRight();
    if (markdown.isEmpty) {
      _showEditorMessage('该行没有可复制的内容');
      return;
    }
    await Clipboard.setData(ClipboardData(text: markdown));
    if (!mounted) {
      return;
    }
    _showEditorMessage('已复制该行内容');
  }

  /// 删除一行，并把焦点交给相邻行。
  void _deleteBlockAt(int index, {String? blockId}) {
    final int count = widget.controller.document.blocks.length;
    final int currentIndex = blockId == null
        ? index
        : widget.controller.document.indexOfBlockId(blockId);
    if (count <= 1 || currentIndex < 0 || currentIndex >= count) {
      return;
    }
    final int target = currentIndex >= count - 1
        ? math.max(0, count - 2)
        : currentIndex;
    widget.controller.executeCommand(
      DeleteBlockCommand(blockIndex: currentIndex),
    );
    if (!mounted) {
      return;
    }
    unawaited(_navigateEditorBlock(target, 0, 0));
  }

  /// 在宿主 Scaffold 上提示一句操作结果；没有 ScaffoldMessenger 时静默跳过。
  void _showEditorMessage(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  /// 只读判定：组件参数与控制器任一为只读都按只读处理。
  bool get _readOnly => widget.readOnly || widget.controller.readOnly;

  bool _canEdit(Object session) => _isCurrent(session) && !_readOnly;

  Future<void> _cutSelection() async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final controller = widget.controller;
    final DocumentSelection selection = _effectiveSelection;
    final document = controller.document;
    await _copySelection();
    if (!_canEdit(session) ||
        !identical(document, controller.document) ||
        selection != _effectiveSelection) {
      return;
    }
    controller.setSelection(selection);
    controller.deleteSelection();
    _crossBlockSelection = null;
  }

  Future<void> _pasteFromClipboard() async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final controller = widget.controller;
    // 跨块选区上粘贴同样按完整选区替换；文档选区若已被输入框收缩，先放回去。
    final DocumentSelection selection = _effectiveSelection;
    final bool crossBlock =
        !selection.isCollapsed &&
        selection.start.blockIndex != selection.end.blockIndex;
    if (crossBlock && controller.selection.isCollapsed) {
      controller.setSelection(selection);
    }
    final focus = FocusManager.instance.primaryFocus;
    final document = controller.document;
    final local = crossBlock ? null : _focusedLocalSurface();
    final localSelection = local?.controller.selection;
    // 异步剪贴板只能写入发起粘贴的文档、输入框和选区。
    bool canPaste() =>
        _canEdit(session) &&
        identical(document, controller.document) &&
        identical(focus, FocusManager.instance.primaryFocus) &&
        (local == null
            ? _effectiveSelection == selection
            : local.controller.selection == localSelection);

    final RichClipboardData? rich = await widget.onReadRichClipboard?.call();
    if (!canPaste()) return;
    if (rich != null) {
      if (rich.filePaths.isNotEmpty) {
        final List<MediaSelection> media = widget.onImportMediaPaths == null
            ? <MediaSelection>[
                for (final String path in rich.filePaths)
                  MediaSelection(source: path),
              ]
            : await widget.onImportMediaPaths!(rich.filePaths);
        if (!canPaste()) return;
        for (final MediaSelection item in media) {
          final String name =
              item.name ?? item.source.split(RegExp(r'[/\\]')).last;
          final bool image =
              item.mimeType?.startsWith('image/') == true ||
              RegExp(
                r'\.(png|jpe?g|gif|webp|bmp|svg)$',
                caseSensitive: false,
              ).hasMatch(item.source);
          if (image) {
            controller.insertImage(source: item.source, alt: name);
          } else {
            controller.insertFile(
              name: name,
              path: item.source,
              mimeType: item.mimeType,
            );
          }
        }
        return;
      }
      if (rich.imageSource?.isNotEmpty == true) {
        controller.insertImage(source: rich.imageSource!);
        return;
      }
      if (local != null) {
        // 代码块、公式块与单元格只装得下文字：富剪贴板内容取它的纯文本形态
        // 落在本地光标处，不在这里长块结构；图片与文件按块插入（上面的分支）。
        _pasteIntoLocalSurface(local, _localTextOf(rich));
        return;
      }
      if (rich.html?.isNotEmpty == true && controller.pasteHtml(rich.html!)) {
        return;
      }
      if (rich.text?.isNotEmpty == true) {
        _pastePlainRaw(controller, rich.text!);
        return;
      }
    }
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!canPaste() || data?.text == null) return;
    if (local != null) {
      _pasteIntoLocalSurface(local, data!.text!);
      return;
    }
    _pastePlainRaw(controller, data!.text!);
  }

  /// 富剪贴板的文字形态：优先纯文本槽，其次 HTML 解出的正文。
  String _localTextOf(RichClipboardData rich) {
    final String? text = rich.text;
    if (text != null && text.isNotEmpty) {
      return text;
    }
    final String? html = rich.html;
    if (html != null && html.isNotEmpty) {
      try {
        return const HtmlCodec().decode(html).plainText;
      } catch (_) {
        return '';
      }
    }
    return '';
  }

  /// 当前聚焦的局部输入表面（代码/公式/Mermaid 块、表格单元格）。
  ///
  /// 这些表面的光标只存在于各自的 [TextEditingController] 里：表格单元格没有
  /// 文档位置，代码块的光标也不保证跟文档选区同步，粘贴必须读它们的本地选区。
  _LocalEditSurface? _focusedLocalSurface() {
    for (final BlockNode block in widget.controller.document.blocks.items) {
      if (block is! TableBlockNode) {
        continue;
      }
      for (int row = 0; row < block.table.rowCount; row++) {
        for (int column = 0; column < block.table.columnCount; column++) {
          final String key = '${block.id}:$row:$column';
          if (!(_cellFocusNodes[key]?.hasFocus ?? false)) {
            continue;
          }
          final TextEditingController? field = _cellControllers[key];
          if (field == null) {
            continue;
          }
          return _LocalEditSurface.cell(
            blockId: block.id,
            row: row,
            column: column,
            controller: field,
          );
        }
      }
    }
    for (final BlockNode block in widget.controller.document.blocks.items) {
      if (block is! CodeBlockNode) {
        continue;
      }
      if (!(_focusNodes[block.id]?.hasFocus ?? false)) {
        continue;
      }
      final TextEditingController? field = _textControllers[block.id];
      if (field == null) {
        continue;
      }
      return _LocalEditSurface.block(blockId: block.id, controller: field);
    }
    return null;
  }

  void _pasteIntoLocalSurface(_LocalEditSurface surface, String text) {
    if (text.isNotEmpty) _replaceLocalSelection(surface, text);
  }

  /// 按局部输入框自己的选区替换，光标落到插入文本之后。
  void _replaceLocalSelection(_LocalEditSurface surface, String text) {
    final TextEditingController field = surface.controller;
    final String current = field.text;
    final TextSelection selection = field.selection;
    final int start = selection.isValid
        ? selection.start.clamp(0, current.length)
        : current.length;
    final int end = selection.isValid
        ? selection.end.clamp(start, current.length)
        : current.length;
    final bool changed = surface.isCell
        ? widget.controller.replaceTableCellRange(
            surface.blockId,
            row: surface.row!,
            column: surface.column!,
            start: start,
            end: end,
            text: text,
          )
        : widget.controller.replaceBlockRange(
            surface.blockId,
            start: start,
            end: end,
            text: text,
          );
    if (!changed) {
      return;
    }
    final int caret = start + text.length;
    if (!surface.isCell) {
      final int index = widget.controller.document.indexOfBlockId(
        surface.blockId,
      );
      if (index >= 0) {
        _setCaret(index, caret);
      }
    }
    // 文档回写只负责文本：本地光标停在哪里是输入框自己的状态，这里显式对齐，
    // 否则单元格会停在格尾、代码块会沿用回写时算出的旧位置。
    field.value = TextEditingValue(
      text: field.text,
      selection: TextSelection.collapsed(
        offset: caret.clamp(0, field.text.length),
      ),
    );
    _refreshEditorTools(() {});
  }

  /// 粘贴一段没有富剪贴板结构的文本。
  ///
  /// 先识别本编辑器的块载荷，否则只有明显是 Markdown 源码
  /// 时才按 Markdown 解析成块，其余按纯文本插入。避免把普通段落里的 * # - 之类
  /// 误当格式，导致粘贴结果错乱。
  void _pastePlainRaw(NotemarkRichTextController controller, String raw) {
    if (controller.pasteBlocksPayload(raw)) return;
    if (MarkdownCodec.looksLikeMarkdown(raw) && controller.pasteMarkdown(raw)) {
      return;
    }
    controller.pastePlainText(raw);
  }

  Future<void> _insertImage() async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final controller = widget.controller;
    final MediaSelection? media = await widget.onPickImage?.call();
    if (!mounted || !_canEdit(session)) return;
    if (media == null) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('未选择图片。')));
      return;
    }
    controller.insertImage(source: media.source, alt: media.name);
  }

  Future<void> _insertFile() async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final controller = widget.controller;
    MediaSelection? media = await widget.onPickFile?.call();
    if (!mounted || !_canEdit(session)) return;
    if (media == null && widget.onPickFile == null) {
      final TextEditingController path = TextEditingController();
      final String? result = await showNotemarkDialog<String>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: const Text('插入文件'),
          content: TextField(
            controller: path,
            autofocus: true,
            decoration: const InputDecoration(labelText: '文件路径'),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, path.text.trim()),
              child: const Text('确定'),
            ),
          ],
        ),
      );
      path.dispose();
      if (!_canEdit(session)) return;
      if (result != null && result.isNotEmpty) {
        media = MediaSelection(source: result);
      }
    }
    if (media == null) return;
    final name = media.name ?? media.source.split(RegExp(r'[/\\]')).last;
    if (attachmentIconName(name, mimeType: media.mimeType) == 'image') {
      controller.insertImage(source: media.source, alt: name);
    } else {
      controller.insertFile(
        name: name,
        path: media.source,
        mimeType: media.mimeType,
      );
    }
  }

  /// 工具栏：不依赖选区就能用的动作都留在这里。
  ///
  /// 判据是「这个动作要不要先选中文字」：要的进右键菜单（文字格式、批注），
  /// 不要的留在工具栏。块级与插入类动作在光标折叠时就能用，放进右键只是让用户
  /// 多点一次。块类型按钮上的两个字本身就是「你在哪种块里」的可见反馈。
  Widget buildRichEditorToolbar(ThemeData theme) {
    final BlockNode block = widget.controller.document.blockAt(
      widget.controller.selection.caret.blockIndex,
    );
    final List<PopupMenuEntry<String>> hostItems =
        widget.toolbarMenuBuilder?.call(context) ??
        const <PopupMenuEntry<String>>[];
    Widget divider() => Container(
      width: 1,
      height: 16,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: theme.colorScheme.outlineVariant,
    );

    return NotemarkQuietTooltips(
      child: Container(
        key: const ValueKey<String>('rich-editor-toolbar'),
        height: AppControlHeight.toolbar,
        // 左侧内缩与正文列表一致：工具栏的第一个控件落在行首槽位的正上方，
        // 而不是浮在版心之外。
        padding: const EdgeInsets.only(
          left: _NotemarkRichTextEditorState._toolbarInset,
          right: 4,
        ),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              // 窄窗口下仍可横向滚动取用：左侧动作不变形、不换行。
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    _blockTypeControl(theme, block),
                    _toolbarMenu(
                      theme,
                      anchorKey: _listAnchorKey,
                      tooltip: '列表',
                      icon: 'list',
                      active: block.type.isList,
                      entries: <_EditorMenuEntry>[
                        _EditorMenuEntry.item(
                          value: 'listBulleted',
                          label: '无序列表',
                          icon: 'list',
                          checked: block.type == BlockType.bulletedList,
                        ),
                        _EditorMenuEntry.item(
                          value: 'listNumbered',
                          label: '有序列表',
                          icon: 'list-ordered',
                          checked: block.type == BlockType.numberedList,
                        ),
                        _EditorMenuEntry.item(
                          value: 'listTodo',
                          label: '待办',
                          icon: 'list-checks',
                          checked: block.type == BlockType.todoList,
                        ),
                      ],
                    ),
                    _toolbarMenu(
                      theme,
                      anchorKey: _paragraphAnchorKey,
                      tooltip: '段落排版',
                      icon: _alignmentIcon(block.attributes.alignment),
                      active:
                          block.attributes.alignment != BlockAlignment.left ||
                          block.attributes.indent > 0,
                      entries: <_EditorMenuEntry>[
                        _EditorMenuEntry.item(
                          value: 'indent',
                          label: '增加缩进',
                          icon: 'indent-increase',
                          shortcut: 'Tab',
                        ),
                        _EditorMenuEntry.item(
                          value: 'outdent',
                          label: '减少缩进',
                          icon: 'indent-decrease',
                          shortcut: 'Shift+Tab',
                        ),
                        const _EditorMenuEntry.divider(),
                        for (final BlockAlignment alignment
                            in BlockAlignment.values)
                          _EditorMenuEntry.item(
                            value: 'align:${alignment.wireName}',
                            label: _alignmentLabel(alignment),
                            icon: _alignmentIcon(alignment),
                            checked: block.attributes.alignment == alignment,
                          ),
                      ],
                    ),
                    _toolbarButton(
                      'link',
                      '链接',
                      _readOnly
                          ? null
                          : () => unawaited(_runEditorTool('link')),
                      shortcut: 'Ctrl+K',
                    ),
                    divider(),
                    _toolbarMenu(
                      theme,
                      anchorKey: _insertAnchorKey,
                      tooltip: '插入',
                      icon: 'plus',
                      entries: const <_EditorMenuEntry>[
                        _EditorMenuEntry.section('媒体'),
                        _EditorMenuEntry.item(
                          value: 'image',
                          label: '图片…',
                          icon: 'image',
                        ),
                        _EditorMenuEntry.item(
                          value: 'file',
                          label: '文件…',
                          icon: 'file',
                        ),
                        _EditorMenuEntry.section('结构'),
                        _EditorMenuEntry.item(
                          value: 'table',
                          label: '表格',
                          icon: 'table',
                        ),
                        _EditorMenuEntry.item(
                          value: 'code',
                          label: '代码块',
                          icon: 'code',
                        ),
                        _EditorMenuEntry.item(
                          value: 'inlineFormula',
                          label: '公式…',
                          icon: 'square-function',
                        ),
                        _EditorMenuEntry.item(
                          value: 'mermaid',
                          label: 'Mermaid 图',
                          icon: 'workflow',
                        ),
                        _EditorMenuEntry.item(
                          value: 'divider',
                          label: '分割线',
                          icon: 'minus',
                        ),
                        _EditorMenuEntry.section('容器'),
                        _EditorMenuEntry.item(
                          value: 'quote',
                          label: '引用',
                          icon: 'quote',
                        ),
                        _EditorMenuEntry.item(
                          value: 'callout',
                          label: '提示框',
                          icon: 'lightbulb',
                        ),
                        _EditorMenuEntry.item(
                          value: 'toggle',
                          label: '折叠列表',
                          icon: 'list-tree',
                        ),
                      ],
                    ),
                    _toolbarButton(
                      'file-text',
                      'Frontmatter',
                      _readOnly
                          ? null
                          : () => unawaited(_runEditorTool('frontmatter')),
                    ),
                    divider(),
                    _toolbarButton(
                      'undo',
                      '撤销',
                      !_readOnly && widget.controller.canUndo
                          ? () => _runToolAction(widget.controller.undo)
                          : null,
                      shortcut: 'Ctrl+Z',
                    ),
                    _toolbarButton(
                      'redo',
                      '重做',
                      !_readOnly && widget.controller.canRedo
                          ? () => _runToolAction(widget.controller.redo)
                          : null,
                      shortcut: 'Ctrl+Shift+Z',
                    ),
                    divider(),
                    _toolbarButton(
                      'search',
                      '查找与替换',
                      () => _refreshEditorTools(() => _showFind = true),
                      shortcut: 'Ctrl+F',
                    ),
                    _toolbarButton(
                      'panel-left',
                      '大纲',
                      () => _refreshEditorTools(
                        () => _showOutline = !_showOutline,
                      ),
                      active: _showOutline,
                    ),
                  ],
                ),
              ),
            ),
            if (widget.toolbarTrailing != null) widget.toolbarTrailing!,
            if (hostItems.isNotEmpty)
              PopupMenuButton<String>(
                tooltip: '更多操作',
                padding: EdgeInsets.zero,
                iconSize: 18,
                requestFocus: false,
                popUpAnimationStyle: const AnimationStyle(
                  duration: Duration(milliseconds: 90),
                  curve: Curves.easeOutCubic,
                ),
                constraints: const BoxConstraints(minWidth: 180, maxWidth: 300),
                icon: const LucideIcon('more-horizontal', size: 18),
                onSelected: (String value) =>
                    widget.onToolbarMenuSelected?.call(value),
                itemBuilder: (_) => hostItems,
              ),
          ],
        ),
      ),
    );
  }

  /// 工具栏上的图标下拉：点击展开，再点或点菜单外收起。
  ///
  /// 只读时入口留在原位不展开：这类下拉里全是改动正文的动作，
  /// 置灰保证只读与编辑的版式一致，又不会误开面板。
  Widget _toolbarMenu(
    ThemeData theme, {
    required GlobalKey anchorKey,
    required String tooltip,
    required String icon,
    required List<_EditorMenuEntry> entries,
    bool active = false,
  }) {
    return _ReadOnlyDisabled(
      disabled: _readOnly,
      child: _ToolbarHoverMenu(
        anchorKey: anchorKey,
        tooltip: tooltip,
        icon: icon,
        active: active,
        entries: entries,
        onOpen: (GlobalKey key) => _openToolbarMenu(key, entries),
      ),
    );
  }

  /// 展开工具栏下拉：锚在按钮下沿；点选后把焦点与光标还给正文。
  Future<void> _openToolbarMenu(
    GlobalKey anchorKey,
    List<_EditorMenuEntry> entries,
  ) async {
    final session = _documentSession;
    if (_readOnly) return;
    final RenderBox? button =
        anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (button == null || !button.attached || !mounted) return;
    final String? action = await _EditorMenuSession.show(
      context,
      button.localToGlobal(Offset(0, button.size.height + 2)),
      entries,
    );
    if (!_isCurrent(session) || action == null) return;
    _runToolAction(() => unawaited(_runEditorTool(action)));
  }

  /// 块类型入口：文字按钮 + 与其它下拉同一套菜单，切换类型时只换按钮上的两个字。
  /// 只读时保留按钮上的当前类型作为可见反馈，但不展开菜单。
  Widget _blockTypeControl(ThemeData theme, BlockNode block) {
    return _ReadOnlyDisabled(
      disabled: _readOnly,
      child: _blockTypeButton(theme, block),
    );
  }

  Widget _blockTypeButton(ThemeData theme, BlockNode block) {
    return ValueListenableBuilder<bool>(
      valueListenable: _blockTypeHovered,
      builder: (BuildContext context, bool hovered, Widget? child) => Tooltip(
        message: '块类型',
        triggerMode: TooltipTriggerMode.manual,
        child: NotemarkHoverRegion(
          onEnter: (_) => _blockTypeHovered.value = true,
          onExit: (_) => _blockTypeHovered.value = false,
          child: GestureDetector(
            key: _blockTypeAnchorKey,
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_openBlockTypeMenu(block)),
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              constraints: const BoxConstraints(minWidth: 64, minHeight: 28),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              // 与工具栏其它按钮一致的悬停浅底；块类型没有选中态，
              // 悬停只给一层 onSurface 灰，不弹面板、不改变文字色。
              decoration: BoxDecoration(
                color: hovered
                    ? theme.colorScheme.onSurface.withValues(alpha: 0.06)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    _blockTypeLabel(block.type),
                    style: theme.textTheme.labelMedium,
                  ),
                  const SizedBox(width: 4),
                  IconTheme(
                    data: IconThemeData(
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    child: const LucideIcon('chevron-down', size: 14),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 展开块类型菜单：锚在按钮下沿，当前类型打勾。
  Future<void> _openBlockTypeMenu(BlockNode block) async {
    final session = _documentSession;
    if (_readOnly) return;
    final RenderBox? button =
        _blockTypeAnchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (button == null || !button.attached || !mounted) return;
    final String? action = await _EditorMenuSession.show(
      context,
      button.localToGlobal(Offset(0, button.size.height + 2)),
      <_EditorMenuEntry>[
        for (final BlockType type
            in _NotemarkRichTextEditorState._blockTypeChoices)
          _EditorMenuEntry.item(
            value: 'blockType:${type.wireName}',
            label: switch (type) {
              BlockType.heading1 => '一级标题',
              BlockType.heading2 => '二级标题',
              BlockType.heading3 => '三级标题',
              _ => '正文',
            },
            checked: block.type == type,
          ),
      ],
    );
    if (!_isCurrent(session) || action == null) return;
    _runToolAction(() => unawaited(_runEditorTool(action)));
  }

  String _alignmentIcon(BlockAlignment alignment) => switch (alignment) {
    BlockAlignment.left => 'text-align-start',
    BlockAlignment.center => 'text-align-center',
    BlockAlignment.right => 'text-align-end',
    BlockAlignment.justify => 'text-align-justify',
  };

  /// 对齐方式的中文标签；工具栏按钮与菜单共用。
  String _alignmentLabel(BlockAlignment alignment) => switch (alignment) {
    BlockAlignment.left => '左对齐',
    BlockAlignment.center => '居中对齐',
    BlockAlignment.right => '右对齐',
    BlockAlignment.justify => '两端对齐',
  };

  /// 工具栏动作执行前记录光标，结束后把焦点与光标还给编辑器。
  void _runToolAction(VoidCallback action) {
    final DocumentPosition caret = widget.controller.selection.caret;
    try {
      action();
    } finally {
      _restoreEditorFocus(caret);
    }
  }

  void _restoreEditorFocus(DocumentPosition caret) {
    if (widget.readOnly || widget.controller.readOnly) {
      return;
    }
    final session = _documentSession;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_canEdit(session)) {
        _focusBlock(caret.blockIndex, caret.offset);
      }
    });
  }

  Future<void> _runEditorTool(String value) async {
    final session = _documentSession;
    final DocumentPosition caret = widget.controller.selection.caret;
    final bool restoreFocus =
        value != 'find' &&
        value != 'outline' &&
        value != 'paste' &&
        value != 'cut' &&
        value != 'copy' &&
        value != 'selectAll';
    try {
      await _performEditorTool(value);
    } finally {
      if (restoreFocus && _canEdit(session)) {
        _restoreEditorFocus(caret);
      }
    }
  }

  /// 只读下不执行的工具：全部写类动作。查找、大纲、复制、全选与宿主菜单保留，
  /// 它们在只读态仍然可用。
  static const Set<String> _readOnlyBlockedTools = <String>{
    'undo',
    'redo',
    'cut',
    'paste',
    'clearFormat',
    'deleteBlock',
    'comment',
    'textColor',
    'backgroundColor',
    'clearTextColor',
    'clearBackgroundColor',
    'highlight',
    'inlineCode',
    'subscript',
    'superscript',
    'bullets',
    'listBulleted',
    'listNumbered',
    'listTodo',
    'indent',
    'outdent',
    'toggle',
    'quote',
    'callout',
    'table',
    'image',
    'file',
    'code',
    'mermaid',
    'divider',
    'link',
    'inlineFormula',
    'frontmatter',
  };

  /// [value] 是否为改动正文的工具；块类型、对齐、标记、提示框变体按前缀识别。
  bool _isWriteToolValue(String value) =>
      value.startsWith('align:') ||
      value.startsWith('callout:') ||
      value.startsWith('blockType:') ||
      value.startsWith('mark:') ||
      _readOnlyBlockedTools.contains(value);

  Future<void> _performEditorTool(String value) async {
    // 只读下写类工具不执行：入口已置灰，这里再挡一层，
    // 快捷键与宿主程序调用都不会绕过。
    if (_readOnly && _isWriteToolValue(value)) return;
    if (value.startsWith('align:')) {
      widget.controller.setAlignment(
        BlockAlignment.fromWire(value.substring(6)),
      );
      return;
    }
    if (value.startsWith('callout:')) {
      widget.controller.setCalloutVariant(value.substring(8));
      return;
    }
    if (value.startsWith('blockType:')) {
      widget.controller.setBlockType(
        BlockType.fromWire(value.substring('blockType:'.length)),
      );
      return;
    }
    if (value.startsWith('mark:')) {
      widget.controller.toggleMark(
        InlineMark.fromWire(value.substring('mark:'.length)) ?? InlineMark.bold,
      );
      return;
    }
    switch (value) {
      case 'undo':
        widget.controller.undo();
      case 'redo':
        widget.controller.redo();
      case 'find':
        _refreshEditorTools(() => _showFind = true);
      case 'outline':
        _refreshEditorTools(() => _showOutline = !_showOutline);
      case 'copy':
        await _copySelection();
      case 'cut':
        await _cutSelection();
      case 'paste':
        await _pasteFromClipboard();
      case 'selectAll':
        _selectAllWholeDocument();
      case 'clearFormat':
        widget.controller.executeCommand(const ClearStyleCommand());
      case 'copyBlock':
        await _copyBlockContent(widget.controller.selection.caret.blockIndex);
      case 'deleteBlock':
        _deleteBlockAt(widget.controller.selection.caret.blockIndex);
      case 'comment':
        await _addSelectionComment();
      case 'textColor':
        await _pickTextColor(false);
      case 'backgroundColor':
        await _pickTextColor(true);
      case 'clearTextColor':
        _applyToSelectionOnly(
          () => widget.controller.executeCommand(const SetTextColorCommand()),
        );
      case 'clearBackgroundColor':
        _applyToSelectionOnly(
          () => widget.controller.executeCommand(
            const SetTextColorCommand(background: true),
          ),
        );
      case 'highlight':
        _applyToSelectionOnly(
          () => widget.controller.toggleMark(InlineMark.highlight),
        );
      case 'inlineCode':
        _applyToSelectionOnly(
          () => widget.controller.toggleMark(InlineMark.code),
        );
      case 'subscript':
        _applyToSelectionOnly(
          () => widget.controller.toggleMark(InlineMark.subscript),
        );
      case 'superscript':
        _applyToSelectionOnly(
          () => widget.controller.toggleMark(InlineMark.superscript),
        );
      case 'bullets':
        widget.controller.toggleList(BlockType.bulletedList);
      case 'listBulleted':
        widget.controller.toggleList(BlockType.bulletedList);
      case 'listNumbered':
        widget.controller.toggleList(BlockType.numberedList);
      case 'listTodo':
        widget.controller.toggleList(BlockType.todoList);
      case 'indent':
        widget.controller.indent(1);
      case 'outdent':
        widget.controller.indent(-1);
      case 'toggle':
        widget.controller.setBlockType(BlockType.toggle);
      case 'quote':
        widget.controller.toggleQuote();
      case 'callout':
        widget.controller.setBlockType(BlockType.callout);
      case 'table':
        widget.controller.insertTable();
      case 'image':
        await _insertImage();
      case 'file':
        await _insertFile();
      case 'code':
        widget.controller.setBlockType(BlockType.codeBlock);
      case 'mermaid':
        widget.controller.setBlockType(BlockType.mermaid);
      case 'divider':
        widget.controller.setBlockType(BlockType.divider);
      case 'link':
        await _editLink();
      case 'inlineFormula':
        await _editFormula();
      case 'frontmatter':
        await _editFrontmatter();
      default:
        widget.onToolbarMenuSelected?.call(value);
    }
  }

  /// 只在有选区时执行格式命令。
  ///
  /// 上下标、行内代码与颜色都只作用于当前选区：光标折叠时没有可施加的目标，
  /// 点了也不该把格式留给之后的输入，否则会出现「点过一次，后面打的字
  /// 全是上标」的持续生效。
  void _applyToSelectionOnly(VoidCallback action) {
    if (widget.controller.selection.isCollapsed) return;
    action();
  }

  /// 为当前选区新建批注。选区折叠时不弹输入框，只提示先选中文本。
  Future<void> _addSelectionComment() async {
    if (widget.controller.selection.isCollapsed) return;
    await showNotemarkCommentComposer(context, widget.controller);
  }

  Future<void> _pickTextColor(bool background) async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final DocumentSelection selection = widget.controller.selection;
    // 没有选区时不弹取色框：上色目标不存在，确认后会把整段默认色改掉。
    if (selection.isCollapsed) return;
    final BlockNode block = widget.controller.document.blockAt(
      selection.caret.blockIndex,
    );
    final List<InlineNode> selected = InlineNodes.slice(
      block.inlines,
      selection.normalized().start.offset,
      selection.normalized().end.offset,
    );
    final int? initial = background
        ? (selected.firstOrNull?.backgroundColor ??
              block.attributes.backgroundColor)
        : (selected.firstOrNull?.textColor ?? block.attributes.textColor);
    final RichTextColorSelection? result =
        await showNotemarkDialog<RichTextColorSelection>(
          context: context,
          builder: (_) => RichTextColorPickerDialog(
            initialColor: initial,
            background: background,
          ),
        );
    if (!_canEdit(session) || result == null) return;
    widget.controller.setSelection(selection);
    widget.controller.executeCommand(
      SetTextColorCommand(color: result.color, background: background),
    );
  }

  Future<void> _editLink({String? initialUrl}) async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final DocumentSelection selection = widget.controller.selection;
    final TextEditingController url = TextEditingController(
      text: initialUrl ?? '',
    );
    final String? result = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('链接'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: url,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '链接地址',
              hintText: 'https://',
            ),
            onSubmitted: (_) => Navigator.pop(dialogContext, url.text.trim()),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, ''),
            child: const Text('移除链接'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, url.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    url.dispose();
    if (!_canEdit(session) || result == null) return;
    widget.controller.setSelection(selection);
    if (selection.isCollapsed && result.isNotEmpty) {
      widget.controller.executeCommand(InsertTextCommand(result, link: result));
    } else {
      widget.controller.executeCommand(
        SetLinkCommand(result.isEmpty ? null : result),
      );
    }
  }

  Future<void> _editFormula({bool display = false, String? blockId}) async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final DocumentSelection selection = widget.controller.selection;
    final BlockNode selectedBlock = widget.controller.document.blockAt(
      selection.caret.blockIndex,
    );
    final bool editingBlock =
        selectedBlock is CodeBlockNode &&
        selectedBlock.type == BlockType.formula;
    final String source = editingBlock
        ? selectedBlock.code
        : widget.controller.selectedText();
    final String? result = await showNotemarkDialog<String>(
      context: context,
      builder: (_) =>
          FormulaEditDialog(source: source, display: display || editingBlock),
    );
    if (!_canEdit(session) || result == null) return;
    widget.controller.setSelection(selection);
    if (display || editingBlock) {
      if (!editingBlock) widget.controller.setBlockType(BlockType.formula);
      final BlockNode target = widget.controller.document.blockAt(
        widget.controller.selection.caret.blockIndex,
      );
      widget.controller.updateBlockFormula(blockId ?? target.id, result);
    } else {
      widget.controller.updateInlineFormula(result);
    }
  }

  Future<void> _editFrontmatter() async {
    final session = _documentSession;
    if (!_canEdit(session)) return;
    final TextEditingController source = TextEditingController(
      text: widget.controller.document.frontmatter ?? '',
    );
    final String? result = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Frontmatter'),
        content: SizedBox(
          width: 480,
          child: NotemarkTextArea(
            controller: source,
            autofocus: true,
            minLines: 6,
            maxLines: 16,
            style: const TextStyle(fontFamily: 'Consolas'),
            contentPadding: const EdgeInsets.fromLTRB(
              10,
              8,
              AppScrollbar.gap,
              8,
            ),
            decoration: const InputDecoration(hintText: 'title: 未命名笔记'),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, source.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    source.dispose();
    if (!_canEdit(session) || result == null) return;
    widget.controller.executeCommand(SetFrontmatterCommand(result));
  }

  Widget buildRichCodeBlock(
    ThemeData theme,
    CodeBlockNode block, {
    bool selected = false,
  }) {
    final TextEditingController controller = _textControllerFor(
      block.id,
      block.code,
    );
    final FocusNode focus = _focusNodeFor(block.id);
    final bool formula = block.type == BlockType.formula;
    final bool mermaid = block.type == BlockType.mermaid;
    final bool wrap = block.attributes.extra['wrap'] != false;
    const TextStyle codeStyle = TextStyle(
      fontFamily: 'Consolas',
      fontFamilyFallback: <String>['Courier New'],
      fontSize: 14,
    );
    final Widget field = _editorField(
      focusNode: focus,
      child: Focus(
        onKeyEvent: (_, KeyEvent event) => _handleKey(event, block, controller),
        child: TextField(
          controller: controller,
          focusNode: focus,
          readOnly: widget.readOnly,
          maxLines: null,
          minLines: 2,
          style: codeStyle,
          // 与正文、只读视图同一取框口径：代码块的选区行高不随平台默认变化。
          selectionHeightStyle: AppSelectionGeometry.heightStyle,
          selectionWidthStyle: AppSelectionGeometry.widthStyle,
          // 右键菜单由编辑器统一接管，粘贴与 Ctrl+V 走同一条富剪贴板管道。
          contextMenuBuilder: _contextMenu,
          decoration: InputDecoration(
            isCollapsed: true,
            contentPadding: EdgeInsets.zero,
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            errorBorder: InputBorder.none,
            focusedErrorBorder: InputBorder.none,
            hintText: formula ? '输入 LaTeX 公式…' : '在此输入代码…',
          ),
          // 连击与拖选后的首次点击也必须同步：框架默认只在「独立的一次点击」
          // 时回调 onTap，连点或拖选后点空白时不触发，光标与文档选区会脱节。
          onTapAlwaysCalled: true,
          onTap: () => _setCaret(
            widget.controller.document.indexOfBlockId(block.id),
            controller.selection.extentOffset.clamp(0, controller.text.length),
          ),
          onChanged: (String value) {
            widget.controller.composing =
                controller.value.composing.isValid &&
                !controller.value.composing.isCollapsed;
            widget.controller.applyTextEdit(
              block.id,
              value,
              caretOffset: controller.selection.extentOffset,
            );
          },
        ),
      ),
    );
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        // 整块落在选区里时，底色直接换成「选区色落在页面表面上」的不透明
        // 结果：工具条、内边距与代码区一起变色，不留白边，也不会与字形上的
        // 原生选区重复叠加而深浅不一。
        color: selected
            ? AppSelectionStyle.blockSurfaceFill(context)
            : theme.colorScheme.surfaceContainerHighest.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: selected
              ? AppSelectionStyle.blockBorder(context)
              : theme.colorScheme.outlineVariant.withValues(alpha: .6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _DragHoverGuard(
            selectionPressed: () => _selectionPointerDown != null,
            child: Row(
            children: <Widget>[
              LucideIcon(
                formula
                    ? 'square-function'
                    : mermaid
                    ? 'git-branch'
                    : 'code',
                size: 14,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 6),
              if (formula || mermaid)
                Text(
                  formula ? '公式' : 'Mermaid',
                  style: theme.textTheme.labelSmall,
                )
              else
                PopupMenuButton<String>(
                  tooltip: '代码语言',
                  initialValue: block.language ?? 'text',
                  onSelected: widget.readOnly
                      ? null
                      : (String language) => widget.controller.setCodeLanguage(
                          language,
                          blockId: block.id,
                        ),
                  itemBuilder: (_) => <PopupMenuEntry<String>>[
                    for (final String language in editorCodeLanguages)
                      CheckedPopupMenuItem<String>(
                        value: language,
                        checked: (block.language ?? 'text') == language,
                        child: Text(language == 'text' ? '纯文本' : language),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 3,
                      horizontal: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          block.language ?? '纯文本',
                          style: theme.textTheme.labelSmall,
                        ),
                        const LucideIcon('chevron-down', size: 14),
                      ],
                    ),
                  ),
                ),
              const Spacer(),
              if (formula && !widget.readOnly)
                _toolbarButton('pencil', '编辑公式', () {
                  _setCaret(
                    widget.controller.document.indexOfBlockId(block.id),
                    0,
                  );
                  unawaited(_editFormula(display: true, blockId: block.id));
                }),
              if (!formula && !mermaid)
                _toolbarButton(
                  'scroll-text',
                  '自动换行',
                  widget.readOnly
                      ? null
                      : () => widget.controller.executeCommand(
                          SetBlockAttributesCommand(
                            block.attributes.copyWith(
                              extra: <String, Object?>{
                                ...block.attributes.extra,
                                'wrap': !wrap,
                              },
                            ),
                            blockId: block.id,
                          ),
                        ),
                  active: wrap,
                ),
              _toolbarButton(
                'copy',
                '复制源码',
                () => Clipboard.setData(ClipboardData(text: controller.text)),
              ),
              if (!widget.readOnly)
                _blockDeleteButton(block.id, tooltip: '删除代码块'),
            ],
          ),
          ),
          if (mermaid && block.code.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: MermaidDiagram(source: block.code, maxWidth: 720),
            ),
          if (formula)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: FormulaView(
                source: block.code,
                display: true,
                textStyle: widget.textStyle,
              ),
            ),
          if (!formula ||
              focus.hasFocus ||
              _inlineSourceBlocks.contains(block.id))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: wrap || formula || mermaid
                  ? field
                  : _HorizontalCodeField(
                      blockId: block.id,
                      code: block.code,
                      style: codeStyle,
                      thumbKey: _blockThumbKeyFor(block.id),
                      child: field,
                    ),
            ),
          if (formula &&
              !widget.readOnly &&
              !focus.hasFocus &&
              !_inlineSourceBlocks.contains(block.id))
            TextButton(
              onPressed: () => _activateInlineSource(
                block,
                widget.controller.document.indexOfBlockId(block.id),
                0,
              ),
              child: const Text('编辑源码'),
            ),
        ],
      ),
    );
  }

  void _activateInlineSource(BlockNode block, int index, int offset) {
    _refreshEditorTools(() => _inlineSourceBlocks.add(block.id));
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _focusBlock(index, offset),
    );
  }

  Widget _formulaTextPreview(
    TextBlockNode block,
    int index,
    TextStyle base,
    TextEditingController controller,
  ) {
    int offset = 0;
    final List<InlineSpan> spans = <InlineSpan>[];
    for (final InlineNode node in block.inlines) {
      final int start = offset;
      offset += node.text.length;
      final TextStyle style = controller is _RichTextEditingController
          ? controller._styleForNode(node, base, context)
          : base;
      if (node.formula) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: GestureDetector(
              onDoubleTap: widget.readOnly
                  ? null
                  : () {
                      widget.controller.setSelection(
                        DocumentSelection(
                          DocumentPosition(index, start),
                          DocumentPosition(index, start + node.text.length),
                        ),
                      );
                      unawaited(_editFormula());
                    },
              child: FormulaView(source: node.text, textStyle: style),
            ),
          ),
        );
      } else {
        spans.add(TextSpan(text: node.text, style: style));
      }
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.readOnly
          ? null
          : () => _activateInlineSource(block, index, block.plainText.length),
      child: RichText(
        textAlign: switch (block.attributes.alignment) {
          BlockAlignment.left => TextAlign.start,
          BlockAlignment.center => TextAlign.center,
          BlockAlignment.right => TextAlign.right,
          BlockAlignment.justify => TextAlign.justify,
        },
        text: TextSpan(style: base, children: spans),
      ),
    );
  }

  Widget _linkHoverField(Widget field, TextBlockNode block, int index) {
    EditorLinkRange? resolve(Offset global) {
      final DocumentPosition? position = _positionAt(global);
      if (position?.blockIndex != index) return null;
      int offset = 0;
      for (final InlineNode node in block.inlines) {
        final int end = offset + node.text.length;
        if (position!.offset >= offset &&
            position.offset < end &&
            node.link != null &&
            node.link!.isNotEmpty) {
          return EditorLinkRange(
            blockIndex: index,
            start: offset,
            end: end,
            url: node.link!,
          );
        }
        offset = end;
      }
      return null;
    }

    void open(EditorLinkRange link) => widget.onOpenFile?.call(link.url);

    // 站内链接（notemark://）与 agent 页面一致：指针悬停时高亮，单击直接打开
    // 目标笔记或知识库。普通网址与本地路径仍交给悬停面板的「打开链接」，
    // 避免在正文里误触外链。输入框自己的点击照常处理，不影响定位光标。
    final Widget interactive = Listener(
      onPointerDown: (PointerDownEvent event) {
        if (event.buttons & kPrimaryButton == 0) return;
        final EditorLinkRange? link = resolve(event.position);
        if (link == null || !link.url.startsWith('notemark://')) {
          _linkTapCandidate = null;
          _linkTapDown = null;
          return;
        }
        _linkTapCandidate = link;
        _linkTapDown = event.position;
      },
      onPointerUp: (PointerUpEvent event) {
        final EditorLinkRange? candidate = _linkTapCandidate;
        final Offset? down = _linkTapDown;
        _linkTapCandidate = null;
        _linkTapDown = null;
        if (candidate == null || down == null) return;
        if ((event.position - down).distance > 4) return;
        final EditorLinkRange? link = resolve(event.position);
        if (link == null ||
            link.url != candidate.url ||
            link.start != candidate.start ||
            link.blockIndex != candidate.blockIndex) {
          return;
        }
        open(link);
      },
      child: field,
    );

    return LinkHoverRegion(
      readOnly: widget.readOnly,
      // 文档换了（键入、撤销、切换文档）时面板必须立刻收起。
      contentRevision: widget.controller.document,
      resolve: resolve,
      onHoverChanged: (EditorLinkRange? link) {
        if (!mounted) return;
        if (_hoveredLink?.blockIndex == link?.blockIndex &&
            _hoveredLink?.start == link?.start &&
            _hoveredLink?.end == link?.end &&
            _hoveredLink?.url == link?.url) {
          return;
        }
        _refreshEditorTools(() => _hoveredLink = link);
      },
      onOpen: open,
      onEdit: (EditorLinkRange link) {
        widget.controller.setSelection(
          DocumentSelection(
            DocumentPosition(link.blockIndex, link.start),
            DocumentPosition(link.blockIndex, link.end),
          ),
        );
        unawaited(_editLink(initialUrl: link.url));
      },
      onRemove: (EditorLinkRange link) {
        widget.controller.setSelection(
          DocumentSelection(
            DocumentPosition(link.blockIndex, link.start),
            DocumentPosition(link.blockIndex, link.end),
          ),
        );
        widget.controller.executeCommand(const SetLinkCommand(null));
      },
      child: interactive,
    );
  }

  List<int> _visibleEditorBlocks() {
    final List<int> visible = <int>[];
    int? collapsedIndent;
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    for (int index = 0; index < blocks.length; index++) {
      final BlockNode block = blocks[index];
      if (collapsedIndent != null &&
          block.attributes.indent > collapsedIndent) {
        continue;
      }
      collapsedIndent = null;
      visible.add(index);
      if (block.type == BlockType.toggle &&
          (_toggleOverrides[block.id] ?? block.attributes.collapsed)) {
        collapsedIndent = block.attributes.indent;
      }
    }
    return visible;
  }

  void _toggleBlock(TextBlockNode block) {
    final bool collapsed =
        !(_toggleOverrides[block.id] ?? block.attributes.collapsed);
    // 折叠状态改变可见块集合，几何必须重算。
    _geometryDirty = true;
    if (widget.readOnly) {
      _refreshEditorTools(() => _toggleOverrides[block.id] = collapsed);
      return;
    }
    widget.controller.executeCommand(
      SetBlockAttributesCommand(
        block.attributes.copyWith(collapsed: collapsed),
        blockId: block.id,
      ),
    );
  }

  Future<void> _navigateEditorBlock(int index, int start, int end) async {
    final session = _documentSession;
    final List<BlockNode> blocks = widget.controller.document.blocks.items;
    if (index < 0 || index >= blocks.length) return;
    final List<BlockNode> ancestors = <BlockNode>[];
    for (int i = 0; i < index; i++) {
      final BlockNode block = blocks[i];
      while (ancestors.isNotEmpty &&
          block.attributes.indent <= ancestors.last.attributes.indent) {
        ancestors.removeLast();
      }
      if (block.type == BlockType.toggle) ancestors.add(block);
    }
    for (final BlockNode ancestor in ancestors) {
      if (blocks[index].attributes.indent > ancestor.attributes.indent &&
          (_toggleOverrides[ancestor.id] ?? ancestor.attributes.collapsed)) {
        if (widget.readOnly) {
          _refreshEditorTools(() => _toggleOverrides[ancestor.id] = false);
        } else {
          widget.controller.executeCommand(
            SetBlockAttributesCommand(
              ancestor.attributes.copyWith(collapsed: false),
              blockId: ancestor.id,
            ),
          );
        }
      }
    }
    if (!_scroll.hasClients) return;
    double low = 0;
    double high = _scroll.position.maxScrollExtent;
    for (int attempt = 0; attempt < 22 && _isCurrent(session); attempt++) {
      final BuildContext? target = _blockKeys[blocks[index].id]?.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(
          target,
          alignment: 0.25,
          duration: const Duration(milliseconds: 100),
        );
        if (!_isCurrent(session)) return;
        _focusBlock(index, end);
        final TextEditingController? text = _textControllers[blocks[index].id];
        if (text != null) {
          text.selection = TextSelection(
            baseOffset: start.clamp(0, text.text.length),
            extentOffset: end.clamp(0, text.text.length),
          );
        }
        widget.controller.setSelection(
          DocumentSelection(
            DocumentPosition(index, start),
            DocumentPosition(index, end),
          ),
        );
        return;
      }
      final List<int> built = <int>[
        for (int i = 0; i < blocks.length; i++)
          if (_blockKeys[blocks[i].id]?.currentContext != null) i,
      ];
      if (built.isNotEmpty) {
        if (index < built.first) {
          high = _scroll.offset;
        } else if (index > built.last) {
          low = _scroll.offset;
        }
      }
      final double offset = attempt == 0
          ? high * index / math.max(1, blocks.length - 1)
          : (low + high) / 2;
      _scroll.jumpTo(offset.clamp(0, _scroll.position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
  }
}

/// 代码块的横向滚动区：文字在上，贴边拇指在下。
///
/// 拇指占一条独立的高带（[AppScrollbar.gap]），不压在文字上：滚动条是画在
/// 内容之上的装饰，不属于文字排版。拇指与文字分层后，按住拇指拖动只是滚动，
/// 不会把光标带进代码块、也不会拖出正文选区。
class _HorizontalCodeField extends StatefulWidget {
  const _HorizontalCodeField({
    required this.blockId,
    required this.code,
    required this.style,
    required this.thumbKey,
    required this.child,
  });

  final String blockId;
  final String code;
  final TextStyle style;

  /// 拇指的渲染对象：由编辑区登记，用来把「按在滚动条上」从文字命中里排掉。
  final GlobalKey thumbKey;

  final Widget child;

  @override
  State<_HorizontalCodeField> createState() => _HorizontalCodeFieldState();
}

class _HorizontalCodeFieldState extends State<_HorizontalCodeField> {
  final ScrollController _scroll = ScrollController();
  bool _draggingThumb = false;

  @override
  void dispose() {
    if (_draggingThumb) NotemarkDragSession.endDrag();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: widget.code, style: widget.style),
          textDirection: TextDirection.ltr,
        )..layout();
        final double contentWidth = math.max(
          constraints.maxWidth,
          painter.width + 24,
        );
        painter.dispose();
        final double viewportWidth = math.max(1, constraints.maxWidth);
        final double maxOffset = math.max(0, contentWidth - viewportWidth);
        if (maxOffset <= 0.5) {
          return SizedBox(width: contentWidth, child: widget.child);
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: contentWidth, child: widget.child),
            ),
            SizedBox(
              height: AppScrollbar.gap,
              child: KeyedSubtree(
                key: widget.thumbKey,
                child: NotemarkHorizontalThumb(
                  viewportWidth: viewportWidth,
                  contentWidth: contentWidth,
                  offset: _scroll.hasClients ? _scroll.offset : 0,
                  dragging: _draggingThumb,
                  dragHandleKey: ValueKey<String>(
                    'editor-code-thumb-${widget.blockId}',
                  ),
                  onDragStart: () {
                    if (_draggingThumb) return;
                    setState(() => _draggingThumb = true);
                    NotemarkDragSession.beginDrag();
                  },
                  onDragUpdate: (double delta, double travel) {
                    if (!_scroll.hasClients) return;
                    final double next =
                        _scroll.offset +
                        delta * maxOffset / math.max(1, travel);
                    _scroll.jumpTo(
                      next.clamp(0, _scroll.position.maxScrollExtent),
                    );
                  },
                  onDragEnd: () {
                    if (!_draggingThumb) return;
                    setState(() => _draggingThumb = false);
                    NotemarkDragSession.endDrag();
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 为当前选区新建批注：弹出输入框，内容非空时写入控制器。
///
/// 选区折叠时只提示先选中文本，不凭空创建批注；批注面板与宿主按钮共用这一入口。
Future<void> showNotemarkCommentComposer(
  BuildContext context,
  NotemarkRichTextController controller,
) async {
  if (controller.readOnly) return;
  final session = controller.documentSession;
  final DocumentSelection selection = controller.selection;
  if (selection.isCollapsed) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(const SnackBar(content: Text('请先选中要批注的文本。')));
    return;
  }
  final TextEditingController text = TextEditingController();
  final String? result = await showNotemarkDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: const Text('添加批注'),
      content: NotemarkTextArea(
        controller: text,
        autofocus: true,
        minLines: 2,
        maxLines: 6,
        contentPadding: const EdgeInsets.fromLTRB(10, 8, AppScrollbar.gap, 8),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, text.text),
          child: const Text('确定'),
        ),
      ],
    ),
  );
  text.dispose();
  if (!context.mounted ||
      result == null ||
      controller.readOnly ||
      !identical(session, controller.documentSession)) {
    return;
  }
  controller.setSelection(selection);
  controller.addComment(body: result);
}

/// 只读时为写类工具栏入口套一层「保持版式但不可操作」的外观。
///
/// 只读与编辑共用同一条工具栏：入口不增不减，只把可操作性收起来。
class _ReadOnlyDisabled extends StatelessWidget {
  const _ReadOnlyDisabled({required this.disabled, required this.child});

  final bool disabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!disabled) return child;
    return IgnorePointer(
      child: Opacity(opacity: 0.38, child: ExcludeSemantics(child: child)),
    );
  }
}

/// 有自己输入框与本地光标的编辑表面：代码/公式/Mermaid 块或表格单元格。
///
/// 这类表面的选区不落在文档坐标上，粘贴按 [controller] 自己的光标落点写入。
class _LocalEditSurface {
  const _LocalEditSurface.block({
    required this.blockId,
    required this.controller,
  }) : row = null,
       column = null;

  const _LocalEditSurface.cell({
    required this.blockId,
    required int this.row,
    required int this.column,
    required this.controller,
  });

  final String blockId;

  /// 表格单元格的行列；块内文字表面为 null。
  final int? row;
  final int? column;
  final TextEditingController controller;

  bool get isCell => row != null && column != null;
}

/// 拖选时从命中结果里移除悬停目标，保留按钮点击、输入框拖选与滚动事件。
/// 鼠标跟踪器在分发移动事件前就会重新命中，按下与首个移动之间不保证有一帧。
class _DragHoverGuard extends SingleChildRenderObjectWidget {
  const _DragHoverGuard({required this.selectionPressed, required super.child});

  final bool Function() selectionPressed;

  @override
  _RenderDragHoverGuard createRenderObject(BuildContext context) =>
      _RenderDragHoverGuard(selectionPressed);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDragHoverGuard renderObject,
  ) {
    renderObject.selectionPressed = selectionPressed;
  }
}

class _RenderDragHoverGuard extends RenderProxyBox {
  _RenderDragHoverGuard(this.selectionPressed);

  bool Function() selectionPressed;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final suppress = NotemarkDragSession.isSuppressing || selectionPressed();
    return super.hitTestChildren(
      suppress ? _NoHoverHitTestResult(result) : result,
      position: position,
    );
  }
}

class _NoHoverHitTestResult extends BoxHitTestResult {
  _NoHoverHitTestResult(super.result) : super.wrap();

  @override
  void add(HitTestEntry entry) {
    if (entry.target is! MouseTrackerAnnotation) super.add(entry);
  }
}
