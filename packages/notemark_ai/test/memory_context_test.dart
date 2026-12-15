import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AssistantMemoryRecord _record(
  String id, {
  String text = '普通记忆',
  AssistantMemoryKind kind = AssistantMemoryKind.fact,
  String module = '',
  String projectId = '',
  List<String> objectRefs = const <String>[],
}) => AssistantMemoryRecord(
  id: id,
  conversationId: 'c1',
  kind: kind,
  module: module,
  text: text,
  createdMs: 1,
  projectId: projectId,
  turnId: 't1',
  objectRefs: objectRefs,
);

void main() {
  test('注入上下文排除模块目录并保留选定 ID', () {
    final ({String text, List<String> ids}) built =
        AssistantMemoryContext.build(<AssistantMemoryRecord>[
          _record('m1', text: '偏好深色主题'),
          _record('mod', kind: AssistantMemoryKind.module, module: '笔记'),
          _record(
            'decision',
            kind: AssistantMemoryKind.decision,
            text: '决定使用本地存储',
            objectRefs: <String>['code:lib/storage.dart'],
          ),
          _record('m2', text: '使用本地存储'),
        ]);
    final List<dynamic> items = jsonDecode(built.text) as List<dynamic>;
    expect(items, hasLength(3));
    expect(built.ids, <String>['m1', 'decision', 'm2']);
    expect(built.text, contains('偏好深色主题'));
    expect(built.text, contains('决定使用本地存储'));
    expect(built.text, contains('code:lib/storage.dart'));
    expect(built.text, isNot(contains('"mod"')));
  });

  test('单条正文超限时按 Unicode 字符截断', () {
    final ({String text, List<String> ids}) built =
        AssistantMemoryContext.build(<AssistantMemoryRecord>[
          _record('long', text: '😀' * 900),
        ], maxRecordCharacters: 10);
    final List<dynamic> items = jsonDecode(built.text) as List<dynamic>;
    final String text =
        (items.single as Map<String, dynamic>)['text'] as String;
    expect(text.runes.length, 11);
    expect(text.endsWith('…'), isTrue);
  });

  test('总预算不足时停止追加并遵守条数上限', () {
    final ({String text, List<String> ids}) counted =
        AssistantMemoryContext.build(<AssistantMemoryRecord>[
          for (var index = 0; index < 12; index++)
            _record('m$index', text: '记忆内容 $index', module: '项目'),
        ]);
    expect(counted.ids, hasLength(8));

    final ({String text, List<String> ids}) budgeted =
        AssistantMemoryContext.build(<AssistantMemoryRecord>[
          _record('a', text: 'x' * 200),
          _record('b', text: 'y' * 200),
        ], maxCharacters: 120);
    expect(budgeted.ids, isEmpty);
    expect(budgeted.text, isEmpty);
  });

  test('空输入返回空串', () {
    final ({String text, List<String> ids}) built =
        AssistantMemoryContext.build(const <AssistantMemoryRecord>[]);
    expect(built.text, isEmpty);
    expect(built.ids, isEmpty);
  });
}
