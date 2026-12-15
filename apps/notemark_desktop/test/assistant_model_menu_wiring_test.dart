import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_model_menu.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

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

void main() {
  testWidgets('在模型弹层选择思考档位后写入当前供应商配置', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_model_menu_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        AppDiagnostics(),
      ),
    ))!;
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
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

    await tester.tap(find.byTooltip('模型与推理档位'));
    await tester.pumpAndSettle();
    final Finder slider = find.byKey(
      const ValueKey<String>('assistant-reasoning-slider'),
    );
    expect(slider, findsOneWidget);
    final menuSize = tester.getSize(find.byType(AssistantModelMenu));
    expect(menuSize.width, 300, reason: '浮层宽度固定，不能铺满整个 Overlay');
    expect(menuSize.height, lessThan(400), reason: '浮层按内容收缩，不能撑满窗口');
    final Rect menuRect = tester.getRect(find.byType(AssistantModelMenu));
    // 浮层右缘与输入胶囊右缘对齐：弹层属于输入卡片这一层，跟着卡片走而不是
    // 跟着卡片内部的模型入口走。
    final Rect capsuleRect = tester.getRect(
      find.byKey(const ValueKey<String>('assistant-composer-capsule')),
    );
    expect(menuRect.right, closeTo(capsuleRect.right, 1), reason: '弹层与输入胶囊右对齐');
    expect(
      menuRect.bottom,
      lessThan(capsuleRect.top + 1),
      reason: '弹层在输入胶囊上方展开',
    );
    expect(menuRect.top, greaterThanOrEqualTo(0), reason: '弹层不越出窗口顶部');

    // 拖到最右：默认档位表最后一档是 max。
    await tester.drag(slider, const Offset(1000, 0));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();

    final AiProviderConfig config = (await tester.runAsync(
      service.loadConfig,
    ))!;
    expect(config.reasoningEffort, 'max');
  });
}
