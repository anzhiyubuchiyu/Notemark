import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pi-global-catalog-');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> write(String relative, String content) async {
    final File file = File('${root.path}${Platform.pathSeparator}$relative');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  group('PiGlobalCatalogReader', () {
    test('目录不存在时返回空清单且不报错', () async {
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader()
          .read('${root.path}${Platform.pathSeparator}missing');
      expect(catalog.isEmpty, isTrue);
      expect(catalog.warnings, isEmpty);
    });

    test('空路径直接返回空清单', () async {
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader()
          .read('   ');
      expect(catalog.agentDirectory, isEmpty);
      expect(catalog.isEmpty, isTrue);
    });

    test('读取技能的 name 与 description', () async {
      await write('skills/demo/SKILL.md', '''
---
name: demo-skill
description: "用于演示的技能"
---

正文
''');
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      final List<PiGlobalEntry> skills = catalog.ofKind(
        PiGlobalResourceKind.skill,
      );
      expect(skills, hasLength(1));
      expect(skills.single.name, 'demo-skill');
      expect(skills.single.description, '用于演示的技能');
    });

    test('缺少 front matter 时用目录名兜底', () async {
      await write('skills/plain/SKILL.md', '没有 front matter 的技能正文');
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      expect(catalog.ofKind(PiGlobalResourceKind.skill).single.name, 'plain');
    });

    test('同名技能只保留一份', () async {
      await write('skills/a/SKILL.md', '---\nname: same\n---\n');
      await write('skills/b/SKILL.md', '---\nname: same\n---\n');
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      expect(catalog.ofKind(PiGlobalResourceKind.skill), hasLength(1));
    });

    test('只列出扩展文件，不加载执行', () async {
      await write('extensions/alpha.ts', 'throw new Error("不应被执行");');
      await write('extensions/beta.mjs', 'throw new Error("不应被执行");');
      await write('extensions/notes.txt', '忽略非脚本文件');
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      final List<PiGlobalEntry> extensions = catalog.ofKind(
        PiGlobalResourceKind.extension,
      );
      expect(extensions.map((PiGlobalEntry e) => e.name), <String>[
        'alpha',
        'beta',
      ]);
    });

    test('解析 mcp.json 的服务器与连接目标', () async {
      await write(
        'mcp.json',
        jsonEncode(<String, dynamic>{
          'mcpServers': <String, dynamic>{
            'stdio-one': <String, dynamic>{
              'command': 'node',
              'args': <String>['server.js'],
              'description': '本地服务',
            },
            'http-one': <String, dynamic>{
              'url': 'https://mcp.example.test/mcp',
            },
          },
        }),
      );
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      final List<PiGlobalEntry> servers = catalog.ofKind(
        PiGlobalResourceKind.mcp,
      );
      expect(servers.map((PiGlobalEntry e) => e.name), <String>[
        'http-one',
        'stdio-one',
      ]);
      expect(
        servers.firstWhere((PiGlobalEntry e) => e.name == 'stdio-one').detail,
        'node',
      );
      expect(
        servers.firstWhere((PiGlobalEntry e) => e.name == 'stdio-one').description,
        '本地服务',
      );
    });

    test('mcp.json 不是合法 JSON 时记警告并跳过', () async {
      await write('mcp.json', '{ 不是 json');
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      expect(catalog.ofKind(PiGlobalResourceKind.mcp), isEmpty);
      expect(catalog.warnings, isNotEmpty);
    });

    test('识别根目录下的 AGENTS.md', () async {
      await write('AGENTS.md', '# 全局规则');
      final PiGlobalCatalog catalog = await const PiGlobalCatalogReader().read(
        root.path,
      );
      expect(catalog.ofKind(PiGlobalResourceKind.rules), hasLength(1));
    });
  });

  group('AssistantMcpServerOrigin', () {
    test('默认来源是本应用，且可编辑', () {
      const AssistantMcpServer server = AssistantMcpServer(
        id: 'x',
        name: 'x',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
      );
      expect(server.origin, AssistantMcpServerOrigin.app);
      expect(server.editable, isTrue);
    });

    test('Pi 全局条目不可编辑', () {
      const AssistantMcpServer server = AssistantMcpServer(
        id: 'x',
        name: 'x',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
        origin: AssistantMcpServerOrigin.piGlobal,
      );
      expect(server.editable, isFalse);
    });

    test('来源字段随 JSON 往返保留', () {
      const AssistantMcpServer server = AssistantMcpServer(
        id: 'x',
        name: 'x',
        transport: AssistantMcpTransportKind.stdio,
        command: 'node',
        origin: AssistantMcpServerOrigin.piGlobal,
      );
      final AssistantMcpServer restored = AssistantMcpServer.fromJson(
        server.toJson(),
      );
      expect(restored.origin, AssistantMcpServerOrigin.piGlobal);
    });
  });

  group('AiProviderConfig Pi 全局兼容字段', () {
    test('默认关闭且没有授权扩展', () {
      const AiProviderConfig config = AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'http://localhost',
        model: 'm',
      );
      expect(config.piGlobalCompatEnabled, isFalse);
      expect(config.enabledPiGlobalExtensionPaths, isEmpty);
    });

    test('开启与授权路径随 JSON 往返保留', () {
      const AiProviderConfig config = AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'http://localhost',
        model: 'm',
        piGlobalCompatEnabled: true,
        enabledPiGlobalExtensionPaths: <String>{'C:/pi/agent/extensions/a.ts'},
      );
      final AiProviderConfig restored = AiProviderConfig.fromJson(
        config.toJson(),
      );
      expect(restored.piGlobalCompatEnabled, isTrue);
      expect(restored.enabledPiGlobalExtensionPaths, <String>{
        'C:/pi/agent/extensions/a.ts',
      });
    });
  });

  group('AssistantPiRuntimeOptions 扩展文件', () {
    test('扩展清单随载荷下发', () {
      const AssistantPiRuntimeOptions options = AssistantPiRuntimeOptions(
        extensionFiles: <String>['C:/pi/agent/extensions/a.ts'],
      );
      expect(options.toPayload()['extensionFiles'], <String>[
        'C:/pi/agent/extensions/a.ts',
      ]);
    });

    test('空清单不下发该字段', () {
      const AssistantPiRuntimeOptions options = AssistantPiRuntimeOptions();
      expect(options.toPayload().containsKey('extensionFiles'), isFalse);
    });

    test('扩展清单参与相等比较', () {
      const AssistantPiRuntimeOptions a = AssistantPiRuntimeOptions(
        extensionFiles: <String>['a.ts'],
      );
      const AssistantPiRuntimeOptions b = AssistantPiRuntimeOptions(
        extensionFiles: <String>['b.ts'],
      );
      expect(a == b, isFalse);
    });
  });
}
