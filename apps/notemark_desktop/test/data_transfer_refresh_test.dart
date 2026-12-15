import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/data_transfer/data_transfer_page.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final extension in ['txt', 'md', 'jsonl', 'zip']) {
    testWidgets('页面导入 $extension 后刷新已缓存文档列表和索引', (tester) async {
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final temporary = Directory(
        p.join(Directory.current.path, '..', '..', 'dshtmp'),
      )..createSync(recursive: true);
      final root = temporary.createTempSync('notemark_import_refresh_');
      final paths = NotemarkV2PathsImpl(root.path);
      final space = SpaceDescriptor(
        id: 'test-space',
        name: '测试空间',
        rootPath: paths.spaceRoot('test-space'),
        createdMs: 1,
        lastOpenedMs: 1,
      );
      final session = SpaceSession.open(space, paths);
      final dependencies = AppDependencies(
        environment: AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        paths: paths,
        registry: _Registry(),
        settings: _Settings(),
        sessions: _Sessions(),
        clock: _Clock(),
        ids: _Ids(),
      );
      final container = ProviderContainer(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          activeSpaceSessionProvider.overrideWith((ref) => _Session(session)),
          knowledgeStoreProvider.overrideWith(
            (ref) => KnowledgeStore(session.database),
          ),
        ],
      );
      addTearDown(() {
        container.dispose();
        session.close();
        root.deleteSync(recursive: true);
      });
      final subscription = container.listen(documentIndexProvider, (_, _) {});
      final documentsSubscription = container.listen(
        documentsProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      addTearDown(documentsSubscription.close);
      final cachedIndex = container.read(documentIndexProvider.future);
      final cachedDocuments = container.read(documentsProvider.future);
      await tester.pump();
      expect(container.read(documentsProvider).requireValue, isEmpty);
      expect(container.read(documentIndexProvider).requireValue, isEmpty);

      final file = File(p.join(root.path, '导入内容.$extension'));
      final portableText =
          '${jsonEncode({'type': 'notemark-portable', 'version': 1})}\n${jsonEncode({
            'table': 'content_rows',
            'row': {'id': 'imported-document', 'kind': 'document', 'title': '导入内容', 'created_ms': 1, 'updated_ms': 1},
          })}\n${jsonEncode({
            'table': 'document_rows',
            'row': {'id': 'imported-document'},
          })}\n';
      if (extension == 'zip') {
        final source = NotemarkDatabase.openSpace(
          p.join(root.path, 'source.db'),
        );
        try {
          final transfer = LocalDataTransfer(
            source,
            attachmentsDir: p.join(root.path, 'source-attachments'),
          );
          transfer.importJsonl(portableText);
          await tester.runAsync(() => transfer.exportPortableZip(file.path));
        } finally {
          source.close();
        }
      } else {
        file.writeAsStringSync(
          extension == 'jsonl' ? portableText : '# 导入正文\n\n需要立即显示',
          encoding: utf8,
        );
      }
      const channel = MethodChannel('plugins.flutter.io/file_selector');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        expect(call.method, 'openFile');
        return [file.path];
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: DataTransferPage())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('选择文件并导入')));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('确认导入')));
      await tester.pump();
      final importMessage =
          '导入 ${extension == 'jsonl' || extension == 'zip' ? 2 : 1} 项';
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (find.textContaining(importMessage).evaluate().isNotEmpty &&
            !container.read(documentIndexProvider).isLoading &&
            !container.read(documentsProvider).isLoading) {
          break;
        }
      }
      expect(
        find.textContaining(
          '导入 ${extension == 'jsonl' || extension == 'zip' ? 2 : 1} 项',
        ),
        findsOneWidget,
      );
      expect(container.read(documentIndexProvider).isLoading, isFalse);
      expect(container.read(documentsProvider).isLoading, isFalse);
      expect(
        container.read(documentIndexProvider.future),
        isNot(same(cachedIndex)),
      );
      expect(
        container.read(documentsProvider.future),
        isNot(same(cachedDocuments)),
      );
      final index = container.read(documentIndexProvider).requireValue;
      expect(index.map((content) => content.title), contains('导入内容'));
      final documents = container.read(documentsProvider).requireValue;
      expect(
        documents.map((content) => content.title),
        extension == 'txt' ? isEmpty : contains('导入内容'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

class _Registry extends Fake implements SpaceRegistry {}

class _Settings extends Fake implements AppSettingsRepository {}

class _Sessions extends Fake implements SpaceSessionFactory {}

class _Clock implements ClockPort {
  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(1);

  @override
  int nowMs() => 1;
}

class _Ids implements IdGeneratorPort {
  int _next = 0;

  @override
  String newId() => 'import-${_next++}';
}

class _Session implements SpaceSessionHandle {
  _Session(this.session);

  final SpaceSession session;

  @override
  SpaceDescriptor get space => session.space;
  @override
  ContentRepository get content => session.content;
  @override
  TodoRepository get todos => session.todos;
  @override
  SearchRepository get search => session.search;
  @override
  TagRepository get tags => session.tags;
  @override
  LinkRepository get links => session.links;
  @override
  FileRepository get files => session.files;
  @override
  void close() => session.close();
}
