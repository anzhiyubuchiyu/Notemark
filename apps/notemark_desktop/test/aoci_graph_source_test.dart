import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/aoci_graph_source.dart';
import 'package:path/path.dart' as p;

const _rootMarker = '#AOCI-ROOT-MANIFEST: 1';
const _rootFormat = '#Format-Version: cognition-volumes/v1';
const _metaMarker = '#AOCI-META-VOLUME: 1';
const _codeMarker = '#AOCI-CODE-VOLUME: 1';
const _databaseMarker = '#AOCI-DATABASE-VOLUME: 1';
const _meta =
    '#Volume: id=meta kind=meta path=aoci.meta.txt '
    'format=meta-v1 depends=-';
const _code =
    '#Volume: id=code kind=code path=aoci.code.txt '
    'format=object-fras-v2 depends=meta';
const _database =
    '#Volume: id=database kind=database path=aoci.database.txt '
    'format=table-fras-v2 depends=meta';

String _manifest(List<String> declarations) =>
    '$_rootMarker\n$_rootFormat\n#Project: 图谱样本\n${declarations.join('\n')}\n';

Matcher _formatError(String fragment) => isA<FormatException>().having(
  (error) => error.message,
  'message',
  contains(fragment),
);

void main() {
  late Directory scratch;
  late Directory repo;

  setUp(() {
    final temp = Directory(p.absolute('../../dshtmp'))
      ..createSync(recursive: true);
    scratch = temp.createTempSync('notemark_aoci_');
    repo = Directory(p.join(scratch.path, 'checkout'))..createSync();
  });

  tearDown(() => scratch.deleteSync(recursive: true));

  File write(String relative, String text, {bool bomAndCrlf = false}) {
    final file = File(p.joinAll([repo.path, ...relative.split('/')]))
      ..createSync(recursive: true);
    if (bomAndCrlf) {
      file.writeAsBytesSync([
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode(text.replaceAll('\n', '\r\n')),
      ]);
    } else {
      file.writeAsStringSync(text);
    }
    return file;
  }

  test('读取 CRLF/BOM 和两种卷，保留规范 ID、原始字段及文件行号', () async {
    final root = write(
      'picked.txt',
      _manifest([
        _meta,
        '$_database state=enabled',
        _code.replaceFirst('aoci.code.txt', 'volumes/code.txt'),
      ]),
      bomAndCrlf: true,
    );
    write(
      'aoci.meta.txt',
      '$_metaMarker\n#Ignored: 未解析的元信息\n',
      bomAndCrlf: true,
    );
    write('volumes/code.txt', '''$_codeMarker

===/<repository>/===
main.go[CG7T]: F:读写|保留[] | R:database://primary/public/users, Common.go, code:missing/x.go | A:Main(x,y) | S:保持原样
# A code-volume comment
===Code/<repository>/lib/alpha/===
common.go[CG5T]: F:alpha | R:- | A:- | S:-
===Code/<repository>/lib/beta/===
common.go[Code.Core.7.T]: F:beta | R:code:lib/alpha/common.go | A:- | S:-
''', bomAndCrlf: true);
    write('aoci.database.txt', '''$_databaseMarker
===Primary PostgreSQL public tables/database://primary/public/===
users[DB9S]: F:store users | R:code:main.go | A:UserRepository | S:-
===Archive/database://archive/public/===
users[DB9S]: F:archive users | R:- | A:- | S:-
''', bomAndCrlf: true);

    final snapshot = await AociGraphSource.read(root.path);
    expect(snapshot.rootPath, root.path);
    expect(snapshot.project, '图谱样本');
    expect(snapshot.entries.map((entry) => entry.id), [
      'code:main.go',
      'code:lib/alpha/common.go',
      'code:lib/beta/common.go',
      'database://primary/public/users',
      'database://archive/public/users',
    ]);
    final main = snapshot.entries.first;
    expect(main.kind, AociObjectKind.code);
    expect(main.title, 'main.go');
    expect(main.tag, 'CG7T');
    expect(main.purpose, '读写|保留[]');
    expect(main.relations, [
      'database://primary/public/users',
      'Common.go',
      'code:missing/x.go',
    ]);
    expect(main.access, 'Main(x,y)');
    expect(main.constraint, '保持原样');
    expect(main.volumePath, 'volumes/code.txt');
    expect(main.lineNumber, 4);
    expect(snapshot.entries[1].relations, isEmpty);
    expect(snapshot.entries[2].tag, 'Code.Core.7.T');
    expect(snapshot.entries[2].lineNumber, 9);
    final table = snapshot.entries[3];
    expect(table.title, 'users');
    expect(table.kind, AociObjectKind.database);
    expect(table.relations, ['code:main.go']);
    expect(table.volumePath, 'aoci.database.txt');
    expect(table.lineNumber, 3);
  });

  test('绝对 Code 段以所选 checkout 为基准，无须读取源代码', () async {
    final root = write('aoci.txt', _manifest([_meta, _code]));
    write('aoci.meta.txt', _metaMarker);
    final checkout = p.normalize(repo.path).replaceAll('\\', '/');
    write('aoci.code.txt', '''$_codeMarker
===Go sources$checkout/===
main.go[CD9S]: F:run the fixture | R:aoci.meta.txt | A:main | S:Keep the process deterministic
===Nested$checkout/lib (generated)/===
route[slug].go[CD5T]: F:handle a route | R:- | A:- | S:-
''');

    final snapshot = await AociGraphSource.read(root.path);
    expect(snapshot.entries.map((entry) => entry.id), [
      'code:main.go',
      'code:lib (generated)/route[slug].go',
    ]);
    expect(snapshot.entries.first.relations, ['aoci.meta.txt']);
  });

  test('子目录中单独的 neutral 段保留完整路径', () async {
    final root = write('aoci.txt', _manifest([_meta, _code]));
    write('aoci.meta.txt', _metaMarker);
    write('aoci.code.txt', '''$_codeMarker
===/<repository>/only/subdir/===
main.go[CD9S]: F:run the fixture | R:- | A:- | S:-
''');

    final snapshot = await AociGraphSource.read(root.path);
    expect(snapshot.entries.single.id, 'code:only/subdir/main.go');
  });

  test('允许 marker-only 空卷，跳过已停用的卷及未声明文件', () async {
    final root = write('aoci.txt', _manifest([_meta, _code, _database]));
    write('aoci.meta.txt', _metaMarker);
    write('aoci.code.txt', _codeMarker);
    write('aoci.database.txt', _databaseMarker);
    expect((await AociGraphSource.read(root.path)).entries, isEmpty);

    write(
      'aoci.txt',
      _manifest([
        _meta,
        '${_database.replaceFirst('aoci.database.txt', 'absent.txt')} state=disabled',
      ]),
    );
    write('aoci.code.txt', '这份文件不在 manifest 中。');
    expect((await AociGraphSource.read(root.path)).entries, isEmpty);
  });

  test('允许只有 Database 的布局', () async {
    final root = write('aoci.txt', _manifest([_meta, _database]));
    write('aoci.meta.txt', _metaMarker);
    write('aoci.database.txt', '''$_databaseMarker
===Warehouse/database://warehouse_1/reporting-v2/===
order_\$facts[DB9S]: F:store facts | R:- | A:- | S:-
''');
    final snapshot = await AociGraphSource.read(root.path);
    expect(
      snapshot.entries.single.id,
      r'database://warehouse_1/reporting-v2/order_$facts',
    );
  });

  for (final path in [
    '../aoci.meta.txt',
    r'..\aoci.meta.txt',
    '/tmp/aoci.meta.txt',
    'C:/tmp/aoci.meta.txt',
    'C:aoci.meta.txt',
    r'\\server\share\aoci.meta.txt',
    'volumes/./aoci.meta.txt',
    'volumes//aoci.meta.txt',
    'volumes/../aoci.meta.txt',
  ]) {
    test('拒绝非规范卷路径 $path', () async {
      final root = write(
        'aoci.txt',
        _manifest([_meta.replaceFirst('aoci.meta.txt', path)]),
      );
      await expectLater(
        AociGraphSource.read(root.path),
        throwsA(_formatError('相对路径')),
      );
    });
  }

  test('拒绝指向 checkout 外的卷文件和目录链接', () async {
    final outside = File(p.join(scratch.path, 'external-meta.txt'))
      ..writeAsStringSync(_metaMarker);
    final root = write('aoci.txt', _manifest([_meta]));
    final fileLink = Link(p.join(repo.path, 'aoci.meta.txt'));
    try {
      await fileLink.create(outside.path);
    } on FileSystemException catch (error) {
      if (!Platform.isWindows || error.osError?.errorCode != 1314) rethrow;
      markTestSkipped('当前 Windows 测试进程无法创建符号链接。');
      return;
    }
    try {
      await expectLater(
        AociGraphSource.read(root.path),
        throwsA(_formatError('链接')),
      );
    } finally {
      await fileLink.delete();
    }

    final outsideDir = Directory(p.join(scratch.path, 'external'))
      ..createSync();
    File(
      p.join(outsideDir.path, 'aoci.meta.txt'),
    ).writeAsStringSync(_metaMarker);
    final directoryLink = await Link(
      p.join(repo.path, 'volumes'),
    ).create(outsideDir.path);
    try {
      write(
        'aoci.txt',
        _manifest([
          _meta.replaceFirst('aoci.meta.txt', 'volumes/aoci.meta.txt'),
        ]),
      );
      await expectLater(
        AociGraphSource.read(root.path),
        throwsA(_formatError('链接')),
      );
    } finally {
      await directoryLink.delete();
    }
  });

  test('拒绝重复卷 ID 和大小写折叠后相同的卷路径', () async {
    final root = write('aoci.txt', _manifest([_meta, _code, _code]));
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('重复')),
    );
    write(
      'aoci.txt',
      _manifest([_meta, _code.replaceFirst('aoci.code.txt', 'AOCI.meta.txt')]),
    );
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('重复')),
    );
  });

  test('跨段生成重复 Code ID 和大小写折叠重复表时拒绝', () async {
    final root = write('aoci.txt', _manifest([_meta, _code, _database]));
    write('aoci.meta.txt', _metaMarker);
    write('aoci.code.txt', '''$_codeMarker
===/<repository>/===
lib/main.go[CG7T]: F:run | R:- | A:- | S:-
===/<repository>/lib/===
main.go[CG7T]: F:duplicate | R:- | A:- | S:-
''');
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('重复')),
    );
    write('aoci.code.txt', _codeMarker);
    write('aoci.database.txt', '''$_databaseMarker
===Tables/database://primary/public/===
users[DB9S]: F:run | R:- | A:- | S:-
===Repeated/database://primary/public/===
Users[DB9S]: F:duplicate | R:- | A:- | S:-
''');
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('重复')),
    );
  });

  test('不接受错误的 manifest marker、format 或停用的 Meta', () async {
    final root = write(
      'aoci.txt',
      _manifest([_meta]).replaceFirst(_rootMarker, '#AOCI-ROOT-MANIFEST: 2'),
    );
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError(_rootMarker)),
    );
    write(
      'aoci.txt',
      _manifest([_meta]).replaceFirst(_rootFormat, '#Format-Version: other/v1'),
    );
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('格式')),
    );
    write('aoci.txt', _manifest(['$_meta state=disabled']));
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('meta')),
    );
  });

  test('卷 marker 必须匹配，I/O 失败仍由调用方处理', () async {
    final root = write('aoci.txt', _manifest([_meta, _code]));
    write('aoci.meta.txt', _metaMarker);
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(isA<FileSystemException>()),
    );
    write('aoci.code.txt', _databaseMarker);
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError(_codeMarker)),
    );
  });

  for (final body in [
    'F:  | R:- | A:- | S:-',
    'F:valid | R:- | S:-',
    'R:- | F:valid | A:- | S:-',
    'F:valid| R:- | A:- | S:-',
    'F:valid | R:- | A:- | S:- | Extra:invalid',
  ]) {
    test('报告无效 FRAS 的原文件行号 $body', () async {
      final root = write('aoci.txt', _manifest([_meta, _code]));
      write('aoci.meta.txt', _metaMarker);
      write(
        'aoci.code.txt',
        '$_codeMarker\n\n===/<repository>/===\nmain.go[CG7T]: $body\n',
      );
      await expectLater(
        AociGraphSource.read(root.path),
        throwsA(_formatError('4 行')),
      );
    });
  }

  test('拒绝缺少 namespace 的 Database 段', () async {
    final root = write('aoci.txt', _manifest([_meta, _database]));
    write('aoci.meta.txt', _metaMarker);
    write(
      'aoci.database.txt',
      '$_databaseMarker\n===Tables/database://primary/===\n',
    );
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('2 行')),
    );
  });

  test('非 UTF-8 字节及文件超限给出格式错误', () async {
    final root = write('aoci.txt', _manifest([_meta]));
    final meta = write('aoci.meta.txt', '$_metaMarker\n');
    meta.writeAsBytesSync([0xff], mode: FileMode.append);
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('UTF-8')),
    );

    final out = meta.openSync(mode: FileMode.write);
    try {
      out.truncateSync(8 * 1024 * 1024 + 1);
    } finally {
      out.closeSync();
    }
    await expectLater(
      AociGraphSource.read(root.path),
      throwsA(_formatError('8 MiB')),
    );
  });
}
