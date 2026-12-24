import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {
  test('FTS5 与 trigram 索引随插入、更新、删除保持一致并通过完整性校验', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final db = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    addTearDown(db.close);
    final repo = SqliteAssistantRepository(db);

    await repo.createConversation(id: 'c1', title: '架构讨论', nowMs: 100);
    await repo.appendMessage(
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: '我们在 Café 讨论数据库迁移方案',
        createdMs: 1000,
      ),
      nowMs: 1000,
    );
    await repo.appendMessage(
      'c1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '建议先做增量索引回填',
        createdMs: 2000,
      ),
      nowMs: 2000,
    );

    // 拉丁变音折叠（unicode61 remove_diacritics 2）
    final cafe = await repo.searchConversationMessages(query: 'cafe');
    expect(cafe.route, 'fts');
    expect(cafe.hits.single.position, 1);

    // 中文 3 字及以上走 trigram
    final cjk3 = await repo.searchConversationMessages(query: '数据库迁移');
    expect(cjk3.route, 'trigram');
    expect(cjk3.hits.single.position, 1);

    // 中文 2 字自动回退 LIKE
    final cjk2 = await repo.searchConversationMessages(query: '迁移');
    expect(cjk2.route, 'like');
    expect(cjk2.hits.single.position, 1);

    // 更新消息触发器同步
    db.execute(
      "UPDATE messages SET payload=? WHERE conversation_id='c1' AND position=2",
      [
        jsonEncode(
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: '已替换为回滚校验步骤',
            createdMs: 2500,
          ).toJson(),
        ),
      ],
    );
    expect(
      (await repo.searchConversationMessages(query: '增量索引')).hits,
      isEmpty,
    );
    expect(
      (await repo.searchConversationMessages(query: '回滚校验')).hits.single.position,
      2,
    );

    // 完整性校验
    expect(
      () => db.execute("INSERT INTO messages_fts(messages_fts) VALUES('integrity-check')"),
      returnsNormally,
    );
    expect(
      () => db.execute(
        "INSERT INTO messages_fts_trigram(messages_fts_trigram) VALUES('integrity-check')",
      ),
      returnsNormally,
    );

    // 删除会话后同步清除索引
    await repo.deleteConversation('c1');
    expect((await repo.searchConversationMessages(query: '数据库迁移')).hits, isEmpty);
    expect(
      () => db.execute("INSERT INTO messages_fts(messages_fts) VALUES('integrity-check')"),
      returnsNormally,
    );
    expect(
      () => db.execute(
        "INSERT INTO messages_fts_trigram(messages_fts_trigram) VALUES('integrity-check')",
      ),
      returnsNormally,
    );
  });

  test('旧版 v8 空间库升级至 v9 时自动回填现有消息索引', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final path = p.join(root.path, 'legacy.db');
    final raw = sqlite3.open(path);
    raw.execute(
      'CREATE TABLE conversations(id TEXT PRIMARY KEY, position INTEGER NOT NULL, payload TEXT NOT NULL)',
    );
    raw.execute(
      'CREATE TABLE messages(conversation_id TEXT NOT NULL, position INTEGER NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(conversation_id, position))',
    );
    raw.execute(
      'INSERT INTO conversations VALUES (?, ?, ?)',
      [
        'c1',
        1,
        jsonEncode(
          const AssistantConversation(
            id: 'c1',
            title: '历史会话',
            createdMs: 10,
            updatedMs: 10,
          ).toJson(),
        ),
      ],
    );
    raw.execute(
      'INSERT INTO messages VALUES (?, ?, ?)',
      [
        'c1',
        1,
        jsonEncode(
          const AssistantMessage(
            role: AssistantRole.user,
            content: 'legacy deployment playbook 部署手册',
            createdMs: 100,
          ).toJson(),
        ),
      ],
    );
    raw.execute('PRAGMA user_version = 8');
    raw.close();

    final upgraded = NotemarkDatabase.openAiSpace(path);
    addTearDown(upgraded.close);
    final repo = SqliteAssistantRepository(upgraded);
    expect(
      (await repo.searchConversationMessages(query: 'playbook')).hits.single.conversationId,
      'c1',
    );
    expect(
      (await repo.searchConversationMessages(query: '部署手册')).hits.single.conversationId,
      'c1',
    );
  });

  test('布尔语法、OR 放宽重试、回声过滤、内部会话隔离与隐藏参数防护', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final db = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    addTearDown(db.close);
    final repo = SqliteAssistantRepository(db);

    await repo.createConversation(id: 'c1', title: '常规会话A', nowMs: 10);
    await repo.createConversation(id: 'c2', title: '常规会话B', nowMs: 20);
    await repo.createConversation(id: 'c1--sub--s1', title: '子代理', nowMs: 30);
    await repo.createConversation(id: 'team:t1:m1', title: '团队成员', nowMs: 40);

    await repo.appendMessage(
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: 'alpha token design',
        createdMs: 1000,
      ),
      nowMs: 1000,
    );
    // 回声消息：无正文，只调用历史检索工具
    await repo.appendMessage(
      'c1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        createdMs: 1001,
        toolCalls: [
          AssistantToolCall(
            id: 'e1',
            name: 'search_conversation_history',
            argumentsJson: '{"query":"zebra"}',
          ),
        ],
      ),
      nowMs: 1001,
    );
    // 含隐藏工具参数的消息
    await repo.appendMessage(
      'c2',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: 'beta finished',
        createdMs: 2000,
        toolCalls: [
          AssistantToolCall(
            id: 'h1',
            name: 'read',
            argumentsJson: '{"path":"hiddenNeedle"}',
          ),
        ],
      ),
      nowMs: 2000,
    );
    await repo.appendMessage(
      'c1--sub--s1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: 'alpha internal subagent note',
        createdMs: 3000,
      ),
      nowMs: 3000,
    );
    await repo.appendMessage(
      'team:t1:m1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: 'alpha internal team note',
        createdMs: 4000,
      ),
      nowMs: 4000,
    );

    // 默认排除内部会话
    final defaultRes = await repo.searchConversationMessages(query: 'alpha');
    expect(defaultRes.hits.map((h) => h.conversationId), ['c1']);

    // 显式 includeInternal 纳入子代理与团队会话
    final withInternal = await repo.searchConversationMessages(
      query: 'alpha',
      includeInternal: true,
    );
    expect(
      withInternal.hits.map((h) => h.conversationId).toSet(),
      {'c1', 'c1--sub--s1', 'team:t1:m1'},
    );

    // OR 放宽重试
    final relaxed = await repo.searchConversationMessages(query: 'alpha beta');
    expect(relaxed.relaxedFrom, 'alpha beta');
    expect(relaxed.hits.map((h) => h.conversationId).toSet(), {'c1', 'c2'});

    // 回声过滤
    expect((await repo.searchConversationMessages(query: 'zebra')).hits, isEmpty);

    // 隐藏工具参数不能被探测命中
    expect(
      (await repo.searchConversationMessages(
        query: 'hiddenNeedle',
        includeToolArguments: false,
      )).hits,
      isEmpty,
    );
    expect(
      (await repo.searchConversationMessages(
        query: 'hiddenNeedle',
        includeToolArguments: true,
      )).hits.single.conversationId,
      'c2',
    );
  });

  test('readMessageWindow 居中读取并在锚点缺失时吸附到最近消息', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final db = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    addTearDown(db.close);
    final repo = SqliteAssistantRepository(db);

    await repo.createConversation(id: 'c1', title: '长会话', nowMs: 1);
    for (var i = 1; i <= 10; i++) {
      await repo.appendMessage(
        'c1',
        AssistantMessage(role: AssistantRole.user, content: 'msg-$i', createdMs: i),
        nowMs: i,
      );
    }

    final win = await repo.readMessageWindow('c1', aroundPosition: 5, window: 2);
    expect(win, isNotNull);
    expect(win!.resolvedPosition, 5);
    expect(win.snappedFrom, isNull);
    expect(win.rows.map((r) => r.position), [3, 4, 5, 6, 7]);
    expect(win.messagesBefore, 2);
    expect(win.messagesAfter, 3);

    // 模拟删除中间消息后锚点吸附
    db.execute("DELETE FROM messages WHERE conversation_id='c1' AND position=5");
    final snapped = await repo.readMessageWindow('c1', aroundPosition: 5, window: 1);
    expect(snapped!.snappedFrom, 5);
    expect(snapped.resolvedPosition, 6);
    expect(snapped.rows.map((r) => r.position), [4, 6, 7]);
  });
}
