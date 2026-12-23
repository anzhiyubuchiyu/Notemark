import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection_repository.dart';
import 'package:notemark_desktop/features/remote_files/remote_file_client.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_page.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_navigation_pane.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_providers.dart';
import 'package:notemark_desktop/features/remote_files/remote_trust_store.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_workspace.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';
import 'package:notemark_desktop/features/terminal/terminal_page.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';

class _SavedHosts extends Fake implements SshHostRepository {
  final hosts = <SshHost>[];
  @override
  Future<List<SshHost>> loadHosts() async => List.of(hosts);
  @override
  Future<String?> readPassword(String id) async => 'ssh-only';
  @override
  String knownHostsPath(String id) => 'ssh/$id.known_hosts';
}

class _Sessions extends TerminalSessionsController {
  _Sessions(this.session);
  final TerminalSession session;
  @override
  TerminalSessionsState build() =>
      TerminalSessionsState(sessions: [session], activeId: session.id);
}

const _shared = SshHost(
  id: 'saved-1',
  name: '共享主机',
  host: 'shared.invalid',
  userName: 'demo',
  port: 2222,
);

const Key _captureKey = ValueKey<String>('remote-files-capture');

/// 内存连接仓储：页面只关心读写语义，不需要真实落盘。
class _MemoryRepository implements RemoteConnectionRepository {
  _MemoryRepository({List<RemoteConnection>? initial})
    : connections = <RemoteConnection>[...?initial];

  final List<RemoteConnection> connections;
  final Map<String, String> passwords = <String, String>{};

  @override
  Future<List<RemoteConnection>> loadConnections() async =>
      List<RemoteConnection>.of(connections);

  @override
  Future<void> saveConnection(
    RemoteConnection connection, {
    String? password,
    bool clearPassword = false,
  }) async {
    final int index = connections.indexWhere(
      (RemoteConnection item) => item.id == connection.id,
    );
    if (index >= 0) {
      connections[index] = connection;
    } else {
      connections.add(connection);
    }
    if (clearPassword) {
      passwords.remove(connection.id);
    } else if (password != null && password.isNotEmpty) {
      passwords[connection.id] = password;
    }
  }

  @override
  Future<void> deleteConnection(String id) async {
    connections.removeWhere((RemoteConnection item) => item.id == id);
    passwords.remove(id);
  }

  @override
  Future<String?> readPassword(String id) async => passwords[id];

  @override
  Future<void> clearPassword(String id) async => passwords.remove(id);

  @override
  Future<String> exportConnections() async => '{"connections": []}';

  @override
  Future<int> importConnections(String raw) async => 0;
}

class _MemoryTrustStore implements RemoteTrustStore {
  final Map<String, RemoteHostTrust> trusts = <String, RemoteHostTrust>{};

  @override
  Future<RemoteHostTrust?> read(String connectionId) async =>
      trusts[connectionId];

  @override
  Future<void> write(String connectionId, RemoteHostTrust trust) async =>
      trusts[connectionId] = trust;

  @override
  Future<void> clear(String connectionId) async => trusts.remove(connectionId);
}

/// 假远端：目录内容与云端一致地按路径查询，并记录上传下载调用。
class _FakeClient implements RemoteFileClient {
  _FakeClient({Map<String, List<RemoteEntry>>? tree})
    : tree =
          tree ??
          <String, List<RemoteEntry>>{
            '/home/user': <RemoteEntry>[
              const RemoteEntry(name: 'docs', isDirectory: true),
              const RemoteEntry(
                name: 'notes.md',
                isDirectory: false,
                size: 2048,
              ),
            ],
            '/home/user/docs': <RemoteEntry>[
              const RemoteEntry(
                name: 'report.pdf',
                isDirectory: false,
                size: 4096,
              ),
            ],
          };

  final String home = '/home/user';
  final Map<String, List<RemoteEntry>> tree;

  final List<String> listed = <String>[];
  final List<String> uploaded = <String>[];
  final List<String> downloaded = <String>[];
  final List<String> created = <String>[];
  final List<String> deleted = <String>[];
  bool closed = false;

  /// 设置后 list/upload 等方法抛出这条错误，用于验证失败文案。
  RemoteFileException? failure;

  @override
  String get homePath => home;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    listed.add(path);
    if (failure != null) throw failure!;
    return tree[path] ?? const <RemoteEntry>[];
  }

  @override
  Future<String> upload(
    String localPath,
    String remotePath, {
    void Function(int bytes)? onProgress,
  }) async {
    if (failure != null) throw failure!;
    final int total = File(localPath).lengthSync();
    onProgress?.call(total);
    uploaded.add(remotePath);
    return RemotePath.nameOf(RemoteProtocol.sftp, remotePath);
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int bytes)? onProgress,
  }) async {
    if (failure != null) throw failure!;
    downloaded.add(remotePath);
    onProgress?.call(16);
    await File(localPath).writeAsString('content');
  }

  @override
  Future<String> createDirectory(String parent, String name) async {
    if (failure != null) throw failure!;
    final String target = RemotePath.join(RemoteProtocol.sftp, parent, name);
    created.add(target);
    return target;
  }

  @override
  Future<void> delete(String path, {required bool isDirectory}) async {
    if (failure != null) throw failure!;
    deleted.add(path);
  }

  @override
  Future<void> close() async => closed = true;
}

void main() {
  late _MemoryRepository repository;
  late _MemoryTrustStore trustStore;
  late _FakeClient client;
  late List<RemoteConnectRequest> requests;

  setUpAll(() async {
    // 截图需要真实字体：测试默认字体渲染不了中文与图标。
    await _loadFont('packages/notemark_design_system/NotoSansSC', <String>[
      '../../packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
      '../../packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
    ]);
    final FontLoader icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
    final String? mono = <String>[
      r'C:\Windows\Fonts\consola.ttf',
      r'C:\Windows\Fonts\CascadiaMono.ttf',
    ].where((String path) => File(path).existsSync()).firstOrNull;
    if (mono != null) {
      await _loadFont(NotemarkTheme.monoFont, <String>[mono]);
    }
  });

  late _SavedHosts ssh;
  setUp(() {
    ssh = _SavedHosts();
    repository = _MemoryRepository(
      initial: <RemoteConnection>[
        const RemoteConnection(
          id: 'saved-1',
          name: '测试服务器',
          host: '10.0.0.8',
          userName: 'root',
          updatedMs: 100,
        ),
      ],
    );
    repository.passwords['saved-1'] = 'secret';
    trustStore = _MemoryTrustStore();
    client = _FakeClient();
    requests = <RemoteConnectRequest>[];
  });

  Widget buildPage({
    RemoteFileClientFactory? factory,
    double panelWidth = 320,
  }) {
    return ProviderScope(
      overrides: [
        sshHostRepositoryProvider.overrideWithValue(ssh),
        remoteConnectionRepositoryProvider.overrideWithValue(repository),
        remoteTrustStoreProvider.overrideWithValue(trustStore),
        remoteFileClientFactoryProvider.overrideWithValue(
          factory ??
              (RemoteConnectRequest request) async {
                requests.add(request);
                return client;
              },
        ),
      ],
      child: MaterialApp(
        theme: NotemarkTheme.dark(),
        home: RepaintBoundary(
          key: _captureKey,
          child: Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  width: panelWidth,
                  child: const RemoteFilesNavigationPane(),
                ),
                const VerticalDivider(width: 1),
                const Expanded(child: RemoteFilesPage()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    RemoteFileClientFactory? factory,
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(factory: factory));
    // 页面在首帧之后读仓储，需要推进真实异步。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  final Finder savedList = find.byKey(
    const ValueKey<String>('remote-saved-connections'),
  );
  final Finder savedToggle = find.byKey(
    const ValueKey<String>('remote-saved-connections-toggle'),
  );

  /// 已保存的连接默认折叠：需要时点击标题展开。
  Future<void> expandSaved(WidgetTester tester) async {
    if (savedList.evaluate().isEmpty) {
      await tester.tap(savedToggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  /// 展开已保存的连接并点击「测试服务器」建连。
  Future<void> connectSaved(WidgetTester tester) async {
    await expandSaved(tester);
    await tester.tap(
      find.descendant(of: savedList, matching: find.text('测试服务器')),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// 点击「+」→ 选择连接类型 → 打开对应协议的连接管理对话框。
  Future<void> openNewConnectionDialog(
    WidgetTester tester, {
    String protocolLabel = 'SFTP（SSH 加密）',
  }) async {
    await tester.tap(find.byTooltip('新建连接'));
    await tester.pumpAndSettle();
    expect(find.text('选择连接类型'), findsOneWidget);
    await tester.tap(find.text(protocolLabel).last);
    await tester.pumpAndSettle();
  }

  testWidgets('已保存连接默认折叠，展开后点击即用保存的口令建连', (WidgetTester tester) async {
    await pumpPage(tester);
    // 默认折叠：标题与数量可见，连接行不在树中。
    expect(find.text('已保存的连接'), findsOneWidget);
    expect(savedList, findsNothing);
    expect(find.text('测试服务器'), findsNothing);

    await connectSaved(tester);
    expect(savedList, findsOneWidget);
    expect(find.textContaining('SFTP · root@10.0.0.8:22'), findsWidgets);

    expect(requests, hasLength(1));
    // 连接使用的是已保存口令，不需要再次输入。
    expect(requests.single.password, 'secret');
    expect(requests.single.connection.id, 'saved-1');
    // 家目录内容已渲染：目录与文件都在表里。
    expect(find.text('docs'), findsOneWidget);
    expect(find.text('notes.md'), findsOneWidget);
    // 当前连接进入左侧「我的连接」分组。
    expect(find.text('我的连接'), findsOneWidget);
    expect(
      find.textContaining('SFTP · root@10.0.0.8:22'),
      findsWidgets,
      reason: '左栏连接行与右侧工具栏各显示一次',
    );
  });

  testWidgets('点击目录进入下一级，面包屑可回上级', (WidgetTester tester) async {
    await pumpPage(tester);
    await connectSaved(tester);

    // 目录改为双击进入：单击不触发任何远端操作。
    await tester.tap(find.text('docs'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(client.listed, isNot(contains('/home/user/docs')));
    await tester.tap(find.text('docs'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(client.listed, contains('/home/user/docs'));
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('notes.md'), findsNothing);

    // 工具栏「上级目录」回到 home。
    await tester.tap(find.byTooltip('上级目录'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('notes.md'), findsOneWidget);
  });

  testWidgets('返回按钮按浏览历史回退到上一个目录', (WidgetTester tester) async {
    await pumpPage(tester);
    await connectSaved(tester);

    // 首屏没有历史：返回按钮禁用。
    final Finder back = find.byKey(const ValueKey<String>('remote-go-back'));
    expect(back, findsOneWidget);
    expect(
      tester.widget<IconButton>(back).onPressed,
      isNull,
      reason: '没有可回退的目录时按钮应禁用，而不是静默失败',
    );

    await tester.tap(find.text('docs'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('docs'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('report.pdf'), findsOneWidget);

    expect(tester.widget<IconButton>(back).onPressed, isNotNull);
    await tester.tap(back);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('notes.md'), findsOneWidget);
    // 回退到起点后按钮重新禁用，不会反复重读同一个目录。
    expect(tester.widget<IconButton>(back).onPressed, isNull);
  });

  testWidgets('新建连接：选择类型打开连接对话框，校验必填项并把口令写入仓储', (WidgetTester tester) async {
    await pumpPage(tester);

    // 「+」弹出选择连接类型菜单，选中 SFTP 后打开连接管理对话框。
    await openNewConnectionDialog(tester);
    expect(find.text('远程连接管理'), findsOneWidget);
    expect(find.text('保存并连接'), findsOneWidget);

    // 主机为空时点「保存并连接」给出校验提示，不会发起连接。
    await tester.tap(
      find.byKey(const ValueKey<String>('remote-connect-button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('主机地址不能为空。'), findsOneWidget);
    expect(requests, isEmpty);

    await tester.enterText(
      find.widgetWithText(TextField, '主机 / IP').first,
      '10.0.0.9',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('remote-password-field')),
      'secret-nine',
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('remote-connect-button')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(requests, hasLength(1));
    expect(requests.single.connection.host, '10.0.0.9');
    // 新连接落进仓储，刷新后出现在左侧已保存连接里。
    expect(
      repository.connections.any((RemoteConnection c) => c.host == '10.0.0.9'),
      isTrue,
    );
    expect(
      repository.passwords.values,
      contains('secret-nine'),
      reason: '对话框里输入的口令写入安全存储',
    );
    // 保存并连接后自动进入远端浏览。
    expect(find.text('远程连接管理'), findsNothing);
    expect(find.text('docs'), findsOneWidget);
  });

  testWidgets('连接失败时展示可读的中文原因', (WidgetTester tester) async {
    client.failure = const RemoteFileException('已取消主机指纹确认，未连接。');
    // 让建连本身失败：与真实流程里「指纹被拒」的位置一致。
    await pumpPage(
      tester,
      factory: (RemoteConnectRequest request) async {
        requests.add(request);
        throw client.failure!;
      },
    );
    await connectSaved(tester);

    expect(find.text('已取消主机指纹确认，未连接。'), findsOneWidget);
    expect(find.text('还没有连接远程主机'), findsNothing);
  });

  testWidgets('新建目录后刷新列表并按远端路径记录', (WidgetTester tester) async {
    await pumpPage(tester);
    await connectSaved(tester);

    await tester.tap(find.byTooltip('新建目录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.widgetWithText(TextField, '目录名称'), 'archive');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '创建'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(client.created, contains('/home/user/archive'));
  });

  testWidgets('删除条目需要确认，取消不发起请求', (WidgetTester tester) async {
    await pumpPage(tester);
    await connectSaved(tester);

    // 悬停文件行后操作按钮可见。
    final Finder row = find.text('notes.md');
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: tester.getCenter(row));
    await gesture.moveTo(tester.getCenter(row));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.byTooltip('删除').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('删除远端条目'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(client.deleted, isEmpty);

    await gesture.removePointer();
  });

  testWidgets('断开连接后回到空状态并关闭客户端', (WidgetTester tester) async {
    await pumpPage(tester);
    await connectSaved(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('remote-disconnect-button')),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(client.closed, isTrue);
    expect(find.text('还没有连接远程主机'), findsOneWidget);
  });

  testWidgets('SMB 选择器要求填写共享名称并隐藏口令框', (WidgetTester tester) async {
    await pumpPage(tester);
    await openNewConnectionDialog(tester, protocolLabel: 'SMB（共享文件夹）');

    // 协议跟着类型菜单走：直接是 SMB，共享名称可见、口令框隐藏。
    expect(find.text('共享名称'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('remote-password-field')),
      findsNothing,
      reason: 'SMB 走系统凭据，不在表单里收集口令',
    );

    await tester.enterText(
      find.widgetWithText(TextField, '主机 / IP').first,
      '10.0.0.5',
    );
    await tester.pump();
    // SMB 多出共享与域两行，表单变高后按钮可能落到滚动区下方。
    final Finder connectButton = find.byKey(
      const ValueKey<String>('remote-connect-button'),
    );
    await tester.ensureVisible(connectButton);
    await tester.pump();
    await tester.tap(connectButton);
    await tester.pumpAndSettle();
    expect(find.text('SMB 需要填写共享名称，例如 shared。'), findsOneWidget);
  });

  testWidgets('窄导航面板：已保存连接默认折叠，展开后连接行完整可见', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(panelWidth: AppLayout.listPanel));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 默认折叠：标题与数量可见，连接行不在树中。
    expect(find.text('已保存的连接'), findsOneWidget);
    expect(savedList, findsNothing);
    expect(find.text('测试服务器'), findsNothing);

    await expandSaved(tester);
    expect(
      find.descendant(of: savedList, matching: find.text('测试服务器')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: savedList,
        matching: find.textContaining('SFTP · root@10.0.0.8:22'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄导航面板选中连接后当前连接分组不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(panelWidth: AppLayout.listPanel));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await connectSaved(tester);

    // 当前连接进入「我的连接」分组，左侧面板仍贴住窗口下沿。
    expect(find.text('我的连接'), findsOneWidget);
    final Rect nav = tester.getRect(find.byType(RemoteFilesNavigationPane));
    expect(nav.bottom, closeTo(760, 0.5));
    // 矮窗口下侧边栏仍完整可见。
    tester.view.physicalSize = const Size(1000, 620);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.getRect(find.byType(RemoteFilesNavigationPane)).bottom,
      closeTo(620, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄导航面板选中连接后截图', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(panelWidth: AppLayout.listPanel));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await connectSaved(tester);

    expect(find.text('我的连接'), findsOneWidget);
    final RenderRepaintBoundary boundary = tester
        .renderObject<RenderRepaintBoundary>(find.byKey(_captureKey));
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1);
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final Directory output = Directory('../../dshtmp/visual-baseline/visual')
        ..createSync(recursive: true);
      File('${output.path}/remote-narrow-actions-1000x760.png')
          .writeAsBytesSync(
            data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
      image.dispose();
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('已连接浏览区截图：返回按钮与双击打开', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await connectSaved(tester);

    // 进入子目录：返回按钮从禁用变为可用。
    await tester.tap(find.text('docs'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('docs'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final Finder back = find.byKey(const ValueKey<String>('remote-go-back'));
    expect(tester.widget<IconButton>(back).onPressed, isNotNull);

    final RenderRepaintBoundary boundary = tester
        .renderObject<RenderRepaintBoundary>(find.byKey(_captureKey));
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1);
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final Directory output = Directory('../../dshtmp/visual-baseline/visual')
        ..createSync(recursive: true);
      File('${output.path}/remote-browser-1280x800.png').writeAsBytesSync(
        data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      image.dispose();
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('连接对话框在矮窗口下主操作完整可见', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await openNewConnectionDialog(tester);
    final Finder button = find.byKey(
      const ValueKey<String>('remote-connect-button'),
    );
    expect(button, findsOneWidget);
    final Rect rect = tester.getRect(button);
    expect(rect.bottom, lessThanOrEqualTo(620), reason: '主操作不该被表单挤出窗口底部');
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(find.text('远程连接管理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同 ID 的 SSH 主机与独立 SFTP 并存，派生项随主机同步', (tester) async {
    ssh.hosts.add(_shared);
    await pumpPage(tester);
    await expandSaved(tester);
    expect(find.text('测试服务器'), findsOneWidget);
    expect(find.text('共享主机'), findsOneWidget);
    expect(find.byTooltip('管理 SSH 主机'), findsOneWidget);
    expect(find.byTooltip('删除连接'), findsOneWidget);
    await tester.tap(find.text('共享主机'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final request = requests.single;
    expect(request.connection.fromSsh, isTrue);
    expect(request.password, 'ssh-only');
    expect(request.sshAccess!.knownHostsPath, 'ssh/saved-1.known_hosts');
    expect(request.askTrust, isNotNull);
    expect(request.connection.port, 2222);
    expect(repository.connections, hasLength(1));
    expect(repository.passwords['saved-1'], 'secret');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RemoteFilesPage)),
      listen: false,
    );
    ssh.hosts.clear();
    await container.read(sshHostsProvider.notifier).reload();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(remoteFilesWorkspaceProvider).session, isNull);
    expect(client.closed, isTrue);
    expect(find.text('共享主机'), findsNothing);
    expect(find.text('测试服务器'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('终端工具栏按 SSH 来源打开远程文件并保留同主机连接', (tester) async {
    ssh.hosts.add(_shared);
    final terminal = TerminalSession(
      id: 's',
      kind: TerminalKind.ssh,
      title: '测试终端',
      sshHost: _shared,
      columns: 80,
      lines: 24,
    )..status = TerminalSessionStatus.running;
    addTearDown(terminal.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sshHostRepositoryProvider.overrideWithValue(ssh),
          terminalSessionsProvider.overrideWith(() => _Sessions(terminal)),
          remoteFileClientFactoryProvider.overrideWithValue((req) async {
            requests.add(req);
            return client;
          }),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.dark(),
          home: const Scaffold(
            body: SizedBox(width: 310, child: TerminalPage()),
          ),
        ),
      ),
    );
    await tester.pump();
    final entry = find.byKey(const ValueKey<String>('terminal-remote-files'));
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(TerminalPage)),
      listen: false,
    );
    final session = container.read(remoteFilesWorkspaceProvider).session;
    expect(session?.connection.sourceKey, 'ssh:saved-1');
    await tester.tap(entry);
    await tester.pump();
    expect(container.read(remoteFilesWorkspaceProvider).session, same(session));
    expect(requests, hasLength(1));
    expect(terminal.isRunning, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('从 SSH 主机派生连接保留连接参数', (WidgetTester tester) async {
    final RemoteConnection derived = connectionFromSshHost(
      const SshHost(
        id: 'ssh-1',
        name: '服务器 A',
        host: '47.116.75.103',
        userName: 'Administrator',
        port: 22,
      ),
    );
    expect(derived.id, 'ssh-1');
    expect(derived.protocol, RemoteProtocol.sftp);
    expect(derived.host, '47.116.75.103');
    expect(derived.userName, 'Administrator');
    expect(derived.displayName, '服务器 A');
  });
}

Future<void> _loadFont(String family, List<String> paths) async {
  final FontLoader loader = FontLoader(family);
  for (final String path in paths) {
    final File file = File(path);
    if (!file.existsSync()) {
      return;
    }
    loader.addFont(
      Future<ByteData>.value(ByteData.sublistView(file.readAsBytesSync())),
    );
  }
  await loader.load();
}
