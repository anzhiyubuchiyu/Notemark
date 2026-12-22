/// 路由常量与路径构造。全部路由集中在 `AppRoutes`。
abstract final class AppRoutes {
  static const String dashboard = '/';
  static const String settings = '/settings';
  static const String library = '/library';
  static const String files = '/files';
  static const String terminal = '/terminal';
  static const String remoteFiles = '/remote-files';
  static const String search = '/search';
  static const String todos = '/todos';
  static const String documents = '/documents';
  static const String notes = '/notes';
  static const String links = '/links';
  static const String attachments = '/attachments';
  static const String trash = '/trash';
  static const String dataTransfer = '/data-transfer';

  static const String conversations = '/conversations';
  static const String noteGraph = '/note-graph';
  static const String assistantMemoryGraph = '/ai-memory-graph';
  static const String recentMessages = '/recent-messages';
  static const String recentNotes = '/recent-notes';
  static const String aiRemote = '/ai-remote';
  static const String tagsManage = '/tags/manage';
  static const String spaces = '/spaces';

  static String document(String id) => '$documents/$id';

  static String todo(String id) => '$todos/$id';

  /// 新建待办的二级页面：不在列表里就地录入，而是打开独立表单页。
  static const String todoNew = '$todos/new';

  static String assistantConversation(String id) => '$conversations/$id';
}
