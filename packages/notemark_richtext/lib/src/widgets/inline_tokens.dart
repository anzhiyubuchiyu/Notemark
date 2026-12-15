/// 行内内容识别：把行内代码或裸文本里的网址、文件路径识别成可点击标记。
///
/// 渲染层只做语法识别，不访问文件系统；路径能否打开由宿主决定。
library;

/// 行内标记的种类。
enum InlineTokenKind { url, file }

/// 一次识别结果：[start]..[end] 是原文区间，[target] 是点击目标。
class InlineToken {
  const InlineToken({
    required this.start,
    required this.end,
    required this.kind,
    required this.target,
  });

  final int start;
  final int end;
  final InlineTokenKind kind;

  /// 网址原样；文件路径已去掉行号后缀。
  final String target;

  String textIn(String source) => source.substring(start, end);
}

/// 行内标记识别规则。
///
/// 与渲染层解耦：行内代码内容整段判定用 [classify]，
/// 普通文本里扫描裸网址用 [findUrls]。
abstract final class InlineTokens {
  static final RegExp _url = RegExp(
    r'https?://[A-Za-z0-9#;/?:@=+$,_.!~*()\[\]\-]+',
  );
  static final RegExp _mailto = RegExp(r'mailto:[^\s<>"]+');
  static final RegExp _extension = RegExp(r'\.[A-Za-z0-9]{1,12}$');
  static final RegExp _lineSuffix = RegExp(
    r'(?::\d+(?::\d+)?|#L\d+(?:C\d+)?)$',
  );

  /// 整段文本能否作为网址或文件路径。
  ///
  /// 用于行内代码：内容命中时不再显示为代码，而是对应的可点击标记。
  static InlineToken? classify(String text) {
    final String value = text.trim();
    if (value.isEmpty || value.contains(RegExp(r'\s'))) {
      return null;
    }
    if (_url.hasMatch(value) && _url.firstMatch(value)!.group(0) == value) {
      return InlineToken(
        start: 0,
        end: value.length,
        kind: InlineTokenKind.url,
        target: value,
      );
    }
    if (_mailto.hasMatch(value)) {
      return InlineToken(
        start: 0,
        end: value.length,
        kind: InlineTokenKind.url,
        target: value,
      );
    }
    if (!_looksLikePath(value)) {
      return null;
    }
    final String target = value.replaceFirst(_lineSuffix, '');
    if (target.isEmpty) return null;
    return InlineToken(
      start: 0,
      end: value.length,
      kind: InlineTokenKind.file,
      target: target,
    );
  }

  /// 在普通文本里扫描裸网址，返回按出现顺序排列的区间。
  static List<InlineToken> findUrls(String text) {
    final List<InlineToken> found = <InlineToken>[];
    for (final RegExpMatch match in _url.allMatches(text)) {
      found.add(
        InlineToken(
          start: match.start,
          end: match.end,
          kind: InlineTokenKind.url,
          target: match.group(0)!,
        ),
      );
    }
    for (final RegExpMatch match in _mailto.allMatches(text)) {
      found.add(
        InlineToken(
          start: match.start,
          end: match.end,
          kind: InlineTokenKind.url,
          target: match.group(0)!,
        ),
      );
    }
    found.sort((InlineToken a, InlineToken b) => a.start.compareTo(b.start));
    return found;
  }

  /// 路径形态：显式相对/绝对前缀，或含目录分隔符且带扩展名；
  /// 单文件名带行号后缀（`main.dart:12`）也算文件引用。
  ///
  /// 单反斜杠开头的片段是正则/转义写法（`\w`、`\p{L}\p{N}`、`\n`），
  /// 不是文件路径；Windows UNC 路径以双反斜杠开头，不在此列。
  static bool _looksLikePath(String value) {
    if (_looksLikeRegexEscape(value)) return false;
    if (value.contains('/') == false && value.contains(r'\') == false) {
      final bool hasLineSuffix = _lineSuffix.hasMatch(value);
      if (!hasLineSuffix) return false;
      final String name = value.replaceFirst(_lineSuffix, '');
      return _extension.hasMatch(name);
    }
    if (_lineSuffix.hasMatch(value) == false &&
        _extension.hasMatch(value) == false) {
      // 目录结尾的路径只在有显式前缀时才算文件。
      return value.startsWith('./') ||
          value.startsWith('../') ||
          value.startsWith('/') ||
          value.startsWith(r'\') ||
          RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value);
    }
    return true;
  }

  /// 单反斜杠开头（且不是 UNC 双反斜杠）视为正则/转义片段。
  static bool _looksLikeRegexEscape(String value) =>
      value.startsWith(r'\') && !value.startsWith(r'\\');
}
