import 'package:material_ui/material_ui.dart';
import 'package:notemark_core/notemark_core.dart';

import 'package:go_router/go_router.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../files/files_page.dart';
import '../shell/desktop_destinations.dart';
import '../assistant/assistant_page.dart';
import '../assistant/assistant_memory_graph_page.dart';
import '../assistant/recent_messages_page.dart';
import '../library/library_page.dart';
import '../attachments/attachments_page.dart';
import '../trash/trash_page.dart';
import '../data_transfer/data_transfer_page.dart';
import '../knowledge/knowledge_page.dart';

import '../todos/todo_detail_page.dart';
import '../todos/todo_new_page.dart';
import '../dashboard/dashboard_page.dart';
import '../documents/document_editor_page.dart';
import '../documents/documents_page.dart';
import '../note_graph/note_graph_page.dart';
import '../search/search_page.dart';
import '../settings/settings_page.dart';
import '../spaces/spaces_page.dart';

import '../todos/todos_page.dart';
import '../terminal/terminal_page.dart';
import '../remote_files/remote_files_page.dart';

/// 工作台页面注册表：按路由路径构建页面，供分栏内多个标签同时渲染。
abstract final class WorkbenchPageRegistry {
  static Widget build(String path, {bool hasDocumentListPanel = false}) {
    final Uri? uri = Uri.tryParse(path);
    final List<String> segments = uri?.pathSegments ?? const <String>[];
    if (segments.isEmpty) {
      return const DashboardPage();
    }
    return switch (segments.first) {
      'documents' =>
        segments.length > 1
            ? DocumentEditorPage(
                key: ValueKey<String>('document-${segments[1]}'),
                documentId: segments[1],
              )
            : hasDocumentListPanel
            ? const Center(child: Text('从左侧选择知识库内容，或新建文档与文件夹'))
            : const DocumentsPage(initialKind: ContentKind.document),
      'todos' =>
        segments.length > 1
            ? (segments[1] == 'new'
                  ? const TodoNewPage(key: ValueKey<String>('todo-new'))
                  : TodoDetailPage(
                      key: ValueKey<String>('todo-${segments[1]}'),
                      todoId: segments[1],
                    ))
            : const TodosPage(),
      'notes' =>
        hasDocumentListPanel
            ? const Center(child: Text('从左侧选择笔记，或新建笔记'))
            : const DocumentsPage(initialKind: ContentKind.note),
      'links' => const KnowledgePage(mode: KnowledgeMode.links),
      'tags' => const KnowledgePage(mode: KnowledgeMode.tags),
      'recent-notes' => const KnowledgePage(mode: KnowledgeMode.recent),
      'attachments' => const AttachmentsPage(),
      'trash' => const TrashPage(),
      'data-transfer' => const DataTransferPage(),
      'search' => const SearchPage(),
      'spaces' => const SpacesPage(),
      'settings' => const SettingsPage(),
      'conversations' || 'ai-remote' => AssistantPage(
        key: ValueKey<String>(
          'conversation-${segments.length > 1 ? segments[1] : 'new'}',
        ),
        conversationId: segments.length > 1 ? segments[1] : null,
        showConversationList: false,
        projectId: uri?.queryParameters['projectId'],
      ),
      'ai-memory-graph' => Builder(
        builder: (BuildContext context) => AssistantMemoryGraphPage(
          projectId: uri?.queryParameters['projectId'],
          onOpenConversation: (String id) =>
              context.go(AppRoutes.assistantConversation(id)),
        ),
      ),
      'recent-messages' => Builder(
        builder: (BuildContext context) => RecentMessagesPage(
          onOpenConversation: (String id) =>
              context.go(AppRoutes.assistantConversation(id)),
        ),
      ),
      'library' => const LibraryPage(),
      'files' => FilesPage(
        // 桌面工作台的右侧只承载具体文件的编辑区；目录树与筛选在左侧面板。
        editorOnly: true,
        projectId: uri?.queryParameters['projectId'],
        initialPath: uri?.queryParameters['path'],
      ),
      'note-graph' => NoteGraphPage(
        // 从笔记进入的标签带 contentId；其它入口直接打开时保持未选中。
        contentId: uri?.queryParameters['contentId'],
      ),
      'terminal' => const TerminalPage(),
      'remote-files' => const RemoteFilesPage(),
      _ => const DashboardPage(),
    };
  }

  static Widget iconFor(WorkbenchTabKind kind) {
    final destination = DesktopDestinations.forKind(kind);
    if (destination != null) return LucideIcon(destination.icon);
    return switch (kind) {
      WorkbenchTabKind.document => const LucideIcon('file-text'),
      WorkbenchTabKind.todo => const LucideIcon('list-checks'),
      _ => const LucideIcon('panel-left'),
    };
  }

  /// 新建标签菜单中可选的固定入口。
  static List<String> get newTabRoutes =>
      DesktopDestinations.newTabEntries.map((item) => item.route).toList();
}
