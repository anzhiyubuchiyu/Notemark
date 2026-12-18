import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/codebase_runtime.dart';
import 'package:notemark_desktop/features/settings/codebase_index_panel.dart';
import 'package:notemark_desktop/features/settings/settings_page.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// 只提供索引项目管理的最小传输：列出指定项目、记录删除调用。
class _AdminTransport implements AssistantMcpTransport {
  _AdminTransport(this.projects);

  final List<Map<String, dynamic>> projects;
  final List<Map<String, dynamic>> calls = <Map<String, dynamic>>[];
  bool closed = false;

  @override
  Future<void> connect() async {}

  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {}

  @override
  Future<void> close() async => closed = true;

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'initialize':
        return {
          'protocolVersion': '2025-06-18',
          'serverInfo': {'name': 'codebase-memory-mcp', 'version': '0.12.1'},
          'capabilities': {'tools': <String, dynamic>{}},
        };
      case 'tools/list':
        return {'tools': <Object>[]};
      case 'tools/call':
        calls.add(params);
        if (params['name'] == 'list_projects') {
          return {
            'structuredContent': {
              'projects': projects,
              'has_more': false,
            },
          };
        }
        if (params['name'] == 'delete_project') {
          return {
            'structuredContent': {
              'project':
                  (params['arguments'] as Map<String, dynamic>)['project'],
              'status': 'deleted',
            },
          };
        }
        return {
          'structuredContent': {'rows': <Object>[]},
        };
      default:
        throw StateError(method);
    }
  }
}

void main() {
  testWidgets('代码索引面板列出本机索引项目，确认删除后移除记录并清理 .codebase-memory', (
    WidgetTester tester,
  ) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_codebase_panel_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final Directory repo = Directory(p.join(root.path, 'demo'))..createSync();
    final Directory persistence = Directory(
      p.join(repo.path, '.codebase-memory'),
    )..createSync();
    File(
      p.join(persistence.path, 'graph.db.zst'),
    ).writeAsStringSync('artifact');
    File(p.join(repo.path, 'main.dart')).writeAsStringSync('void main() {}');

    final _AdminTransport admin = _AdminTransport(<Map<String, dynamic>>[
      {
        'name': 'demo-project',
        'root_path': repo.path.replaceAll('\\', '/'),
        'branch': 'main',
        'nodes': 12,
        'edges': 30,
        'size_bytes': 2048,
      },
      {
        'name': 'other-project',
        'root_path': p.join(root.path, 'other').replaceAll('\\', '/'),
      },
    ]);
    final AssistantService service = AssistantService(
      paths: NotemarkV2PathsImpl(p.join(root.path, 'data')),
      secureStorage: _MemorySecureStorage(),
      codebaseRuntime: CodebaseRuntime(adminTransport: () => admin),
    );
    addTearDown(service.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [assistantServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          home: Scaffold(body: CodebaseIndexPanel()),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('代码索引'), findsOneWidget);
    expect(find.text('demo'), findsOneWidget);
    expect(find.text('other'), findsOneWidget);
    expect(find.text('main'), findsOneWidget);
    expect(find.textContaining('12 节点 · 30 关系'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('codebase-index-demo-project')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(
        const ValueKey<String>('codebase-index-delete-demo-project'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('删除代码索引'), findsOneWidget);
    expect(find.textContaining('.codebase-memory'), findsWidgets);
    expect(admin.calls.where((c) => c['name'] == 'delete_project'), isEmpty);

    await tester.tap(
      find.byKey(const ValueKey<String>('codebase-index-delete-confirm')),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      admin.calls
          .where((c) => c['name'] == 'delete_project')
          .single['arguments'],
      {'project': 'demo-project'},
    );
    expect(persistence.existsSync(), isFalse);
    expect(File(p.join(repo.path, 'main.dart')).existsSync(), isTrue);
    expect(find.text('demo'), findsNothing);
    expect(find.text('other'), findsOneWidget);
    expect(find.text('已删除「demo」的代码索引'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('应用数据页展示代码索引面板；列表为空时显示空状态', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_settings_data_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: p.join(root.path, 'data'),
          appVersion: 'test',
          platformLabel: 'test',
        ),
        AppDiagnostics(),
      ),
    ))!;
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
      codebaseRuntime: CodebaseRuntime(
        adminTransport: () => _AdminTransport(const <Map<String, dynamic>>[]),
      ),
    );
    addTearDown(service.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SettingsPage(
              embedded: true,
              initialSection: SettingsSection.data,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('数据根目录'), findsOneWidget);
    expect(find.text('代码索引'), findsOneWidget);
    expect(find.text('本机还没有代码索引'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('codebase-index-refresh')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
