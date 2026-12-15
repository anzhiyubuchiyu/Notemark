import 'dart:io';
import 'dart:typed_data';

import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late NotemarkDatabase database;

  List<int> keyFor(int seed) => List<int>.generate(32, (int index) => (index + seed) % 256);

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_vault_');
    database = NotemarkDatabase.openSettings(p.join(root.path, 'settings.db'));
  });

  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });

  test('写入后可读回，密文不含明文', () async {
    final SqliteCredentialVault vault = SqliteCredentialVault(
      database,
      keyBytes: keyFor(1),
    );
    await vault.write(<String, String>{'sync.secret': 's3cr3t-value'});

    expect(await vault.read(), <String, String>{'sync.secret': 's3cr3t-value'});
    final Object? sealed = database.select('SELECT sealed FROM vault WHERE id = 1').first['sealed'];
    expect(sealed, isA<Uint8List>());
    expect(String.fromCharCodes(sealed! as Uint8List).contains('s3cr3t'), isFalse);
  });

  test('put 与 remove 增量更新凭据', () async {
    final SqliteCredentialVault vault = SqliteCredentialVault(
      database,
      keyBytes: keyFor(2),
    );
    await vault.put('a', '1');
    await vault.put('b', '2');
    expect(await vault.read(), <String, String>{'a': '1', 'b': '2'});

    await vault.put('a', '3');
    expect((await vault.read())['a'], '3');

    await vault.remove('b');
    expect(await vault.read(), <String, String>{'a': '3'});

    await vault.remove('missing');
    expect(await vault.read(), <String, String>{'a': '3'});
  });

  test('clear 后读回空表', () async {
    final SqliteCredentialVault vault = SqliteCredentialVault(
      database,
      keyBytes: keyFor(3),
    );
    await vault.write(<String, String>{'token': 'abc'});
    await vault.clear();
    expect(await vault.read(), isEmpty);
    expect(database.select('SELECT 1 FROM vault WHERE id = 1'), isEmpty);
  });

  test('不同密钥读取和增量修改失败，原密文可用正确密钥恢复', () async {
    final SqliteCredentialVault writer = SqliteCredentialVault(
      database,
      keyBytes: keyFor(4),
    );
    await writer.write(<String, String>{'token': 'abc'});

    final SqliteCredentialVault reader = SqliteCredentialVault(
      database,
      keyBytes: keyFor(5),
    );
    final ciphertext = List<int>.of(database.select('SELECT sealed FROM vault').single['sealed'] as Uint8List);
    await expectLater(reader.read(), throwsA(isA<Exception>()));
    await expectLater(reader.put('new', 'secret'), throwsA(isA<Exception>()));
    await expectLater(reader.remove('token'), throwsA(isA<Exception>()));
    expect(database.select('SELECT sealed FROM vault').single['sealed'], ciphertext);
    expect(await writer.read(), <String, String>{'token': 'abc'});
  });

  for (final corruptNonce in [true, false]) {
    test('损坏${corruptNonce ? '随机数' : '密文'}后拒绝增量覆盖', () async {
      final vault = SqliteCredentialVault(database, keyBytes: keyFor(6));
      await vault.write({'token': 'abc'});
      database.execute(
        'UPDATE vault SET ${corruptNonce ? 'nonce' : 'sealed'}=? WHERE id=1',
        [Uint8List.fromList([1, 2, 3])],
      );
      final before = database.select('SELECT nonce,sealed FROM vault').single;
      final nonce = List<int>.of(before['nonce'] as Uint8List);
      final sealed = List<int>.of(before['sealed'] as Uint8List);
      await expectLater(vault.read(), throwsFormatException);
      await expectLater(vault.put('new', 'value'), throwsFormatException);
      final after = database.select('SELECT nonce,sealed FROM vault').single;
      expect(after['nonce'], nonce);
      expect(after['sealed'], sealed);
    });
  }

  test('密钥长度非法时抛出 ArgumentError', () {
    expect(
      () => SqliteCredentialVault(database, keyBytes: <int>[1, 2, 3]),
      throwsArgumentError,
    );
  });
}