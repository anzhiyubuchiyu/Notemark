import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  late DesktopToolExecutor executor;
  late SqliteAssistantRepository conversations;

  setUp(() async {
    final root = Directory.systemTemp.createTempSync('conversation_tools_');
    addTearDown(() => root.deleteSync(recursive: true));
    final paths = NotemarkV2PathsImpl(root.path);
    final db = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    addTearDown(db.close);
    conversations = SqliteAssistantRepository(db);
    await conversations.createConversation(id: 'c1', title: 'Aa%_', nowMs: 1);
    executor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      contentDatabaseProvider: (_) => db,
      aiDatabaseProvider: (_) => db,
    );
  });

  Future<Map<String, dynamic>> call(
    String name,
    Map<String, dynamic> args,
  ) async {
    final raw = await executor.execute(
      AssistantToolCall(
        id: 'test',
        name: name,
        argumentsJson: jsonEncode(args),
      ),
    );
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  test('会话按标题字面量搜索，先过滤全库再按列表顺序分页', () async {
    for (var i = 2; i <= 105; i++) {
      await conversations.createConversation(
        id: 'c$i',
        title: i == 2 ? '旧 aA%_ 会话' : 'aa$i',
        nowMs: i,
      );
    }
    final args = {'action': 'search', 'query': 'aa%_', 'limit': 1};
    final first = await call('list_conversations', args);
    expect(first['ok'], isTrue);
    expect(first['count'], 1);
    expect(first['offset'], 0);
    expect(first['items'].single['id'], 'c2');
    expect(first['hasMore'], isTrue);
    expect(first['nextOffset'], 1);
    final last = await call('list_conversations', {
      ...args,
      'offset': first['nextOffset'],
    });
    expect(last['items'].single['id'], 'c1');
    expect(last['hasMore'], isFalse);
    final list = await call('list_conversations', {'limit': 1, 'offset': 104});
    expect(list, {...last, 'offset': 104});
  });

  test('历史保留消息位置、工具调用与错误，先按工具和角色筛选再分页', () async {
    const messages = [
      AssistantMessage(role: AssistantRole.user, content: '问题'),
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '查询',
        createdMs: 20,
        reasoning: '内部思考',
        providerMetadata: {'pi': '私有响应'},
        toolCalls: [
          AssistantToolCall(
            id: 'a',
            name: 'read',
            argumentsJson: '{"path":"配置"}',
          ),
          AssistantToolCall(id: 'b', name: 'ls', argumentsJson: '{}'),
        ],
      ),
      AssistantMessage(
        role: AssistantRole.tool,
        toolCallId: 'a',
        toolName: 'read',
        providerMetadata: {'isError': true, 'exitCode': 2},
        content: '文件不存在',
        createdMs: 21,
      ),
      AssistantMessage(
        role: AssistantRole.tool,
        toolCallId: 'b',
        toolName: 'ls',
        content: '{"ok":false}',
      ),
      AssistantMessage(
        role: AssistantRole.system,
        content: '失败',
        isErrorNotice: true,
      ),
      AssistantMessage(
        role: AssistantRole.system,
        content: '截断',
        isTruncationNotice: true,
      ),
    ];
    for (final message in messages) {
      await conversations.appendMessage('c1', message, nowMs: 100);
    }
    const name = 'read_conversation_history';
    final all = await call(name, {});
    expect(all['conversationId'], 'c1');
    expect(all['count'], 6);
    for (final private in ['内部思考', '私有响应', '配置', '文件不存在']) {
      expect(jsonEncode(all), isNot(contains(private)));
    }
    final page = await call(name, {'toolName': 'read', 'limit': 1});
    expect(page['hasMore'], isTrue);
    expect(page['nextOffset'], 1);
    final item = page['items'].single;
    expect(item['content'], '查询');
    expect(item['position'], 2);
    expect(item['createdMs'], 20);
    expect(item['toolCalls'].first, {'id': 'a', 'name': 'read'});
    final result = await call(name, {'toolName': 'read', 'offset': 1});
    expect(result['items'].single['toolCallId'], 'a');
    expect(result['items'].single['toolName'], 'read');
    expect(result['items'].single['createdMs'], 21);
    expect(result['items'].single['isError'], isTrue);
    expect(result['items'].single['exitCode'], 2);
    final errors = await call(name, {'errorsOnly': true});
    expect(errors['count'], 3);
    expect(errors['items'].last['isErrorNotice'], isTrue);
    final filtered = await call(name, {
      'role': 'tool',
      'toolCallId': 'a',
      'errorsOnly': true,
    });
    expect(filtered['items'], result['items']);
    final mismatch = await call(name, {'toolName': 'ls', 'toolCallId': 'a'});
    expect(mismatch['items'], isEmpty);
  });

  test('历史按编码后整页字节数限制，续读长消息不丢字符或跳过下一条', () async {
    final long = '甲🙂"\n' * 1700;
    for (final body in [long, '结束', '尾' * 250, '标' * 250]) {
      await conversations.appendMessage(
        'c1',
        AssistantMessage(role: AssistantRole.user, content: body),
        nowMs: 1,
      );
    }
    final args = {'maxBytes': 1024, 'role': 'user'};
    final content = <int, String>{};
    var pages = 0;
    var offset = 0;
    var contentOffset = 0;
    while (true) {
      expect(++pages, lessThan(40));
      final page = await call('read_conversation_history', {
        ...args,
        'offset': offset,
        'contentOffset': contentOffset,
      });
      expect(utf8.encode(jsonEncode(page)).length, lessThanOrEqualTo(1024));
      expect(page['items'], isNotEmpty);
      for (final item in page['items']) {
        final part = item['content'] as String;
        expect(utf8.decode(utf8.encode(part)), part);
        final key = item['position'] as int;
        content[key] = (content[key] ?? '') + part;
      }
      if (page['hasMore'] == false) break;
      offset = page['nextOffset'] as int;
      contentOffset = (page['nextContentOffset'] as int?) ?? 0;
    }
    expect(content, {1: long, 2: '结束', 3: '尾' * 250, 4: '标' * 250});
  });

  test('按需读取参数与结果，脱敏先于分页，权限关闭时只保留调用关系', () async {
    final prompt = '普通内容 Bearer privateValue，password=hunter12';
    final argument = jsonEncode({
      'headers': {
        'Authorization': 'Bearer privateAccess',
        'Cookie': 'session=customer',
      },
      'inputs': [
        {'api_key': 'privateApi', 'password': 'privatePassword', 'path': '项目'},
      ],
      'token': 'privateToken',
      'reasoning': 'privateThinking',
    });
    final result = jsonEncode({
      'ok': true,
      'data': '成功',
      'access_token': 'privateResult',
    });
    final messages = [
      AssistantMessage(role: AssistantRole.user, content: prompt),
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        toolCalls: [
          AssistantToolCall(
            id: 'read1',
            name: 'read_note',
            argumentsJson: argument,
          ),
        ],
      ),
      AssistantMessage(
        role: AssistantRole.tool,
        content: result,
        toolName: 'read_note',
        toolCallId: 'read1',
      ),
    ];
    for (final message in messages) {
      await conversations.appendMessage('c1', message, nowMs: 100);
    }
    const args = {'includeToolArguments': true, 'includeToolResults': true};
    const name = 'read_conversation_history';
    final history = await call(name, args);
    expect(history['items'][0]['content'], contains('普通内容'));
    final arguments =
        history['items'][1]['toolCalls'].single['arguments'] as String;
    expect(jsonDecode(arguments)['inputs'].single['path'], '项目');
    expect(jsonDecode(history['items'][2]['content'])['data'], '成功');
    expect(jsonEncode(history), isNot(matches('private|hunter12|customer')));
    executor = DesktopToolExecutor(
      paths: executor.paths,
      spaceId: 's1',
      conversationId: 'c1',
      aiDatabaseProvider: executor.aiDatabaseProvider,
      contentDatabaseProvider: executor.contentDatabaseProvider,
      dataPermissions: const AssistantDataPermissions(read: {}),
    );
    final restricted = await call(name, args);
    expect(restricted['items'][2]['toolCallId'], 'read1');
    expect(jsonEncode(restricted), isNot(matches('成功|项目')));
  });

  test('参数和结果超过页预算也可连续拼接，不返回鉴权头', () async {
    final original = jsonEncode({'path': '文🙂' * 400});
    final output = '输出' * 450;
    final messages = [
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '读取',
        toolCalls: [
          AssistantToolCall(id: 'x', name: 'read', argumentsJson: original),
        ],
      ),
      AssistantMessage(
        role: AssistantRole.tool,
        toolCallId: 'x',
        toolName: 'read',
        content: 'Authorization: Bearer leaked-value\n$output',
      ),
    ];
    for (final message in messages) {
      await conversations.appendMessage('c1', message, nowMs: 1);
    }
    final args = <String, dynamic>{
      'maxBytes': 1024,
      'includeToolArguments': true,
      'includeToolResults': true,
    };
    final arguments = StringBuffer();
    final results = StringBuffer();
    for (var pageNumber = 0; pageNumber < 30; pageNumber++) {
      final page = await call('read_conversation_history', args);
      expect(page['ok'], isTrue, reason: page.toString());
      expect(utf8.encode(jsonEncode(page)).length, lessThanOrEqualTo(1024));
      for (final item in page['items']) {
        if (item['role'] == 'tool') {
          results.write(item['content']);
        } else {
          arguments.write(item['toolCalls'].single['arguments']);
        }
      }
      if (page['hasMore'] == false) break;
      args['offset'] = page['nextOffset'];
      args['contentOffset'] = page['nextContentOffset'] ?? 0;
    }
    expect(arguments.toString(), original);
    expect(results.toString(), endsWith(output));
    expect(results.toString(), isNot(contains('leaked-value')));
  });

  test('无效查询和无效续读位置均返回可区分的错误', () async {
    const name = 'read_conversation_history';
    await conversations.appendMessage(
      'c1',
      const AssistantMessage(role: AssistantRole.user, content: '🙂'),
      nowMs: 1,
    );
    for (final (tool, arguments) in [
      ('list_conversations', {'action': 'search', 'query': ' '}),
      ('list_conversations', {'action': 'search'}),
      ('list_conversations', {'offset': -1}),
      ('list_conversations', {'limit': 'x'}),
      (name, {'limit': 0}),
      (name, {'role': 'any'}),
      (name, {'maxBytes': 80000}),
      (name, {'includeToolResults': 'true'}),
      (name, {'contentOffset': 1}),
      (name, {'contentOffset': 100}),
    ]) {
      final result = await call(tool, arguments);
      expect(result['ok'], isFalse, reason: arguments.toString());
      expect(result['code'], 'invalid_arguments');
      expect(result['retriable'], isFalse);
      expect(result['error'], isNotEmpty);
    }
    final missing = await call(name, {'conversationId': 'missing'});
    expect(missing['code'], 'not_found');
    final empty = await call(name, {'offset': 20});
    expect(empty['items'], isEmpty);
    expect(empty['hasMore'], isFalse);
  });

  test('损坏参数不会回退为默认会话读取，关闭的工具详情不可见', () async {
    const name = 'read_conversation_history';
    for (final message in const [
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '调用',
        toolCalls: [
          AssistantToolCall(
            id: 'd',
            name: 'read',
            argumentsJson: '{"path":"隐藏路径"}',
          ),
        ],
      ),
      AssistantMessage(
        role: AssistantRole.tool,
        toolName: 'read',
        toolCallId: 'd',
        content: '隐藏结果',
      ),
    ]) {
      await conversations.appendMessage('c1', message, nowMs: 100);
    }
    executor = DesktopToolExecutor(
      paths: executor.paths,
      spaceId: 's1',
      conversationId: 'c1',
      aiDatabaseProvider: executor.aiDatabaseProvider,
      contentDatabaseProvider: executor.contentDatabaseProvider,
      disabledToolNames: {'read'},
    );
    final restricted = await call(name, {
      'includeToolArguments': true,
      'includeToolResults': true,
    });
    expect(restricted['items'].last['toolCallId'], 'd');
    expect(jsonEncode(restricted), isNot(contains('隐藏')));
    final raw = await executor.execute(
      const AssistantToolCall(id: 'test', name: name, argumentsJson: '{broken'),
    );
    expect(jsonDecode(raw)['code'], 'invalid_arguments');
  });

  test('标题及消息正文中的思考标记、私钥和已配置密钥在分片前清除', () async {
    await conversations.renameConversation('c1', '标题 sk-sample004', nowMs: 10);
    executor = DesktopToolExecutor(
      paths: executor.paths,
      spaceId: 's1',
      conversationId: 'c1',
      aiDatabaseProvider: executor.aiDatabaseProvider,
      contentDatabaseProvider: executor.contentDatabaseProvider,
      currentConfig: () => const AiProviderConfig(
        providerId: 'example',
        protocol: AiProtocol.responses,
        baseUrl: '',
        model: 'example',
        apiKey: 'sample-secret',
      ),
    );
    await conversations.appendMessage(
      'c1',
      AssistantMessage(
        role: AssistantRole.assistant,
        content:
            '<think>不可见思考</think>保留正文 sample-secret\n'
            '-----BEGIN PRIVATE KEY-----\n不可见密钥\n-----END PRIVATE KEY-----'
            '${'正文' * 220}<thinking>不可见思考\n第二行</thinking>'
            '-----BEGIN RSA PRIVATE KEY-----\n不可见密钥\n-----END RSA PRIVATE KEY-----结尾',
      ),
      nowMs: 20,
    );
    final list = await call('list_conversations', {});
    expect(jsonEncode(list), isNot(contains('sample004')));
    final page = await call('read_conversation_history', {'maxBytes': 1024});
    expect(page['items'].single['content'], contains('保留正文'));
    expect(jsonEncode(page), isNot(matches('不可见|sample-secret')));
    expect(page['hasMore'], isTrue);
    final rest = await call('read_conversation_history', {
      'maxBytes': 1024,
      'offset': page['nextOffset'],
      'contentOffset': page['nextContentOffset'],
    });
    expect(rest['hasMore'], isFalse);
    expect(rest['items'].single['content'], endsWith('结尾'));
    expect(jsonEncode(rest), isNot(matches('不可见|第二行|PRIVATE KEY')));
  });

  test('search_conversation_history 跨会话召回、自适应水合、时间窗与内部会话过滤', () async {
    final now = DateTime.now().toUtc();
    final twoDaysAgo = now.subtract(const Duration(days: 2)).millisecondsSinceEpoch;
    final twentyDaysAgo = now.subtract(const Duration(days: 20)).millisecondsSinceEpoch;

    await conversations.createConversation(id: 'c2', title: '缓存排查', nowMs: twoDaysAgo);
    await conversations.createConversation(id: 'c3', title: '旧记录', nowMs: twentyDaysAgo);
    await conversations.createConversation(id: 'c1--sub--s1', title: '子代理', nowMs: twoDaysAgo);

    await conversations.appendMessage(
      'c1',
      AssistantMessage(role: AssistantRole.user, content: '缓存排查 current-only', createdMs: twoDaysAgo),
      nowMs: twoDaysAgo,
    );
    await conversations.appendMessage(
      'c2',
      AssistantMessage(role: AssistantRole.user, content: '我们发现数据库缓存穿透问题', createdMs: twoDaysAgo),
      nowMs: twoDaysAgo,
    );
    await conversations.appendMessage(
      'c2',
      AssistantMessage(role: AssistantRole.assistant, content: '建议加上布隆过滤器和短期空值缓存', createdMs: twoDaysAgo + 1000),
      nowMs: twoDaysAgo + 1000,
    );
    await conversations.appendMessage(
      'c3',
      AssistantMessage(role: AssistantRole.user, content: '很久之前的缓存穿透复盘', createdMs: twentyDaysAgo),
      nowMs: twentyDaysAgo,
    );
    await conversations.appendMessage(
      'c1--sub--s1',
      AssistantMessage(role: AssistantRole.assistant, content: '子代理关于缓存穿透的笔记', createdMs: twoDaysAgo),
      nowMs: twoDaysAgo,
    );

    // 默认排除当前会话 c1 和内部会话 c1--sub--s1，自适应仅展开首位
    final adaptive = await call('search_conversation_history', {'query': '缓存穿透'});
    expect(adaptive['ok'], isTrue);
    expect(adaptive['route'], 'trigram');
    expect(adaptive['detail'], 'adaptive');
    expect(adaptive['count'], 2);
    expect(adaptive['items'][0]['detail'], 'full');
    expect(adaptive['items'][0]['messages'], isNotEmpty);
    expect(adaptive['items'][0]['bookendStart'], isNotEmpty);
    expect(adaptive['items'][0]['snippet'], contains('>>>缓存穿透<<<'));
    expect(adaptive['items'][1]['detail'], 'compact');
    expect(adaptive['items'][1].containsKey('messages'), isFalse);

    // 相对时间下界 7d 过滤掉 20 天前的会话
    final recent = await call('search_conversation_history', {
      'query': '缓存穿透',
      'after': '7d',
    });
    expect(recent['items'].map((i) => i['conversationId']), ['c2']);

    // includeInternal=true 时返回内部代理会话并标记 isInternal
    final withInternal = await call('search_conversation_history', {
      'query': '缓存穿透',
      'includeInternal': true,
    });
    final internalItem = (withInternal['items'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((i) => i['conversationId'] == 'c1--sub--s1');
    expect(internalItem['isInternal'], isTrue);
  });

  test('read_conversation_history 支持单会话 query 检索与 aroundPosition 窗口滚动', () async {
    for (var i = 1; i <= 8; i++) {
      await conversations.appendMessage(
        'c1',
        AssistantMessage(
          role: i.isOdd ? AssistantRole.user : AssistantRole.assistant,
          content: i == 5 ? '第5条命中关键令牌校验逻辑' : '普通步骤 $i',
          createdMs: i * 1000,
        ),
        nowMs: i * 1000,
      );
    }

    final searched = await call('read_conversation_history', {
      'query': '关键令牌校验',
    });
    expect(searched['ok'], isTrue);
    expect(searched['mode'], 'search');
    expect(searched['items'].single['position'], 5);
    expect(searched['items'].single['snippet'], contains('>>>关键令牌校验<<<'));

    final win = await call('read_conversation_history', {
      'aroundPosition': 5,
      'window': 1,
    });
    expect(win['ok'], isTrue);
    expect(win['mode'], 'window');
    expect(win['aroundPosition'], 5);
    expect(win['messagesBefore'], 3);
    expect(win['messagesAfter'], 2);
    expect(win['items'].map((i) => i['position']), [4, 5, 6]);
    expect(win['items'][1]['anchor'], isTrue);
  });

  test('跨会话检索先脱敏再高亮，搜索词仅命中密钥或自身工具载荷时不返回', () async {
    executor = DesktopToolExecutor(
      paths: executor.paths,
      spaceId: 's1',
      conversationId: 'c1',
      aiDatabaseProvider: executor.aiDatabaseProvider,
      contentDatabaseProvider: executor.contentDatabaseProvider,
      currentConfig: () => const AiProviderConfig(
        providerId: 'example',
        protocol: AiProtocol.responses,
        baseUrl: '',
        model: 'example',
        apiKey: 'top-secret-api-value',
      ),
    );
    await conversations.createConversation(id: 'c2', title: '调试', nowMs: 2);
    await conversations.appendMessage(
      'c2',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '正常说明 Bearer hidden-bearer-token 与 top-secret-api-value 以及部署步骤',
        createdMs: 100,
      ),
      nowMs: 100,
    );

    // 命中的词在密钥旁：先脱敏再高亮，不得泄露密钥
    final hit = await call('search_conversation_history', {'query': '部署步骤'});
    expect(hit['items'], hasLength(1));
    expect(hit['items'].single['snippet'], contains('>>>部署步骤<<<'));
    expect(jsonEncode(hit), isNot(contains('hidden-bearer-token')));
    expect(jsonEncode(hit), isNot(contains('top-secret-api-value')));

    // 仅命中脱敏密钥本身：不返回命中
    final probe = await call('search_conversation_history', {
      'query': 'top-secret-api-value',
    });
    expect(probe['items'], isEmpty);

    // 非法时间窗与数组参数校验
    final badTime = await call('search_conversation_history', {
      'query': '部署步骤',
      'after': 'not-a-date',
    });
    expect(badTime['code'], 'invalid_arguments');
    final badArr = await call('search_conversation_history', {
      'query': '部署步骤',
      'excludeConversationIds': [''],
    });
    expect(badArr['code'], 'invalid_arguments');
  });
}
