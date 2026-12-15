import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_permission_panel.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 面板标题、说明与八个权限条目的定位键。
const Key _panelKey = ValueKey<String>('assistant-permission-panel');
const Key _closeKey = ValueKey<String>('assistant-permission-close');
const Key _preferencesKey = ValueKey<String>(
  'assistant-permission-preferences',
);
const Key _chipKey = ValueKey<String>('assistant-permission-chip');
const Key _chipClosedKey = ValueKey<String>('assistant-permission-chip-closed');
const String _memoryScopeNote = '记忆库包含记忆与记忆模块；项目认知（AOCI）不在此范围。';

const AiProviderConfig _config = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: 'm',
  allowWrites: true,
  mode: AssistantPermissionMode.acceptEdits,
);

/// 一个可打开的按钮宿主：点击后弹出权限面板，保存写入 [saved]。
Future<void> _pumpPanel(
  WidgetTester tester, {
  AiProviderConfig? config,
  Future<void> Function(AiProviderConfig)? onSave,
  required List<AiProviderConfig> saved,
}) async {
  tester.view.physicalSize = const ui.Size(1000, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: ElevatedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (BuildContext context) => AssistantPermissionPanel(
                  config: config,
                  onSave:
                      onSave ??
                      (AiProviderConfig next) async => saved.add(next),
                ),
              ),
              child: const Text('打开面板'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开面板'));
  await tester.pumpAndSettle();
}

Finder _dataTile(String domain, {required bool write}) => find.byKey(
  ValueKey<String>(
    'assistant-permission-data-$domain-${write ? 'write' : 'read'}',
  ),
);

Finder _modeRow(AssistantPermissionMode mode) =>
    find.byKey(ValueKey<String>('assistant-permission-mode-${mode.wireName}'));

/// 档位选中时右侧的勾选图标。
final Finder _checkIcon = find.byWidgetPredicate(
  (Widget widget) => widget is LucideIcon && widget.name == 'check',
);

void main() {
  testWidgets('权限面板列出工作区三档与八项应用数据权限，并说明记忆库范围', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    expect(find.byKey(_panelKey), findsOneWidget);
    expect(find.text('应用权限'), findsOneWidget);
    expect(find.text('工作区权限'), findsOneWidget);
    expect(find.text('当前：编辑'), findsOneWidget);
    for (final AssistantPermissionMode mode in <AssistantPermissionMode>[
      AssistantPermissionMode.readonly,
      AssistantPermissionMode.acceptEdits,
      AssistantPermissionMode.fullAccess,
    ]) {
      expect(_modeRow(mode), findsOneWidget, reason: mode.wireName);
    }
    expect(find.text('应用数据权限'), findsOneWidget);
    for (final String label in <String>[
      '笔记读取',
      '笔记写入',
      '知识库读取',
      '知识库写入',
      '待办任务读取',
      '待办任务写入',
      '记忆库读取',
      '记忆库写入',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text(_memoryScopeNote), findsOneWidget);
    expect(find.text('远程权限'), findsOneWidget);
    expect(find.text('远程'), findsOneWidget);
    expect(
      find.text('允许 AI 打开已开启「允许 AI 访问」的 SSH 主机；读取输出与发送输入都归这一项。'),
      findsOneWidget,
    );
    expect(find.byKey(_closeKey), findsOneWidget);
    expect(find.byKey(_preferencesKey), findsOneWidget);
    expect(find.text('偏好设置'), findsOneWidget);
    expect(find.text('撤权即时生效，新增授权从下轮生效'), findsOneWidget);
    expect(find.text('Pi · read、grep、find、ls、write、edit'), findsOneWidget);
    expect(find.textContaining('内置函数  '), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('勾选与取消勾选立即保存，读与写分别记录', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    // 关闭笔记写入：立即保存，读取保持授权。
    expect(
      find.descendant(
        of: _dataTile('notes', write: true),
        matching: find.text('6/6'),
      ),
      findsOneWidget,
    );
    await tester.tap(_dataTile('notes', write: true));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: _dataTile('notes', write: true),
        matching: find.text('0/6'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _dataTile('notes', write: false),
        matching: find.text('2/2'),
      ),
      findsOneWidget,
    );
    expect(saved, hasLength(1));
    final AssistantDataPermissions closed = saved.last.dataPermissions;
    expect(closed.canWrite(AssistantDataDomain.notes), isFalse);
    expect(closed.canRead(AssistantDataDomain.notes), isTrue);
    expect(
      saved.last.mode,
      AssistantPermissionMode.acceptEdits,
      reason: '只改数据权限，不动执行模式',
    );

    // 关闭记忆库读取：读取轴单独变化。
    await tester.tap(_dataTile('memory', write: false));
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    final AssistantDataPermissions noMemoryRead = saved.last.dataPermissions;
    expect(noMemoryRead.canRead(AssistantDataDomain.memory), isFalse);
    expect(noMemoryRead.canWrite(AssistantDataDomain.memory), isTrue);
    expect(
      noMemoryRead.canWrite(AssistantDataDomain.notes),
      isFalse,
      reason: '上一次保存的笔记写入关闭仍然生效',
    );

    // 再勾选回来：恢复为全部授权。
    await tester.tap(_dataTile('notes', write: true));
    await tester.pumpAndSettle();
    expect(saved, hasLength(3));
    expect(
      saved.last.dataPermissions.canWrite(AssistantDataDomain.notes),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存失败恢复权限和可用函数计数', (tester) async {
    await _pumpPanel(
      tester,
      config: _config,
      saved: [],
      onSave: (_) async => throw StateError('写入失败'),
    );
    final write = _dataTile('notes', write: true);
    await tester.tap(write);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: write, matching: find.text('6/6')),
      findsOneWidget,
    );
    expect(find.textContaining('保存失败'), findsOneWidget);
  });

  testWidgets('「远程」许可独立保存，关闭后计入已关闭条目', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    await tester.tap(
      find.byKey(const ValueKey<String>('assistant-permission-remote')),
    );
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(saved.last.dataPermissions.remote, isFalse);
    expect(saved.last.dataPermissions.closedCount, 1);
    expect(
      saved.last.dataPermissions.canRead(AssistantDataDomain.notes),
      isTrue,
      reason: '关闭远程不影响四个数据域',
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('assistant-permission-remote')),
    );
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    expect(saved.last.dataPermissions.remote, isTrue);
    expect(saved.last.dataPermissions.closedCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换全部权限需要二次确认，取消则不保存', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    await tester.tap(_modeRow(AssistantPermissionMode.fullAccess));
    await tester.pumpAndSettle();
    expect(find.text('启用完全访问？'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty, reason: '取消确认不保存');
    expect(find.text('当前：编辑'), findsOneWidget);

    await tester.tap(_modeRow(AssistantPermissionMode.fullAccess));
    await tester.pumpAndSettle();
    await tester.tap(find.text('启用完全访问'));
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(saved.last.mode, AssistantPermissionMode.fullAccess);
    expect(saved.last.allowWrites, isTrue, reason: '全部权限同时授权写入');
    expect(find.text('当前：全部权限'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切到只读与编辑不需要额外确认，档位同时写入授权状态', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    await tester.tap(_modeRow(AssistantPermissionMode.readonly));
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(saved.last.mode, AssistantPermissionMode.readonly);
    expect(saved.last.allowWrites, isFalse, reason: '只读档不授权写入');
    expect(find.text('启用完全访问？'), findsNothing);
    expect(find.text('当前：只读'), findsOneWidget);
    expect(find.text('Pi · read、grep、find、ls'), findsOneWidget);

    await tester.tap(_modeRow(AssistantPermissionMode.acceptEdits));
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    expect(saved.last.mode, AssistantPermissionMode.acceptEdits);
    expect(saved.last.allowWrites, isTrue, reason: '编辑档同时授权写入');
    expect(find.text('当前：编辑'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('当前档位显示为已选中，其它档位不打勾', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    expect(find.text('当前：编辑'), findsOneWidget);
    expect(
      find.descendant(
        of: _modeRow(AssistantPermissionMode.acceptEdits),
        matching: _checkIcon,
      ),
      findsOneWidget,
      reason: '当前档位显示选中',
    );
    for (final AssistantPermissionMode mode in <AssistantPermissionMode>[
      AssistantPermissionMode.readonly,
      AssistantPermissionMode.fullAccess,
    ]) {
      expect(
        find.descendant(of: _modeRow(mode), matching: _checkIcon),
        findsNothing,
        reason: '${mode.wireName} 不是当前档位',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭按钮与「偏好设置」入口可用', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, config: _config, saved: saved);

    await tester.tap(find.byKey(_preferencesKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_panelKey), findsNothing, reason: '点入口后关闭面板');

    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.byKey(_panelKey), findsOneWidget);
    await tester.tap(find.byKey(_closeKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_panelKey), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未配置模型时面板照常打开，只显示配置说明', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    await _pumpPanel(tester, saved: saved);

    expect(find.byKey(_panelKey), findsOneWidget);
    expect(find.textContaining('尚未配置 AI 模型'), findsOneWidget);
    expect(find.text('应用数据权限'), findsNothing);
    expect(find.byKey(_preferencesKey), findsNothing);
    expect(saved, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('数据格与档位行是整行热区，说明文字换行不撑破面板', (WidgetTester tester) async {
    final List<AiProviderConfig> saved = <AiProviderConfig>[];
    // 窄窗口 + 放大文字：两列八格仍完整可点，标题与说明不越界。
    tester.view.physicalSize = const ui.Size(720, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: AssistantPermissionPanel(
              config: _config,
              onSave: (AiProviderConfig next) async => saved.add(next),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(_panelKey), findsOneWidget);
    final Rect panel = tester.getRect(find.byKey(_panelKey));
    expect(panel.width, lessThanOrEqualTo(720), reason: '面板不越过屏幕宽度');
    // 八个数据格都落在面板内，可点且不互相重叠。
    final List<Rect> tiles = <Rect>[
      for (final String domain in <String>[
        'notes',
        'knowledge',
        'todos',
        'memory',
      ])
        for (final bool write in <bool>[false, true])
          tester.getRect(_dataTile(domain, write: write)),
    ];
    for (final Rect tile in tiles) {
      expect(tile.left, greaterThanOrEqualTo(panel.left));
      expect(tile.right, lessThanOrEqualTo(panel.right));
    }
    for (int index = 0; index < tiles.length; index += 2) {
      expect(
        tiles[index].right,
        lessThanOrEqualTo(tiles[index + 1].left),
        reason: '同一行的读取与写入不重叠',
      );
      expect(
        tiles[index].width,
        closeTo(tiles[index + 1].width, 0.5),
        reason: '两列等宽',
      );
    }
    // 档位行的单选圈与数据格内的勾选圈都只作状态指示，热区是整行。
    await tester.tap(_dataTile('memory', write: false));
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(
      saved.last.dataPermissions.canRead(AssistantDataDomain.memory),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('从输入区执行权限 chip 打开面板，保存后 chip 显示关闭项数', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_permission_panel_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDiagnostics diagnostics = AppDiagnostics();
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        diagnostics,
      ),
    ))!;
    final _MemorySecureStorage secureStorage = _MemorySecureStorage();
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: secureStorage,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(_chipKey), findsOneWidget);
    expect(find.byKey(_chipClosedKey), findsNothing, reason: '默认全部授权');

    await tester.tap(find.byKey(_chipKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_panelKey), findsOneWidget, reason: 'chip 打开应用权限面板');
    expect(find.text(_memoryScopeNote), findsOneWidget);

    // 关闭笔记写入：走 assistantService.saveConfig，chip 立刻提示关闭项。
    await tester.tap(_dataTile('notes', write: true));
    await tester.pumpAndSettle();
    final AiProviderConfig persisted = await service.loadConfig();
    expect(
      persisted.dataPermissions.canWrite(AssistantDataDomain.notes),
      isFalse,
    );

    await tester.tap(find.byKey(_closeKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_panelKey), findsNothing);
    expect(find.byKey(_chipClosedKey), findsOneWidget);
    expect(find.textContaining('1 项关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
