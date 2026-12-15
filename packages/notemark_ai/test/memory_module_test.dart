import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('记忆记录 JSON 往返', () {
    const AssistantMemoryRecord record = AssistantMemoryRecord(
      id: 'm1',
      conversationId: 'c1',
      kind: AssistantMemoryKind.fact,
      module: 'notes',
      text: '历史回复',
      objectRefs: <String>['code:lib/a.dart'],
      createdMs: 1,
    );
    final AssistantMemoryRecord restored = AssistantMemoryRecord.fromJson(
      record.toJson(),
    );
    expect(restored.id, 'm1');
    expect(restored.kind, AssistantMemoryKind.fact);
    expect(restored.module, 'notes');
    expect(restored.text, '历史回复');
    expect(restored.objectRefs, <String>['code:lib/a.dart']);
  });

  test('记忆副本保留项目标识，并可显式覆盖', () {
    const AssistantMemoryRecord record = AssistantMemoryRecord(
      id: 'm2',
      conversationId: 'c1',
      kind: AssistantMemoryKind.fact,
      module: 'notes',
      text: '归属记忆',
      createdMs: 1,
      projectId: 'p1',
    );
    expect(record.copyWith(text: '改写').projectId, 'p1');
    expect(record.copyWith(projectId: 'p2').projectId, 'p2');
    expect(record.projectId, 'p1');
  });

  test('记忆模块带上项目归属与说明', () {
    const AssistantMemoryModule module = AssistantMemoryModule(
      id: 'm-1',
      name: '研发/编辑器',
      updatedMs: 5,
      projectId: 'p1',
      summary: '编辑器与文档渲染',
    );
    final Map<String, dynamic> json = module.toJson();
    expect(json['projectId'], 'p1');
    expect(json['summary'], '编辑器与文档渲染');

    final AssistantMemoryModule copy = module.copyWith(
      updatedMs: 9,
      summary: '新的说明',
    );
    expect(copy.projectId, 'p1');
    expect(copy.name, '研发/编辑器');
    expect(copy.updatedMs, 9);
    expect(copy.summary, '新的说明');
  });

  test('模块归类的认知对象随模块保存，副本可覆盖', () {
    const AssistantMemoryModule module = AssistantMemoryModule(
      id: 'm-2',
      name: '研发/编辑器',
      updatedMs: 6,
      projectId: 'p1',
      objectRefs: <String>['code:lib/persist/session_store.dart'],
    );
    expect(module.toJson()['objectRefs'], <String>[
      'code:lib/persist/session_store.dart',
    ]);
    expect(module.copyWith(name: '研发').objectRefs, module.objectRefs);
    expect(
      module.copyWith(objectRefs: const <String>['code:x']).objectRefs,
      <String>['code:x'],
    );

    const AssistantMemoryModule empty = AssistantMemoryModule(
      id: 'm-3',
      name: '运营',
      updatedMs: 1,
    );
    expect(empty.objectRefs, isEmpty);
    expect(empty.toJson()['objectRefs'], isEmpty);
  });

  test('模块路径规范形式去掉首尾与重复分隔符', () {
    expect(normalizeMemoryModulePath(r' 研发\编辑器 / 渲染 '), '研发/编辑器/渲染');
    expect(normalizeMemoryModulePath('/研发//编辑器/'), '研发/编辑器');
    expect(normalizeMemoryModulePath('   '), '');
  });
}
