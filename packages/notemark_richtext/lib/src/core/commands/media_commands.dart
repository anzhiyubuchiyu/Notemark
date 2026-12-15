import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/rich_text_document.dart';
import 'editor_command.dart';

/// 插入图片块。
class InsertImageBlockCommand extends EditorCommand {
  const InsertImageBlockCommand({
    required this.source,
    this.alt,
    this.width,
    this.alignment = BlockAlignment.center,
    this.blockIndex,
  });

  final String source;
  final String? alt;
  final double? width;
  final BlockAlignment alignment;
  final int? blockIndex;

  @override
  String get label => 'insertImageBlock';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    final BlockNode image = ImageBlockNode(
      id: BlockIds.next(),
      source: source,
      alt: alt,
      width: width,
      alignment: alignment,
    );
    blocks.insert(index + 1, image);
    blocks.insert(index + 2, TextBlockNode(id: BlockIds.next()));
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(index + 2, 0)),
    );
  }
}

/// 更新图片块属性。
class UpdateImageBlockCommand extends EditorCommand {
  const UpdateImageBlockCommand({
    required this.blockId,
    this.source,
    this.alt,
    this.width,
    this.alignment,
    this.clearAlt = false,
    this.clearWidth = false,
  });

  final String blockId;
  final String? source;
  final String? alt;
  final double? width;
  final BlockAlignment? alignment;
  final bool clearAlt;
  final bool clearWidth;

  @override
  String get label => 'updateImageBlock';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! ImageBlockNode) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        ImageBlockNode(
          id: block.id,
          source: source ?? block.source,
          alt: clearAlt ? null : (alt ?? block.alt),
          width: clearWidth ? null : (width ?? block.width),
          alignment: alignment ?? block.alignment,
          attributes: block.attributes,
        ),
      ),
      selection: context.selection,
    );
  }
}

/// 插入文件引用块。
class InsertFileReferenceCommand extends EditorCommand {
  const InsertFileReferenceCommand({
    required this.name,
    required this.path,
    this.byteSize,
    this.mimeType,
    this.blockIndex,
  });

  final String name;
  final String path;
  final int? byteSize;
  final String? mimeType;
  final int? blockIndex;

  @override
  String get label => 'insertFileReference';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    blocks.insert(
      index + 1,
      FileBlockNode(
        id: BlockIds.next(),
        name: name,
        path: path,
        byteSize: byteSize,
        mimeType: mimeType,
      ),
    );
    blocks.insert(index + 2, TextBlockNode(id: BlockIds.next()));
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(index + 2, 0)),
    );
  }
}

/// 更新文件引用块属性。
class UpdateFileBlockCommand extends EditorCommand {
  const UpdateFileBlockCommand({
    required this.blockId,
    this.name,
    this.path,
    this.byteSize,
    this.mimeType,
    this.clearMeta = false,
  });

  final String blockId;
  final String? name;
  final String? path;
  final int? byteSize;
  final String? mimeType;
  final bool clearMeta;

  @override
  String get label => 'updateFileBlock';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! FileBlockNode) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        FileBlockNode(
          id: block.id,
          name: name ?? block.name,
          path: path ?? block.path,
          byteSize: clearMeta ? null : (byteSize ?? block.byteSize),
          mimeType: clearMeta ? null : (mimeType ?? block.mimeType),
          attributes: block.attributes,
        ),
      ),
      selection: context.selection,
    );
  }
}

/// 插入未使用的媒体类型占位（供块类型菜单兜底）。
class InsertMediaPlaceholderCommand extends EditorCommand {
  const InsertMediaPlaceholderCommand({required this.type, this.blockIndex});

  final BlockType type;
  final int? blockIndex;

  @override
  String get label => 'insertMediaPlaceholder';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode? block = switch (type) {
      BlockType.image => ImageBlockNode(id: BlockIds.next(), source: ''),
      BlockType.file => FileBlockNode(
        id: BlockIds.next(),
        name: '未命名文件',
        path: '',
      ),
      _ => null,
    };
    if (block == null) {
      return CommandResult.unchanged(context);
    }
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    blocks.insert(index + 1, block);
    blocks.insert(index + 2, TextBlockNode(id: BlockIds.next()));
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(index + 2, 0)),
    );
  }
}
