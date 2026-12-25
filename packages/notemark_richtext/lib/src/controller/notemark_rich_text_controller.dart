import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../codecs/html_codec.dart';
import '../codecs/markdown_codec.dart';
import '../codecs/richtext_json_codec.dart';
import '../history/history_manager.dart';
import '../core/commands/batch_command.dart';
import '../core/commands/command_utils.dart';
import '../core/commands/block_commands.dart';
import '../core/commands/command_executor.dart';
import '../core/commands/editor_command.dart';
import '../core/commands/extra_commands.dart';
import '../core/commands/inline_commands.dart';
import '../core/commands/markdown_shortcut_commands.dart';
import '../core/commands/media_commands.dart';
import '../core/commands/table_commands.dart';
import '../core/commands/text_commands.dart';
import '../core/model/block_node.dart';
import '../core/model/block_type.dart';
import '../core/model/comment_model.dart';
import '../core/model/document_position.dart';
import '../core/model/inline_node.dart';
import '../core/model/rich_text_document.dart';
import '../core/model/table_model.dart';

/// 富文本编辑器主编排控制器。
class NotemarkRichTextController extends ChangeNotifier {
  NotemarkRichTextController({
    RichTextDocument? document,
    DocumentSelection? selection,
    int historyLimit = 200,
    this.readOnly = false,
  }) : _document = _ensureBlock(document),
       _selection = selection ?? DocumentSelection.atStart,
       _history = HistoryManager(limit: historyLimit) {
    _executor = CommandExecutor(history: _history);
    _selection = _clamp(_selection);
  }

  /// 文档至少有一个块；空块列表会让块级读取与光标定位越界。
  static RichTextDocument _ensureBlock(RichTextDocument? document) =>
      document == null
      ? RichTextDocument.empty()
      : document.blocks.isEmpty
      ? document.copyWith(blocks: PersistentBlockList.empty())
      : document;

  RichTextDocument _document;
  DocumentSelection _selection;
  final HistoryManager _history;
  late final CommandExecutor _executor;
  final Set<InlineMark> _pendingMarks = <InlineMark>{};
  String? _commentError;
  bool _composing = false;
  bool _disposed = false;

  bool readOnly;

  /// 整份文档的装载标识；普通编辑、选区变化和撤销重做不会更换它。
  Object _documentSession = Object();
  Object get documentSession => _documentSession;

  RichTextDocument get document => _document;

  DocumentSelection get selection => _selection;

  Set<InlineMark> get pendingMarks =>
      Set<InlineMark>.unmodifiable(_pendingMarks);

  bool get canUndo => _history.canUndo;

  bool get canRedo => _history.canRedo;

  String? get undoLabel => _history.undoLabel;

  String? get redoLabel => _history.redoLabel;

  /// 当前是否正在输入法组字。
  ///
  /// 装了 [composingProbe] 时完全以它为准：判定器直接回读聚焦输入框的组合区间，
  /// 而 [_composing] 只是 `onChanged` 最后一次上报的旧值。输入法上屏的瞬间文本
  /// 常常与组合串完全一致，`onChanged` 不会触发，旧值会永久停在 true；一旦以
  /// 旧值为准，退格合并空行、Tab 缩进与即时保存都会被静默跳过，表现为「编辑器
  /// 像卡死了，只有再删一个字才恢复」。
  bool get isComposing {
    final bool Function()? probe = composingProbe;
    return probe != null ? probe() : _composing;
  }

  set composing(bool value) => _composing = value;

  /// 真实输入法状态的外部判定器，由编辑器安装。
  ///
  /// 返回 true 表示当前聚焦的输入框仍在组字。没有它时退回 [composing] 记录的
  /// 最后一次回调结果（用于不挂编辑器的纯控制器场景，如单元测试与导出）。
  bool Function()? composingProbe;

  void loadDocument(RichTextDocument document, {DocumentSelection? selection}) {
    _documentSession = Object();
    _document = _ensureBlock(document);
    _selection = _clamp(selection ?? DocumentSelection.atStart);
    _selectAllLevel = 0;
    _composing = false;
    _history.clear();
    _pendingMarks.clear();
    _commentError = null;
    _notify();
  }

  void loadJson(String source) =>
      loadDocument(const RichTextJsonCodec().decode(source));

  String serialize() => const RichTextJsonCodec().encode(_document);

  void setSelection(DocumentSelection selection) {
    final DocumentSelection clamped = _clamp(selection);
    if (clamped == _selection) {
      return;
    }
    // 选区被换成「非两级全选」的结果（用户移动光标、拖选、输入后落点变化），
    // 说明这一轮连续全选已中断；下一次 Ctrl+A 从第一级重新开始。
    if (!_isWholeBlockOrDocument(clamped)) {
      _selectAllLevel = 0;
    }
    _selection = clamped;
    _notify();
  }

  /// 该选区是否正好是「某块全文」或「整篇全文」，也就是两级全选会产生的两种结果。
  bool _isWholeBlockOrDocument(DocumentSelection selection) {
    if (_document.blocks.isEmpty) return false;
    final int last = _document.blocks.length - 1;
    final bool wholeDocument =
        selection.start.blockIndex == 0 &&
        selection.start.offset == 0 &&
        selection.end.blockIndex == last &&
        selection.end.offset == _blockLength(_document.blockAt(last));
    if (wholeDocument) return true;
    if (selection.start.blockIndex != selection.end.blockIndex) return false;
    final int index = selection.start.blockIndex;
    return selection.start.offset == 0 &&
        selection.end.offset == _blockLength(_document.blockAt(index));
  }

  void setCaret(int blockIndex, int offset) {
    setSelection(
      DocumentSelection.collapsed(DocumentPosition(blockIndex, offset)),
    );
  }

  /// 两级全选：首次选中当前块全文，已全选当前块时扩展为整篇。
  ///
  /// 单块编辑时 Ctrl+A 直接全选整篇会让只想复制当前位置一段的用户丢掉上下文；
  /// 先选本块、再按一次才扩到全文，两级都有明确反馈。
  ///
  /// 判断以「上一级做到了哪一步」为准而不是读当前选区：块内输入框会在
  /// 选区同步时把范围拉回单块，若每次都比对现有选区，第二级永远进不去。
  int _selectAllLevel = 0;

  void selectAllIncremental() {
    // 用户在此期间移动过光标或换过块，说明这一轮连续 Ctrl+A 已中断，从第一级重来。
    final int index = _selection.caret.blockIndex.clamp(
      0,
      _document.blocks.length - 1,
    );
    final int length = _blockLength(_document.blockAt(index));
    final bool wholeDocumentSelected =
        _selection.start.blockIndex == 0 &&
        _selection.start.offset == 0 &&
        _selection.end.blockIndex == _document.blocks.length - 1 &&
        _selection.end.offset ==
            _blockLength(_document.blockAt(_document.blocks.length - 1));
    final bool wholeBlockSelected =
        _selection.start.blockIndex == index &&
        _selection.end.blockIndex == index &&
        _selection.start.offset == 0 &&
        _selection.end.offset == length;
    if (_selectAllLevel >= 2 && wholeDocumentSelected) {
      // 已经是整篇：保持全选，不再变化。
      return;
    }
    if (_selectAllLevel >= 1 && (wholeBlockSelected || wholeDocumentSelected)) {
      final int last = _document.blocks.length - 1;
      _selectAllLevel = 2;
      setSelection(
        DocumentSelection(
          const DocumentPosition(0, 0),
          DocumentPosition(last, _blockLength(_document.blockAt(last))),
        ),
      );
      return;
    }
    _selectAllLevel = 1;
    setSelection(
      DocumentSelection(
        DocumentPosition(index, 0),
        DocumentPosition(index, length),
      ),
    );
  }

  /// 全选整篇：一次选中从第一块首字符到最后一块末字符。
  ///
  /// 菜单里的「全选」用这个入口，点击一次即整篇选中；键盘 Ctrl+A 仍走
  /// [selectAllIncremental] 的两级节奏，两者最终都覆盖整篇。
  void selectAllDocument() {
    final int last = _document.blocks.length - 1;
    if (last < 0) return;
    _selectAllLevel = 2;
    setSelection(
      DocumentSelection(
        const DocumentPosition(0, 0),
        DocumentPosition(last, _blockLength(_document.blockAt(last))),
      ),
    );
  }

  /// 静默设置选区：不触发监听，供输入管线在写入文本前同步光标位置。
  void setSelectionSilently(DocumentSelection selection) {
    _selection = _clamp(selection);
  }

  bool insertText(String text) {
    if (readOnly || text.isEmpty) {
      return false;
    }
    return _apply(
      InsertTextCommand(
        text,
        marks: Set<InlineMark>.unmodifiable(_pendingMarks),
      ),
    );
  }

  bool deleteBackward() {
    if (readOnly) {
      return false;
    }
    return _apply(const DeleteBackwardCommand());
  }

  bool deleteForward() {
    if (readOnly) {
      return false;
    }
    return _apply(const DeleteForwardCommand());
  }

  bool deleteWordBackward() {
    if (readOnly) {
      return false;
    }
    return _apply(const DeleteWordBackwardCommand());
  }

  bool deleteWordForward() {
    if (readOnly) {
      return false;
    }
    return _apply(const DeleteWordForwardCommand());
  }

  bool enter() {
    if (readOnly) {
      return false;
    }
    final bool changed = _apply(
      const BatchCommand(<EditorCommand>[
        AutoLinkUrlsCommand(),
        EnterCommand(),
      ]),
    );
    _maybeApplyMarkdownShortcut(mergeHistory: true, allowInline: false);
    return changed;
  }

  /// 应用来自 TextField 的差异输入（保持未改动区间的样式）。
  ///
  /// 换行按块类型落到不同位置：代码、公式、Mermaid 块内的换行是块内容，
  /// 留在原块；文本块的换行即分段——光标前的内容留在原块，光标后的内容
  /// 进入新块，块内已有的换行随各自所属的那一段保留。
  void applyTextEdit(String blockId, String newText, {int? caretOffset}) {
    if (readOnly) {
      return;
    }
    final int index = _document.indexOfBlockId(blockId);
    if (index < 0) {
      return;
    }
    final BlockNode block = _document.blockAt(index);
    final String oldText = block is CodeBlockNode
        ? block.code
        : CommandUtils.inlineText(block.inlines);
    if (oldText == newText) {
      if (caretOffset != null) {
        setCaret(index, caretOffset);
      }
      return;
    }

    final _TextDiff diff = _TextDiff.between(oldText, newText);
    final Set<InlineMark> marks = Set<InlineMark>.unmodifiable(_pendingMarks);

    if (block is CodeBlockNode || !diff.inserted.contains('\n')) {
      _apply(
        ReplaceRangeCommand(
          blockId: blockId,
          start: diff.prefix,
          end: diff.prefix + diff.removed.length,
          text: diff.inserted,
          marks: marks,
        ),
      );
      if (caretOffset != null) {
        setCaret(index, caretOffset);
      }
      // 内联语法在「定界符刚闭合」的瞬间触发。
      //
      // 不加 `inserted.length == 1` 限制：中文等输入法会一次提交多个字符
      // （拼音上屏、整词输入），此时键入 `**粗体**` 的 `inserted` 长度大于 1，
      // 限制会导致内联语法永不触发。命令内部已按「闭合定界符紧贴光标」判定，
      // 整段粘贴不会误命中，因此这里可以放宽。
      if (block is! CodeBlockNode) {
        _maybeApplyMarkdownShortcut(mergeHistory: true, allowInline: true);
      }
      return;
    }

    final List<String> segments = diff.inserted.split('\n');
    // 行首换行（光标前没有内容）时，新起的空行落在当前块之上，
    // 当前块的正文与块类型原样保留，不会被拆成空块。
    final bool atLineStart =
        diff.prefix == 0 && diff.removed.isEmpty && segments.first.isEmpty;
    if (atLineStart) {
      // 整块本来就是空的：换行即换行，交给 EnterCommand 决定
      // （空列表项在这里退出列表，正文段落则另起一个空行）。
      // 光标由命令链给出，不能再按原块重算，否则会停回换行前的那一行。
      if (oldText.isEmpty) {
        final List<EditorCommand> newlines = <EditorCommand>[
          for (int i = 1; i < segments.length; i++) ...<EditorCommand>[
            const EnterCommand(),
            if (segments[i].isNotEmpty)
              InsertTextCommand(segments[i], marks: marks),
          ],
        ];
        if (newlines.isEmpty) {
          return;
        }
        setSelectionSilently(
          DocumentSelection.collapsed(DocumentPosition(index, 0)),
        );
        _apply(BatchCommand(newlines));
        _maybeApplyMarkdownShortcut(mergeHistory: true, allowInline: false);
        return;
      }
      final int aboveCount = segments.length - 1;
      final List<BlockNode> above = <BlockNode>[
        for (int i = 0; i < aboveCount; i++)
          TextBlockNode(
            id: BlockIds.next(),
            inlines: segments[i].isEmpty
                ? const <InlineNode>[]
                : <InlineNode>[InlineNode(text: segments[i], marks: marks)],
          ),
      ];
      _apply(
        BatchCommand(<EditorCommand>[
          InsertBlocksCommand(index: index, blocks: above),
          if (segments.last.isNotEmpty)
            ReplaceRangeCommand(
              blockId: blockId,
              start: 0,
              end: 0,
              text: segments.last,
              marks: marks,
            ),
        ]),
      );
      // 光标停在最后一行新空行末尾。
      final int caretIndex = (index + aboveCount - 1).clamp(
        0,
        _document.blocks.length - 1,
      );
      setCaret(
        caretIndex,
        CommandUtils.blockTextLength(_document.blockAt(caretIndex)),
      );
      _maybeApplyMarkdownShortcut(mergeHistory: true, allowInline: false);
      return;
    }

    // 编辑点之前的旧内容留在原块，之后的旧内容接在最后一段后面；
    // 块内已有的换行随各自所属的那一段一起保留，文本内容一字不丢。
    final List<EditorCommand> commands = <EditorCommand>[];
    if (diff.removed.isNotEmpty) {
      commands.add(
        ReplaceRangeCommand(
          blockId: blockId,
          start: diff.prefix,
          end: diff.prefix + diff.removed.length,
          text: '',
        ),
      );
    }
    commands.add(
      ReplaceRangeCommand(
        blockId: blockId,
        start: diff.prefix,
        end: diff.prefix,
        text: segments.first,
        marks: marks,
      ),
    );
    for (int i = 1; i < segments.length; i++) {
      commands.add(const EnterCommand());
      if (segments[i].isNotEmpty) {
        commands.add(InsertTextCommand(segments[i], marks: marks));
      }
    }
    // 后续命令依赖光标停在编辑点，先静默落位避免被上一条输入带偏。
    setSelectionSilently(
      DocumentSelection.collapsed(DocumentPosition(index, diff.prefix)),
    );
    _apply(BatchCommand(commands));
    // 光标跟随命令链的实际落点：分段块的索引以执行结果为准，
    // 不按原索引推算，避免块被归一或改写时光标错位。
    final int lastIndex = _selection.caret.blockIndex.clamp(
      0,
      _document.blocks.length - 1,
    );
    setCaret(
      lastIndex,
      segments.last.length.clamp(
        0,
        CommandUtils.blockTextLength(_document.blockAt(lastIndex)),
      ),
    );
    _maybeApplyMarkdownShortcut(mergeHistory: true, allowInline: false);
  }

  bool toggleMark(InlineMark mark) {
    if (readOnly) {
      return false;
    }
    if (_selection.isCollapsed) {
      if (!_pendingMarks.remove(mark)) {
        // 上标与下标是同一处文字的二选一状态：开启一个必然关闭另一个，
        // 否则两个 mark 同时存在时渲染会按固定顺序取其中一个，另一个点了没反应。
        if (mark == InlineMark.superscript) {
          _pendingMarks.remove(InlineMark.subscript);
        } else if (mark == InlineMark.subscript) {
          _pendingMarks.remove(InlineMark.superscript);
        }
        _pendingMarks.add(mark);
      }
      _notify();
      return true;
    }
    return _apply(ToggleMarkCommand(mark));
  }

  bool setBlockType(BlockType type) => _apply(SetBlockTypeCommand(type));

  bool setCalloutVariant(String variant) =>
      _apply(SetCalloutVariantCommand(variant));

  bool setCodeLanguage(String? language, {String? blockId}) =>
      _apply(SetCodeLanguageCommand(language, blockId: blockId));

  bool indentCodeBlock(int delta, {String? blockId}) =>
      _apply(IndentCodeBlockCommand(delta, blockId: blockId));

  bool setAlignment(BlockAlignment alignment) =>
      _apply(SetAlignmentCommand(alignment));

  bool indent(int delta) => _apply(IndentCommand(delta));

  bool toggleList(BlockType type) => _apply(ListCommand(type));

  bool toggleQuote() => _apply(const ToggleQuoteCommand());

  bool toggleTodo() => _apply(const ToggleTodoCommand());

  bool setTodoChecked(bool value) =>
      _apply(SetTodoCheckedCommand(checked: value));

  bool insertImage({
    required String source,
    String? alt,
    double? width,
    BlockAlignment alignment = BlockAlignment.center,
  }) => _apply(
    InsertImageBlockCommand(
      source: source,
      alt: alt,
      width: width,
      alignment: alignment,
    ),
  );

  bool updateImage(
    String blockId, {
    String? source,
    String? alt,
    double? width,
    BlockAlignment? alignment,
    bool clearAlt = false,
    bool clearWidth = false,
  }) => _apply(
    UpdateImageBlockCommand(
      blockId: blockId,
      source: source,
      alt: alt,
      width: width,
      alignment: alignment,
      clearAlt: clearAlt,
      clearWidth: clearWidth,
    ),
  );

  bool insertFile({
    required String name,
    required String path,
    int? byteSize,
    String? mimeType,
  }) => _apply(
    InsertFileReferenceCommand(
      name: name,
      path: path,
      byteSize: byteSize,
      mimeType: mimeType,
    ),
  );

  bool updateFile(
    String blockId, {
    String? name,
    String? path,
    int? byteSize,
    String? mimeType,
    bool clearMeta = false,
  }) => _apply(
    UpdateFileBlockCommand(
      blockId: blockId,
      name: name,
      path: path,
      byteSize: byteSize,
      mimeType: mimeType,
      clearMeta: clearMeta,
    ),
  );

  bool insertTable({int rows = 2, int columns = 3}) =>
      _apply(InsertTableCommand(rows: rows, columns: columns));

  bool insertRow(String blockId, int rowIndex) =>
      _apply(InsertTableRowCommand(blockId: blockId, rowIndex: rowIndex));

  bool insertColumn(String blockId, int columnIndex) => _apply(
    InsertTableColumnCommand(blockId: blockId, columnIndex: columnIndex),
  );

  bool deleteRow(String blockId, int rowIndex) =>
      _apply(DeleteTableRowCommand(blockId: blockId, rowIndex: rowIndex));

  bool deleteColumn(String blockId, int columnIndex) => _apply(
    DeleteTableColumnCommand(blockId: blockId, columnIndex: columnIndex),
  );

  bool setTableCellText(String blockId, int row, int column, String text) =>
      _apply(
        SetTableCellTextCommand(
          blockId: blockId,
          row: row,
          column: column,
          text: text,
        ),
      );

  /// 合并表格单元格；返回中文错误提示，null 表示成功。
  String? mergeTableCells(
    String blockId, {
    required int startRow,
    required int startColumn,
    required int endRow,
    required int endColumn,
  }) {
    final int index = _document.indexOfBlockId(blockId);
    if (index < 0) {
      return '未找到表格。';
    }
    final BlockNode block = _document.blockAt(index);
    if (block is! TableBlockNode) {
      return '未找到表格。';
    }
    final TableEditResult result = block.table.mergeCells(
      startRow: startRow,
      startColumn: startColumn,
      endRow: endRow,
      endColumn: endColumn,
    );
    if (!result.ok) {
      return result.error;
    }
    final bool applied = _apply(
      ReplaceTableModelCommand(blockId: blockId, table: result.table!),
    );
    return applied ? null : '合并失败。';
  }

  /// 拆分表格单元格；返回中文错误提示，null 表示成功。
  String? splitTableCell(
    String blockId, {
    required int row,
    required int column,
  }) {
    final int index = _document.indexOfBlockId(blockId);
    if (index < 0) {
      return '未找到表格。';
    }
    final BlockNode block = _document.blockAt(index);
    if (block is! TableBlockNode) {
      return '未找到表格。';
    }
    final TableEditResult result = block.table.splitCell(
      row: row,
      column: column,
    );
    if (!result.ok) {
      return result.error;
    }
    final bool applied = _apply(
      ReplaceTableModelCommand(blockId: blockId, table: result.table!),
    );
    return applied ? null : '拆分失败。';
  }

  bool deleteBlock() => _apply(const DeleteBlockCommand());

  bool insertParagraphAfter(int index) => _apply(
    InsertBlocksCommand(
      index: index + 1,
      blocks: <BlockNode>[TextBlockNode(id: BlockIds.next())],
    ),
  );

  bool insertTextBlockAtSelection() =>
      _apply(const InsertTextBlockAtSelectionCommand());

  bool moveBlockRange({
    required int from,
    required int count,
    required int to,
  }) => _apply(MoveBlockRangeCommand(from: from, count: count, to: to));

  bool updateInlineFormula(String formula) =>
      _apply(UpdateInlineFormulaCommand(formula: formula));

  bool applyInlineFormulaShortcut() =>
      _apply(const ApplyInlineFormulaShortcutCommand());

  bool updateBlockFormula(String blockId, String formula) =>
      _apply(UpdateBlockFormulaCommand(blockId: blockId, formula: formula));

  bool clearTextColor() => _apply(const ClearTextColorCommand());

  bool clearTextBackground() => _apply(const ClearTextBackgroundCommand());

  bool moveTableCell(
    String blockId, {
    required int fromRow,
    required int fromColumn,
    required int toRow,
    required int toColumn,
  }) => _apply(
    MoveTableCellCommand(
      blockId: blockId,
      fromRow: fromRow,
      fromColumn: fromColumn,
      toRow: toRow,
      toColumn: toColumn,
    ),
  );

  bool moveTableCellVertical(
    String blockId, {
    required int row,
    required int column,
    required int delta,
  }) => _apply(
    MoveTableCellVerticalCommand(
      blockId: blockId,
      row: row,
      column: column,
      delta: delta,
    ),
  );

  bool setTableCellRangeAlignment(
    String blockId, {
    required int startColumn,
    required int endColumn,
    required BlockAlignment alignment,
  }) => _apply(
    SetTableCellRangeAlignmentCommand(
      blockId: blockId,
      startColumn: startColumn,
      endColumn: endColumn,
      alignment: alignment,
    ),
  );

  bool setTableColumnWidth(
    String blockId, {
    required int column,
    double? width,
  }) => _apply(
    SetTableColumnWidthCommand(blockId: blockId, column: column, width: width),
  );

  bool moveBlock(int from, int to) =>
      _apply(MoveBlockCommand(from: from, to: to));

  bool deleteSelection() => _apply(const DeleteSelectionCommand());

  /// 选区文本；跨块时以换行连接。指定 [range] 时只读取该范围，不移动光标。
  String selectedText({DocumentSelection? range}) {
    final selection = (range == null ? _selection : _clamp(range)).normalized();
    if (selection.isCollapsed) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    for (
      int index = selection.start.blockIndex;
      index <= selection.end.blockIndex;
      index++
    ) {
      final BlockNode block = _document.blockAt(index);
      final int start = index == selection.start.blockIndex
          ? selection.start.offset.clamp(0, CommandUtils.blockTextLength(block))
          : 0;
      final int end = index == selection.end.blockIndex
          ? selection.end.offset.clamp(0, CommandUtils.blockTextLength(block))
          : CommandUtils.blockTextLength(block);
      if (block is TextBlockNode) {
        buffer.write(
          InlineNodes.plainText(InlineNodes.slice(block.inlines, start, end)),
        );
      } else if (block is CodeBlockNode) {
        buffer.write(block.code.substring(start, end));
      } else {
        buffer.write(block.plainText);
      }
      if (index < selection.end.blockIndex) {
        buffer.write('\n');
      }
    }
    return buffer.toString();
  }

  /// 剪切选区：返回被剪切文本并删除选区。
  String cutSelection() {
    final String text = selectedText();
    if (text.isEmpty) {
      return '';
    }
    deleteSelection();
    return text;
  }

  /// 块载荷标记，用于区分本编辑器的块剪贴板与普通文本。
  static const String blocksPayloadKind = 'notemark.blocks';

  /// 选区覆盖的块副本（首块/尾块按偏移截断），用于跨块复制。
  List<BlockNode> blocksForSelection() {
    final DocumentSelection selection = _selection.normalized();
    if (selection.isCollapsed) {
      return const <BlockNode>[];
    }
    final List<BlockNode> result = <BlockNode>[];
    for (
      int index = selection.start.blockIndex;
      index <= selection.end.blockIndex;
      index++
    ) {
      final BlockNode block = _document.blockAt(index);
      final int limit = _blockLength(block);
      final int start = index == selection.start.blockIndex
          ? selection.start.offset.clamp(0, limit)
          : 0;
      final int end = index == selection.end.blockIndex
          ? selection.end.offset.clamp(0, limit)
          : limit;
      result.add(_sliceBlock(block, start, end));
    }
    return result;
  }

  /// 选区 HTML：复制到外部应用时保留粗体、标题、列表等格式。无选区返回空串。
  String selectedHtml() {
    final List<BlockNode> blocks = blocksForSelection();
    if (blocks.isEmpty) {
      return '';
    }
    return const HtmlCodec().encode(RichTextDocument.of(blocks));
  }

  /// 把选区序列化为可写入剪贴板的块载荷；无选区时返回空串。
  String copySelectionPayload() {
    final List<BlockNode> blocks = blocksForSelection();
    if (blocks.isEmpty) {
      return '';
    }
    return jsonEncode(<String, dynamic>{
      'kind': blocksPayloadKind,
      'text': selectedText(),
      'blocks': <Map<String, dynamic>>[
        for (final BlockNode block in blocks) block.toJson(),
      ],
    });
  }

  /// 粘贴块载荷；不是本编辑器的块载荷时返回 false。
  bool pasteBlocksPayload(String payload) {
    if (readOnly || payload.isEmpty) {
      return false;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } catch (_) {
      return false;
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['kind'] != blocksPayloadKind) {
      return false;
    }
    final Object? rawBlocks = decoded['blocks'];
    if (rawBlocks is! List) {
      return false;
    }
    final List<BlockNode> blocks = <BlockNode>[];
    for (final Object? item in rawBlocks) {
      if (item is Map<String, dynamic>) {
        blocks.add(BlockNode.fromJson(item));
      }
    }
    return pasteBlocks(blocks);
  }

  /// 在光标块之后插入块副本。
  bool pasteBlocks(List<BlockNode> blocks) {
    if (readOnly || blocks.isEmpty) {
      return false;
    }
    return _apply(
      PasteBlocksCommand(<BlockNode>[
        for (final BlockNode block in blocks) _cloneBlock(block),
      ]),
    );
  }

  /// 导出为 HTML，供复制到其他应用。
  String toHtml() => const HtmlCodec().encode(_document);

  /// 导出整篇为 Markdown 源码；用于「复制整篇」与外部编辑器粘接。
  String toMarkdown() => const MarkdownCodec().encode(_document);

  /// 当前选区是否覆盖整篇（从第一块首字符到最后一块末字符）。
  bool get isWholeDocumentSelected {
    final DocumentSelection selection = _selection.normalized();
    if (selection.isCollapsed) return false;
    final int last = _document.blocks.length - 1;
    return selection.start.blockIndex == 0 &&
        selection.start.offset == 0 &&
        selection.end.blockIndex == last &&
        selection.end.offset == _blockLength(_document.blockAt(last));
  }

  /// 粘贴 HTML 片段：解析为块后插入光标块之后。
  bool pasteHtml(String html) {
    if (readOnly || html.trim().isEmpty) {
      return false;
    }
    try {
      final RichTextDocument decoded = const HtmlCodec().decode(html);
      final List<BlockNode> blocks = decoded.blocks.items;
      if (blocks.isEmpty) {
        return false;
      }
      final bool hasContent = blocks.any(
        (BlockNode block) => block is! TextBlockNode || !block.isEmptyText,
      );
      if (!hasContent) {
        return false;
      }
      return pasteBlocks(blocks);
    } catch (_) {
      return false;
    }
  }

  /// 粘贴 Markdown 源码：具备多项 Markdown 特征时解析为块并插入光标块之后。
  bool pasteMarkdown(String source) {
    if (readOnly || source.trim().isEmpty) {
      return false;
    }
    if (!MarkdownCodec.looksLikeMarkdown(source)) {
      return false;
    }
    try {
      final RichTextDocument decoded = const MarkdownCodec().decode(source);
      final List<BlockNode> blocks = decoded.blocks.items;
      if (blocks.isEmpty) {
        return false;
      }
      final bool hasContent = blocks.any(
        (BlockNode block) => block is! TextBlockNode || !block.isEmptyText,
      );
      if (!hasContent) {
        return false;
      }
      return pasteBlocks(blocks);
    } catch (_) {
      return false;
    }
  }

  BlockNode _sliceBlock(BlockNode block, int start, int end) {
    if (block is TextBlockNode) {
      return _cloneBlock(
        block.copyWith(inlines: InlineNodes.slice(block.inlines, start, end)),
      );
    }
    if (block is CodeBlockNode) {
      final int limit = block.code.length;
      final int safeStart = start.clamp(0, limit);
      final int safeEnd = end.clamp(safeStart, limit);
      return _cloneBlock(
        block.copyWith(code: block.code.substring(safeStart, safeEnd)),
      );
    }
    return _cloneBlock(block);
  }

  BlockNode _cloneBlock(BlockNode block) {
    final Map<String, dynamic> json = block.toJson();
    json['id'] = BlockIds.next();
    return BlockNode.fromJson(json);
  }

  /// 全部批注（含已解决）。
  List<CommentModel> get comments => _document.comments;

  List<CommentModel> get openComments => <CommentModel>[
    for (final CommentModel comment in _document.comments)
      if (!comment.resolved) comment,
  ];

  List<CommentModel> get resolvedComments => <CommentModel>[
    for (final CommentModel comment in _document.comments)
      if (comment.resolved) comment,
  ];

  /// 最近一次批注/修订操作失败的原因；成功时清空。
  String? get commentError => _commentError;

  List<CommentModel> commentsForBlock(String blockId) =>
      _document.commentsForBlock(blockId);

  CommentModel? commentById(String id) {
    for (final CommentModel comment in _document.comments) {
      if (comment.id == id) {
        return comment;
      }
    }
    return null;
  }

  /// 命中给定块内偏移的批注（用于行内标记）。
  List<CommentModel> commentsAt(String blockId, int offset) => <CommentModel>[
    for (final CommentModel comment in _document.comments)
      if (comment.blockId == blockId && _covers(comment, offset)) comment,
  ];

  /// 在块内局部区间替换文本：代码、公式、Mermaid 块按自己的输入框光标粘贴。
  ///
  /// 与 [pastePlainText] 的区别是不做 Markdown 与块载荷判定，也不拆段：
  /// 这些块里粘贴进来的字符就是块内容本身，不能长出新的块。
  bool replaceBlockRange(
    String blockId, {
    required int start,
    required int end,
    required String text,
  }) {
    if (readOnly || blockId.isEmpty) {
      return false;
    }
    final int index = _document.indexOfBlockId(blockId);
    if (index < 0) {
      return false;
    }
    final BlockNode block = _document.blockAt(index);
    if (block is! CodeBlockNode) {
      return false;
    }
    final int limit = _blockLength(block);
    final int from = start.clamp(0, limit);
    final int to = end.clamp(from, limit);
    if (from == to && text.isEmpty) {
      return false;
    }
    return _apply(
      ReplaceRangeCommand(blockId: blockId, start: from, end: to, text: text),
    );
  }

  /// 在表格单元格内替换局部区间文本。
  ///
  /// 单元格的光标不在文档选区里（文档位置无法指向某一格），粘贴只能按
  /// 单元格输入框自己的选区写入这一格。
  bool replaceTableCellRange(
    String blockId, {
    required int row,
    required int column,
    required int start,
    required int end,
    required String text,
  }) {
    if (readOnly) {
      return false;
    }
    final int index = _document.indexOfBlockId(blockId);
    if (index < 0) {
      return false;
    }
    final BlockNode block = _document.blockAt(index);
    if (block is! TableBlockNode || !block.table.isVisibleCell(row, column)) {
      return false;
    }
    final TableCell cell = block.table.cellAt(row, column);
    final String current = cell.text;
    final int from = start.clamp(0, current.length);
    final int to = end.clamp(from, current.length);
    if (from == to && text.isEmpty) {
      return false;
    }
    return setTableCellText(
      blockId,
      row,
      column,
      current.replaceRange(from, to, text),
    );
  }

  /// 粘贴纯文本：按换行拆段，首段接在光标处，其余各段成为新块。
  ///
  /// 与 Markdown 粘贴的区别是不解析任何语法，原样保留字符；
  /// 代码、公式、Mermaid 块内的换行属于块内容，留在原块。
  bool pastePlainText(String text) {
    if (readOnly) {
      return false;
    }
    final String normalized = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    if (normalized.isEmpty) {
      return false;
    }
    final int index = _selection.start.blockIndex.clamp(
      0,
      _document.blocks.length - 1,
    );
    final BlockNode block = _document.blockAt(index);
    final Set<InlineMark> marks = Set<InlineMark>.unmodifiable(_pendingMarks);
    if (block is CodeBlockNode || !normalized.contains('\n')) {
      return _apply(
        BatchCommand(<EditorCommand>[
          if (!_selection.isCollapsed) const DeleteSelectionCommand(),
          InsertTextCommand(normalized, marks: marks),
        ]),
      );
    }
    final List<String> segments = normalized.split('\n');
    final List<EditorCommand> commands = <EditorCommand>[
      if (!_selection.isCollapsed) const DeleteSelectionCommand(),
      if (segments.first.isNotEmpty)
        InsertTextCommand(segments.first, marks: marks),
    ];
    for (int i = 1; i < segments.length; i++) {
      commands.add(const EnterCommand());
      if (segments[i].isNotEmpty) {
        commands.add(InsertTextCommand(segments[i], marks: marks));
      }
    }
    final bool changed = _apply(BatchCommand(commands));
    if (changed) {
      setCaret(
        (index + segments.length - 1).clamp(0, _document.blocks.length - 1),
        segments.last.length,
      );
    }
    return changed;
  }

  /// 在当前选区内新建批注；选区折叠或跨块时返回 null 并写入 [commentError]。
  CommentModel? addComment({
    required String body,
    String author = '我',
    String? id,
    int? createdMs,
  }) {
    final String trimmed = body.trim();
    if (trimmed.isEmpty) {
      _commentError = '批注内容不能为空。';
      _notify();
      return null;
    }
    final DocumentSelection selection = _selection.normalized();
    if (selection.isCollapsed) {
      _commentError = '请先选中要批注的文本。';
      _notify();
      return null;
    }
    if (selection.start.blockIndex != selection.end.blockIndex) {
      _commentError = '批注锚点需位于同一段落。';
      _notify();
      return null;
    }
    final BlockNode block = _document.blockAt(selection.start.blockIndex);
    final int limit = _blockLength(block);
    final int start = selection.start.offset.clamp(0, limit);
    final int end = selection.end.offset.clamp(0, limit);
    if (end <= start) {
      _commentError = '选区为空，无法创建批注。';
      _notify();
      return null;
    }
    final CommentModel comment = CommentModel(
      id: id ?? 'c_${BlockIds.next()}',
      blockId: block.id,
      startOffset: start,
      endOffset: end,
      author: author,
      body: trimmed,
      createdMs: createdMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    _commentError = null;
    _document = _document.copyWith(
      comments: <CommentModel>[..._document.comments, comment],
    );
    _notify();
    return comment;
  }

  bool setCommentResolved(String id, bool resolved) {
    final int index = _document.comments.indexWhere(
      (CommentModel comment) => comment.id == id,
    );
    if (index < 0) {
      _commentError = '批注不存在。';
      _notify();
      return false;
    }
    final List<CommentModel> next = List<CommentModel>.of(_document.comments);
    next[index] = next[index].copyWith(resolved: resolved);
    _commentError = null;
    _document = _document.copyWith(comments: next);
    _notify();
    return true;
  }

  bool resolveComment(String id) => setCommentResolved(id, true);

  bool reopenComment(String id) => setCommentResolved(id, false);

  bool updateCommentBody(String id, String body) {
    final String trimmed = body.trim();
    if (trimmed.isEmpty) {
      _commentError = '批注内容不能为空。';
      _notify();
      return false;
    }
    final int index = _document.comments.indexWhere(
      (CommentModel comment) => comment.id == id,
    );
    if (index < 0) {
      _commentError = '批注不存在。';
      _notify();
      return false;
    }
    final List<CommentModel> next = List<CommentModel>.of(_document.comments);
    next[index] = next[index].copyWith(body: trimmed);
    _commentError = null;
    _document = _document.copyWith(comments: next);
    _notify();
    return true;
  }

  bool deleteComment(String id) {
    final int index = _document.comments.indexWhere(
      (CommentModel comment) => comment.id == id,
    );
    if (index < 0) {
      _commentError = '批注不存在。';
      _notify();
      return false;
    }
    final List<CommentModel> next = List<CommentModel>.of(_document.comments)
      ..removeAt(index);
    _commentError = null;
    _document = _document.copyWith(comments: next);
    _notify();
    return true;
  }

  /// 把选区移到批注锚点，便于从侧栏定位。
  bool focusComment(String id) {
    final CommentModel? comment = commentById(id);
    if (comment == null) {
      return false;
    }
    final int blockIndex = _document.indexOfBlockId(comment.blockId);
    if (blockIndex < 0) {
      return false;
    }
    final (int start, int end) = comment.orderedRange;
    _selection = _clamp(
      DocumentSelection(
        DocumentPosition(blockIndex, start),
        DocumentPosition(blockIndex, end),
      ),
    );
    _notify();
    return true;
  }

  bool replaceRangeInBlock(
    String blockId,
    int start,
    int end,
    String replacement,
  ) => _apply(
    ReplaceRangeCommand(
      blockId: blockId,
      start: start,
      end: end,
      text: replacement,
    ),
  );

  bool applyMarkdownShortcut() => _maybeApplyMarkdownShortcut();

  /// 宿主和插件使用与编辑器输入一致的事务、历史及只读检查。
  bool executeCommand(EditorCommand command) => _apply(command);

  bool undo() {
    if (readOnly) return false;
    final DocumentSnapshot? snapshot = _history.undo();
    if (snapshot == null) {
      return false;
    }
    final DocumentSelection restored = _selectionAfterUndo(
      snapshot,
      _document,
      _selection,
    );
    _document = snapshot.document;
    _selection = _clamp(restored);
    _notify();
    return true;
  }

  /// 撤销删除后光标落在恢复出来的文字之后。
  ///
  /// 历史快照的选区停在删除点，文本恢复后那个位置正好是恢复文字的开头，
  /// 光标看起来停在字符前面。此处用撤销前的选区与前后文字判断删除发生在
  /// 光标之后（前向删除）还是光标之前（退格）：前向删除把折叠光标移到恢复
  /// 区间末尾；退格快照里的光标本来就在恢复文字之后，保持不动。
  DocumentSelection _selectionAfterUndo(
    DocumentSnapshot snapshot,
    RichTextDocument undone,
    DocumentSelection undoneSelection,
  ) {
    final DocumentSelection restored = snapshot.selection;
    if (!restored.isCollapsed) {
      return restored;
    }
    final int index = restored.caret.blockIndex;
    if (index < 0 || index >= snapshot.document.blocks.length) {
      return restored;
    }
    final BlockNode before = snapshot.document.blockAt(index);
    if (before is! TextBlockNode && before is! CodeBlockNode) {
      return restored;
    }
    final BlockNode? after = undone.blockById(before.id);
    if (after == null || after.runtimeType != before.runtimeType) {
      return restored;
    }
    final String beforeText = _blockTextOf(before);
    final String afterText = _blockTextOf(after);
    // 文字变长才是「撤销删除」；撤销插入时保持快照里的折叠落点。
    final int removed = beforeText.length - afterText.length;
    if (removed <= 0) {
      return restored;
    }
    final int caret = restored.caret.offset;
    if (caret < 0 || caret > beforeText.length) {
      return restored;
    }
    // 删除前光标停在删除点（前向）还是删除点之后（退格）：两个快照的选区
    // 一起判断，重复字符的文本也能区分，不靠公共前后缀猜区间。
    final int undoneCaret =
        undoneSelection.isCollapsed &&
            undoneSelection.caret.blockIndex >= 0 &&
            undoneSelection.caret.blockIndex < undone.blocks.length &&
            undone.blockAt(undoneSelection.caret.blockIndex).id == before.id
        ? undoneSelection.caret.offset
        : -1;
    final bool forwardDelete =
        caret + removed <= beforeText.length &&
        undoneCaret == caret &&
        beforeText.replaceRange(caret, caret + removed, '') == afterText;
    if (forwardDelete) {
      return DocumentSelection.collapsed(
        DocumentPosition(index, caret + removed),
      );
    }
    final bool backwardDelete =
        caret - removed >= 0 &&
        undoneCaret == caret - removed &&
        beforeText.replaceRange(caret - removed, caret, '') == afterText;
    if (backwardDelete) {
      return DocumentSelection.collapsed(DocumentPosition(index, caret));
    }
    // 其它形态（跨块、替换、选区删除）由快照选区决定。
    return restored;
  }

  static String _blockTextOf(BlockNode block) {
    if (block is TextBlockNode) {
      return InlineNodes.plainText(block.inlines);
    }
    if (block is CodeBlockNode) {
      return block.code;
    }
    return block.plainText;
  }

  bool redo() {
    if (readOnly) return false;
    final DocumentSnapshot? snapshot = _history.redo();
    if (snapshot == null) {
      return false;
    }
    _document = snapshot.document;
    _selection = _clamp(snapshot.selection);
    _notify();
    return true;
  }

  bool _apply(EditorCommand command) {
    if (readOnly) {
      return false;
    }
    final RichTextDocument before = _document;
    final CommandResult result = _executor.execute(
      command,
      CommandContext(document: _document, selection: _selection),
    );
    if (!result.changed) {
      return false;
    }
    _document = _rebaseComments(before, result.document);
    _selection = _clamp(result.selection);
    _notify();
    return true;
  }

  bool _maybeApplyMarkdownShortcut({
    bool mergeHistory = false,
    bool allowInline = true,
  }) {
    if (_composing || readOnly) {
      return false;
    }
    bool changed = false;
    for (final EditorCommand command in <EditorCommand>[
      const ApplyMarkdownShortcutCommand(),
      if (allowInline) const ApplyInlineMarkdownShortcutCommand(),
    ]) {
      final RichTextDocument before = _document;
      final CommandResult result = _executor.execute(
        command,
        CommandContext(document: _document, selection: _selection),
        mergeHistory: mergeHistory,
      );
      if (!result.changed) {
        continue;
      }
      _document = _rebaseComments(before, result.document);
      _selection = _clamp(result.selection);
      _notify();
      changed = true;
    }
    return changed;
  }

  DocumentSelection _clamp(DocumentSelection selection) {
    final int blockCount = _document.blocks.length;
    final int anchorBlock = selection.anchor.blockIndex.clamp(
      0,
      blockCount - 1,
    );
    final int extentBlock = selection.extent.blockIndex.clamp(
      0,
      blockCount - 1,
    );
    return DocumentSelection(
      DocumentPosition(
        anchorBlock,
        selection.anchor.offset.clamp(
          0,
          _blockLength(_document.blockAt(anchorBlock)),
        ),
      ),
      DocumentPosition(
        extentBlock,
        selection.extent.offset.clamp(
          0,
          _blockLength(_document.blockAt(extentBlock)),
        ),
      ),
    );
  }

  int _blockLength(BlockNode block) => _blockText(block).length;

  String _blockText(BlockNode block) =>
      block is CodeBlockNode ? block.code : block.plainText;

  bool _covers(CommentModel comment, int offset) {
    final (int start, int end) = comment.orderedRange;
    return end > start && offset >= start && offset < end;
  }

  /// 文本变化后重定位批注锚点：块被删除则丢弃，锚点文本被删光则丢弃。
  RichTextDocument _rebaseComments(
    RichTextDocument before,
    RichTextDocument after,
  ) {
    if (after.comments.isEmpty) {
      return after;
    }
    final List<CommentModel> next = <CommentModel>[];
    for (final CommentModel comment in after.comments) {
      final BlockNode? newBlock = after.blockById(comment.blockId);
      final BlockNode? oldBlock = before.blockById(comment.blockId);
      if (newBlock == null || oldBlock == null) {
        continue;
      }
      final String oldText = _blockText(oldBlock);
      final String newText = _blockText(newBlock);
      final (int rawStart, int rawEnd) = comment.orderedRange;
      int start = rawStart;
      int end = rawEnd;
      if (oldText != newText) {
        int prefix = 0;
        while (prefix < oldText.length &&
            prefix < newText.length &&
            oldText[prefix] == newText[prefix]) {
          prefix++;
        }
        int suffix = 0;
        while (suffix < oldText.length - prefix &&
            suffix < newText.length - prefix &&
            oldText[oldText.length - 1 - suffix] ==
                newText[newText.length - 1 - suffix]) {
          suffix++;
        }
        final int oldTail = oldText.length - suffix;
        final int delta = newText.length - oldText.length;
        start = _remapOffset(rawStart, prefix, oldTail, delta);
        end = _remapOffset(rawEnd, prefix, oldTail, delta);
      }
      final int limit = newText.length;
      start = start.clamp(0, limit);
      end = end.clamp(0, limit);
      if (end <= start) {
        continue;
      }
      next.add(comment.copyWith(startOffset: start, endOffset: end));
    }
    return after.copyWith(comments: next);
  }

  /// 把旧文本坐标映射到新文本坐标：[prefix, oldTail) 为被替换区间。
  int _remapOffset(int offset, int prefix, int oldTail, int delta) {
    if (offset <= prefix) {
      return offset;
    }
    if (offset >= oldTail) {
      return offset + delta;
    }
    return prefix;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _documentSession = Object();
    super.dispose();
  }
}

/// 前后文本的公共前后缀切分结果。
///
/// [prefix] 是公共前缀长度，[removed] 是旧文本被替换的片段，
/// [inserted] 是新文本替换进来的片段。
class _TextDiff {
  const _TextDiff({
    required this.prefix,
    required this.removed,
    required this.inserted,
  });

  factory _TextDiff.between(String oldText, String newText) {
    int prefix = 0;
    while (prefix < oldText.length &&
        prefix < newText.length &&
        oldText[prefix] == newText[prefix]) {
      prefix++;
    }
    int suffix = 0;
    while (suffix < oldText.length - prefix &&
        suffix < newText.length - prefix &&
        oldText[oldText.length - 1 - suffix] ==
            newText[newText.length - 1 - suffix]) {
      suffix++;
    }
    return _TextDiff(
      prefix: prefix,
      removed: oldText.substring(prefix, oldText.length - suffix),
      inserted: newText.substring(prefix, newText.length - suffix),
    );
  }

  final int prefix;
  final String removed;
  final String inserted;

  /// 编辑点之前的旧文本（不在本批命令的改动范围内）。
  String head(String oldText) => oldText.substring(0, prefix);

  /// 编辑点之后的旧文本（不在本批命令的改动范围内）。
  String tail(String oldText) => oldText.substring(prefix + removed.length);
}
