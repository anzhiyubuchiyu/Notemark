import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// 纯 Dart 回归直接验证文件服务，不引入桌面 Flutter 测试运行时。
// ignore: avoid_relative_lib_imports
import '../../../apps/notemark_desktop/lib/infrastructure/local_file_workspace.dart';

void main() {
  late Directory scratch, root;
  late LocalFileWorkspace workspace;
  setUp(() async {
    final temporary = Directory(p.join(Directory.current.path, 'dshtmp'));
    await temporary.create(recursive: true);
    scratch = await temporary.createTemp('local-files-');
    root = await Directory(p.join(scratch.path, '工作目录')).create();
    workspace = LocalFileWorkspace(
      stateFile: p.join(scratch.path, 'state', 'local-files.json'),
    );
    await workspace.load();
    await workspace.addRoot(root.path);
  });
  tearDown(() async {
    await workspace.dispose();
    await scratch.delete(recursive: true);
  });

  test(
    'directory registration survives reload and removal never deletes disk files',
    () async {
      final file = File(p.join(root.path, '保留.txt'));
      await file.writeAsString('保留', encoding: utf8);
      final reloaded = LocalFileWorkspace(stateFile: workspace.stateFile);
      await reloaded.load();
      expect(reloaded.roots, [root.path]);
      await reloaded.removeRoot(root.path);
      expect(reloaded.roots, isEmpty);
      expect(await root.exists(), isTrue);
      expect(await file.readAsString(), '保留');
      await reloaded.dispose();
    },
  );
  test(
    'project associations accept several directories, clear without deleting, and persist',
    () async {
      final second = await Directory(p.join(scratch.path, '第二目录')).create();
      await workspace.setProjectDirectories('项目一', [
        root.path,
        second.path,
        root.path,
      ]);
      final reloaded = LocalFileWorkspace(stateFile: workspace.stateFile);
      await reloaded.load();
      expect(reloaded.projectDirectories('项目一'), [root.path, second.path]);
      await reloaded.setProjectDirectories('项目一', []);
      expect(reloaded.projectDirectories('项目一'), isEmpty);
      expect(reloaded.roots, containsAll([root.path, second.path]));
      expect(await second.exists(), isTrue);
      await reloaded.dispose();
    },
  );
  test('concurrent root registrations do not lose a directory', () async {
    final a = await Directory(p.join(scratch.path, 'a')).create();
    final b = await Directory(p.join(scratch.path, 'b')).create();
    await Future.wait([workspace.addRoot(a.path), workspace.addRoot(b.path)]);
    expect(workspace.roots, containsAll([root.path, a.path, b.path]));
  });
  test(
    'create, rename and delete operate on the real filesystem without overwriting siblings',
    () async {
      final directory = await workspace.createEntry(
        root.path,
        '子目录',
        isDirectory: true,
      );
      final file = await workspace.createEntry(directory, '草稿.md');
      await File(file).writeAsString('# 真实文件', encoding: utf8);
      final target = await workspace.renameEntry(file, '正文.md');
      expect(await File(file).exists(), isFalse);
      expect(await File(target).readAsString(), '# 真实文件');
      await workspace.createEntry(directory, '已有.md');
      await expectLater(
        workspace.renameEntry(target, '已有.md'),
        throwsStateError,
      );
      await expectLater(
        workspace.createEntry(directory, '已有.md'),
        throwsStateError,
      );
      await workspace.deleteEntry(directory);
      expect(await Directory(directory).exists(), isFalse);
      expect(await root.exists(), isTrue);
    },
  );
  test('root deletion, traversal and invalid names are rejected', () async {
    await expectLater(workspace.deleteEntry(root.path), throwsStateError);
    for (final name in [
      '../outside',
      'CON',
      'NUL.txt',
      'a/b',
      'a\\b',
      'a.',
      '',
    ]) {
      await expectLater(
        workspace.createEntry(root.path, name),
        throwsFormatException,
      );
    }
    final outside = File(p.join(scratch.path, 'outside.txt'));
    await outside.writeAsString('外部');
    await expectLater(workspace.readFile(outside.path), throwsStateError);
    expect(await outside.readAsString(), '外部');
  });
  test(
    'directory listing sorts directories first and reads Unicode names',
    () async {
      await workspace.createEntry(root.path, 'z.txt');
      await workspace.createEntry(root.path, 'a.md');
      await workspace.createEntry(root.path, '目录', isDirectory: true);
      final entries = await workspace.listDirectory(root.path);
      expect(entries.map((entry) => entry.name), ['目录', 'a.md', 'z.txt']);
      expect(entries.first.directory, isTrue);
    },
  );
  test(
    'source editing saves UTF-8, preserves CRLF and refreshes its fingerprint',
    () async {
      final file = File(p.join(root.path, '正文.md'));
      await file.writeAsString('# 标题\r\n正文\r\n', encoding: utf8);
      final original = await workspace.readFile(file.path);
      expect(original.kind, LocalFileKind.markdown);
      expect(original.text, '# 标题\n正文\n');
      expect(original.lineEnding, '\r\n');
      final saved = await workspace.saveFile(original, '# 新标题\n新正文\n');
      expect(await file.readAsString(encoding: utf8), '# 新标题\r\n新正文\r\n');
      expect(saved.fingerprint, isNot(original.fingerprint));
      expect(
        (await workspace.readFile(file.path)).fingerprint,
        saved.fingerprint,
      );
      expect(
        (await file.readAsBytes()).take(3).toList(),
        isNot([239, 187, 191]),
      );
    },
  );
  test(
    'same-size external modification is detected without overwriting it',
    () async {
      final file = File(p.join(root.path, 'source.txt'));
      await file.writeAsString('abc');
      final original = await workspace.readFile(file.path);
      final modified = await file.lastModified();
      await file.writeAsString('xyz');
      await file.setLastModified(modified);
      await expectLater(
        workspace.saveFile(original, '本地修改'),
        throwsA(
          isA<LocalFileConflict>().having(
            (error) => error.diskText,
            'diskText',
            'xyz',
          ),
        ),
      );
      expect(await file.readAsString(), 'xyz');
      await workspace.saveFile(original, '明确覆盖', overwrite: true);
      expect(await file.readAsString(), '明确覆盖');
    },
  );
  test(
    'external deletion conflicts and explicit overwrite recreates the file',
    () async {
      final file = File(p.join(root.path, 'deleted.txt'));
      await file.writeAsString('old');
      final original = await workspace.readFile(file.path);
      await file.delete();
      await expectLater(
        workspace.saveFile(original, 'local'),
        throwsA(isA<LocalFileConflict>()),
      );
      await workspace.saveFile(original, 'local', overwrite: true);
      expect(await file.readAsString(), 'local');
    },
  );
  test(
    'draft recovery preserves the original baseline and requires conflict resolution after an external edit',
    () async {
      final file = File(p.join(root.path, '恢复.md'));
      await file.writeAsString('磁盘正文', encoding: utf8);
      final original = await workspace.readFile(file.path);
      await workspace.preserveDraft(original, '未保存草稿');
      expect(await file.readAsString(), '磁盘正文');
      await file.writeAsString('外部新正文');
      final recovered = await workspace.readFile(file.path);
      expect(recovered.recovered, isTrue);
      expect(recovered.text, '未保存草稿');
      expect(recovered.fingerprint, original.fingerprint);
      await expectLater(
        workspace.saveFile(recovered, recovered.text),
        throwsA(isA<LocalFileConflict>()),
      );
      await workspace.discardDraft(file.path);
      final disk = await workspace.readFile(file.path);
      expect(disk.recovered, isFalse);
      expect(disk.text, '外部新正文');
    },
  );
  test('文件夹只允许文字文件内部打开，Markdown 编辑器仅用于 Markdown 格式', () async {
    final image = File(p.join(root.path, '图.png'));
    await image.writeAsBytes([137, 80, 78, 71]);
    final binary = File(p.join(root.path, '附件.zip'));
    await binary.writeAsBytes([80, 75, 0, 1]);
    await expectLater(workspace.readFile(image.path), throwsStateError);
    await expectLater(workspace.readFile(binary.path), throwsStateError);
    expect(LocalFileWorkspace.kindFor('script.dart'), LocalFileKind.text);
    expect(LocalFileWorkspace.kindFor('readme.archive'), LocalFileKind.binary);
    expect(LocalFileWorkspace.kindFor('readme.MD'), LocalFileKind.markdown);
    expect(
      LocalFileWorkspace.kindFor('readme.markdown'),
      LocalFileKind.markdown,
    );
  });
  test('invalid UTF-8 and oversized text stay untouched', () async {
    final invalid = File(p.join(root.path, 'invalid.txt'));
    await invalid.writeAsBytes([255, 0, 254]);
    await expectLater(workspace.readFile(invalid.path), throwsFormatException);
    expect(await invalid.readAsBytes(), [255, 0, 254]);
    final large = await workspace.createEntry(root.path, 'large.txt');
    final handle = await File(large).open(mode: FileMode.write);
    await handle.truncate(LocalFileWorkspace.maxEditableBytes + 1);
    await handle.close();
    await expectLater(workspace.readFile(large), throwsStateError);
    expect(await File(large).length(), LocalFileWorkspace.maxEditableBytes + 1);
  });
}
