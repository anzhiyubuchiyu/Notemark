import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';
import 'package:test/test.dart';

const WorkbenchLayoutNode referenceLayout = WorkbenchLayoutNode.split(
  direction: WorkbenchSplitAxis.horizontal,
  leading: WorkbenchLayoutNode.leaf('left'),
  trailing: WorkbenchLayoutNode.split(
    direction: WorkbenchSplitAxis.vertical,
    leading: WorkbenchLayoutNode.leaf('right-top'),
    trailing: WorkbenchLayoutNode.leaf('right-bottom'),
    fraction: 0.6,
  ),
  fraction: 0.48,
);

WorkbenchSession session() => WorkbenchSession(
  columns: <WorkbenchColumn>[
    for (final String id in referenceLayout.columnIds)
      WorkbenchColumn(
        id: id,
        tabs: <WorkbenchTab>[
          WorkbenchTab(id: 'tab-$id', path: '/documents/$id', title: id),
        ],
        activeTabId: 'tab-$id',
      ),
  ],
  groups: const <WorkbenchTabGroup>[],
  activeColumnId: 'right-bottom',
  layout: referenceLayout,
);

void main() {
  test('会话往返保留左整栏与右侧上下分区及各自比例', () {
    final WorkbenchSession original = session();
    final WorkbenchSession restored = WorkbenchTabsSessionCodec.decode(
      WorkbenchTabsSessionCodec.encode(original),
    );
    expect(restored.effectiveLayout.toJson(), referenceLayout.toJson());
    expect(restored.tabCount, 3);
    expect(restored.activeColumnId, 'right-bottom');
  });

  test('读取不含分区树的会话时保留既有标签和分栏权重', () {
    final Map<String, dynamic> old = session().toJson()..remove('layout');
    old['version'] = 1;
    final WorkbenchSession restored = WorkbenchTabsSessionCodec.decode(
      jsonEncode(old),
    );
    expect(restored.version, WorkbenchTabsSessionCodec.currentVersion);
    expect(restored.effectiveLayout.columnIds, <String>[
      'left',
      'right-top',
      'right-bottom',
    ]);
    expect(restored.effectiveLayout.axis, WorkbenchSplitAxis.horizontal);
    expect(restored.effectiveLayout.first!.axis, WorkbenchSplitAxis.horizontal);
    expect(restored.tabCount, 3);
  });

  test('关闭右下分区只折叠对应分支，保留左栏和右上原位', () {
    final WorkbenchLayoutNode retained = referenceLayout.retainColumns(<String>{
      'left',
      'right-top',
    })!;
    expect(retained.axis, WorkbenchSplitAxis.horizontal);
    expect(retained.first!.columnId, 'left');
    expect(retained.second!.columnId, 'right-top');
    expect(retained.fraction, 0.48);
  });

  test('拖动内部分隔条不改变根分隔条与标签引用', () {
    final WorkbenchLayoutNode resized = referenceLayout.resizeAt(<int>[
      1,
    ], 0.37);
    expect(resized.fraction, 0.48);
    expect(resized.second!.fraction, 0.37);
    expect(resized.columnIds, referenceLayout.columnIds);
  });

  test('布局模板只保存分区序号与比例，不包含文档路径或标签', () {
    final WorkbenchLayoutTemplatePayload payload =
        WorkbenchLayoutTemplatePayload.fromSession(session());
    final String source = payload.encode();
    expect(source, isNot(contains('/documents/')));
    expect(source, isNot(contains('tab-left')));
    expect(source, isNot(contains('right-bottom')));
    final WorkbenchLayoutTemplatePayload decoded =
        WorkbenchLayoutTemplatePayload.decode(source);
    expect(decoded.layout!.columnIds, <String>['0', '1', '2']);
    expect(decoded.layout!.second!.axis, WorkbenchSplitAxis.vertical);
    expect(decoded.layout!.second!.fraction, 0.6);
  });
}
