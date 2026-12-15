import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  const AssistantGoalGuard guard = AssistantGoalGuard();

  test('同一时间只允许一个进行中的目标', () {
    expect(guard.canCreateGoal(0), isTrue);
    expect(guard.canCreateGoal(1), isFalse);
    expect(guard.canCreateGoal(2), isFalse);
  });

  test('计划步骤不能为空或超过 20 步', () {
    expect(guard.validateWorklist(const <AssistantWorkItem>[]), isNotNull);
    final List<AssistantWorkItem> tooMany = <AssistantWorkItem>[
      for (var i = 0; i < 21; i++) AssistantWorkItem(title: '步骤$i'),
    ];
    expect(guard.validateWorklist(tooMany), contains('不能超过 20 步'));
  });

  test('同一时间只能有一个进行中的步骤', () {
    const List<AssistantWorkItem> invalid = <AssistantWorkItem>[
      AssistantWorkItem(title: 'a', status: AssistantWorkStatus.inProgress),
      AssistantWorkItem(title: 'b', status: AssistantWorkStatus.inProgress),
    ];
    expect(guard.validateWorklist(invalid), contains('只能有一个进行中的步骤'));

    const List<AssistantWorkItem> valid = <AssistantWorkItem>[
      AssistantWorkItem(title: 'a', status: AssistantWorkStatus.completed),
      AssistantWorkItem(title: 'b', status: AssistantWorkStatus.inProgress),
      AssistantWorkItem(title: 'c'),
    ];
    expect(guard.validateWorklist(valid), isNull);
  });

  test('续跑次数受上限约束', () {
    expect(guard.canContinueGoal(0), isTrue);
    expect(guard.canContinueGoal(7), isTrue);
    expect(guard.canContinueGoal(8), isFalse);
  });

  test('目标 JSON 往返与状态解析', () {
    const AssistantGoal goal = AssistantGoal(
      id: 'g1',
      title: '目标',
      description: '描述',
      createdMs: 1,
      updatedMs: 2,
    );
    final AssistantGoal restored = AssistantGoal.fromJson(goal.toJson());
    expect(restored.id, 'g1');
    expect(restored.isActive, isTrue);
    expect(restored.isArmed, isTrue);
    expect(
      AssistantGoalActivation.fromWire('disarmed'),
      AssistantGoalActivation.disarmed,
    );
    expect(
      restored.copyWith(status: AssistantGoalStatus.completed).isActive,
      isFalse,
    );
    expect(
      AssistantGoalStatus.fromWire('abandoned'),
      AssistantGoalStatus.abandoned,
    );
  });

  test('目标自动续轮授权独立持久化', () {
    const AssistantGoal disarmed = AssistantGoal(
      id: 'g2',
      title: '目标',
      description: '',
      createdMs: 1,
      updatedMs: 1,
      activation: AssistantGoalActivation.disarmed,
    );
    final AssistantGoal restored = AssistantGoal.fromJson(disarmed.toJson());
    expect(restored.status, AssistantGoalStatus.active);
    expect(restored.isArmed, isFalse);
    expect(
      restored.copyWith(activation: AssistantGoalActivation.armed).isArmed,
      isTrue,
    );
    // 旧记录没有 activation 字段时默认允许自动续轮。
    final AssistantGoal legacy = AssistantGoal.fromJson(<String, dynamic>{
      'id': 'g3',
      'title': '旧目标',
      'description': '',
      'createdMs': 1,
      'updatedMs': 1,
      'status': 'active',
    });
    expect(legacy.isArmed, isTrue);
  });

  test('工作清单 JSON 往返', () {
    const AssistantWorklist worklist = AssistantWorklist(
      goalId: 'g1',
      items: <AssistantWorkItem>[
        AssistantWorkItem(title: 'a', status: AssistantWorkStatus.inProgress),
        AssistantWorkItem(title: 'b'),
      ],
      updatedMs: 3,
    );
    final AssistantWorklist restored = AssistantWorklist.fromJson(
      worklist.toJson(),
    );
    expect(restored.goalId, 'g1');
    expect(restored.items, hasLength(2));
    expect(restored.items.first.status, AssistantWorkStatus.inProgress);
  });
}
