import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/loopback_single_instance.dart';

void main() {
  test('同一数据根只允许一个实例，第二个实例转发参数给首个实例', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_single_instance_',
    );
    addTearDown(() {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });
    final LoopbackSingleInstance first = LoopbackSingleInstance(root.path);
    final LoopbackSingleInstance second = LoopbackSingleInstance(root.path);
    addTearDown(() async {
      await second.release();
      await first.release();
    });

    expect(await first.acquire(), isTrue);
    expect(await second.acquire(), isFalse);

    final Future<List<String>> forwarded = first.forwardedArguments.first;
    await second.forward(<String>['--tab-window', '--entry=/documents/1']);
    expect(await forwarded, <String>['--tab-window', '--entry=/documents/1']);
  });
}
