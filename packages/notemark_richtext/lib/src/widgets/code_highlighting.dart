import 'package:material_ui/material_ui.dart';
import 'package:highlight/highlight.dart' as syntax;

/// 代码输入区直接使用 token 树，保留原文、选区和输入法组合区间。
TextSpan highlightCode(
  String source,
  String? language,
  TextStyle base, {
  required bool dark,
}) {
  if (language == null ||
      language.isEmpty ||
      language == 'text' ||
      language == 'plaintext') {
    return TextSpan(text: source, style: base);
  }
  final Map<String, String> aliases = <String, String>{
    'js': 'javascript',
    'ts': 'typescript',
    'py': 'python',
    'sh': 'bash',
    'yml': 'yaml',
    'c++': 'cpp',
    'c#': 'cs',
    'html': 'xml',
  };
  final String normalized =
      aliases[language.toLowerCase()] ?? language.toLowerCase();
  final Map<String, Color> palette = <String, Color>{
    'keyword': Color(dark ? 0xffc792ea : 0xff8e24aa),
    'built_in': Color(dark ? 0xffffcb6b : 0xff795548),
    'type': Color(dark ? 0xffffcb6b : 0xff795548),
    'literal': Color(dark ? 0xffff9d76 : 0xffa626a4),
    'number': Color(dark ? 0xfff78c6c : 0xff986801),
    'string': Color(dark ? 0xffc3e88d : 0xff50a14f),
    'regexp': Color(dark ? 0xffc3e88d : 0xff50a14f),
    'comment': Color(dark ? 0xff7f8c8d : 0xff7c858e),
    'doctag': Color(dark ? 0xff7f8c8d : 0xff7c858e),
    'title': Color(dark ? 0xff82aaff : 0xff4078f2),
    'attr': Color(dark ? 0xffffcb6b : 0xff986801),
    'attribute': Color(dark ? 0xffffcb6b : 0xff986801),
    'tag': Color(dark ? 0xfff07178 : 0xffe45649),
    'name': Color(dark ? 0xfff07178 : 0xffe45649),
    'variable': Color(dark ? 0xfff07178 : 0xffe45649),
    'meta': Color(dark ? 0xff89ddff : 0xff0184bc),
  };
  try {
    final result = syntax.highlight.parse(
      source,
      language: normalized,
      autoDetection: false,
    );
    TextSpan convert(syntax.Node node) => TextSpan(
      text: node.value,
      style: node.className == null
          ? null
          : TextStyle(
              color: palette[node.className],
              fontStyle: node.className == 'comment' ? FontStyle.italic : null,
            ),
      children: node.children?.map(convert).toList(),
    );
    return TextSpan(
      style: base,
      children:
          result.nodes?.map(convert).toList() ??
          <InlineSpan>[TextSpan(text: source)],
    );
  } on Object {
    return TextSpan(text: source, style: base);
  }
}

const List<String> editorCodeLanguages = <String>[
  'text',
  'dart',
  'javascript',
  'typescript',
  'python',
  'json',
  'yaml',
  'xml',
  'css',
  'sql',
  'bash',
  'powershell',
  'java',
  'kotlin',
  'swift',
  'go',
  'rust',
  'cpp',
  'cs',
  'c',
  'ruby',
  'php',
  'markdown',
  'diff',
];
