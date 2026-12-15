import 'package:test/test.dart';
import 'package:notemark_core/notemark_core.dart';

void main() {
  group('ContentEntity', () {
    test('JSON 往返保持字段', () {
      const ContentEntity entity = ContentEntity(
        id: 'doc-1',
        kind: ContentKind.document,
        title: '架构笔记',
        parentId: 'folder-1',
        orderIndex: 3,
        createdMs: 1000,
        updatedMs: 2000,
        icon: '📘',
        metadata: <String, dynamic>{'tags': <String>['架构', 'Dart']},
      );

      final ContentEntity restored = ContentEntity.fromJson(entity.toJson());

      expect(restored.id, entity.id);
      expect(restored.kind, ContentKind.document);
      expect(restored.title, entity.title);
      expect(restored.parentId, 'folder-1');
      expect(restored.orderIndex, 3);
      expect(restored.metadata['tags'], <String>['架构', 'Dart']);
    });

    test('未知种类回退为 unknown', () {
      expect(ContentKind.fromWire('something-new'), ContentKind.unknown);
      expect(ContentKind.fromWire(null), ContentKind.unknown);
    });

    test('copyWith 可清空父级', () {
      const ContentEntity entity = ContentEntity(
        id: 'a',
        kind: ContentKind.note,
        title: 't',
        parentId: 'p',
        createdMs: 1,
        updatedMs: 2,
      );
      expect(entity.copyWith(clearParent: true).parentId, isNull);
    });
  });

  group('SpaceDescriptor', () {
    test('规范化路径大小写与分隔符', () {
      const SpaceDescriptor space = SpaceDescriptor(
        id: 's',
        name: 'n',
        rootPath: r'C:\Users\Me\Docs\Space\',
      );
      expect(space.normalizedPath, 'c:/users/me/docs/space');
    });
  });

  test('TodoItem JSON 往返', () {
    const TodoItem item = TodoItem(
      id: 't1',
      projectId: 'p1',
      title: '写测试',
      orderIndex: 2,
      completed: true,
      createdMs: 10,
      updatedMs: 20,
    );
    final TodoItem restored = TodoItem.fromJson(item.toJson());
    expect(restored.id, 't1');
    expect(restored.completed, isTrue);
    expect(restored.orderIndex, 2);
  });
}