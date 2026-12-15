/// 时间戳格式化：刚刚 / n 分钟前 / 日期。
String formatTimestamp(int milliseconds) {
  if (milliseconds <= 0) {
    return '—';
  }
  final DateTime time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  final Duration difference = DateTime.now().difference(time);
  if (difference.inSeconds < 60) {
    return '刚刚';
  }
  if (difference.inMinutes < 60) {
    return '${difference.inMinutes} 分钟前';
  }
  if (difference.inHours < 24) {
    return '${difference.inHours} 小时前';
  }
  if (difference.inDays < 7) {
    return '${difference.inDays} 天前';
  }
  final String month = time.month.toString().padLeft(2, '0');
  final String day = time.day.toString().padLeft(2, '0');
  return '${time.year}-$month-$day';
}

/// 文本缩略。
String truncateText(String text, {int maxLength = 120}) {
  final String singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return singleLine.length <= maxLength
      ? singleLine
      : '${singleLine.substring(0, maxLength)}…';
}
