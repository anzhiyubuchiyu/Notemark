import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:path/path.dart' as p;

const ValueKey<String> _captureKey = ValueKey<String>('agent-conversation-ui');
const ValueKey<String> _messageListKey = ValueKey<String>(
  'assistant-message-list',
);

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

/// 生成 AGENT 对话界面的视觉证据：分析块展开 / 折叠与空闲时的回到最新按钮。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory workspace;

  setUpAll(() async {
    workspace = _findWorkspace();
    final FontLoader body = FontLoader(NotemarkTheme.bodyFont)
      ..addFont(
        rootBundle.load(
          'packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
        ),
      )
      ..addFont(
        rootBundle.load(
          'packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
        ),
      );
    await body.load();
    final File mono = File('C:/Windows/Fonts/CascadiaMono.ttf');
    if (mono.existsSync()) {
      await (FontLoader(NotemarkTheme.monoFont)..addFont(
            mono.readAsBytes().then(
              (List<int> bytes) =>
                  ByteData.sublistView(Uint8List.fromList(bytes)),
            ),
          ))
          .load();
    }
  });

  testWidgets('抓取分析块与回到最新按钮', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_agent_visual_',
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
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    final AssistantConversation conversation = (await tester.runAsync(
      () => service.createConversation(
        space.id,
        id: 'conversation-visual',
        nowMs: 1,
        title: '梳理项目结构',
      ),
    ))!;
    // 真实一些的时间戳，截图里的元信息才不会显示成 1970 年。
    final int baseMs = 1763000000000;
    await tester.runAsync(() async {
      await service.append(
        space.id,
        conversation.id,
        AssistantMessage(
          role: AssistantRole.user,
          content: '帮我梳理这个项目的结构，并指出下一步可以改的地方。',
          createdMs: baseMs,
        ),
        nowMs: baseMs,
      );
      await service.append(
        space.id,
        conversation.id,
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '',
          reasoning: '先确认仓库里有哪些资料，再读取项目说明与最近的提交记录，最后核对界面清单的现状。',
          model: 'deepseek-v4.1-flash',
          createdMs: baseMs + 1000,
          toolCalls: <AssistantToolCall>[
            AssistantToolCall(
              id: 'call-read',
              name: 'read_file',
              argumentsJson: '{"path":"README.md"}',
            ),
            AssistantToolCall(
              id: 'call-search',
              name: 'search_library',
              argumentsJson: '{"query":"界面功能清单"}',
            ),
            AssistantToolCall(
              id: 'call-terminal',
              name: 'run_terminal',
              argumentsJson: '{"command":"flutter analyze"}',
            ),
          ],
        ),
        nowMs: baseMs + 1000,
      );
      await service.append(
        space.id,
        conversation.id,
        AssistantMessage(
          role: AssistantRole.tool,
          content:
              'README.md 说明：桌面端由 apps/notemark_desktop 与 packages 下的本地包组成。',
          toolCallId: 'call-read',
          toolName: 'read_file',
          createdMs: baseMs + 2000,
        ),
        nowMs: baseMs + 2000,
      );
      await service.append(
        space.id,
        conversation.id,
        AssistantMessage(
          role: AssistantRole.tool,
          content: '命中 3 条记录：界面功能清单、功能模块文档、能力层清单。',
          toolCallId: 'call-search',
          toolName: 'search_library',
          createdMs: baseMs + 3000,
        ),
        nowMs: baseMs + 3000,
      );
      await service.append(
        space.id,
        conversation.id,
        AssistantMessage(
          role: AssistantRole.tool,
          content: 'flutter analyze：No issues found!',
          toolCallId: 'call-terminal',
          toolName: 'run_terminal',
          createdMs: baseMs + 4000,
        ),
        nowMs: baseMs + 4000,
      );
      await service.append(
        space.id,
        conversation.id,
        AssistantMessage(
          role: AssistantRole.assistant,
          content:
              '# 项目结构梳理\n\n仓库分成桌面应用与本地包两部分：\n\n- `apps/notemark_desktop`：Flutter 桌面应用，按功能域拆分页面。\n- `packages/*`：可复用的本地包，覆盖数据、设计系统与富文本。\n- `wiki/`：当前界面与模块的状态说明。\n\n下一步可以先统一对话消息的渲染路径，再收敛工具与思考的展示层级。',
          model: 'deepseek-v4.1-flash',
          createdMs: baseMs + 5000,
        ),
        nowMs: baseMs + 5000,
      );
      // 追加几轮普通对话，让消息区可以滚动，方便抓取回到最新按钮。
      for (int index = 0; index < 6; index++) {
        final int userMs = baseMs + 10000 + index * 2000;
        await service.append(
          space.id,
          conversation.id,
          AssistantMessage(
            role: AssistantRole.user,
            content: '第 ${index + 1} 个追问：继续展开上面的第 ${index + 1} 点。',
            createdMs: userMs,
          ),
          nowMs: userMs,
        );
        await service.append(
          space.id,
          conversation.id,
          AssistantMessage(
            role: AssistantRole.assistant,
            content: '继续说明第 ${index + 1} 点：把页面状态、渲染组件与数据来源分开处理，界面只保留展示与交互。',
            model: 'deepseek-v4.1-flash',
            createdMs: userMs + 1000,
          ),
          nowMs: userMs + 1000,
        );
      }
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: RepaintBoundary(
            key: _captureKey,
            child: Scaffold(
              body: AssistantPage(
                conversationId: conversation.id,
                showConversationList: false,
              ),
            ),
          ),
        ),
      ),
    );
    for (int round = 0; round < 120; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.byKey(_messageListKey).evaluate().isNotEmpty) break;
    }
    for (int frame = 0; frame < 6; frame++) {
      await tester.pump();
    }

    final ScrollController controller = tester
        .widget<CustomScrollView>(find.byKey(_messageListKey))
        .controller!;
    // 回到顶部查看第一个分析块。
    controller.jumpTo(0);
    await tester.pump();

    // 历史分析块折叠头按块内动作概括：思考 + read_file/search_library/run_terminal 全是未映射工具。
    final Finder analysisHeader = find.text('已调用工具');
    expect(analysisHeader, findsOneWidget);
    await tester.tap(analysisHeader);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.textContaining('思考 · '), findsOneWidget, reason: '展开后显示紧凑步骤行');
    // 块内四步按发生顺序各一行：一个思考 + 三个工具。
    expect(find.textContaining('思考 · 先确认仓库里'), findsOneWidget);
    expect(find.textContaining('read_file · README.md'), findsOneWidget);
    expect(find.textContaining('search_library · '), findsOneWidget);
    expect(find.textContaining('run_terminal · '), findsOneWidget);
    await _capture(tester, workspace, 'analysis-expanded.png');

    await tester.tap(analysisHeader);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await _capture(tester, workspace, 'analysis-collapsed.png');

    // 空闲时向上翻阅：回到最新按钮常驻。
    controller.jumpTo(controller.position.maxScrollExtent * 0.45);
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('回到最新'), findsOneWidget);
    await _capture(tester, workspace, 'scroll-to-bottom-idle.png');
    expect(tester.takeException(), isNull);
  });
}

Future<void> _capture(
  WidgetTester tester,
  Directory workspace,
  String filename,
) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_captureKey));
  final ui.Image image = (await tester.runAsync(
    () => boundary.toImage(pixelRatio: 1),
  ))!;
  try {
    final ByteData? bytes = await tester.runAsync<ByteData?>(
      () => image.toByteData(format: ui.ImageByteFormat.png),
    );
    if (bytes == null) throw StateError('无法编码 PNG：$filename');
    final File output = File(
      p.join(workspace.path, 'dshtmp', 'agent-conversation-ui', filename),
    );
    await tester.runAsync(() async {
      await output.parent.create(recursive: true);
      await output.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        flush: true,
      );
    });
    expect(output.existsSync(), isTrue, reason: '截图已写入 ${output.path}');
  } finally {
    image.dispose();
  }
}

Directory _findWorkspace() {
  Directory directory = Directory.current;
  for (int index = 0; index < 7; index++) {
    if (File(
      p.join(directory.path, 'apps', 'notemark_desktop', 'pubspec.yaml'),
    ).existsSync()) {
      return directory;
    }
    directory = directory.parent;
  }
  throw StateError('找不到工作区根（apps/notemark_desktop/pubspec.yaml）');
}
