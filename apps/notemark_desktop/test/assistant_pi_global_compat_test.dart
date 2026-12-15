import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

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

void main() {
  late Directory root;
  late Directory aiRoot;
  late Directory piAgentDir;

  setUp(() {
    root = Directory.systemTemp.createTempSync('pi-global-merge_');
    aiRoot = Directory.systemTemp.createTempSync('pi-global-merge_ai_');
    piAgentDir = Directory.systemTemp.createTempSync('pi-global-merge_pi_');
  });

  tearDown(() {
    for (final Directory directory in <Directory>[root, aiRoot, piAgentDir]) {
      try {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上句柄释放偶有滞后。
      }
    }
  });

  AssistantService buildService(_MemorySecureStorage storage) => AssistantService(
    paths: NotemarkV2PathsImpl(root.path),
    aiPaths: NotemarkAiPathsImpl(aiRoot.path),
    secureStorage: storage,
    piGlobalAgentDir: piAgentDir.path,
  );

  void writePiMcpJson(Map<String, dynamic> servers) {
    File('${piAgentDir.path}${Platform.pathSeparator}mcp.json')
        .writeAsStringSync(
          jsonEncode(<String, dynamic>{'mcpServers': servers}),
        );
  }

  AiProviderConfig configWith({required bool piGlobal}) =>
      AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'http://localhost',
        model: 'm',
        piGlobalCompatEnabled: piGlobal,
      );

  const AssistantMcpServer own = AssistantMcpServer(
    id: 'own-stdio',
    name: '自有服务',
    transport: AssistantMcpTransportKind.stdio,
    command: 'node',
    fullAccess: true,
  );

  test('兼容开关关闭时不读 Pi 全局 mcp.json', () async {
    writePiMcpJson(<String, dynamic>{
      'global-one': <String, dynamic>{'command': 'x'},
    });
    final _MemorySecureStorage storage = _MemorySecureStorage();
    final AssistantService service = buildService(storage);
    addTearDown(service.dispose);

    final List<AssistantMcpServer> servers = await service
        .loadPiGlobalMcpServers(enabled: false);
    expect(servers, isEmpty);
  });

  test('兼容开关打开时读出 Pi 全局服务并标记来源', () async {
    writePiMcpJson(<String, dynamic>{
      'global-one': <String, dynamic>{
        'command': 'node',
        'args': <String>['server.js'],
      },
      'global-http': <String, dynamic>{'url': 'https://mcp.example.test/mcp'},
    });
    final AssistantService service = buildService(_MemorySecureStorage());
    addTearDown(service.dispose);

    final List<AssistantMcpServer> servers = await service
        .loadPiGlobalMcpServers();
    expect(servers.map((AssistantMcpServer s) => s.id), <String>[
      'global-http',
      'global-one',
    ]);
    expect(
      servers.every(
        (AssistantMcpServer s) => s.origin == AssistantMcpServerOrigin.piGlobal,
      ),
      isTrue,
    );
    expect(
      servers.firstWhere((AssistantMcpServer s) => s.id == 'global-one').transport,
      AssistantMcpTransportKind.stdio,
    );
    expect(
      servers
          .firstWhere((AssistantMcpServer s) => s.id == 'global-http')
          .transport,
      AssistantMcpTransportKind.http,
    );
  });

  test('没有连接目标的条目被丢弃', () async {
    writePiMcpJson(<String, dynamic>{
      'empty': <String, dynamic>{'description': '只有说明'},
      'ok': <String, dynamic>{'command': 'node'},
    });
    final AssistantService service = buildService(_MemorySecureStorage());
    addTearDown(service.dispose);

    final List<AssistantMcpServer> servers = await service
        .loadPiGlobalMcpServers();
    expect(servers.map((AssistantMcpServer s) => s.id), <String>['ok']);
  });

  test('mcp.json 缺失或损坏时返回空清单，不影响自建条目', () async {
    File(
      '${piAgentDir.path}${Platform.pathSeparator}mcp.json',
    ).writeAsStringSync('{坏掉的 json');
    final _MemorySecureStorage storage = _MemorySecureStorage();
    final AssistantService service = buildService(storage);
    addTearDown(service.dispose);

    expect(await service.loadPiGlobalMcpServers(), isEmpty);
    await service.saveMcpServers(<AssistantMcpServer>[own]);
    final List<AssistantMcpServer> merged = await service
        .loadMcpServersWithPiGlobal(config: configWith(piGlobal: true));
    expect(merged.map((AssistantMcpServer s) => s.id), <String>['own-stdio']);
  });

  test('同名时保留自建条目并报告被覆盖的 Pi 全局名', () async {
    writePiMcpJson(<String, dynamic>{
      'own-stdio': <String, dynamic>{
        'command': 'python',
        'description': 'Pi 全局里同名的服务',
      },
      'global-only': <String, dynamic>{'command': 'node'},
    });
    final _MemorySecureStorage storage = _MemorySecureStorage();
    final AssistantService service = buildService(storage);
    addTearDown(service.dispose);
    await service.saveMcpServers(<AssistantMcpServer>[own]);

    final AiProviderConfig config = configWith(piGlobal: true);
    final List<AssistantMcpServer> merged = await service
        .loadMcpServersWithPiGlobal(config: config);
    expect(merged.map((AssistantMcpServer s) => s.id), <String>[
      'own-stdio',
      'global-only',
    ]);
    expect(
      merged.first.command,
      'node',
      reason: '同名冲突必须保留自建条目的连接信息',
    );
    expect(merged.first.origin, AssistantMcpServerOrigin.app);

    final Set<String> overridden = await service.overriddenPiGlobalServerIds(
      config: config,
    );
    expect(overridden, <String>{'own-stdio'});
  });

  test('保存 MCP 只写自建条目，不把 Pi 全局条目落库', () async {
    writePiMcpJson(<String, dynamic>{
      'global-one': <String, dynamic>{'command': 'node'},
    });
    final _MemorySecureStorage storage = _MemorySecureStorage();
    final AssistantService service = buildService(storage);
    addTearDown(service.dispose);

    final List<AssistantMcpServer> merged = await service
        .loadMcpServersWithPiGlobal(config: configWith(piGlobal: true));
    // 模拟设置页把合并后的清单原样保存回去。
    await service.saveMcpServers(<AssistantMcpServer>[
      for (final AssistantMcpServer server in merged)
        if (server.origin == AssistantMcpServerOrigin.app) server,
    ]);
    final List<AssistantMcpServer> stored = await service.loadMcpServers();
    expect(stored, isEmpty);

    // Pi 里删掉之后，下一次读取就不再有它。
    File('${piAgentDir.path}${Platform.pathSeparator}mcp.json')
        .writeAsStringSync(jsonEncode(<String, dynamic>{'mcpServers': {}}));
    expect(
      await service.loadPiGlobalMcpServers(),
      isEmpty,
    );
  });

  test('Pi 全局技能根只在开关打开且目录存在时参与', () async {
    final _MemorySecureStorage storage = _MemorySecureStorage();
    final AssistantService service = buildService(storage);
    addTearDown(service.dispose);

    expect(service.piGlobalSkillRoots, isEmpty, reason: '目录还不存在');

    final Directory skills = Directory(
      '${piAgentDir.path}${Platform.pathSeparator}skills',
    )..createSync(recursive: true);
    expect(service.piGlobalSkillRoots, <String>[skills.path]);
  });

  test('Pi 全局规则路径：存在时用实际文件，不存在时给默认写入位置', () async {
    final AssistantService service = buildService(_MemorySecureStorage());
    addTearDown(service.dispose);

    final String expected = File(
      '${piAgentDir.path}${Platform.pathSeparator}AGENTS.md',
    ).path;
    expect(
      service.piGlobalRulesPath,
      expected,
      reason: '文件还不存在时给出保存时的目标路径',
    );

    final File rules = File(expected)..writeAsStringSync('# 全局规则');
    expect(service.piGlobalRulesPath, rules.path);
  });

  test('Pi 全局规则路径优先采用 AGENTS.override.md', () async {
    final AssistantService service = buildService(_MemorySecureStorage());
    addTearDown(service.dispose);

    final File plain = File(
      '${piAgentDir.path}${Platform.pathSeparator}AGENTS.md',
    )..writeAsStringSync('# 普通规则');
    final File override = File(
      '${piAgentDir.path}${Platform.pathSeparator}AGENTS.override.md',
    )..writeAsStringSync('# 覆盖规则');
    expect(service.piGlobalRulesPath, override.path);

    override.deleteSync();
    expect(service.piGlobalRulesPath, plain.path);
  });

  test('Pi 全局目录里只写 CLAUDE.md 时也能读到', () async {
    final AssistantService service = buildService(_MemorySecureStorage());
    addTearDown(service.dispose);

    final File claude = File(
      '${piAgentDir.path}${Platform.pathSeparator}CLAUDE.md',
    )..writeAsStringSync('CLAUDE 全局规则');
    expect(service.piGlobalRulesPath, claude.path);
    expect(await service.loadInstructions(), 'CLAUDE 全局规则');
  });

  test('未授权的扩展不下发，越界路径被拒绝', () async {
    final Directory extensions = Directory(
      '${piAgentDir.path}${Platform.pathSeparator}extensions',
    )..createSync(recursive: true);
    final File inside = File(
      '${extensions.path}${Platform.pathSeparator}cbmem.ts',
    )..writeAsStringSync('export default () => {};');
    final File outside = File(
      '${root.path}${Platform.pathSeparator}outside.ts',
    )..writeAsStringSync('export default () => {};');

    final AssistantService service = buildService(_MemorySecureStorage());
    addTearDown(service.dispose);

    expect(
      await service.enabledPiGlobalExtensionFiles(configWith(piGlobal: false)),
      isEmpty,
      reason: '兼容开关关闭时即使授权也不加载',
    );
    expect(
      await service.enabledPiGlobalExtensionFiles(
        const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'http://localhost',
          model: 'm',
          piGlobalCompatEnabled: true,
          enabledPiGlobalExtensionPaths: <String>{},
        ),
      ),
      isEmpty,
    );

    final List<String> enabled = await service.enabledPiGlobalExtensionFiles(
      AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'http://localhost',
        model: 'm',
        piGlobalCompatEnabled: true,
        enabledPiGlobalExtensionPaths: <String>{inside.path, outside.path},
      ),
    );
    expect(
      enabled,
      <String>[inside.path],
      reason: '只有确实位于 Pi 全局 extensions 目录内的授权路径生效',
    );
  });
}
