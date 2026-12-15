import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_details.dart';

void main() {
  test('项目节点有中文种类名和已登记的图标', () {
    expect(memoryGraphKind('project'), '项目');
    expect(memoryGraphIcon('project'), 'list-tree');
    expect(
      LucideIcons.contains(memoryGraphIcon('project')),
      isTrue,
      reason: '图标名必须在设计系统里登记过',
    );
  });

  test('项目、模块与记忆的种类名互不相同', () {
    final Set<String> labels = <String>{
      for (final String kind in <String>[
        'project',
        'module',
        'fact',
        'preference',
        'decision',
        'entity',
        'aoci-code',
        'aoci-database',
        'aoci',
      ])
        memoryGraphKind(kind),
    };
    expect(labels, hasLength(9));
  });

  test('认知对象占位节点有中文标签与已登记图标', () {
    expect(memoryGraphKind('aoci'), '认知对象');
    expect(memoryGraphIcon('aoci'), 'package');
    expect(
      LucideIcons.contains(memoryGraphIcon('aoci')),
      isTrue,
      reason: '图标名必须在设计系统里登记过',
    );
    // 接入索引后同名节点换成代码资产 / 数据表。
    expect(memoryGraphKind('aoci-code'), '代码资产');
    expect(memoryGraphIcon('aoci-code'), 'code');
    expect(memoryGraphKind('aoci-database'), '数据表');
    expect(memoryGraphIcon('aoci-database'), 'database');
    expect(memoryGraphKind('unknown'), '对象');
  });
}
