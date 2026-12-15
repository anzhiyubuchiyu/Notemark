import 'block_type.dart';

/// 一段带样式的最小文本单元。
class InlineNode {
  const InlineNode({
    required this.text,
    this.marks = const <InlineMark>{},
    this.link,
    this.formula = false,
    this.textColor,
    this.backgroundColor,
  });

  final String text;
  final Set<InlineMark> marks;
  final String? link;

  /// 为 true 时 `text` 是公式源码。
  final bool formula;

  /// ARGB 颜色；空值继承块与主题。颜色是内联属性，可独立作用于选区。
  final int? textColor;
  final int? backgroundColor;

  int get length => text.length;

  bool get isEmpty => text.isEmpty;

  InlineNode copyWith({
    String? text,
    Set<InlineMark>? marks,
    String? link,
    bool clearLink = false,
    bool? formula,
    int? textColor,
    bool clearTextColor = false,
    int? backgroundColor,
    bool clearBackgroundColor = false,
  }) {
    return InlineNode(
      text: text ?? this.text,
      marks: marks ?? this.marks,
      link: clearLink ? null : (link ?? this.link),
      formula: formula ?? this.formula,
      textColor: clearTextColor ? null : textColor ?? this.textColor,
      backgroundColor: clearBackgroundColor
          ? null
          : backgroundColor ?? this.backgroundColor,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'text': text,
    if (marks.isNotEmpty)
      'marks': <String>[for (final InlineMark mark in marks) mark.wireName],
    if (link != null) 'link': link,
    if (formula) 'formula': true,
    if (textColor != null) 'textColor': textColor,
    if (backgroundColor != null) 'backgroundColor': backgroundColor,
  };

  factory InlineNode.fromJson(Map<String, dynamic> json) {
    final Object? rawMarks = json['marks'];
    final Set<InlineMark> marks = <InlineMark>{};
    if (rawMarks is List) {
      for (final Object? item in rawMarks) {
        final InlineMark? mark = InlineMark.fromWire(
          item is String ? item : '$item',
        );
        if (mark != null) {
          marks.add(mark);
        }
      }
    }
    return InlineNode(
      text: (json['text'] as String?) ?? '',
      marks: marks,
      link: json['link'] as String?,
      formula: json['formula'] == true,
      textColor: (json['textColor'] as num?)?.toInt(),
      backgroundColor: (json['backgroundColor'] as num?)?.toInt(),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is InlineNode &&
        other.text == text &&
        other.link == link &&
        other.formula == formula &&
        other.textColor == textColor &&
        other.backgroundColor == backgroundColor &&
        other.marks.length == marks.length &&
        other.marks.every(marks.contains);
  }

  @override
  int get hashCode => Object.hash(
    text,
    link,
    formula,
    textColor,
    backgroundColor,
    Object.hashAllUnordered(marks),
  );
}

/// 拆分结果。
class InlineSplit {
  const InlineSplit(this.before, this.after);

  final List<InlineNode> before;
  final List<InlineNode> after;
}

/// 内联序列操作。所有方法返回新列表，不修改入参。
abstract final class InlineNodes {
  static String plainText(List<InlineNode> nodes) {
    final StringBuffer buffer = StringBuffer();
    for (final InlineNode node in nodes) {
      buffer.write(node.text);
    }
    return buffer.toString();
  }

  static int length(List<InlineNode> nodes) {
    int total = 0;
    for (final InlineNode node in nodes) {
      total += node.text.length;
    }
    return total;
  }

  /// 合并相邻且样式相同的节点，并移除空节点。
  static List<InlineNode> normalize(List<InlineNode> nodes) {
    final List<InlineNode> result = <InlineNode>[];
    for (final InlineNode node in nodes) {
      if (node.text.isEmpty) {
        continue;
      }
      if (result.isNotEmpty && _sameStyle(result.last, node)) {
        final InlineNode previous = result.removeLast();
        result.add(previous.copyWith(text: previous.text + node.text));
      } else {
        result.add(node);
      }
    }
    return result;
  }

  static bool _sameStyle(InlineNode a, InlineNode b) {
    if (a.link != b.link ||
        a.formula != b.formula ||
        a.textColor != b.textColor ||
        a.backgroundColor != b.backgroundColor ||
        a.marks.length != b.marks.length) {
      return false;
    }
    return a.marks.every(b.marks.contains);
  }

  static InlineSplit splitAt(List<InlineNode> nodes, int offset) {
    final int target = offset.clamp(0, length(nodes));
    final List<InlineNode> before = <InlineNode>[];
    final List<InlineNode> after = <InlineNode>[];
    int cursor = 0;
    for (final InlineNode node in nodes) {
      final int nodeEnd = cursor + node.text.length;
      if (target >= nodeEnd) {
        before.add(node);
      } else if (target <= cursor) {
        after.add(node);
      } else {
        final int local = target - cursor;
        before.add(node.copyWith(text: node.text.substring(0, local)));
        after.add(node.copyWith(text: node.text.substring(local)));
      }
      cursor = nodeEnd;
    }
    return InlineSplit(normalize(before), normalize(after));
  }

  static List<InlineNode> slice(List<InlineNode> nodes, int start, int end) {
    final InlineSplit left = splitAt(nodes, start.clamp(0, length(nodes)));
    final int relativeEnd = (end - start).clamp(0, length(left.after));
    return splitAt(left.after, relativeEnd).before;
  }

  static List<InlineNode> insert(
    List<InlineNode> nodes,
    int offset,
    String text, {
    Set<InlineMark> marks = const <InlineMark>{},
    String? link,
    bool formula = false,
  }) {
    if (text.isEmpty) {
      return nodes;
    }
    final InlineSplit split = splitAt(nodes, offset);
    final InlineNode? inherited = split.before.isNotEmpty
        ? split.before.last
        : (split.after.isEmpty ? null : split.after.first);
    return normalize(<InlineNode>[
      ...split.before,
      InlineNode(
        text: text,
        marks: Set<InlineMark>.unmodifiable(<InlineMark>{
          ...marks,
          if (inherited?.textColor != null) InlineMark.textColor,
          if (inherited?.backgroundColor != null) InlineMark.backgroundColor,
        }),
        link: link,
        formula: formula,
        textColor: inherited?.textColor,
        backgroundColor: inherited?.backgroundColor,
      ),
      ...split.after,
    ]);
  }

  static List<InlineNode> deleteRange(
    List<InlineNode> nodes,
    int start,
    int end,
  ) {
    final int safeStart = start.clamp(0, length(nodes));
    final int safeEnd = end.clamp(safeStart, length(nodes));
    final InlineSplit left = splitAt(nodes, safeStart);
    final InlineSplit right = splitAt(left.after, safeEnd - safeStart);
    return normalize(<InlineNode>[...left.before, ...right.after]);
  }

  static List<InlineNode> replaceRange(
    List<InlineNode> nodes,
    int start,
    int end,
    String text, {
    Set<InlineMark> marks = const <InlineMark>{},
    String? link,
  }) {
    final int safeStart = start.clamp(0, length(nodes));
    final int safeEnd = end.clamp(safeStart, length(nodes));
    final InlineSplit left = splitAt(nodes, safeStart);
    final InlineSplit right = splitAt(left.after, safeEnd - safeStart);
    final InlineNode? inherited = safeStart < safeEnd && left.after.isNotEmpty
        ? left.after.first
        : (left.before.isNotEmpty
              ? left.before.last
              : (left.after.isEmpty ? null : left.after.first));
    final List<InlineNode> inserted = text.isEmpty
        ? const <InlineNode>[]
        : <InlineNode>[
            InlineNode(
              text: text,
              marks: <InlineMark>{
                ...marks,
                if (inherited?.textColor != null) InlineMark.textColor,
                if (inherited?.backgroundColor != null)
                  InlineMark.backgroundColor,
              },
              link: link,
              textColor: inherited?.textColor,
              backgroundColor: inherited?.backgroundColor,
            ),
          ];
    return normalize(<InlineNode>[...left.before, ...inserted, ...right.after]);
  }

  static List<InlineNode> applyMark(
    List<InlineNode> nodes,
    int start,
    int end,
    InlineMark mark, {
    required bool add,
  }) {
    final int safeStart = start.clamp(0, length(nodes));
    final int safeEnd = end.clamp(safeStart, length(nodes));
    if (safeStart == safeEnd) {
      return nodes;
    }
    final InlineSplit left = splitAt(nodes, safeStart);
    final InlineSplit middle = splitAt(left.after, safeEnd - safeStart);
    final InlineMark? opposite = mark == InlineMark.superscript
        ? InlineMark.subscript
        : mark == InlineMark.subscript
        ? InlineMark.superscript
        : null;
    final List<InlineNode> transformed = <InlineNode>[
      for (final InlineNode node in middle.before)
        _withMark(node, mark, add: add, clearWhenAdding: opposite),
    ];
    return normalize(<InlineNode>[
      ...left.before,
      ...transformed,
      ...middle.after,
    ]);
  }

  static InlineNode _withMark(
    InlineNode node,
    InlineMark mark, {
    required bool add,
    InlineMark? clearWhenAdding,
  }) {
    final Set<InlineMark> marks = <InlineMark>{...node.marks};
    if (add) {
      if (clearWhenAdding != null) marks.remove(clearWhenAdding);
      marks.add(mark);
    } else {
      marks.remove(mark);
    }
    return node.copyWith(marks: marks);
  }

  static List<InlineNode> applyFormula(
    List<InlineNode> nodes,
    int start,
    int end, {
    required bool value,
  }) {
    final int safeStart = start.clamp(0, length(nodes));
    final int safeEnd = end.clamp(safeStart, length(nodes));
    if (safeStart == safeEnd) {
      return nodes;
    }
    final InlineSplit left = splitAt(nodes, safeStart);
    final InlineSplit middle = splitAt(left.after, safeEnd - safeStart);
    final List<InlineNode> transformed = <InlineNode>[
      for (final InlineNode node in middle.before)
        node.copyWith(formula: value),
    ];
    return normalize(<InlineNode>[
      ...left.before,
      ...transformed,
      ...middle.after,
    ]);
  }

  static List<InlineNode> applyLink(
    List<InlineNode> nodes,
    int start,
    int end,
    String? link,
  ) {
    final int safeStart = start.clamp(0, length(nodes));
    final int safeEnd = end.clamp(safeStart, length(nodes));
    if (safeStart == safeEnd) {
      return nodes;
    }
    final InlineSplit left = splitAt(nodes, safeStart);
    final InlineSplit middle = splitAt(left.after, safeEnd - safeStart);
    final List<InlineNode> transformed = <InlineNode>[
      for (final InlineNode node in middle.before)
        node.copyWith(link: link, clearLink: link == null),
    ];
    return normalize(<InlineNode>[
      ...left.before,
      ...transformed,
      ...middle.after,
    ]);
  }
}
