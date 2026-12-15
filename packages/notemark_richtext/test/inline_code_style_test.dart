import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 行内代码在深浅两种主题下都要与正文表面拉开明显差异。
void main() {
  double luminanceDistance(Color a, Color b) =>
      (a.computeLuminance() - b.computeLuminance()).abs();

  test('深色主题下行内代码使用等宽字体且底色明显区别于正文表面', () {
    final ThemeData theme = NotemarkTheme.dark();
    final TextStyle base = theme.textTheme.bodyMedium!;
    final TextStyle code = inlineCodeTextStyle(theme, base);

    expect(code.fontFamily, NotemarkTheme.monoFont);
    expect(code.backgroundColor, isNotNull);
    expect(
      luminanceDistance(code.backgroundColor!, theme.colorScheme.surface),
      greaterThan(0.01),
      reason: '深色表面阶梯接近，行内代码必须靠底色明度差才能看出来',
    );
  });

  test('浅色主题下行内代码的底色同样明显区别于正文表面', () {
    final ThemeData theme = NotemarkTheme.light();
    final TextStyle base = theme.textTheme.bodyMedium!;
    final TextStyle code = inlineCodeTextStyle(theme, base);

    expect(code.fontFamily, NotemarkTheme.monoFont);
    expect(code.backgroundColor, isNotNull);
    expect(
      luminanceDistance(code.backgroundColor!, theme.colorScheme.surface),
      greaterThan(0.01),
    );
  });

  test('行内代码保留正文文字颜色，只替换字体与底色', () {
    final ThemeData theme = NotemarkTheme.dark();
    final TextStyle base = theme.textTheme.bodyMedium!;
    final TextStyle code = inlineCodeTextStyle(theme, base);

    expect(code.color, base.color);
    expect(code.fontSize, base.fontSize);
  });
}
