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
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';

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

  setUp(() {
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

  testWidgets('已保存连接出现在左栏，点击即用保存的口令建连', (WidgetTester tester) async {
    await pumpPage(tester);
    expect(find.text('测试服务器'), findsOneWidget);
    expect(find.textContaining('SFTP · root@10.0.0.8:22'), findsOneWidget);

    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(requests, hasLength(1));
    // 连接使用的是已保存口令，不需要再次输入。
    expect(requests.single.password, 'secret');
    expect(requests.single.connection.id, 'saved-1');
    // 家目录内容已渲染：目录与文件都在表里。
    expect(find.text('docs'), findsOneWidget);
    expect(find.text('notes.md'), findsOneWidget);
    expect(
      find.textContaining('SFTP · root@10.0.0.8:22'),
      findsWidgets,
      reason: '左栏连接行与右侧工具栏各显示一次',
    );
  });

  testWidgets('点击目录进入下一级，面包屑可回上级', (WidgetTester tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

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
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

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

  testWidgets('新建连接校验必填项并把口令写入仓储', (WidgetTester tester) async {
    await pumpPage(tester);

    // 首次进入就是新建表单：主机为空时点连接给出校验提示，不会发起连接。
    await tester.tap(
      find.byKey(const ValueKey<String>('remote-connect-button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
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
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(requests, hasLength(1));
    expect(requests.single.connection.host, '10.0.0.9');
    // 新连接落进仓储，刷新后出现在左栏。
    expect(
      repository.connections.any((RemoteConnection c) => c.host == '10.0.0.9'),
      isTrue,
    );
    expect(
      repository.passwords.values,
      contains('secret-nine'),
      reason: '表单输入的口令写入安全存储',
    );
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
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已取消主机指纹确认，未连接。'), findsOneWidget);
    expect(find.text('还没有连接远程主机'), findsNothing);
  });

  testWidgets('新建目录后刷新列表并按远端路径记录', (WidgetTester tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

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
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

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
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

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

    await tester.tap(find.byType(DropdownButton<RemoteProtocol>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SMB（共享文件夹）').last);
    await tester.pumpAndSettle();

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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('SMB 需要填写共享名称，例如 shared。'), findsOneWidget);
  });

  testWidgets('窄导航面板下连接行与表单完整可见', (WidgetTester tester) async {
    // 列表面板默认宽度：表单应改成单列，端口框不会被挤成一条缝。
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(panelWidth: AppLayout.listPanel));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('测试服务器'), findsOneWidget);
    expect(find.text('主机 / IP'), findsOneWidget);
    expect(find.text('端口'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('remote-connect-button')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄导航面板选中连接后动作条不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(panelWidth: AppLayout.listPanel));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 选中已保存连接：动作条出现「清空密码」「清除主机信任」，窄面板下应换行。
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('清空密码'), findsOneWidget);
    expect(find.text('清除主机信任'), findsOneWidget);
    final Finder button = find.byKey(
      const ValueKey<String>('remote-connect-button'),
    );
    expect(button, findsOneWidget);
    // 窄面板里「连接」独占一行，不再和清理入口挤在同一行。
    expect(tester.getRect(button).width, greaterThan(AppLayout.listPanel - 40));
    // 连接清单不再与表单平分高度：动作条贴住面板下沿。
    expect(
      tester.getRect(button).bottom,
      greaterThan(760 - 40),
      reason: '动作条应贴底，而不是停在面板半空',
    );
    // 矮窗口下动作条换成两行后仍完整可见。
    tester.view.physicalSize = const Size(1000, 620);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(button).bottom, lessThanOrEqualTo(620));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄导航面板选中连接后动作条截图', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage(panelWidth: AppLayout.listPanel));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('清除主机信任'), findsOneWidget);
    final RenderRepaintBoundary boundary = tester
        .renderObject<RenderRepaintBoundary>(find.byKey(_captureKey));
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1);
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final Directory output = Directory('../../dshtmp/visual-baseline/visual')
        ..createSync(recursive: true);
      File(
        '${output.path}/remote-narrow-actions-1000x760.png',
      ).writeAsBytesSync(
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
    await tester.tap(find.text('测试服务器'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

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
      File(
        '${output.path}/remote-browser-1280x800.png',
      ).writeAsBytesSync(
        data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      image.dispose();
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('连接按钮固定在左栏底部，矮窗口下也完整可见', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final Finder button = find.byKey(
      const ValueKey<String>('remote-connect-button'),
    );
    expect(button, findsOneWidget);
    final Rect rect = tester.getRect(button);
    expect(rect.bottom, lessThanOrEqualTo(620), reason: '主操作不该被表单挤出窗口底部');
    expect(rect.top, greaterThanOrEqualTo(0));
    // 窗口高度变化不改变按钮可见性：表单在它上方独立滚动。
    final Finder scroll = find.byType(SingleChildScrollView);
    expect(scroll, findsWidgets);
  });

  testWidgets('从 SSH 主机派生连接复用同一份凭据与信任记录', (WidgetTester tester) async {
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
