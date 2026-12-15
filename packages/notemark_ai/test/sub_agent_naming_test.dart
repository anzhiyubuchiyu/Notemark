import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

/// 子代理树的命名、地址解析、目录与容量投影。
///
/// 语义与 dsh 的对齐：根固定 `lead`，子级名在创建者之内唯一，省略时取
/// 第一个空闲的 `agent-N`；完整名是从根起的斜杠路径，无名时退回标识。
void main() {
  final String root = AssistantSubAgentRegistry.rootIdFor('c1');

  AssistantSubAgentRegistry registryWith(List<String> names) {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    for (int index = 0; index < names.length; index += 1) {
      registry.registerStart(
        's$index',
        conversationId: 'c1',
        parentId: root,
        agentName: names[index],
        task: '任务${index + 1}',
      );
    }
    return registry;
  }

  test('省略名称时给同级第一个空闲的 agent-N', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    expect(registry.claimAgentName(parentId: root), 'agent-1');
    registry.registerStart(
      's1',
      conversationId: 'c1',
      parentId: root,
      agentName: 'agent-1',
    );
    expect(registry.claimAgentName(parentId: root), 'agent-2');
    // 不同创建者各自从 1 开始。
    expect(registry.claimAgentName(parentId: 'other'), 'agent-1');
  });

  test('自定义名称按小写字母数字连字符校验，且不能占用 lead', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    expect(registry.claimAgentName(parentId: root, requested: 'reviewer'), 'reviewer');
    expect(
      () => registry.claimAgentName(parentId: root, requested: 'Reviewer'),
      throwsFormatException,
    );
    expect(
      () => registry.claimAgentName(parentId: root, requested: 'reviewer_2'),
      throwsFormatException,
    );
    expect(
      () => registry.claimAgentName(parentId: root, requested: 'lead'),
      throwsFormatException,
    );
    expect(
      () => registry.claimAgentName(parentId: root, requested: '2fast'),
      throwsFormatException,
    );
    expect(
      () => registry.claimAgentName(
        parentId: root,
        requested: 'a' * 33,
      ),
      throwsFormatException,
    );
  });

  test('同级重名被拒绝，占位名称在落成前也算占用', () {
    final AssistantSubAgentRegistry registry = registryWith(<String>['reviewer']);
    expect(
      () => registry.claimAgentName(parentId: root, requested: 'reviewer'),
      throwsFormatException,
    );
    final String pending = registry.claimAgentName(parentId: root, requested: 'checker');
    expect(pending, 'checker');
    // 尚未 registerStart：同名仍被占位挡住。
    expect(
      () => registry.claimAgentName(parentId: root, requested: 'checker'),
      throwsFormatException,
    );
    registry.releaseAgentName(parentId: root, name: pending);
    expect(registry.claimAgentName(parentId: root, requested: 'checker'), 'checker');
  });

  test('地址与路径：根是 lead，后代是路径，任一级无名时退回标识', () {
    final AssistantSubAgentRegistry registry = registryWith(<String>['agent-1']);
    expect(registry.addressOf(root), 'lead');
    expect(registry.pathOf('s0'), 'agent-1');
    expect(registry.addressOf('s0'), 'agent-1');
    expect(registry.addressOf('missing'), 'missing');

    registry.registerStart('s1', conversationId: 'c1', parentId: root);
    expect(registry.pathOf('s1'), isNull, reason: '没有名称的子级只能按标识引用');
    expect(registry.addressOf('s1'), 's1');
  });

  test('namesOf 报告成员自己的名与直接创建者的名', () {
    final AssistantSubAgentRegistry registry = registryWith(<String>['agent-1']);
    expect(registry.namesOf(root).self, 'lead');
    expect(registry.namesOf(root).parent, isNull);
    expect(registry.namesOf('s0').self, 'agent-1');
    expect(registry.namesOf('s0').parent, 'lead');
  });

  test('resolveAgent 只接受当前会话内的 lead、名称与已注册标识', () {
    final AssistantSubAgentRegistry registry = registryWith(<String>['reviewer']);
    expect(registry.resolveAgent(rootId: root, reference: 'lead'), root);
    expect(registry.resolveAgent(rootId: root, reference: 'reviewer'), 's0');
    expect(registry.resolveAgent(rootId: root, reference: 's0'), 's0');
    expect(registry.resolveAgent(rootId: root, reference: 'ghost/child'), isNull);
    expect(registry.resolveAgent(rootId: root, reference: 'sub-1'), isNull);
  });

  test('目录按层展开并携带父级、深度、描述与轮次状态', () {
    final AssistantSubAgentRegistry registry = registryWith(<String>[
      'reviewer',
      'checker',
    ]);
    final List<Map<String, dynamic>> rows = registry.descendants(root);
    expect(rows.map((Map<String, dynamic> row) => row['name']), <String>[
      'reviewer',
      'checker',
    ]);
    expect(rows.every((Map<String, dynamic> row) => row['depth'] == 1), isTrue);
    expect(rows.first['parentId'], root);
    expect(rows.first['description'], '任务1');
    expect(rows.first['status'], 'running');

    registry.registerResult(
      const AssistantSubAgentResult(
        id: 's0',
        text: '完成',
        toolCalls: 1,
        cancelled: false,
      ),
    );
    final Map<String, dynamic> settled = registry
        .descendants(root)
        .firstWhere((Map<String, dynamic> row) => row['id'] == 's0');
    expect(settled['status'], 'inactive', reason: '结束的子级仍在目录里');
  });

  test('容量是未结束子级数量与固定上限', () {
    final AssistantSubAgentRegistry registry = registryWith(<String>[
      'agent-1',
      'agent-2',
    ]);
    expect(registry.capacity(root).running, 2);
    expect(
      registry.capacity(root).limit,
      AssistantSubAgentRegistry.defaultConcurrencyLimit,
    );
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 's1',
        text: '',
        toolCalls: 0,
        cancelled: true,
      ),
    );
    expect(registry.capacity(root).running, 1);
  });
}
