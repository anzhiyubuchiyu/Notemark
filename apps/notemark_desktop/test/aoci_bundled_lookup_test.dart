import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_runtime.dart';

void main() {
  test('内置 AOCI 能被发现并返回版本', () async {
    final String? located = await AssistantAociProject.locateBundled();
    expect(located, isNotNull, reason: '应能找到随应用发布或仓库内的 AOCI');
    expect(located, contains('aoci'));
  });

  test('候选路径包含安装目录下的 notemark_aoci', () {
    final List<String> candidates = AssistantAociProject.bundledCandidates();
    expect(candidates, isNotEmpty);
    expect(
      candidates.any((String path) => path.contains('notemark_aoci')),
      isTrue,
    );
  });

  test('开发态回退到仓库的 third_party/aoci，不取临时目录', () {
    final List<String> candidates = AssistantAociProject.bundledCandidates();
    expect(
      candidates.any((String path) => path.contains('third_party')),
      isTrue,
      reason: '工作区内应能直接找到 third_party/aoci/aoci.exe',
    );
    expect(
      candidates.any((String path) => path.contains('dshtmp')),
      isFalse,
      reason: '引擎不能放在临时目录',
    );
  });
}
