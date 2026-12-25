import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 惰性列表总高度：宿主给出实测总高后，滚动过程中滚动条长度不再跳变。
void main() {
  double height(int index) => 80.0 + ((index * 137) % 320);

  testWidgets('实测总高让 maxScrollExtent 在整段滚动中保持恒定', (WidgetTester tester) async {
    const int count = 200;
    double total = 0;
    for (int index = 0; index < count; index++) {
      total += height(index);
    }
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            controller: controller,
            slivers: <Widget>[
              NotemarkStableExtentSliver(
                totalExtent: total,
                delegate: NotemarkMeasuredExtentChildDelegate(
                  (BuildContext context, int index) => SizedBox(
                    height: height(index),
                    child: Text('item $index'),
                  ),
                  childCount: count,
                  totalExtent: total,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final List<double> extents = <double>[controller.position.maxScrollExtent];
    for (int step = 0; step < 12; step++) {
      controller.jumpTo(controller.offset + 800);
      await tester.pump();
      extents.add(controller.position.maxScrollExtent);
    }
    // 全部步进读到同一个值：滚动条拇指长度不会在滚动中突变。
    expect(extents.toSet(), hasLength(1), reason: '总高保持不变：$extents');
    expect(extents.first, greaterThan(0));
  });

  testWidgets('到达列表末尾与离开末尾时 maxScrollExtent 不跳变', (WidgetTester tester) async {
    // RenderSliverList 在 reachedEnd 时用真实布局底部、否则用估算总高；
    // 两者不一致会让滚动条拇指在触底瞬间突然变化。稳定 sliver 必须让两种
    // 路径得到同一个值。
    const int count = 40;
    const double itemHeight = 100;
    final double total = count * itemHeight;
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            controller: controller,
            slivers: <Widget>[
              NotemarkStableExtentSliver(
                totalExtent: total,
                delegate: NotemarkMeasuredExtentChildDelegate(
                  (BuildContext context, int index) =>
                      SizedBox(height: itemHeight, child: Text('item $index')),
                  childCount: count,
                  totalExtent: total,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 先滚到中间（未 reachedEnd），读一次。
    controller.jumpTo(controller.position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    final double middle = controller.position.maxScrollExtent;

    // 再滚到最底（reachedEnd 分支），读一次。
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final double bottom = controller.position.maxScrollExtent;

    // 回到中间（重新离开末尾），读一次。
    controller.jumpTo(middle / 2);
    await tester.pumpAndSettle();
    final double back = controller.position.maxScrollExtent;

    expect(bottom, closeTo(middle, 0.01), reason: '触底不应改变滚动范围');
    expect(back, closeTo(middle, 0.01), reason: '离开底部不应改变滚动范围');
  });

  testWidgets('总高未知时回落到框架估算，不会把滚动范围压到比已加载内容还小', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView.custom(
            controller: controller,
            childrenDelegate: NotemarkMeasuredExtentChildDelegate(
              (BuildContext context, int index) =>
                  SizedBox(height: height(index), child: Text('item $index')),
              childCount: 200,
              totalExtent: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(controller.position.maxScrollExtent, greaterThan(0));
  });

  test('台账按已测高度累加，未测条目不再用已测均值补齐', () {
    final NotemarkExtentLedger ledger = NotemarkExtentLedger();
    expect(ledger.totalFor(const <String>['a', 'b']), 0, reason: '无实测值时无可依据');

    expect(ledger.record('a', 100), isTrue);
    expect(ledger.record('a', 100), isFalse, reason: '相同高度不重复计脏');
    expect(ledger.record('b', 200), isTrue);

    // c 尚未测量：只累加已测的 300，不按均值补出 450。
    expect(ledger.totalFor(const <String>['a', 'b', 'c']), 300);

    expect(ledger.record('c', 300), isTrue);
    expect(ledger.totalFor(const <String>['a', 'b', 'c']), 600);
  });

  test('冻结基线后按当前批已测中位数补齐，不被单条超高的块拉高', () {
    final NotemarkExtentLedger ledger = NotemarkExtentLedger();
    // 攒够基线样本，其中一条特别高（展开的分析块/整页图片）。
    for (int i = 0; i < 23; i++) {
      ledger.record('a$i', 100);
    }
    ledger.record('tall', 5000);
    expect(ledger.baselineExtent, isNotNull, reason: '攒够样本后应冻结基线');

    final List<String> keys = <String>['a0', 'a1', 'c0', 'c1', 'c2', 'c3', 'c4'];
    // 已测两条各 100，其余五条按当前批已测中位数 100 补齐：合计 700。
    // 若按冻结均值（约 304）补齐会算成 1720，尾部就会多出一大段空白。
    expect(ledger.estimatedTotalFor(keys), 700);
  });

  test('当前批一条都没测到时退回冻结基线，不会算成 0', () {
    final NotemarkExtentLedger ledger = NotemarkExtentLedger();
    for (int i = 0; i < 24; i++) {
      ledger.record('a$i', 120);
    }
    expect(ledger.estimatedTotalFor(const <String>['n0', 'n1']), 240);
  });

  testWidgets('估算总高偏高时滚到底收回到真实高度，尾部不留空白', (WidgetTester tester) async {
    // 估算总高把内容高估一倍：未到达末尾时滚动范围偏大，但一旦滚到最后一条，
    // 稳定 sliver 必须改用真实布局底部，不能让滚动范围停在内容之外。
    const int count = 40;
    const double itemHeight = 100;
    final double actual = count * itemHeight;
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            controller: controller,
            slivers: <Widget>[
              NotemarkStableExtentSliver(
                totalExtent: actual * 2,
                delegate: NotemarkMeasuredExtentChildDelegate(
                  (BuildContext context, int index) =>
                      SizedBox(height: itemHeight, child: Text('item $index')),
                  childCount: count,
                  totalExtent: actual * 2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 反复滚到底：每滚到底都会以真实布局底部重新收口。
    for (int i = 0; i < 4; i++) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }

    final double expected = actual - controller.position.viewportDimension;
    expect(
      controller.position.maxScrollExtent,
      closeTo(expected, 1.5),
      reason: '到达末尾后滚动范围应等于真实内容高度，而不是估算总高',
    );
  });
}
