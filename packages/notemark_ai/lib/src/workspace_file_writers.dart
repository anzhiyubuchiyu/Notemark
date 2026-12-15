import 'dart:io';

/// 宿主进程内共享。每个规范化绝对路径只保留最后一次确认写入的指纹和来源。
class WorkspaceFileWriters {
  static final shared = WorkspaceFileWriters();

  final _latest = <String, ({String hash, String? agentId, String? runId})>{};

  String _key(String path) => Platform.isWindows ? path.toLowerCase() : path;

  void recordHuman(String path, String hash) {
    _latest[_key(path)] = (hash: hash, agentId: null, runId: null);
  }

  void recordAgent(String path, String hash, String agentId, String runId) {
    _latest[_key(path)] = (hash: hash, agentId: agentId, runId: runId);
  }

  /// 观察到文件消失或指纹变化时丢弃归属，内容改回原值也不复用旧身份。
  Map<String, String> lookup(String path, String? hash, String runId) {
    final key = _key(path);
    final writer = _latest[key];
    if (writer == null || writer.hash != hash) {
      _latest.remove(key);
      return const {'source': 'unknown'};
    }
    if (writer.runId == null) return const {'source': 'human'};
    if (writer.runId == runId) return const {'source': 'self'};
    return {
      'source': 'agent',
      'agentId': writer.agentId!,
      'runId': writer.runId!,
    };
  }
}
