/// 文档位置：块索引 + 块内 UTF-16 偏移。
class DocumentPosition implements Comparable<DocumentPosition> {
  const DocumentPosition(this.blockIndex, this.offset);

  static const DocumentPosition zero = DocumentPosition(0, 0);

  final int blockIndex;
  final int offset;

  DocumentPosition copyWith({int? blockIndex, int? offset}) {
    return DocumentPosition(
      blockIndex ?? this.blockIndex,
      offset ?? this.offset,
    );
  }

  @override
  int compareTo(DocumentPosition other) {
    final int byBlock = blockIndex.compareTo(other.blockIndex);
    return byBlock != 0 ? byBlock : offset.compareTo(other.offset);
  }

  @override
  bool operator ==(Object other) =>
      other is DocumentPosition &&
      other.blockIndex == blockIndex &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(blockIndex, offset);

  @override
  String toString() => 'DocumentPosition($blockIndex:$offset)';
}

/// 文档选区：anchor 为起点，extent 为终点；相等即折叠光标。
class DocumentSelection {
  const DocumentSelection(this.anchor, this.extent);

  DocumentSelection.collapsed(DocumentPosition position)
    : anchor = position,
      extent = position;

  static const DocumentSelection atStart = DocumentSelection(
    DocumentPosition.zero,
    DocumentPosition.zero,
  );

  final DocumentPosition anchor;
  final DocumentPosition extent;

  bool get isCollapsed => anchor == extent;

  DocumentPosition get start => anchor.compareTo(extent) <= 0 ? anchor : extent;

  DocumentPosition get end => anchor.compareTo(extent) <= 0 ? extent : anchor;

  DocumentPosition get caret => extent;

  DocumentSelection normalized() {
    if (anchor.compareTo(extent) <= 0) {
      return this;
    }
    return DocumentSelection(extent, anchor);
  }

  DocumentSelection copyWith({
    DocumentPosition? anchor,
    DocumentPosition? extent,
  }) {
    return DocumentSelection(anchor ?? this.anchor, extent ?? this.extent);
  }

  @override
  bool operator ==(Object other) =>
      other is DocumentSelection &&
      other.anchor == anchor &&
      other.extent == extent;

  @override
  int get hashCode => Object.hash(anchor, extent);

  @override
  String toString() => 'DocumentSelection($anchor -> $extent)';
}
