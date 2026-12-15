import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  test('本地工具可创建、读取并追加笔记', () async {
    final Directory root = Directory.systemTemp.createTempSync('notemark_ai_');
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      allowWrites: true,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    final String created = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'create_note',
        argumentsJson: '{"title":"测试笔记","body":"第一行"}',
      ),
    );
    final Map<String, dynamic> createdJson =
        jsonDecode(created) as Map<String, dynamic>;
    final String id = createdJson['id'] as String;

    final Map<String, dynamic> read =
        jsonDecode(
              await executor.execute(
                AssistantToolCall(
                  id: 'c2',
                  name: 'read_note',
                  argumentsJson: jsonEncode(<String, dynamic>{'id': id}),
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(read['title'], '测试笔记');
    expect(read['body'], '第一行');

    await executor.execute(
      AssistantToolCall(
        id: 'c3',
        name: 'append_note',
        argumentsJson: jsonEncode(<String, dynamic>{'id': id, 'text': '第二行'}),
      ),
    );
    final Map<String, dynamic> updated =
        jsonDecode(
              await executor.execute(
                AssistantToolCall(
                  id: 'c4',
                  name: 'read_note',
                  argumentsJson: jsonEncode(<String, dynamic>{'id': id}),
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(updated['body'], '第一行\n第二行');

    // create_note 创建的是笔记，通过 read_notes 校验
    // （read_documents 现在只返回 document 类型）。
    final Map<String, dynamic> list =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'c5',
                  name: 'read_notes',
                  argumentsJson: '{}',
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(list['ok'], isTrue);
    expect(list['count'], 1);
    expect(list['items'], hasLength(1));
  });

  test('文档、待办、标签与会话工具', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_tools_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final SqliteAssistantRepository conversations = SqliteAssistantRepository(
      database,
    );
    await conversations.createConversation(id: 'c1', title: '会话', nowMs: 1);
    await conversations.appendMessage(
      'c1',
      const AssistantMessage(role: AssistantRole.user, content: '你好'),
      nowMs: 2,
    );
    // 目录只能从界面创建，工具侧没有建文件夹入口：夹具直接写一行文件夹行。
    await SqliteContentRepository(database).insert(
      const ContentEntity(
        id: 'f1',
        kind: ContentKind.folder,
        title: '文件夹',
        createdMs: 1,
        updatedMs: 1,
      ),
    );
    database.close();

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      allowWrites: true,
      clock: () => DateTime.fromMillisecondsSinceEpoch(2000),
    );

    final Map<String, dynamic> doc =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'd1',
                  name: 'create_library_item',
                  argumentsJson: '{"title":"文档","body":"正文"}',
                ),
              ),
            )
            as Map<String, dynamic>;
    final String docId = doc['id'] as String;

    await executor.execute(
      AssistantToolCall(
        id: 'd2',
        name: 'rename_content',
        argumentsJson: jsonEncode(<String, dynamic>{
          'id': docId,
          'title': '新标题',
        }),
      ),
    );
    await executor.execute(
      AssistantToolCall(
        id: 'd3',
        name: 'write_library_item',
        argumentsJson: jsonEncode(<String, dynamic>{
          'id': docId,
          'body': '新正文',
        }),
      ),
    );
    final Map<String, dynamic> moved =
        jsonDecode(
              await executor.execute(
                AssistantToolCall(
                  id: 'd4',
                  name: 'move_content',
                  argumentsJson: jsonEncode(<String, dynamic>{
                    'id': docId,
                    'parentId': 'f1',
                  }),
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(moved['parentId'], 'f1');
    final Map<String, dynamic> read =
        jsonDecode(
              await executor.execute(
                AssistantToolCall(
                  id: 'd5',
                  name: 'read_library_item',
                  argumentsJson: jsonEncode(<String, dynamic>{'id': docId}),
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(read['title'], '新标题');
    expect(read['body'], '新正文');

    final Map<String, dynamic> todo =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 't1',
                  name: 'create_todo',
                  argumentsJson: '{"title":"待办"}',
                ),
              ),
            )
            as Map<String, dynamic>;
    final String todoId = todo['id'] as String;
    await executor.execute(
      AssistantToolCall(
        id: 't2',
        name: 'set_todo_completed',
        argumentsJson: jsonEncode(<String, dynamic>{
          'id': todoId,
          'completed': true,
        }),
      ),
    );
    final Map<String, dynamic> todoRead =
        jsonDecode(
              await executor.execute(
                AssistantToolCall(
                  id: 't3',
                  name: 'read_todo',
                  argumentsJson: jsonEncode(<String, dynamic>{'id': todoId}),
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(todoRead['completed'], isTrue);

    final Map<String, dynamic> tagsJson =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'l1',
                  name: 'list_tags',
                  argumentsJson: '{}',
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(tagsJson['ok'], isTrue);
    expect(tagsJson['items'], isA<List<dynamic>>());

    final Map<String, dynamic> filesJson =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'l2',
                  name: 'list_attachments',
                  argumentsJson: '{}',
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(filesJson['ok'], isTrue);
    expect(filesJson['items'], isA<List<dynamic>>());

    final Map<String, dynamic> convJson =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'c1',
                  name: 'list_conversations',
                  argumentsJson: '{}',
                ),
              ),
            )
            as Map<String, dynamic>;
    expect(convJson['ok'], isTrue);
    expect(convJson['count'], 1);
    expect(convJson['items'], hasLength(1));
    final List<dynamic> history =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'c2',
                  name: 'read_conversation_history',
                  argumentsJson: '{}',
                ),
              ),
            )
            as List<dynamic>;
    expect(history, hasLength(1));

    await executor.execute(
      AssistantToolCall(
        id: 'd6',
        name: 'delete_content',
        argumentsJson: jsonEncode(<String, dynamic>{'id': docId}),
      ),
    );
    final String deletedRead = await executor.execute(
      AssistantToolCall(
        id: 'd7',
        name: 'read_library_item',
        argumentsJson: jsonEncode(<String, dynamic>{'id': docId}),
      ),
    );
    expect(deletedRead, contains('未找到文档'));
  });

  test('宿主工具目录只保留领域能力与统一子代理入口', () {
    final Set<String> names = <String>{
      for (final AssistantTool tool in desktopAssistantTools) tool.name,
    };
    expect(names, contains('sub_agent'));
    for (final String removed in <String>[
      'read_file',
      'write_file',
      'search_files',
      'read_webpage',
      'run_sub_agent',
      'delegate_tasks',
      'manage_sub_agents',
      'read_sub_agent_activity',
      'read_sub_agent_report',
      'send_sub_agent_message',
    ]) {
      expect(names, isNot(contains(removed)), reason: removed);
    }
  });

  test('工具职责清单覆盖全部工具', () {
    final Set<String> names = <String>{
      for (final AssistantTool tool in desktopAssistantTools) tool.name,
    };
    expect(desktopToolSpecs, hasLength(desktopAssistantTools.length));
    expect(desktopToolSpecsByName, hasLength(names.length));
    expect(desktopToolSpecsByName['write_note']?.mutating, isTrue);
    expect(
      desktopToolSpecsByName['read_library_item']?.readOnlyForSubAgent,
      isTrue,
    );
    expect(desktopToolSpecsByName['web_fetch']?.mutating, isFalse);
  });
}
