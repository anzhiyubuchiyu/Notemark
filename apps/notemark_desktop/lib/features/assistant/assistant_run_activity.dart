import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 正在运行的助手会话 ID 集合。
///
/// 由 AssistantPage 在发起/结束流式运行时上报，工作台标签据此显示运行中动效。
class AssistantRunActivityController extends Notifier<Set<String>> {
  @override
  Set<String> build() => <String>{};

  /// 标记会话进入或退出运行态；集合不可变，变更时整体替换以触发监听者刷新。
  ///
  /// 标签页失活后运行态的收尾在帧末执行，此时 provider 可能已随容器销毁，
  /// 这里跳过写入，避免在页面销毁过程中抛错。
  void setRunning(String conversationId, bool running) {
    if (!ref.mounted) return;
    if (running) {
      if (state.contains(conversationId)) return;
      state = <String>{...state, conversationId};
    } else {
      if (!state.contains(conversationId)) return;
      state = <String>{
        for (final String id in state)
          if (id != conversationId) id,
      };
    }
  }
}

final NotifierProvider<AssistantRunActivityController, Set<String>>
assistantRunningConversationsProvider =
    NotifierProvider<AssistantRunActivityController, Set<String>>(
      AssistantRunActivityController.new,
    );
