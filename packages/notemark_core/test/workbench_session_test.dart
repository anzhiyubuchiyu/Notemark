import 'package:test/test.dart';
import 'package:notemark_core/notemark_core.dart';

WorkbenchTab _tab(
  String id,
  String path, {
  String? title,
  String? groupId,
}) {
  return WorkbenchTab(
    id: id,
    path: path,
    title: title ?? '标签 $id',
    groupId: groupId,
    createdMs: 1,
  );
}

void main() {
  test('标签会话编解码往返保留分栏、分组与活动项', () {
    final WorkbenchSession session = WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: 'c1',
          tabs: <WorkbenchTab>[
            _tab('t1', '/', title: '工作台'),
            _tab('t2', '/documents/abc', title: '设计稿', groupId: 'g1'),
          ],
          activeTabId: 't2',
          flex: 2,
        ),
        WorkbenchColumn(
          id: 'c2',
          tabs: <WorkbenchTab>[_tab('t3', '/todos', title: '待办')],
          activeTabId: 't3',
        ),
      ],
      groups: const <WorkbenchTabGroup>[
        WorkbenchTabGroup(id: 'g1', name: '写作', colorValue: 0xFF10B981),
      ],
      activeColumnId: 'c2',
      savedMs: 42,
    );

    final String encoded = WorkbenchTabsSessionCodec.encode(session);
    final WorkbenchSession decoded = WorkbenchTabsSessionCodec.decode(encoded);

    expect(decoded.columns, hasLength(2));
    expect(decoded.activeColumnId, 'c2');
    expect(decoded.columns.first.flex, 2);
    expect(decoded.columns.first.activeTabId, 't2');
    expect(decoded.columns.first.tabs[1].groupId, 'g1');
    expect(decoded.groups.single.name, '写作');
    expect(decoded.savedMs, 42);
    expect(decoded.tabCount, 3);
  });

  test('规范化丢弃重复标签、空栏与失效分组引用', () {
    final WorkbenchSession session = WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: 'c1',
          tabs: <WorkbenchTab>[
            _tab('t1', '/', title: ''),
            _tab('t1', '/documents/1'),
            _tab('t2', '/todos', groupId: 'missing'),
          ],
          activeTabId: 't1',
          flex: 99,
        ),
        const WorkbenchColumn(id: 'c2', tabs: <WorkbenchTab>[], activeTabId: ''),
      ],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: 'c2',
    );

    final WorkbenchSession normalized = session.normalized();

    expect(normalized.columns, hasLength(2));
    expect(normalized.columns.first.tabs, hasLength(2));
    expect(normalized.columns.first.tabs.first.title, '工作台');
    expect(normalized.columns.first.tabs.last.groupId, isNull);
    expect(normalized.columns.first.flex, 6);
    expect(normalized.columns.last.tabs, isEmpty);
    expect(normalized.activeColumnId, 'c2');
  });

  test('空会话与旧版本解码边界', () {
    expect(WorkbenchTabsSessionCodec.decodeOrNull('不是 JSON'), isNull);
    expect(
      WorkbenchTabsSessionCodec.decodeOrNull(
        '{"version":1,"columns":[],"groups":[],"activeColumnId":""}',
      ),
      isNull,
    );
    expect(
      () => WorkbenchTabsSessionCodec.decode(
        '{"version":99,"columns":[],"groups":[],"activeColumnId":""}',
      ),
      throwsFormatException,
    );
  });

  test('按路径推断页面类型', () {
    expect(WorkbenchTabKind.fromPath('/'), WorkbenchTabKind.dashboard);
    expect(WorkbenchTabKind.fromPath('/documents'), WorkbenchTabKind.documents);
    expect(WorkbenchTabKind.fromPath('/documents/abc'), WorkbenchTabKind.document);
    expect(WorkbenchTabKind.fromPath('/conversations'), WorkbenchTabKind.assistant);
    expect(WorkbenchTabKind.fromPath('/unknown-page'), WorkbenchTabKind.unknown);
  });

  test('布局模板载荷只保存分栏结构与权重', () {
    final WorkbenchSession session = WorkbenchSession(
      columns: <WorkbenchColumn>[
        const WorkbenchColumn(id: 'c1', tabs: <WorkbenchTab>[], activeTabId: '', flex: 2),
        const WorkbenchColumn(id: 'c2', tabs: <WorkbenchTab>[], activeTabId: '', flex: 3),
      ],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: 'c2',
    );

    final WorkbenchLayoutTemplatePayload payload = WorkbenchLayoutTemplatePayload.fromSession(session);
    expect(payload.columnFlex, <int>[2, 3]);
    expect(payload.activeColumnIndex, 1);

    final WorkbenchLayoutTemplatePayload decoded = WorkbenchLayoutTemplatePayload.decode(payload.encode());
    expect(decoded.columnFlex, <int>[2, 3]);
    expect(decoded.activeColumnIndex, 1);
    expect(
      () => WorkbenchLayoutTemplatePayload.decode('{"columnFlex":[]}'),
      throwsFormatException,
    );
  });

  test('固定标签排在最左、清空分组并保留持久化状态', () {
    final WorkbenchSession session = WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: 'c1',
          tabs: <WorkbenchTab>[
            _tab('a', '/'),
            WorkbenchTab(
              id: 'b',
              path: '/todos',
              title: '待办',
              pinned: true,
              groupId: 'g1',
              createdMs: 1,
            ),
            _tab('c', '/settings'),
          ],
          activeTabId: 'a',
        ),
      ],
      groups: const <WorkbenchTabGroup>[
        WorkbenchTabGroup(id: 'g1', name: '写作', colorValue: 0xFF10B981),
      ],
      activeColumnId: 'c1',
    );

    final WorkbenchSession normalized = session.normalized();
    expect(
      normalized.columns.single.tabs.map((WorkbenchTab tab) => tab.id),
      <String>['b', 'a', 'c'],
    );
    expect(normalized.columns.single.tabs.first.pinned, isTrue);
    expect(normalized.columns.single.tabs.first.groupId, isNull);

    final WorkbenchSession decoded = WorkbenchTabsSessionCodec.decode(
      WorkbenchTabsSessionCodec.encode(session),
    );
    expect(decoded.findTab('b')?.pinned, isTrue);
    expect(
      decoded.columns.single.tabs.map((WorkbenchTab tab) => tab.id),
      <String>['b', 'a', 'c'],
    );
  });
}