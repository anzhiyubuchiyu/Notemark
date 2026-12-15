import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/custom_font_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('不存在或为空的字体路径加载失败且不改变当前字体族', () async {
    final String? before = CustomFontService.instance.family;
    expect(await CustomFontService.instance.loadFromFile(''), isFalse);
    expect(
      await CustomFontService.instance.loadFromFile('C:/__missing_font__.ttf'),
      isFalse,
    );
    expect(CustomFontService.instance.family, before);

    await CustomFontService.instance.restore(null);
    expect(CustomFontService.instance.family, before);
  });
}
