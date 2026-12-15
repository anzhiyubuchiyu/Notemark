import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _MemoryPreferences implements AssistantPreferencesPort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_turn_residual_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return (root: root, paths: NotemarkV2PathsImpl(root.path));
  }

  AssistantService serviceFor(({Directory root, NotemarkV2PathsImpl paths}) s) {
    final AssistantService service = AssistantService(
      paths: s.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
    );
    addTearDown(service.dispose);
    return service;
  }

  test('isTruncationNotice 随 JSON 往返，并区别于 isErrorNotice', () {
    const AssistantMessage truncation = AssistantMessage(
      role: AssistantRole.system,
      content: '本轮被截断',
      createdMs: 5,
      isTruncationNotice: true,
    );
    final AssistantMessage restored = AssistantMessage.fromJson(
      truncation.toJson(),
    );
    expect(restored.isTruncationNotice, isTrue);
    expect(restored.isErrorNotice, isFalse);

    final AssistantMessage asError = truncation.copyWith(
      isTruncationNotice: false,
      isErrorNotice: true,
    );
    expect(asError.isTruncationNotice, isFalse);
    expect(asError.isErrorNotice, isTrue);
  });

  test('deleteTurnResiduals 清掉失败回合的全部残留，保留用户消息', () async {
    final AssistantService service = serviceFor(createSpace());
    await service.createConversation('s1', id: 'c1', nowMs: 1);
    await service.append(
      's1',
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: 'hello',
        createdMs: 10,
      ),
      nowMs: 10,
    );
    await service.append(
      's1',
      'c1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '半截回答',
        createdMs: 20,
      ),
      nowMs: 20,
    );
    await service.recordErrorNotice('s1', 'c1', '401 报错', nowMs: 30);

    final int removed = await service.deleteTurnResiduals('s1', 'c1');
    expect(removed, 2, reason: '不完整回复 + 错误提示条都被清掉');

    final List<AssistantMessage> left = await service.messages('s1', 'c1');
    expect(left.length, 1);
    expect(left.single.role, AssistantRole.user);
    expect(left.single.content, 'hello');
  });
}
