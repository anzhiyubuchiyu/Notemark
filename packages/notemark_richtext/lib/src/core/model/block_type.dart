/// 块类型。`wireName` 是文档序列化使用的稳定取值，大小写不统一。
enum BlockType {
  paragraph('paragraph'),
  heading1('heading1'),
  heading2('heading2'),
  heading3('heading3'),
  heading4('heading4'),
  heading5('heading5'),
  heading6('heading6'),
  bulletedList('bulletedList'),
  numberedList('numberedList'),
  todoList('todoList'),
  quote('quote'),
  callout('callout'),
  toggle('toggle'),
  codeBlock('codeBlock'),
  formula('formula'),
  mermaid('mermaid'),
  divider('divider'),
  table('table'),
  image('image'),
  file('file'),
  embed('embed');

  const BlockType(this.wireName);

  final String wireName;

  static BlockType fromWire(String? value) {
    final String normalized = (value ?? '').toLowerCase().replaceAll('_', '');
    for (final BlockType type in BlockType.values) {
      if (type.wireName.toLowerCase() == normalized) {
        return type;
      }
    }
    switch (normalized) {
      case 'h1':
        return BlockType.heading1;
      case 'h2':
        return BlockType.heading2;
      case 'h3':
        return BlockType.heading3;
      case 'h4':
        return BlockType.heading4;
      case 'h5':
        return BlockType.heading5;
      case 'h6':
        return BlockType.heading6;
      case 'heading':
        return BlockType.heading1;
      case 'code':
        return BlockType.codeBlock;
      case 'hr':
        return BlockType.divider;
    }
    return BlockType.paragraph;
  }

  bool get isHeading =>
      this == BlockType.heading1 ||
      this == BlockType.heading2 ||
      this == BlockType.heading3 ||
      this == BlockType.heading4 ||
      this == BlockType.heading5 ||
      this == BlockType.heading6;

  /// 标题级别 1..6；不是标题时为 0。
  int get headingLevel => switch (this) {
    BlockType.heading1 => 1,
    BlockType.heading2 => 2,
    BlockType.heading3 => 3,
    BlockType.heading4 => 4,
    BlockType.heading5 => 5,
    BlockType.heading6 => 6,
    _ => 0,
  };

  /// 按 1..6 取对应标题类型；越界时收敛到 1 与 6。
  static BlockType forHeadingLevel(int level) => switch (level.clamp(1, 6)) {
    1 => BlockType.heading1,
    2 => BlockType.heading2,
    3 => BlockType.heading3,
    4 => BlockType.heading4,
    5 => BlockType.heading5,
    _ => BlockType.heading6,
  };

  bool get isList =>
      this == BlockType.bulletedList ||
      this == BlockType.numberedList ||
      this == BlockType.todoList;

  /// 承载纯文本内联的块类型（段落、标题、列表、引用、提示框、折叠块）。
  bool get isTextual =>
      this == BlockType.paragraph ||
      isHeading ||
      isList ||
      this == BlockType.quote ||
      this == BlockType.callout ||
      this == BlockType.toggle;

  bool get isCodeLike =>
      this == BlockType.codeBlock ||
      this == BlockType.formula ||
      this == BlockType.mermaid;
}

/// 块对齐方式。
enum BlockAlignment {
  left('left'),
  center('center'),
  right('right'),
  justify('justify');

  const BlockAlignment(this.wireName);

  final String wireName;

  static BlockAlignment fromWire(String? value) {
    for (final BlockAlignment alignment in BlockAlignment.values) {
      if (alignment.wireName == value) {
        return alignment;
      }
    }
    return BlockAlignment.left;
  }
}

/// 内联 Mark。
enum InlineMark {
  bold('bold'),
  italic('Italic'),
  underline('underline'),
  strikethrough('strikethrough'),
  code('code'),
  link('link'),
  highlight('highlight'),
  subscript('subscript'),
  superscript('superscript'),
  textColor('textColor'),
  backgroundColor('backgroundColor');

  const InlineMark(this.wireName);

  final String wireName;

  static InlineMark? fromWire(String? value) {
    final String normalized = (value ?? '').toLowerCase();
    for (final InlineMark mark in InlineMark.values) {
      if (mark.wireName.toLowerCase() == normalized) {
        return mark;
      }
    }
    return null;
  }
}

/// 块属性。
class BlockAttributes {
  const BlockAttributes({
    this.alignment = BlockAlignment.left,
    this.indent = 0,
    this.textColor,
    this.backgroundColor,
    this.fontSize,
    this.fontWeight,
    this.lineHeight,
    this.checked = false,
    this.collapsed = false,
    this.calloutVariant = 'info',
    this.listStart,
    this.listDelimiter,
    this.extra = const <String, Object?>{},
  });

  final BlockAlignment alignment;
  final int indent;
  final int? textColor;
  final int? backgroundColor;
  final double? fontSize;
  final int? fontWeight;
  final double? lineHeight;
  final bool checked;
  final bool collapsed;
  final String calloutVariant;

  /// 有序列表在源文本里的起始序号；null 表示从 1 开始。
  ///
  /// 只用于「块被改过、需要重新编码」时保住 `3.` 这类不从 1 开始的列表；
  /// 偏移一个序号就足以改变整段编号，不能默认归 1。
  final int? listStart;

  /// 有序列表的序号分隔符：`.` 或 `)`；null 按 `.` 处理。
  final String? listDelimiter;

  final Map<String, Object?> extra;

  BlockAttributes copyWith({
    BlockAlignment? alignment,
    int? indent,
    int? textColor,
    bool clearTextColor = false,
    int? backgroundColor,
    bool clearBackgroundColor = false,
    double? fontSize,
    int? fontWeight,
    double? lineHeight,
    bool? checked,
    bool? collapsed,
    String? calloutVariant,
    int? listStart,
    bool clearListStart = false,
    String? listDelimiter,
    bool clearListDelimiter = false,
    Map<String, Object?>? extra,
  }) {
    return BlockAttributes(
      alignment: alignment ?? this.alignment,
      indent: indent ?? this.indent,
      textColor: clearTextColor ? null : (textColor ?? this.textColor),
      backgroundColor: clearBackgroundColor
          ? null
          : (backgroundColor ?? this.backgroundColor),
      fontSize: fontSize ?? this.fontSize,
      fontWeight: fontWeight ?? this.fontWeight,
      lineHeight: lineHeight ?? this.lineHeight,
      checked: checked ?? this.checked,
      collapsed: collapsed ?? this.collapsed,
      calloutVariant: calloutVariant ?? this.calloutVariant,
      listStart: clearListStart ? null : (listStart ?? this.listStart),
      listDelimiter: clearListDelimiter
          ? null
          : (listDelimiter ?? this.listDelimiter),
      extra: extra ?? this.extra,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'alignment': alignment.wireName,
    'indent': indent,
    if (textColor != null) 'textColor': textColor,
    if (backgroundColor != null) 'backgroundColor': backgroundColor,
    if (fontSize != null) 'fontSize': fontSize,
    if (fontWeight != null) 'fontWeight': fontWeight,
    if (lineHeight != null) 'lineHeight': lineHeight,
    'checked': checked,
    'collapsed': collapsed,
    'calloutVariant': calloutVariant,
    if (listStart != null) 'listStart': listStart,
    if (listDelimiter != null) 'listDelimiter': listDelimiter,
    if (extra.isNotEmpty) 'extra': extra,
  };

  factory BlockAttributes.fromJson(Map<String, dynamic> json) {
    return BlockAttributes(
      alignment: BlockAlignment.fromWire(json['alignment'] as String?),
      indent: _int(json['indent'])?.clamp(0, 8) ?? 0,
      textColor: _int(json['textColor']),
      backgroundColor: _int(json['backgroundColor']),
      fontSize: _double(json['fontSize']),
      fontWeight: _int(json['fontWeight']),
      lineHeight: _double(json['lineHeight']),
      checked: json['checked'] == true,
      collapsed: json['collapsed'] == true,
      calloutVariant: (json['calloutVariant'] as String?) ?? 'info',
      listStart: _int(json['listStart']),
      listDelimiter: json['listDelimiter'] as String?,
      extra: _map(json['extra']),
    );
  }

  static int? _int(Object? value) =>
      value is int ? value : int.tryParse('$value');

  static double? _double(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('$value');

  static Map<String, Object?> _map(Object? value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map(
        (Object? key, Object? item) =>
            MapEntry<String, Object?>(key.toString(), item),
      );
    }
    return const <String, Object?>{};
  }
}
