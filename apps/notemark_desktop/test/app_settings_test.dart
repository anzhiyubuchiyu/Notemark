import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';

void main() {
  test('默认开启系统通知，默认关闭关闭到托盘', () {
    const AppSettings settings = AppSettings();
    expect(settings.notificationsEnabled, isTrue);
    expect(settings.closeToTray, isFalse);
  });

  test('默认字号：正文 15、非正文 14（14 即界面原始尺寸）', () {
    const AppSettings settings = AppSettings();
    expect(settings.bodyFontSize, 15);
    expect(settings.uiFontSize, 14);
    expect(settings.uiFontSize, AppSettings.defaultUiFontSize);
  });

  test('旧 JSON 里的保存模式字段被忽略，不再作为设置项写出', () {
    final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
      'saveMode': 'manual',
      'autoSaveIntervalMs': 900,
    });
    expect(restored.toJson().containsKey('saveMode'), isFalse);
    expect(restored.toJson().containsKey('autoSaveIntervalMs'), isFalse);
  });

  test('窗口与通知开关随 JSON 往返保留', () {
    const AppSettings settings = AppSettings(
      closeToTray: true,
      notificationsEnabled: false,
    );
    final AppSettings restored = AppSettings.fromJson(settings.toJson());
    expect(restored.closeToTray, isTrue);
    expect(restored.notificationsEnabled, isFalse);
  });

  test('两个字号字段随 JSON 往返保留，写回只使用新键', () {
    const AppSettings settings = AppSettings(bodyFontSize: 18, uiFontSize: 17);
    final Map<String, dynamic> json = settings.toJson();
    expect(json['bodyFontSize'], 18);
    expect(json['uiFontSize'], 17);
    expect(json.containsKey('editorFontSize'), isFalse, reason: '旧键不再写入');
    final AppSettings restored = AppSettings.fromJson(json);
    expect(restored.bodyFontSize, 18);
    expect(restored.uiFontSize, 17);
  });

  test('旧版 JSON 只有 editorFontSize 时读入为正文字号', () {
    final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
      'themePreference': 'dark',
      'editorFontSize': 18,
      'autoSaveIntervalMs': 1200,
    });
    expect(restored.bodyFontSize, 18);
    expect(restored.uiFontSize, AppSettings.defaultUiFontSize);
    expect(restored.themePreference, ThemePreference.dark);
  });

  test('缺少字号字段时使用默认值', () {
    final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
      'themePreference': 'dark',
      'closeToTray': true,
    });
    expect(restored.bodyFontSize, AppSettings.defaultBodyFontSize);
    expect(restored.uiFontSize, AppSettings.defaultUiFontSize);
  });

  test('字号越界时收敛到可选范围', () {
    final AppSettings tooLarge = AppSettings.fromJson(<String, dynamic>{
      'bodyFontSize': 40,
      'uiFontSize': 40,
    });
    expect(tooLarge.bodyFontSize, AppSettings.maxBodyFontSize);
    expect(tooLarge.uiFontSize, AppSettings.maxUiFontSize);

    final AppSettings tooSmall = AppSettings.fromJson(<String, dynamic>{
      'bodyFontSize': 4,
      'uiFontSize': 4,
    });
    expect(tooSmall.bodyFontSize, AppSettings.minBodyFontSize);
    expect(tooSmall.uiFontSize, AppSettings.minUiFontSize);
  });

  test('copyWith 只改通知开关，其余字段保持', () {
    const AppSettings settings = AppSettings(closeToTray: true);
    final AppSettings next = settings.copyWith(notificationsEnabled: false);
    expect(next.closeToTray, isTrue);
    expect(next.notificationsEnabled, isFalse);
    expect(next.bodyFontSize, settings.bodyFontSize);
    expect(next.uiFontSize, settings.uiFontSize);
  });

  test('设置控制器收敛字号并广播新值', () async {
    final _MemorySettingsRepository repository = _MemorySettingsRepository();
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDependenciesProvider.overrideWithValue(
          AppDependencies(
            environment: const AppEnvironment(
              dataRoot: 'test',
              appVersion: 'test',
              platformLabel: 'test',
            ),
            paths: _Unused(),
            registry: _Unused(),
            settings: repository,
            sessions: _Unused(),
            clock: _Clock(),
            ids: _Unused(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);

    await container.read(appSettingsProvider.notifier).setBodyFontSize(40);
    expect(
      container.read(appSettingsProvider).value!.bodyFontSize,
      AppSettings.maxBodyFontSize,
    );
    await container.read(appSettingsProvider.notifier).setUiFontSize(3);
    expect(
      container.read(appSettingsProvider).value!.uiFontSize,
      AppSettings.minUiFontSize,
    );
    await container.read(appSettingsProvider.notifier).setBodyFontSize(18);
    await container.read(appSettingsProvider.notifier).setUiFontSize(17);
    final AppSettings broadcast = container.read(appSettingsProvider).value!;
    expect(broadcast.bodyFontSize, 18);
    expect(broadcast.uiFontSize, 17);
    expect(repository.value.bodyFontSize, 18);
    expect(repository.value.uiFontSize, 17);
  });
}

class _MemorySettingsRepository implements AppSettingsRepository {
  AppSettings value = const AppSettings();

  @override
  Future<AppSettings> load() async => value;

  @override
  Future<void> save(AppSettings settings) async => value = settings;
}

class _Clock implements ClockPort {
  int _now = 1;

  @override
  int nowMs() => _now++;

  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(nowMs());
}

class _Unused
    implements
        NotemarkV2Paths,
        SpaceRegistry,
        SpaceSessionFactory,
        IdGeneratorPort {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
