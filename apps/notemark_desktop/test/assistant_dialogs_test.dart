import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_capability_settings_dialog.dart';
import 'package:notemark_desktop/features/assistant/assistant_mcp_server_editor_dialog.dart';
import 'package:notemark_desktop/features/assistant/assistant_mcp_settings_dialog.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_settings_dialog.dart';
import 'package:notemark_desktop/features/assistant/assistant_settings_dialogs.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/codebase_runtime.dart';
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

AssistantService _service() {
  final Directory root = Directory.systemTemp.createTempSync(
    'notemark_dialogs_',
  );
  addTearDown(() => root.deleteSync(recursive: true));
  final AssistantService service = _FakeMcpService(
    paths: NotemarkV2PathsImpl(root.path),
    secureStorage: _MemorySecureStorage(),
  );
  // 先释放数据库句柄，再删临时目录：Windows 上仍打开的文件会让删除失败。
  addTearDown(service.dispose);
  return service;
}

/// 连接测试用网关：流式返回一段固定文本后结束，不触碰网络与 worker。
class _ReplyGateway implements AssistantChatGateway {
  _ReplyGateway(this.reply);

  final String reply;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield ChatChunk(text: reply);
    yield const ChatChunk(done: true);
  }

  @override
  Future<void> close() async {}
}

/// MCP 连接测试不拉起真实子进程，用空工具清单确认添加与启用链路。
class _FakeMcpService extends AssistantService {
  _FakeMcpService({required super.paths, required super.secureStorage})
    : super(
        codebaseRuntime: CodebaseRuntime(bundleDirectory: p.absolute('assets')),
      );

  List<AssistantMcpServer> globalServers = const [];

  @override
  Future<List<AssistantMcpServer>> loadPiGlobalMcpServers({
    bool enabled = true,
  }) async => enabled ? globalServers : const [];

  @override
  Future<List<AssistantMcpTool>> testMcpServer(
    AssistantMcpServer server,
  ) async => const <AssistantMcpTool>[];
}

void main() {
  testWidgets('子代理 / 团队成员共用 Agent 运行详情，只读无运行入口', (WidgetTester tester) async {
    final AssistantService service = _service();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantSubAgentDialog(
            service: service,
            config: const AiProviderConfig(
              providerId: 'custom',
              protocol: AiProtocol.chatCompletions,
              baseUrl: 'https://example.test/v1',
              model: 'test',
            ),
            spaceId: 's1',
            conversationId: 'c1',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Agent 运行详情'), findsOneWidget);
    expect(find.text('本会话暂无后台运行记录。'), findsOneWidget);
    expect(find.text('只读工具'), findsNothing);
    expect(find.text('运行'), findsNothing);
    expect(find.text('关闭'), findsOneWidget);
  });

  testWidgets('MCP 对话框在无配置时显示空状态', (WidgetTester tester) async {
    final AssistantService service = _service();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantMcpSettingsView(service: service)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('尚未配置 MCP 服务'), findsOneWidget);
    expect(find.text('添加 MCP'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('mcp-codebase-reserved')),
      findsOneWidget,
    );
    expect(find.text('项目认知 · Codebase Memory'), findsOneWidget);
    expect(find.text('内置'), findsOneWidget);
    expect(find.text('管理仓库'), findsNothing);
    expect(find.text('登记仓库'), findsNothing);
    final Finder scroll = find.byType(ListView);
    expect(scroll, findsOneWidget);
    for (final Finder item in <Finder>[
      find.text('MCP 服务'),
      find.text('项目认知 · Codebase Memory'),
      find.text('尚未配置 MCP 服务'),
    ]) {
      expect(
        find.ancestor(of: item, matching: scroll),
        findsOneWidget,
        reason: '标题、项目识别说明与空状态必须处于同一个整页滚动容器',
      );
    }

    await tester.tap(find.text('添加 MCP'));
    await tester.pumpAndSettle();
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('可执行程序'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'local');
    await tester.enterText(find.byType(TextField).at(1), 'npx');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('local'), findsOneWidget);
  });

  testWidgets('MCP 编辑器收集 stdio 环境变量并按名称=值校验', (WidgetTester tester) async {
    final AssistantService service = _service();
    AssistantMcpServer? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  saved = await showDialog<AssistantMcpServer>(
                    context: context,
                    builder: (BuildContext context) =>
                        AssistantMcpServerEditorDialog(service: service),
                  );
                },
                child: const Text('打开编辑器'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开编辑器'));
    await tester.pumpAndSettle();

    final Finder envField = find.byKey(
      const ValueKey<String>('mcp-editor-env'),
    );
    expect(envField, findsOneWidget, reason: 'stdio 服务提供环境变量输入');

    // HTTP 服务不启动进程，不提供环境变量输入。
    expect(find.text('连接方式'), findsOneWidget);
    await tester.tap(find.text('STDIO · 本地进程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('HTTP · 服务地址').last);
    await tester.pumpAndSettle();
    expect(envField, findsNothing);
    await tester.tap(find.text('HTTP · 服务地址'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('STDIO · 本地进程').last);
    await tester.pumpAndSettle();
    expect(envField, findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), '本地服务');
    await tester.enterText(find.byType(TextField).at(1), 'npx');

    // 缺少等号的行不接受，对话框停在原地并说明格式。
    await tester.enterText(envField, 'NO_EQUALS');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('环境变量请按每行「名称=值」填写。'), findsOneWidget);
    expect(saved, isNull);

    // 值里的等号属于值本身；每行一个变量，前后的空白被丢掉。
    await tester.enterText(envField, 'TOKEN=abc  \n  MODE = 中文值\nURL=a=b');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.environment, <String, String>{
      'TOKEN': 'abc',
      'MODE': '中文值',
      'URL': 'a=b',
    });
  });

  testWidgets('MCP 服务级开关：勾选即启用该服务全部工具，不再逐项授权', (WidgetTester tester) async {
    final AssistantService service = _service();
    await service.saveMcpServers(<AssistantMcpServer>[
      const AssistantMcpServer(
        id: 'mcp-1',
        name: 'tavily',
        transport: AssistantMcpTransportKind.http,
        baseUrl: 'https://mcp.example.test/mcp',
        fullAccess: true,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantMcpSettingsView(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    // 常用连接动作直接可见，其余动作收进统一菜单。
    expect(
      find.byKey(const ValueKey<String>('mcp-connect-mcp-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('mcp-more-mcp-1')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey<String>('mcp-more-mcp-1')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('mcp-edit-mcp-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('mcp-disconnect-mcp-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('mcp-delete-mcp-1')),
      findsOneWidget,
    );
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.textContaining('资源与提示词'), findsNothing);
    expect(find.textContaining('浏览资源'), findsNothing);
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();

    // 开关默认反映已启用；关掉后落盘，重新读取仍为停用。
    final Finder toggle = find.byKey(
      const ValueKey<String>('mcp-enable-mcp-1'),
    );
    expect(tester.widget<Switch>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    late List<AssistantMcpServer> saved;
    await tester.runAsync(() async {
      saved = await service.loadMcpServers();
    });
    expect(saved.single.fullAccess, isFalse, reason: '关掉服务级开关即整体停用该服务');
    expect(find.textContaining('已停用 · 已保留调用方式'), findsOneWidget);
  });

  testWidgets('MCP 操作反馈走底部浮起的轻提示，不占列表位置', (WidgetTester tester) async {
    final AssistantService service = _service();
    await service.saveMcpServers(<AssistantMcpServer>[
      const AssistantMcpServer(
        id: 'mcp-toast',
        name: 'duckduckgo',
        transport: AssistantMcpTransportKind.http,
        baseUrl: 'https://mcp.example.test/mcp',
        fullAccess: true,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantMcpSettingsView(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    // 切换工具调用方式时通过浮起的轻提示反馈。
    final Finder picker = find.byKey(
      const ValueKey<String>('mcp-exposure-mcp-toast'),
    );
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('检索后调用').last);
    await tester.pumpAndSettle();

    expect(find.text('duckduckgo：检索后调用'), findsOneWidget, reason: '反馈文案不丢');
    expect(
      find.byType(NotemarkBanner),
      findsNothing,
      reason: '不再在服务清单上方插入行内提示条',
    );
  });

  testWidgets('MCP 服务行渲染名称、状态与紧凑操作', (WidgetTester tester) async {
    final AssistantService service = _service();
    await service.saveMcpServers(<AssistantMcpServer>[
      const AssistantMcpServer(
        id: 'mcp-http',
        name: 'tavily',
        transport: AssistantMcpTransportKind.http,
        baseUrl: 'https://mcp.example.test/mcp',
        fullAccess: true,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantMcpSettingsView(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('tavily'), findsOneWidget);
    expect(find.text('HTTP'), findsOneWidget);
    expect(find.textContaining('下一轮对话生效'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('mcp-connect-mcp-http')),
      findsOneWidget,
    );
    expect(find.text('编辑连接'), findsNothing);
  });

  testWidgets('MCP 服务列表在窄窗口与宽窗口均不溢出', (WidgetTester tester) async {
    final AssistantService service = _service();
    await service.saveMcpServers(<AssistantMcpServer>[
      const AssistantMcpServer(
        id: 'mcp-narrow',
        name: '项目知识检索与发布服务',
        transport: AssistantMcpTransportKind.stdio,
        command: 'npx',
        arguments: <String>['-y', '@example/project-knowledge-server'],
        fullAccess: true,
      ),
      const AssistantMcpServer(
        id: 'mcp-wide',
        name: '远程协作服务',
        transport: AssistantMcpTransportKind.http,
        baseUrl: 'https://mcp.example.test/mcp',
        fullAccess: true,
        exposure: AssistantMcpExposure.deferred,
      ),
    ]);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final Size size in <Size>[
      const Size(360, 720),
      const Size(1100, 760),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: AssistantMcpSettingsView(service: service),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: '${size.width.toInt()}px 宽度不得溢出',
      );
      expect(find.text('项目知识检索与发布服务'), findsOneWidget);
      expect(find.text('远程协作服务'), findsOneWidget);
    }
  });

  testWidgets('Pi 全局 MCP 服务只显示调用方式，不提供无法保存的下拉框', (tester) async {
    final service = _service() as _FakeMcpService;
    final config = await service.loadConfig();
    await service.saveConfig(config.copyWith(piGlobalCompatEnabled: true));
    service.globalServers = const [
      AssistantMcpServer(
        id: 'global',
        name: '全局服务',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
        fullAccess: true,
        exposure: AssistantMcpExposure.deferred,
        origin: AssistantMcpServerOrigin.piGlobal,
      ),
      AssistantMcpServer(
        id: 'private',
        name: '隐藏服务',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
        fullAccess: true,
        exposure: AssistantMcpExposure.hidden,
        origin: AssistantMcpServerOrigin.piGlobal,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantMcpSettingsView(service: service)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('检索后调用'), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-exposure-global')), findsNothing);
    expect(find.textContaining('已配置 2 个，向模型开放 1 个'), findsOneWidget);
    expect(find.text('Pi 全局'), findsNWidgets(2));
    expect(find.text('已隐藏'), findsOneWidget);
    expect(find.text('模型无法查看或调用该服务的工具'), findsOneWidget);
    expect(find.text('直接调用'), findsNothing);
    expect(find.text('在 Pi 的 mcp.json 中修改'), findsNWidgets(2));
  });

  testWidgets('MCP 卡片可切换工具调用方式并落盘', (WidgetTester tester) async {
    final AssistantService service = _service();
    await service.saveMcpServers(<AssistantMcpServer>[
      const AssistantMcpServer(
        id: 'mcp-1',
        name: 'tavily',
        transport: AssistantMcpTransportKind.http,
        baseUrl: 'https://mcp.example.test/mcp',
        fullAccess: true,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantMcpSettingsView(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('直接调用'), findsOneWidget);
    expect(find.textContaining('模型可以看到该服务的全部工具'), findsOneWidget);

    final Finder picker = find.byKey(
      const ValueKey<String>('mcp-exposure-mcp-1'),
    );
    expect(picker, findsOneWidget);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('直接调用'), findsWidgets);
    expect(find.text('检索后调用'), findsWidgets);
    expect(find.text('脚本调用'), findsWidgets);
    expect(find.text('已隐藏'), findsNothing);
    expect(find.textContaining('deferred'), findsNothing);
    await tester.tap(find.text('检索后调用').last);
    await tester.pumpAndSettle();

    late List<AssistantMcpServer> saved;
    await tester.runAsync(() async {
      saved = await service.loadMcpServers();
    });
    expect(saved.single.exposure, AssistantMcpExposure.deferred);
    expect(find.textContaining('先搜索工具，再调用匹配项'), findsOneWidget);

    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('脚本调用').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('在脚本中查找和调用工具'), findsOneWidget);
    await tester.runAsync(() async {
      saved = await service.loadMcpServers();
    });
    expect(saved.single.exposure, AssistantMcpExposure.codemode);
    expect(saved.single.transport, AssistantMcpTransportKind.http);

    await tester.tap(find.byKey(const ValueKey<String>('mcp-more-mcp-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑连接'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '新名称');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      saved = await service.loadMcpServers();
    });
    expect(saved.single.name, '新名称');
    expect(saved.single.exposure, AssistantMcpExposure.codemode);
    expect(saved.single.fullAccess, isTrue);
  });

  testWidgets('内置函数显示权限限制、保留个人勾选并能按操作名定位', (tester) async {
    final service = _service();
    const config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: 'test',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );
    AiProviderConfig? saved;
    Future<void> render(AiProviderConfig config) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: AssistantCapabilitySettingsView(
              config: config,
              service: service,
              skills: false,
              onSaved: (value) => saved = value,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await render(
      config.copyWith(dataPermissions: AssistantDataPermissions.readsOnly),
    );
    await tester.enterText(find.byType(TextField), 'replace_text');
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('tool-edit_note'));
    final checkbox = find.descendant(of: row, matching: find.byType(Checkbox));
    expect(tester.widget<Checkbox>(checkbox).value, isTrue);
    expect(
      find.descendant(of: row, matching: find.text('笔记写入已关闭')),
      findsOneWidget,
    );
    await render(config);
    expect(
      find.descendant(of: row, matching: find.text('笔记写入 · 可用')),
      findsOneWidget,
    );
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(find.textContaining('已手动关闭'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('capability-save')));
    expect(saved?.disabledToolNames, {'edit_note'});
    expect(saved?.dataPermissions, AssistantDataPermissions.all);
  });

  testWidgets('内置 codebase-memory 始终启用、可预览且不能移除', (tester) async {
    final service = _service();
    final path = File(service.codebase.skillFile).resolveSymbolicLinksSync();
    final config = service.defaultConfig().copyWith(disabledSkillPaths: {path});
    AiProviderConfig? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantCapabilitySettingsView(
            config: config,
            service: service,
            skills: true,
            onSaved: (value) => saved = value,
            onCancel: () {},
          ),
        ),
      ),
    );
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 120 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(finder, findsOneWidget);
    }

    final row = find.byKey(ValueKey<String>('skill-$path'));
    await waitFor(row);
    expect(find.text('codebase-memory'), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('内置')), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byType(Checkbox)),
      findsNothing,
    );
    final preview = find.descendant(of: row, matching: find.byType(IconButton));
    expect(preview, findsOneWidget);
    await tester.ensureVisible(preview);
    await tester.tap(preview);
    await waitFor(find.byType(AppSelectableText));
    expect(
      tester.widget<AppSelectableText>(find.byType(AppSelectableText)).data,
      contains('codebase_query_graph'),
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    expect(saved!.disabledSkillPaths, isEmpty);
    expect(saved!.skillRoots, isEmpty);
  });

  testWidgets('技能设置识别并展示自定义文件夹中的 SKILL.md', (WidgetTester tester) async {
    final Directory skillRoot = Directory.systemTemp.createTempSync(
      'notemark_skill_root_',
    );
    addTearDown(() {
      try {
        if (skillRoot.existsSync()) skillRoot.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final Directory skillDirectory = Directory(p.join(skillRoot.path, 'writer'))
      ..createSync(recursive: true);
    File(p.join(skillDirectory.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: My Skill\ndescription: 测试技能\n---\n# My Skill\n正文',
    );
    final AssistantService service = _service();
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: '',
      skillRoots: <String>[skillRoot.path],
    );
    await service.saveConfig(config);
    expect(
      service.skillRoots.map((String root) => root.toLowerCase()),
      contains(skillRoot.path.toLowerCase()),
    );

    final AssistantSkillDiscoveryResult discovered = (await tester.runAsync(
      () => service.discoverSkills(),
    ))!;
    expect(
      discovered.skills.map((AssistantSkill skill) => skill.name),
      contains('My Skill'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantCapabilitySettingsView(
            config: config,
            service: service,
            skills: true,
            onSaved: (AiProviderConfig _) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining(skillRoot.path), findsOneWidget);
    expect(find.text('添加文件夹'), findsOneWidget);
  });

  testWidgets('技能页整页共用一个滚动区，保存固定在底部', (WidgetTester tester) async {
    final Directory skillRoot = Directory.systemTemp.createTempSync(
      'notemark_skill_scroll_',
    );
    addTearDown(() {
      try {
        if (skillRoot.existsSync()) skillRoot.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    for (int index = 0; index < 10; index += 1) {
      final Directory skillDirectory = Directory(
        p.join(skillRoot.path, 'skill-$index'),
      )..createSync(recursive: true);
      File(p.join(skillDirectory.path, 'SKILL.md')).writeAsStringSync(
        '---\nname: Skill $index\ndescription: 第 $index 个用于滚动校验的技能\n---\n'
        '# Skill $index',
      );
    }
    final AssistantService service = _service();
    final AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: '',
      skillRoots: <String>[skillRoot.path],
    );
    await service.saveConfig(config);

    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantCapabilitySettingsView(
            config: config,
            service: service,
            skills: true,
            onSaved: (AiProviderConfig _) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    // 技能发现走真实文件 IO：等它跑完再检查清单。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 视图自己发起的技能发现挂在测试 zone 上：在真实事件循环里逐轮给它推进机会。
    for (int round = 0; round < 200; round += 1) {
      if (find.text('Skill 0').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    final Finder scrollArea = find.byKey(
      const ValueKey<String>('capability-scroll-skills'),
    );
    expect(scrollArea, findsOneWidget, reason: '整页只有一个滚动区');
    // 说明、文件夹与 Pi 全局目录都在同一个滚动区里，不再单独占固定高度。
    expect(
      find.descendant(of: scrollArea, matching: find.text('技能文件夹')),
      findsOneWidget,
    );
    final Finder saveButton = find.byKey(
      const ValueKey<String>('capability-save'),
    );
    expect(saveButton, findsOneWidget);
    expect(
      find.descendant(of: scrollArea, matching: saveButton),
      findsNothing,
      reason: '保存常驻滚动区之外',
    );
    expect(find.text('Skill 0'), findsOneWidget, reason: '清单未加载');
    // 清单末尾的技能要能被滚到：说明滚动范围覆盖整页内容。
    for (int step = 0; step < 8; step += 1) {
      await tester.drag(scrollArea, const Offset(0, -260));
      await tester.pump();
    }
    expect(find.text('Skill 9'), findsOneWidget);
  });

  testWidgets('AI 记忆设置只保留运行时记忆开关，保存不改动旧自动路由字段', (WidgetTester tester) async {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test',
      runtimeMemoryEnabled: false,
    );
    AiProviderConfig? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => FilledButton(
              onPressed: () async {
                saved = await showDialog<AiProviderConfig>(
                  context: context,
                  builder: (BuildContext context) =>
                      const AssistantMemorySettingsDialog(config: config),
                );
              },
              child: const Text('打开记忆设置'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开记忆设置'));
    await tester.pumpAndSettle();

    expect(find.text('模型自主运行时记忆'), findsOneWidget);
    expect(find.text('自动路由模块'), findsNothing, reason: '模块归属不再由开关控制');
    expect(find.textContaining('读写范围受记忆库权限限制'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.runtimeMemoryEnabled, isTrue);
  });

  test('token 数量单位解析与格式化往返', () {
    expect(parseTokenCount('1M'), 1000000);
    expect(parseTokenCount('128K'), 131072);
    expect(parseTokenCount('200000'), 200000);
    expect(parseTokenCount(' 1.5K '), 1536);
    expect(parseTokenCount('1,000,000'), 1000000);
    expect(parseTokenCount('0'), isNull);
    expect(parseTokenCount('abc'), isNull);
    expect(parseTokenCount(''), isNull);
    expect(parseTokenCount('12M3'), isNull);
    expect(formatTokenCount(1000000), '1M');
    expect(formatTokenCount(131072), '128K');
    expect(formatTokenCount(200000), '200000');
    expect(parseTokenCount(formatTokenCount(131072)), 131072);
  });

  test('供应商配置往返保留推理档位、输入类型与输出上限，旧 JSON 回退默认值', () {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test-model',
      contextBudget: 200000,
      maxTokens: 65536,
      reasoningEnabled: false,
      reasoningLevels: <AiReasoningLevel>[
        AiReasoningLevel(level: 'off', apiValue: ''),
        AiReasoningLevel(level: 'high', apiValue: 'reasoning_effort=high'),
      ],
      inputTypes: <String>{'image'},
    );
    final AiProviderConfig restored = AiProviderConfig.fromJson(
      config.toJson(),
    );
    expect(restored.contextBudget, 200000);
    expect(restored.maxTokens, 65536);
    expect(restored.effectiveMaxTokens, 50000);
    expect(restored.reasoningEnabled, isFalse);
    expect(restored.reasoningLevels, hasLength(2));
    expect(restored.reasoningLevels.last.level, 'high');
    expect(restored.reasoningLevels.last.apiValue, 'reasoning_effort=high');
    expect(restored.inputTypes, <String>{'image'});

    final AiProviderConfig legacy = AiProviderConfig.fromJson(<String, dynamic>{
      'providerId': 'custom',
      'protocol': 'chat-completions',
      'baseUrl': 'https://example.test/v1',
      'model': 'test-model',
    });
    expect(legacy.contextBudget, 1000000);
    expect(legacy.maxTokens, 131072);
    expect(legacy.reasoningEnabled, isTrue);
    expect(legacy.inputTypes, <String>{'text', 'image'});
    expect(legacy.reasoningLevels, hasLength(6));

    final AiProviderConfig malformed = AiProviderConfig.fromJson(
      <String, dynamic>{
        'providerId': 'custom',
        'protocol': 'chat-completions',
        'baseUrl': 'https://example.test/v1',
        'model': 'test-model',
        'reasoningLevels': <Object?>[
          'bad',
          <String, dynamic>{'level': 'unknown', 'apiValue': 1},
        ],
      },
    );
    expect(malformed.reasoningLevels, hasLength(1));
    expect(malformed.reasoningLevels.first.level, 'unknown');
    expect(malformed.reasoningLevels.first.apiValue, isEmpty);
  });

  testWidgets('模型设置：上下文窗口、输入类型与推理档位表按参考布局展示', (WidgetTester tester) async {
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
      ),
    );

    expect(find.text('模型供应商'), findsOneWidget);
    expect(find.text('上下文窗口'), findsOneWidget);
    expect(find.text('最大输出 token 数'), findsOneWidget);
    expect(_fieldText(tester, 'provider-context-budget'), '1M');
    expect(_fieldText(tester, 'provider-max-output'), '128K');

    expect(find.text('输入类型'), findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('provider-input-text')),
              matching: find.byType(Checkbox),
            ),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<Checkbox>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('provider-input-image')),
              matching: find.byType(Checkbox),
            ),
          )
          .value,
      isTrue,
    );

    expect(find.text('推理等级'), findsOneWidget);
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey<String>('provider-reasoning-enabled')),
          )
          .value,
      isTrue,
    );
    expect(find.byType(Autocomplete<String>), findsNWidgets(6));
    const List<String> expectedValues = <String>[
      '',
      'low',
      'medium',
      'high',
      'xhigh',
      'max',
    ];
    for (int index = 0; index < expectedValues.length; index++) {
      final TextField field = tester.widget<TextField>(
        find.byKey(ValueKey<String>('provider-reasoning-value-$index')),
      );
      expect(field.controller?.text, expectedValues[index]);
      expect(field.enabled, index != 0, reason: 'off 档的 API 参数值输入框禁用');
    }
    final TextField offField = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('provider-reasoning-value-0')),
    );
    expect(offField.enabled, isFalse);
    expect(offField.decoration?.hintText, '关闭思考');
    expect(find.text('添加档位'), findsOneWidget);
    expect(find.text('更多参数'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('provider-turns')),
      findsNothing,
      reason: '更多参数默认折叠',
    );

    await _tapKey(tester, 'provider-reasoning-enabled');
    expect(find.byType(Autocomplete<String>), findsNothing);
    expect(find.text('添加档位'), findsNothing);
    await _tapKey(tester, 'provider-reasoning-enabled');
    expect(find.byType(Autocomplete<String>), findsNWidgets(6));

    expect(tester.takeException(), isNull);
    expect(result.value, isNull);
  });

  testWidgets('模型设置：保存写回上下文窗口、输入类型与默认档位表', (WidgetTester tester) async {
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
      ),
    );

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(result.value, isNotNull);
    final AiProviderConfig saved = result.value!.config;
    expect(saved.contextBudget, 1000000);
    expect(saved.maxTokens, 131072);
    expect(saved.effectiveMaxTokens, 131072);
    expect(saved.reasoningEnabled, isTrue);
    expect(saved.inputTypes, <String>{'text', 'image'});
    expect(saved.reasoningLevels, hasLength(6));
    expect(
      saved.reasoningLevels
          .map((AiReasoningLevel level) => level.level)
          .toList(),
      <String>['off', 'low', 'medium', 'high', 'xhigh', 'max'],
    );
    expect(
      saved.reasoningLevels
          .map((AiReasoningLevel level) => level.apiValue)
          .toList(),
      <String>['', 'low', 'medium', 'high', 'xhigh', 'max'],
    );
    expect(result.value!.instructions, isEmpty);
  });

  testWidgets('模型设置：单位解析、增删档位与非法输入提示', (WidgetTester tester) async {
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
      ),
    );

    await _typeKey(tester, 'provider-context-budget', '200000');
    await _typeKey(tester, 'provider-max-output', '64K');
    expect(_fieldText(tester, 'provider-context-budget'), '200000');

    await _tapKey(tester, 'provider-add-reasoning-level');
    expect(find.byType(Autocomplete<String>), findsNWidgets(7));
    expect(_fieldText(tester, 'provider-reasoning-value-6'), 'low');

    await _tapKey(tester, 'provider-delete-reasoning-6');
    expect(find.byType(Autocomplete<String>), findsNWidgets(6));

    await _typeKey(tester, 'provider-context-budget', 'abc');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('上下文窗口须为 Token 数量'), findsOneWidget);
    expect(result.value, isNull);

    await _typeKey(tester, 'provider-context-budget', '1M');
    await _typeKey(tester, 'provider-max-output', '128K');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(result.value, isNotNull);
    expect(result.value!.config.contextBudget, 1000000);
    expect(result.value!.config.maxTokens, 131072);
  });

  testWidgets('模型设置：ChatGPT 登录档案的密钥框只读，保存不改写登录令牌', (WidgetTester tester) async {
    const AiProviderConfig chatgpt = AiProviderConfig(
      providerId: 'chatgpt',
      protocol: AiProtocol.responses,
      baseUrl: 'https://chatgpt.com/backend-api/codex',
      model: 'gpt-5-codex',
      apiKey: 'login-token',
    );
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: _service(),
      config: chatgpt,
    );

    final Finder keyFinder = find.byKey(
      const ValueKey<String>('provider-api-key'),
    );
    expect(tester.widget<TextField>(keyFinder).readOnly, isTrue);
    expect(find.text('由登录管理，登录后自动写入'), findsOneWidget);

    // 密钥框不可编辑：保存时沿用档案里已登录的令牌，不会被表单内容改写成空。
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(result.value, isNotNull);
    expect(result.value!.config.providerId, 'chatgpt');
    expect(result.value!.config.apiKey, 'login-token');
  });

  testWidgets('模型设置：切到自定义供应商后密钥框恢复可编辑', (WidgetTester tester) async {
    await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'chatgpt',
        protocol: AiProtocol.responses,
        baseUrl: 'https://chatgpt.com/backend-api/codex',
        model: 'gpt-5-codex',
        apiKey: 'login-token',
      ),
    );

    final Finder keyFinder = find.byKey(
      const ValueKey<String>('provider-api-key'),
    );
    expect(tester.widget<TextField>(keyFinder).readOnly, isTrue);

    await _tapKey(tester, 'provider-preset');
    await tester.tap(find.text('自定义').last);
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(keyFinder).readOnly, isFalse);
    expect(find.text('由登录管理，登录后自动写入'), findsNothing);
  });

  testWidgets('模型设置：密钥框默认密文，右侧按钮可切换显示与隐藏', (WidgetTester tester) async {
    await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
        apiKey: 'sk-secret',
      ),
    );

    final Finder keyFinder = find.byKey(
      const ValueKey<String>('provider-api-key'),
    );
    expect(tester.widget<TextField>(keyFinder).obscureText, isTrue);

    await tester.tap(
      find.byKey(const ValueKey<String>('provider-api-key-visibility')),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(keyFinder).obscureText, isFalse);

    await tester.tap(
      find.byKey(const ValueKey<String>('provider-api-key-visibility')),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(keyFinder).obscureText, isTrue);
  });

  testWidgets('模型设置：档位切换与更多参数保留运行轮次', (WidgetTester tester) async {
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
        reasoningEffort: 'high',
      ),
    );

    await _typeKey(tester, 'provider-reasoning-level-field-0', 'high');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey<String>('provider-reasoning-value-0')),
          )
          .enabled,
      isTrue,
      reason: '档位切到 high 后 API 参数值输入框可用',
    );

    await _tapKey(tester, 'provider-advanced');
    expect(
      find.byKey(const ValueKey<String>('provider-turns')),
      findsOneWidget,
    );
    expect(find.text('Temperature'), findsNothing);
    expect(find.text('思考强度'), findsNothing);

    await _typeKey(tester, 'provider-turns', '256');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(result.value, isNotNull);
    expect(result.value!.config.maxTurns, 256);
    expect(
      result.value!.config.reasoningEffort,
      'high',
      reason: '思考档位由输入区选择，设置保存不回退',
    );
    expect(result.value!.config.reasoningLevels.first.level, 'high');
  });

  testWidgets('模型设置：档位可手动填写自定义名称并保存', (WidgetTester tester) async {
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: _service(),
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
      ),
    );

    // 把首行 off 直接改写为自定义档位名，验证下拉可自由输入。
    await _typeKey(tester, 'provider-reasoning-level-field-0', 'reasoning_x');
    await tester.pumpAndSettle();
    expect(
      _fieldText(tester, 'provider-reasoning-level-field-0'),
      'reasoning_x',
    );

    await _typeKey(tester, 'provider-reasoning-value-0', 'reasoning_x');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(result.value, isNotNull);
    expect(result.value!.config.reasoningLevels.first.level, 'reasoning_x');
    expect(result.value!.config.reasoningLevels.first.apiValue, 'reasoning_x');
  });

  testWidgets('模型设置：测试连接使用当前表单配置并显示结果', (WidgetTester tester) async {
    final AssistantService service = _service();
    final List<AiProviderConfig> tested = <AiProviderConfig>[];
    service.gatewayFactory = (AiProviderConfig config) {
      tested.add(config);
      return _ReplyGateway('连接正常');
    };
    await _openProviderDialog(
      tester,
      service: service,
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
        apiKey: 'sk-test',
      ),
    );

    await _tapKey(tester, 'provider-test-connection');
    await tester.pumpAndSettle();

    expect(find.textContaining('连接成功'), findsOneWidget);
    expect(find.textContaining('连接正常'), findsOneWidget);
    expect(tested, hasLength(1));
    expect(tested.single.baseUrl, 'https://example.test/v1');
    expect(tested.single.model, 'test-model');
    expect(tested.single.apiKey, 'sk-test');
  });

  testWidgets('模型设置：获取模型列表并用选中项回填模型字段', (WidgetTester tester) async {
    final AssistantService service = _service();
    final List<AiProviderConfig> listed = <AiProviderConfig>[];
    service.modelCatalog = (AiProviderConfig config) async {
      listed.add(config);
      return const <String>['gpt-5', 'gpt-5-mini', 'gpt-5-nano'];
    };
    final _ProviderDialogResult result = await _openProviderDialog(
      tester,
      service: service,
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
        apiKey: 'sk-test',
      ),
    );

    await _tapKey(tester, 'provider-fetch-models');
    expect(find.text('选择模型'), findsOneWidget);
    expect(listed, hasLength(1));
    expect(listed.single.baseUrl, 'https://example.test/v1');
    expect(listed.single.apiKey, 'sk-test');

    await _tapKey(tester, 'provider-model-option-gpt-5-mini');
    expect(_fieldText(tester, 'provider-model'), 'gpt-5-mini');

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(result.value?.config.model, 'gpt-5-mini');
  });

  testWidgets('模型设置：获取模型列表失败时显示原因且不改动模型字段', (WidgetTester tester) async {
    final AssistantService service = _service();
    service.modelCatalog = (AiProviderConfig config) async {
      throw const AssistantChatException('认证失败（HTTP 401），请检查 API Key。');
    };
    await _openProviderDialog(
      tester,
      service: service,
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
        apiKey: 'sk-bad',
      ),
    );

    await _tapKey(tester, 'provider-fetch-models');
    expect(find.textContaining('认证失败'), findsOneWidget);
    expect(find.text('选择模型'), findsNothing);
    expect(_fieldText(tester, 'provider-model'), 'test-model');
  });

  testWidgets('模型选择对话框：搜索过滤与当前模型标记', (WidgetTester tester) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => FilledButton(
              onPressed: () async {
                picked = await showDialog<String>(
                  context: context,
                  builder: (BuildContext context) =>
                      const AssistantModelPickerDialog(
                        models: <String>[
                          'gpt-5',
                          'gpt-5-mini',
                          'claude-sonnet-4-5',
                        ],
                        current: 'gpt-5-mini',
                      ),
                );
              },
              child: const Text('打开选择'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开选择'));
    await tester.pumpAndSettle();

    expect(find.text('共 3 个模型。'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model-search')),
      'claude',
    );
    await tester.pumpAndSettle();
    expect(find.text('gpt-5'), findsNothing);
    expect(find.text('claude-sonnet-4-5'), findsOneWidget);

    await _tapKey(tester, 'provider-model-option-claude-sonnet-4-5');
    expect(picked, 'claude-sonnet-4-5');
  });
}

/// 模型设置对话框的返回值容器：对话框关闭后由 [showDialog] 写入。
class _ProviderDialogResult {
  ({AiProviderConfig config, String instructions})? value;
}

Future<_ProviderDialogResult> _openProviderDialog(
  WidgetTester tester, {
  required AssistantService service,
  required AiProviderConfig config,
}) async {
  final _ProviderDialogResult result = _ProviderDialogResult();
  await tester.pumpWidget(
    MaterialApp(
      theme: NotemarkTheme.dark(),
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => FilledButton(
            onPressed: () async {
              result.value =
                  await showDialog<
                    ({AiProviderConfig config, String instructions})
                  >(
                    context: context,
                    builder: (BuildContext context) =>
                        AssistantProviderSettingsDialog(
                          config: config,
                          instructions: '',
                          service: service,
                        ),
                  );
            },
            child: const Text('打开模型设置'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开模型设置'));
  await tester.pumpAndSettle();
  return result;
}

String? _fieldText(WidgetTester tester, String key) => tester
    .widget<TextField>(find.byKey(ValueKey<String>(key)))
    .controller
    ?.text;

Future<void> _tapKey(WidgetTester tester, String key) async {
  final Finder finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _typeKey(WidgetTester tester, String key, String text) async {
  final Finder finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.enterText(finder, text);
  await tester.pump();
}
