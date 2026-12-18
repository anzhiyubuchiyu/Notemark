import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('默认全部授权：四个数据域都可读可写', () {
    const AssistantDataPermissions permissions = AssistantDataPermissions.all;
    for (final AssistantDataDomain domain in AssistantDataDomain.values) {
      expect(permissions.canRead(domain), isTrue, reason: domain.wireName);
      expect(permissions.canWrite(domain), isTrue, reason: domain.wireName);
      expect(permissions.canAccess(AssistantDataAccess(domain)), isTrue);
      expect(
        permissions.canAccess(AssistantDataAccess(domain, write: true)),
        isTrue,
      );
    }
    expect(permissions.closedCount, 0);
    expect(permissions.isAllGranted, isTrue);
    expect(AssistantDataPermissions.domains, hasLength(4));
  });

  test('只读授权：读取全开、写入全关', () {
    const AssistantDataPermissions permissions =
        AssistantDataPermissions.readsOnly;
    for (final AssistantDataDomain domain in AssistantDataDomain.values) {
      expect(permissions.canRead(domain), isTrue);
      expect(permissions.canWrite(domain), isFalse);
      expect(
        permissions.isClosed(AssistantDataAccess(domain, write: true)),
        isTrue,
      );
    }
    expect(permissions.closedCount, 4);
    expect(permissions.isAllGranted, isFalse);
  });

  test('切换单个权限条目只影响对应的读或写集合', () {
    const AssistantDataPermissions base = AssistantDataPermissions.all;
    final AssistantDataPermissions closed = base.withAccess(
      const AssistantDataAccess(AssistantDataDomain.todos, write: true),
      false,
    );
    expect(closed.canWrite(AssistantDataDomain.todos), isFalse);
    expect(closed.canRead(AssistantDataDomain.todos), isTrue);
    expect(closed.canWrite(AssistantDataDomain.notes), isTrue);
    expect(closed.closedCount, 1);

    final AssistantDataPermissions reopened = closed.withAccess(
      const AssistantDataAccess(AssistantDataDomain.todos, write: true),
      true,
    );
    expect(reopened, base);

    final AssistantDataPermissions noRead = base.copyWith(
      read: <AssistantDataDomain>{AssistantDataDomain.memory},
    );
    expect(noRead.canRead(AssistantDataDomain.notes), isFalse);
    expect(noRead.canRead(AssistantDataDomain.memory), isTrue);
    expect(noRead.write, base.write, reason: 'copyWith 只换读集合');
  });

  test('权限条目名是数据域中文名加读取或写入', () {
    expect(
      const AssistantDataAccess(AssistantDataDomain.notes).label,
      '笔记读取',
    );
    expect(
      const AssistantDataAccess(
        AssistantDataDomain.knowledge,
        write: true,
      ).label,
      '知识库写入',
    );
    expect(
      const AssistantDataAccess(AssistantDataDomain.todos, write: true).label,
      '待办任务写入',
    );
    expect(
      const AssistantDataAccess(AssistantDataDomain.memory).label,
      '记忆库读取',
    );
  });

  test('JSON 往返保留读取与写入授权', () {
    const AssistantDataPermissions permissions = AssistantDataPermissions(
      read: <AssistantDataDomain>{
        AssistantDataDomain.notes,
        AssistantDataDomain.memory,
      },
      write: <AssistantDataDomain>{AssistantDataDomain.todos},
    );
    final Map<String, dynamic> json = permissions.toJson();
    expect(
      json,
      <String, dynamic>{
        'read': <String>['memory', 'notes'],
        'write': <String>['todos'],
        'remote': true,
      },
      reason: '序号稳定，开关顺序不影响配置内容',
    );
    expect(AssistantDataPermissions.fromJson(json), permissions);
  });

  test('历史配置缺少数据权限时按全部授权处理', () {
    expect(AssistantDataPermissions.fromJson(null), AssistantDataPermissions.all);
    expect(
      AssistantDataPermissions.fromJson(<String, dynamic>{}),
      AssistantDataPermissions.all,
    );
    expect(
      AssistantDataPermissions.fromJson(<String, dynamic>{'read': <String>[]}),
      AssistantDataPermissions(
        read: const <AssistantDataDomain>{},
        write: AssistantDataDomain.values.toSet(),
      ),
      reason: '显式写出的读取集合按原样解析',
    );
    expect(
      AssistantDataPermissions.fromJson(<String, dynamic>{
        'write': <String>['notes', 'unknown'],
      }),
      AssistantDataPermissions(
        read: AssistantDataDomain.values.toSet(),
        write: const <AssistantDataDomain>{AssistantDataDomain.notes},
      ),
      reason: '未知标识被忽略，缺失的读取轴默认全开',
    );
  });

  test('供应商配置默认数据权限全开，并随 JSON 往返', () {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'm',
    );
    expect(config.dataPermissions, AssistantDataPermissions.all);

    final AiProviderConfig saved = config.copyWith(
      dataPermissions: const AssistantDataPermissions(
        read: <AssistantDataDomain>{AssistantDataDomain.notes},
        write: <AssistantDataDomain>{},
      ),
    );
    final AiProviderConfig restored = AiProviderConfig.fromJson(saved.toJson());
    expect(
      restored.dataPermissions,
      const AssistantDataPermissions(
        read: <AssistantDataDomain>{AssistantDataDomain.notes},
        write: <AssistantDataDomain>{},
      ),
    );
    expect(restored.dataPermissions.canRead(AssistantDataDomain.notes), isTrue);
    expect(restored.dataPermissions.canWrite(AssistantDataDomain.notes), isFalse);
  });

  test('Pi 扩展开关默认关闭，并随配置往返', () {
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'm',
    );
    expect(config.codemodeEnabled, isFalse);
    expect(config.toolSearchEnabled, isFalse);
    expect(config.cacheWarming, AssistantCacheWarming.off);

    final AiProviderConfig saved = config.copyWith(
      codemodeEnabled: true,
      toolSearchEnabled: true,
      cacheWarming: AssistantCacheWarming.idle,
    );
    final AiProviderConfig restored = AiProviderConfig.fromJson(saved.toJson());
    expect(restored.codemodeEnabled, isTrue);
    expect(restored.toolSearchEnabled, isTrue);
    expect(restored.cacheWarming, AssistantCacheWarming.idle);
  });

  test('旧配置没有 dataPermissions 字段时默认全开，不会静默锁死数据域', () {    final AiProviderConfig legacy = AiProviderConfig.fromJson(
      <String, dynamic>{
        'providerId': 'custom',
        'protocol': 'chat-completions',
        'baseUrl': 'https://example.test/v1',
        'model': 'm',
        'allowWrites': true,
        'mode': 'acceptEdits',
      },
    );
    expect(legacy.dataPermissions.isAllGranted, isTrue);
    expect(
      legacy.dataPermissions.canWrite(AssistantDataDomain.knowledge),
      isTrue,
    );
  });

  test('未知数据域标识被忽略，相等性按集合比较', () {
    expect(AssistantDataDomain.fromWire('notes'), AssistantDataDomain.notes);
    expect(AssistantDataDomain.fromWire('codebase'), isNull);
    expect(AssistantDataDomain.fromWire(null), isNull);
    expect(
      const AssistantDataPermissions(
        read: <AssistantDataDomain>{
          AssistantDataDomain.notes,
          AssistantDataDomain.memory,
        },
      ),
      const AssistantDataPermissions(
        read: <AssistantDataDomain>{
          AssistantDataDomain.memory,
          AssistantDataDomain.notes,
        },
      ),
      reason: '集合顺序不影响相等性',
    );
  });
}