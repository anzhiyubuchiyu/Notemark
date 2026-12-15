import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/files/local_file_editor.dart';
import 'package:notemark_desktop/features/files/local_file_providers.dart';
import 'package:notemark_desktop/infrastructure/local_file_workspace.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late LocalFileWorkspace workspace;
  setUp(() async {
    final temporary = Directory(
      p.normalize(p.join(Directory.current.path, '../../dshtmp')),
    );
    await temporary.create(recursive: true);
    root = await temporary.createTemp('text_file_policy_');
    workspace = LocalFileWorkspace(stateFile: p.join(root.path, 'state.json'));
    await workspace.addRoot(root.path);
  });
  tearDown(() async {
    await workspace.dispose();
    await root.delete(recursive: true);
  });

  for (final name in [
    'photo.png',
    'report.pdf',
    'archive.zip',
    'program.exe',
    'unknown.bin',
  ]) {
    test('文件夹编辑拒绝非文字文件：$name', () async {
      final file = File(p.join(root.path, name));
      await file.writeAsBytes([1, 2, 3, 4]);
      await expectLater(
        workspace.readFile(file.path),
        throwsA(isA<StateError>()),
      );
    });
  }
  for (final name in [
    'note.txt',
    'main.dart',
    'App.vue',
    'build.gradle',
    'Main.kt',
    '.env.local',
    'README',
  ]) {
    test('代码与配置文字文件使用普通文字编辑：$name', () async {
      final file = File(p.join(root.path, name));
      await file.writeAsString('# 保留文字，不渲染');
      final document = await workspace.readFile(file.path);
      expect(document.kind, LocalFileKind.text);
      expect(document.text, '# 保留文字，不渲染');
    });
  }
  test('只有 Markdown 格式可以进入预览与富文本编辑', () async {
    final container = ProviderContainer(
      overrides: [localFileWorkspaceProvider.overrideWith((ref) => workspace)],
    );
    addTearDown(container.dispose);
    final controller = container.read(localFilesControllerProvider.notifier);
    final file = File(p.join(root.path, 'note.txt'));
    await file.writeAsString('**这是文字**');
    await controller.open(file.path);
    controller.setMode(file.path, LocalFileEditorMode.preview);
    expect(
      container.read(localFilesControllerProvider).active!.mode,
      LocalFileEditorMode.source,
    );
    final markdown = File(p.join(root.path, 'note.MD'));
    await markdown.writeAsString('**粗体**');
    await controller.open(markdown.path);
    expect(
      container.read(localFilesControllerProvider).active!.mode,
      LocalFileEditorMode.preview,
    );
    controller.setMode(markdown.path, LocalFileEditorMode.edit);
    expect(
      container.read(localFilesControllerProvider).active!.mode,
      LocalFileEditorMode.edit,
    );
  });
  testWidgets('普通文字编辑器不出现 Markdown 模式与公式工具', (tester) async {
    const text = '# 普通文字';
    const file = LocalFileBuffer(
      document: LocalFileDocument(
        path: 'note.txt',
        kind: LocalFileKind.text,
        text: text,
        fingerprint: 'text',
        byteSize: 10,
      ),
      text: text,
      mode: LocalFileEditorMode.preview,
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: LocalFileEditor(file: file, onOpenSystem: (_) async {}),
          ),
        ),
      ),
    );
    expect(find.text('源码'), findsNothing);
    expect(find.text('预览'), findsNothing);
    expect(find.text('编辑'), findsNothing);
    expect(find.byType(NotemarkMarkdownView), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      text,
    );
  });
}
