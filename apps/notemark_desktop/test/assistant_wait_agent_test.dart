import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  NotemarkV2PathsImpl pathsFor(Directory root) {
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return paths;
  }

  test('wait_agent 把等待参数交给宿主回调', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_wait_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    String? seenAgent;
    int? seenTimeout;
    String? seenUntil;
    bool? seenIncludeText;
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: pathsFor(root),
      spaceId: 's1',
      conversationId: 'c1',
      waitAgent:
          (
            String agentId,
            int timeoutMs,
            String until,
            bool includeText,
          ) async {
            seenAgent = agentId;
            seenTimeout = timeoutMs;
            seenUntil = until;
            seenIncludeText = includeText;
            return jsonEncode(<String, dynamic>{
              'ok': true,
              'timed_out': false,
              'agents': <dynamic>[],
            });
          },
    );
    final String raw = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'wait_agent',
        argumentsJson: '{"agent_id":"member-1","timeout_ms":120000}',
      ),
    );
    expect(seenAgent, 'member-1');
    expect(seenTimeout, 120000);
    // 默认等到目标结束，且不附正文摘要。
    expect(seenUntil, 'settled');
    expect(seenIncludeText, isFalse);
    expect((jsonDecode(raw) as Map<String, dynamic>)['timed_out'], isFalse);

    await executor.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'wait_agent',
        argumentsJson: '{"until":"progress","include_text":true}',
      ),
    );
    expect(seenUntil, 'progress');
    expect(seenIncludeText, isTrue);
  });

  test('wait_agent 的等待上限收敛到 5 分钟', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_wait_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    int? seenTimeout;
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: pathsFor(root),
      spaceId: 's1',
      conversationId: 'c1',
      waitAgent:
          (
            String agentId,
            int timeoutMs,
            String until,
            bool includeText,
          ) async {
            seenTimeout = timeoutMs;
            return '{}';
          },
    );
    await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'wait_agent',
        argumentsJson: '{"timeout_ms":999999}',
      ),
    );
    expect(seenTimeout, 300000);
  });

  test('缺少等待回调时返回不可用错误', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_wait_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: pathsFor(root),
      spaceId: 's1',
      conversationId: 'c1',
    );
    final String raw = await executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'wait_agent',
        argumentsJson: '{}',
      ),
    );
    expect(raw, contains('不支持等待后台运行'));
  });

  test('停止本轮时等待立即结束', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_wait_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final Completer<String> never = Completer<String>();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: pathsFor(root),
      spaceId: 's1',
      conversationId: 'c1',
      waitAgent:
          (String agentId, int timeoutMs, String until, bool includeText) =>
              never.future,
      waitCancellation: cancellation,
    );
    final Future<String> waited = executor.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'wait_agent',
        argumentsJson: '{"timeout_ms":300000}',
      ),
    );
    cancellation.cancel();
    final String raw = await waited;
    expect((jsonDecode(raw) as Map<String, dynamic>)['cancelled'], isTrue);
  });

  test('wait_agent 只属于主 agent，子代理不可再派发', () {
    expect(AssistantSubAgentRuntime.isNonDelegatable('wait_agent'), isTrue);
    expect(
      AssistantSubAgentRuntime.isNonDelegatable('read_library_items'),
      isFalse,
    );
  });
}
