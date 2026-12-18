import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// Windows 只从持焦的文本字段读取选区；不能让焦点格或焦点段另报局部范围。
String? focusedSelectionText() {
  final fields = find.semantics
      .byPredicate(
        (node) =>
            node.flagsCollection.isTextField &&
            node.flagsCollection.isFocused == ui.Tristate.isTrue,
      )
      .evaluate();
  if (fields.isEmpty) return null;
  final field = fields.single;
  final range = field.textSelection;
  if (range == null || range.isCollapsed) return null;
  return range.textInside(field.value);
}
