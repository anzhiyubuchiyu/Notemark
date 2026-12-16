import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'package:notemark_desktop/features/library/library_page.dart';
import 'package:notemark_desktop/features/library/theme_library.dart';

NotemarkThemeProfile _profile({
  String id = 'custom',
  String name = '测试主题',
  String mode = 'dark',
  String? fontPath,
}) => NotemarkThemeProfile.fromJson(<String, dynamic>{
  'schemaVersion': 1,
  'id': id,
  'name': name,
  'mode': mode,
  'colors': <String, dynamic>{
    'light': <String, String>{
      'brand': '#123456',
      'surface': '#FAFAFA',
      'text': '#212121',
    },
    'dark': <String, String>{
      'brand': '#ABCDEF',
      'surface': '#101416',
      'text': '#F0F0F0',
    },
  },
  'typography': <String, dynamic>{
    'fontFamilyName': 'NotoSansSC',
    'fontFilePath': ?fontPath,
  },
  'styles': <String, dynamic>{'bodyMediumSize': 17},
  'radii': <String, dynamic>{'sm': 0},
  'extensionPayload': <String, dynamic>{
    'preserved': <int>[1, 2, 3],
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('主题完整JSON往返、未知令牌和零圆角保留，颜色与正文样式实际应用', () {
    final profile = NotemarkThemeProfile.parse(_profile().encode());
    expect(profile.data['extensionPayload'], <String, dynamic>{
      'preserved': <int>[1, 2, 3],
    });
    expect(profile.number('radii', 'sm', 9), 0);
    expect(profile.number('sizes', 'missing', 30), 30);
    expect(
      profile.color(Brightness.dark, 'brand', Colors.red),
      const Color(0xFFABCDEF),
    );
    final theme = NotemarkTheme.dark(profile: profile);
    expect(theme.colorScheme.primary, const Color(0xFFABCDEF));
    expect(theme.colorScheme.surface, const Color(0xFF101416));
    expect(theme.textTheme.bodyMedium?.fontSize, 17);
    final copied = profile.copyWith(id: 'copy', name: '副本');
    final decoded = jsonDecode(copied.encode()) as Map;
    expect(decoded['id'], 'copy');
    expect(decoded['name'], '副本');
    expect(decoded['extensionPayload'], profile.data['extensionPayload']);
  });

  test('无效主题版本、结构、颜色被拒绝，设置中的重复主题按最后一份读取', () {
    for (final invalid in <String>[
      '[]',
      '{}',
      jsonEncode(<String, dynamic>{..._profile().data, 'schemaVersion': 2}),
      jsonEncode(<String, dynamic>{
        ..._profile().data,
        'colors': <String, dynamic>{
          'light': <String, String>{'brand': 'invalid'},
          'dark': <String, String>{},
        },
      }),
    ]) {
      expect(() => NotemarkThemeProfile.parse(invalid), throwsFormatException);
    }
    final profiles = themeProfilesFromSettings(
      AppSettings(
        extra: <String, dynamic>{
          'themeLibrary': <Object?>[
            null,
            12,
            <String, dynamic>{},
            _profile(name: '旧').data,
            _profile(name: '新').data,
            _profile(id: defaultThemeId).data,
          ],
        },
      ),
    );
    expect(profiles, hasLength(1));
    expect(profiles.single.name, '新');
  });

  testWidgets('两套内置配色可直接切换和恢复，保留自定义主题与明暗模式', (tester) async {
    final initial = AppSettings(
      themePreference: ThemePreference.dark,
      extra: {
        'themeLibrary': [_profile().data, _profile(id: classicThemeId).data],
      },
    );
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(() => _MemorySettings(initial)),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: LibraryPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('内置'), findsNWidgets(2));
    expect(find.text('Claude'), findsOneWidget);
    expect(find.text('经典蓝灰'), findsOneWidget);
    expect(find.byTooltip('删除主题'), findsOneWidget);
    expect(find.byTooltip('编辑主题'), findsOneWidget);
    expect(find.text('浅色'), findsNWidgets(3));
    expect(find.text('深色'), findsNWidgets(3));
    final controller = container.read(themeLibraryProvider.notifier);
    expect(container.read(themeLibraryProvider).single.id, 'custom');
    await expectLater(controller.save(classicTheme), throwsFormatException);
    await expectLater(controller.remove(classicThemeId), throwsFormatException);

    Future<void> apply(String id) async {
      final tile = find.byKey(ValueKey('theme-$id'));
      await tester.tap(find.descendant(of: tile, matching: find.text('应用主题')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: tile, matching: find.text('使用中')),
        findsOneWidget,
      );
    }

    await apply(classicThemeId);
    final saved = container.read(appSettingsProvider).requireValue;
    expect(saved.themePreference, ThemePreference.dark);
    final restored = activeThemeProfileFromSettings(saved);
    expect(restored?.id, classicThemeId);
    expect(
      NotemarkTheme.light(profile: restored).colorScheme.primary,
      const Color(0xFF4F46E5),
    );
    expect(
      NotemarkTheme.dark(profile: restored).colorScheme.primary,
      const Color(0xFF818CF8),
    );
    expect(
      NotemarkTheme.light(profile: restored).scaffoldBackgroundColor,
      const Color(0xFFF6F7FB),
    );
    expect(
      NotemarkTheme.dark(profile: restored).scaffoldBackgroundColor,
      const Color(0xFF101216),
    );
    expect(NotemarkThemeProfile.parse(restored!.encode()).name, '经典蓝灰');
    await apply(defaultThemeId);
    expect(container.read(activeThemeProfileProvider), isNull);
    expect(
      container.read(appSettingsProvider).requireValue.themePreference,
      ThemePreference.dark,
    );
    expect(container.read(themeLibraryProvider).single.id, 'custom');
  });

  test('新建、应用、修改活动主题和删除完整持久化并保留其他设置', () async {
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(
          () => _MemorySettings(
            const AppSettings(extra: <String, dynamic>{'unrelated': 'keep'}),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);
    final subscription = container.listen(themeLibraryProvider, (_, _) {});
    addTearDown(subscription.close);
    final controller = container.read(themeLibraryProvider.notifier);
    await controller.save(_profile());
    expect(container.read(themeLibraryProvider).single.name, '测试主题');
    expect(container.read(activeThemeProfileProvider), isNull);
    await controller.apply('custom');
    expect(container.read(activeThemeProfileProvider)?.id, 'custom');
    expect(
      container.read(appSettingsProvider).requireValue.themePreference,
      ThemePreference.dark,
    );
    await controller.save(_profile(name: '已更新', mode: 'light'));
    expect(container.read(activeThemeProfileProvider)?.name, '已更新');
    expect(
      container.read(appSettingsProvider).requireValue.themePreference,
      ThemePreference.light,
    );
    expect(
      container.read(appSettingsProvider).requireValue.extra['unrelated'],
      'keep',
    );
    await controller.remove('custom');
    expect(container.read(themeLibraryProvider), isEmpty);
    final settings = container.read(appSettingsProvider).requireValue;
    expect(settings.extra['activeThemeId'], defaultThemeId);
    expect(settings.extra.containsKey('customFontPath'), isFalse);
  });

  test('活动主题字体无效时拒绝保存，不写入失效主题和字体路径', () async {
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(
          () => _MemorySettings(const AppSettings()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);
    final subscription = container.listen(themeLibraryProvider, (_, _) {});
    addTearDown(subscription.close);
    final controller = container.read(themeLibraryProvider.notifier);
    await controller.save(_profile());
    await controller.apply('custom');
    await expectLater(
      controller.save(
        _profile(name: '不应保存', fontPath: 'dshtmp/nonexistent-theme-font.ttf'),
      ),
      throwsFormatException,
    );
    expect(container.read(activeThemeProfileProvider)?.name, '测试主题');
    expect(
      container
          .read(appSettingsProvider)
          .requireValue
          .extra
          .containsKey('customFontPath'),
      isFalse,
    );
    await expectLater(controller.apply('missing'), throwsFormatException);
    await expectLater(
      controller.save(_profile(id: defaultThemeId)),
      throwsFormatException,
    );
    await expectLater(controller.remove(defaultThemeId), throwsFormatException);
  });

  testWidgets('可视控件与JSON双向切换，JSON的配色、名称和模式真实预览并保存', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    NotemarkThemeProfile? saved;
    await _editor(tester, (value) => saved = value);
    await tester.enterText(_field('主题名称'), '可视编辑');
    await tester.enterText(_field('界面字号'), '19');
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    final source = tester.widget<TextField>(_field('主题 JSON')).controller!.text;
    final data = Map<String, dynamic>.from(jsonDecode(source) as Map);
    expect(data['name'], '可视编辑');
    expect(
      (data['typography'] as Map)['fontScale'] as num,
      closeTo(19 / 14, 1e-9),
    );
    expect((data['styles'] as Map)['bodyMediumSize'], 17);
    data['id'] = 'cannot-change-id';
    data['name'] = 'JSON 编辑';
    data['mode'] = 'dark';
    await tester.enterText(_field('主题 JSON'), jsonEncode(data));
    await tester.pump();
    expect(
      Theme.of(tester.element(find.text('主题预览'))).brightness,
      Brightness.dark,
    );
    expect(find.text('JSON 编辑'), findsOneWidget);
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_field('主题名称')).controller!.text,
      'JSON 编辑',
    );
    await tester.tap(find.text('保存主题'));
    await tester.pumpAndSettle();
    expect(saved?.id, 'custom');
    expect(saved?.name, 'JSON 编辑');
    expect(
      saved?.data['extensionPayload'],
      _profile().data['extensionPayload'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('无效JSON不会退出JSON模式或关闭保存对话框', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    NotemarkThemeProfile? saved;
    await _editor(tester, (value) => saved = value);
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.enterText(_field('主题 JSON'), '{invalid');
    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    await tester.tap(find.text('保存主题'));
    await tester.pumpAndSettle();
    expect(find.byType(CustomThemeEditor), findsOneWidget);
    expect(saved, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);
Future<void> _editor(
  WidgetTester tester,
  ValueChanged<NotemarkThemeProfile?> onSaved,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: NotemarkTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => onSaved(
              await showDialog<NotemarkThemeProfile>(
                context: context,
                builder: (_) =>
                    CustomThemeEditor(profile: _profile(mode: 'light')),
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

class _MemorySettings extends SettingsController {
  _MemorySettings(this.initial);
  final AppSettings initial;
  @override
  Future<AppSettings> build() async => initial;
  @override
  Future<void> saveSettings(AppSettings settings) async =>
      state = AsyncData<AppSettings>(settings);
}
