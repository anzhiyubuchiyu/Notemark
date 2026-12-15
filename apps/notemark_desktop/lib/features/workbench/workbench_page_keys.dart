import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 标签页面元素的身份注册表：按标签 id 提供稳定的 [GlobalKey]。
///
/// 工作台的页面必须一直挂在「按标签 id 稳定」的元素上：
/// 栏内重排时子列表按 key 复用同一元素，跨栏移动时 [GlobalKey] 让元素被搬到
/// 目标分栏而不是重建，页面 State 因此不会被重置。
class WorkbenchPageKeys {
  final Map<String, GlobalKey> _keys = <String, GlobalKey>{};

  /// 取标签对应的稳定 key；第一次访问时创建。
  GlobalKey keyFor(String tabId) => _keys.putIfAbsent(tabId, GlobalKey.new);

  /// 只保留仍在会话中的标签 key，已关闭标签的 key 不再占用注册表。
  void retainOnly(Set<String> tabIds) {
    _keys.removeWhere((String tabId, GlobalKey _) => !tabIds.contains(tabId));
  }
}

/// 整个工作台共享一份注册表：跨栏移动要在两个分栏之间复用同一个 key。
final Provider<WorkbenchPageKeys> workbenchPageKeysProvider =
    Provider<WorkbenchPageKeys>((Ref ref) => WorkbenchPageKeys());
