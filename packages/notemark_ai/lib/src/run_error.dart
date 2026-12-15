/// 运行失败的可读化。
///
/// 只调整展示文案，不改变错误判定：原始错误始终保留在返回文本里，
/// 便于用户与日志继续排查供应商侧问题。
library;

/// 上游限流类错误的识别：429、限流、模型冷却与过载。
final RegExp _throttlePattern = RegExp(
  r'\b429\b|rate.?limit|too many requests|cooling down|overloaded',
  caseSensitive: false,
);

/// 上游在正文里给出的等待建议，例如 `retry after 39s`。
final RegExp _retryAfterPattern = RegExp(
  r'retry after\s+(\d+)\s*s',
  caseSensitive: false,
);

/// 空回复失败码：模型以完成态收尾，却连一个内容块都没有。
const String emptyResponseCode = 'EMPTY_RESPONSE';

/// 该错误是否为「完成态零内容」的空回复。
bool isAssistantEmptyResponse(String raw) =>
    raw.trim().startsWith('$emptyResponseCode:') || raw.contains(emptyResponseCode);

/// 把供应商原始错误整理成界面可读文案。
///
/// 命中空回复码时给出可读说明：那不是网络故障，可点「重试」重新生成；
/// 命中限流类错误时补一句中文说明与上游建议的等待时长；未命中时原样返回。
String describeAssistantRunError(String raw) {
  final String text = raw.trim();
  if (text.isEmpty) return text;
  if (isAssistantEmptyResponse(text)) {
    final String detail = text.startsWith('$emptyResponseCode:')
        ? text.substring(emptyResponseCode.length + 1).trim()
        : '';
    return '模型这次没有返回任何内容（完成态但零内容块）$detail\n'
        '可以点「重试」重新生成。';
  }
  if (!_throttlePattern.hasMatch(text)) return text;
  final RegExpMatch? retry = _retryAfterPattern.firstMatch(text);
  final String wait = retry == null ? '' : '，约 ${retry.group(1)} 秒后可重试';
  return '上游模型繁忙或限流（429）$wait；这是供应商侧的临时限制。\n原始错误：$text';
}