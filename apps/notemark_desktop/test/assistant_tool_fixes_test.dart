import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

/// 实机验证中发现的五处缺陷的回归测试。
void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late DesktopToolExecutor executor;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fix_');
    paths = NotemarkV2PathsImpl(root.path);
    NotemarkDatabase.openSpace(paths.databaseFile('s1')).close();
    executor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.fullAccess,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<String> call(String name, [Map<String, dynamic>? args]) =>
      executor.execute(
        AssistantToolCall(
          id: 'c1',
          name: name,
          argumentsJson: jsonEncode(args ?? <String, dynamic>{}),
        ),
      );

  Map<String, dynamic> decode(String raw) =>
      jsonDecode(raw) as Map<String, dynamic>;

  test('缺陷1 修复：read_documents 只返回文档', () async {
    await call('create_note', <String, dynamic>{'title': '笔记甲'});
    await call('create_library_item', <String, dynamic>{'title': '文档乙'});

    final Map<String, dynamic> result = decode(
      await call('read_library_items'),
    );
    final List<dynamic> items = result['items'] as List<dynamic>;
    expect(items, hasLength(1));
    expect((items.first as Map<String, dynamic>)['title'], '文档乙');
    expect((items.first as Map<String, dynamic>)['kind'], 'document');
  });

  test('缺陷2 修复：id 前缀按类型区分', () async {
    final String noteRaw = await call('create_note', <String, dynamic>{
      'title': 'N',
    });
    final String docRaw = await call('create_library_item', <String, dynamic>{
      'title': 'D',
    });
    final String todoRaw = await call('create_todo', <String, dynamic>{
      'title': 'T',
    });

    final String noteId = decode(noteRaw)['id'] as String;
    final String docId = decode(docRaw)['id'] as String;
    final String todoId = decode(todoRaw)['id'] as String;

    expect(noteId, startsWith('note-'));
    expect(docId, startsWith('document-'));
    expect(todoId, startsWith('todo-'));
  });

  test('缺陷5 修复：列表工具返回可区分的空结果', () async {
    for (final String tool in <String>[
      'read_library_items',
      'read_notes',
      'read_todos',
      'list_tags',
      'list_attachments',
      'list_conversations',
    ]) {
      final Map<String, dynamic> result = decode(await call(tool));
      expect(result['ok'], isTrue, reason: '$tool 应返回 ok');
      expect(result['count'], isA<int>(), reason: '$tool 应返回 count');
      expect(result['items'], isA<List<dynamic>>(), reason: '$tool 应返回 items');
      expect(
        result['count'],
        (result['items'] as List<dynamic>).length,
        reason: '$tool 的 count 应与 items 长度一致',
      );
    }
  });

  test('缺陷5 修复：非空结果同样带 count', () async {
    await call('create_note', <String, dynamic>{'title': '甲'});
    await call('create_note', <String, dynamic>{'title': '乙'});
    final Map<String, dynamic> result = decode(await call('read_notes'));
    expect(result['ok'], isTrue);
    expect(result['count'], 2);
    expect(result['scope'], 'content');
  });

  test('缺陷4 修复：web_fetch 失败返回结构化错误而非抛异常', () async {
    // 使用必然失败的地址（非法 scheme 会被 fetcher 拒绝）
    final String raw = await call('web_fetch', <String, dynamic>{
      'url': 'not-a-url',
    });
    final Map<String, dynamic> result = decode(raw);
    expect(result['ok'], isFalse);
    expect(result['scope'], 'web_page');
    expect(result['error'], isA<String>());
  });
}
