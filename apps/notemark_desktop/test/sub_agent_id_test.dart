import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

/// 复刻服务里生成子代理 id 的算法，验证连续派发不会撞车。
///
/// 历史上用纯时间戳作 id，Windows 上 `DateTime.now()` 精度远粗于微秒，
/// 同一次 delegate 循环里连续派发会拿到相同 id，导致运行记录被覆盖、
/// 取消失效、返回的 ids 重复。
void main() {
  int sequence = 0;
  String newSubAgentId() {
    final int stamp = DateTime.now().microsecondsSinceEpoch;
    final String salt = Random.secure()
        .nextInt(1 << 32)
        .toRadixString(16)
        .padLeft(8, '0');
    sequence += 1;
    return 'sub-$stamp-$salt-$sequence';
  }

  test('连续生成的子代理 id 全部唯一', () {
    final Set<String> ids = <String>{};
    for (int i = 0; i < 200; i++) {
      ids.add(newSubAgentId());
    }
    expect(ids, hasLength(200), reason: '连续派发不应产生重复 id');
  });

  test('纯时间戳 id 在连发时确实会撞车（回归护栏）', () {
    final Set<String> ids = <String>{};
    for (int i = 0; i < 50; i++) {
      ids.add('sub-${DateTime.now().microsecondsSinceEpoch}');
    }
    // 这条断言记录的是「为什么不能只用时间戳」；
    // 若某平台精度足够高导致不撞车，说明该前提变化，可调整此护栏。
    expect(ids.length, lessThan(50), reason: '时间戳在连发时会重复，因此 id 必须叠加随机量与序号');
  });
}
