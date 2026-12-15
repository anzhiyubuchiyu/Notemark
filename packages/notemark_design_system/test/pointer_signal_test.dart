import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  test('指针按下广播发给所有注册方，注销后不再收到', () {
    final NotemarkPointerSignal signal = NotemarkPointerSignal.instance;
    final List<Offset> received = <Offset>[];
    void listener(PointerDownEvent event) => received.add(event.position);

    signal.addListener(listener);
    addTearDown(() => signal.removeListener(listener));

    signal.dispatchDown(
      const PointerDownEvent(position: Offset(12, 34)),
    );
    expect(received, <Offset>[const Offset(12, 34)]);

    signal.removeListener(listener);
    signal.dispatchDown(
      const PointerDownEvent(position: Offset(56, 78)),
    );
    expect(
      received,
      <Offset>[const Offset(12, 34)],
      reason: '注销之后不该再收到广播',
    );
  });

  test('广播过程中注销自己不影响本轮其余监听方', () {
    final NotemarkPointerSignal signal = NotemarkPointerSignal.instance;
    final List<String> order = <String>[];
    late void Function(PointerDownEvent event) first;
    bool done = false;

    void second(PointerDownEvent event) => order.add('second');
    first = (PointerDownEvent event) {
      order.add('first');
      signal.removeListener(first);
    };
    signal.addListener(first);
    signal.addListener(second);
    addTearDown(() {
      signal.removeListener(first);
      signal.removeListener(second);
    });

    expect(done, isFalse);
    signal.dispatchDown(const PointerDownEvent());
    done = true;
    expect(order, <String>['first', 'second']);
  });
}
