import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/wake_lock_service.dart';

void main() {
  test('多个重叠运行只在最后一个结束后释放唤醒锁', () async {
    final List<bool> calls = <bool>[];
    final WakeLockService service = WakeLockService(
      toggle: (bool enable) async => calls.add(enable),
    );
    await service.acquire();
    await service.acquire();
    await service.release();
    expect(calls, <bool>[true]);
    await service.release();
    expect(calls, <bool>[true, false]);
    await service.release();
    expect(calls, <bool>[true, false]);
  });

  test('唤醒锁切换异常不影响业务计数与后续释放', () async {
    final WakeLockService service = WakeLockService(
      toggle: (bool enable) async {
        if (enable) throw StateError('平台不支持');
      },
    );
    await service.acquire();
    await service.release();
    final List<bool> later = <bool>[];
    final WakeLockService recovering = WakeLockService(
      toggle: (bool enable) async => later.add(enable),
    );
    await recovering.acquire();
    await recovering.release();
    expect(later, <bool>[true, false]);
  });
}
