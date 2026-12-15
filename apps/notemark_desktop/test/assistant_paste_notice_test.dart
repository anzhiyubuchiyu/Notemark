import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';

void main() {
  test('剪贴板无内容提示走浮窗，不占用正文布局', () {
    expect(
      isClipboardPasteNotice('未读到可粘贴的文件、图片或文本，请重新复制后再试。'),
      isTrue,
    );
  });

  test('其它错误仍保留在行内，避免丢失持久错误', () {
    expect(isClipboardPasteNotice('请先选择数据空间。'), isFalse);
    expect(isClipboardPasteNotice('复制失败：权限不足'), isFalse);
    expect(isClipboardPasteNotice(null), isFalse);
  });
}
