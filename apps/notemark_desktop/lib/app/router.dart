import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_core/notemark_core.dart';

import '../features/assistant/assistant_page.dart';
import '../features/assistant/assistant_memory_graph_page.dart';
import '../features/library/library_page.dart';
import '../features/attachments/attachments_page.dart';
import '../features/data_transfer/data_transfer_page.dart';
import '../features/knowledge/knowledge_page.dart';
import '../features/recent_notes/recent_notes_page.dart';
import '../features/assistant/recent_messages_page.dart';

import '../features/todos/todo_detail_page.dart';
import '../features/todos/todo_new_page.dart';
import '../features/dashboard/dashboard_page.dart';
import '../features/documents/document_editor_page.dart';
import '../features/documents/documents_page.dart';
import '../features/note_graph/note_graph_page.dart';
import '../features/search/search_page.dart';
import '../features/settings/settings_page.dart';
import '../features/shell/desktop_shell.dart';
import '../features/spaces/spaces_page.dart';
import '../features/trash/trash_page.dart';

import '../features/todos/todos_page.dart';
import '../features/files/files_page.dart';
import '../features/terminal/terminal_page.dart';
import '../features/remote_files/remote_files_page.dart';

final GoRouter appRouter = GoRouter(
  initialLocation: AppRoutes.dashboard,
  routes: <RouteBase>[
    ShellRoute(
      builder: (BuildContext context, GoRouterState state, Widget child) =>
          DesktopShell(child: child),
      routes: <RouteBase>[
        GoRoute(
          path: AppRoutes.dashboard,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: DashboardPage()),
        ),
        GoRoute(
          path: AppRoutes.documents,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(
                child: DocumentsPage(initialKind: ContentKind.document),
              ),
          routes: <RouteBase>[
            GoRoute(
              path: ':id',
              pageBuilder: (BuildContext context, GoRouterState state) =>
                  NoTransitionPage<void>(
                    child: DocumentEditorPage(
                      documentId: state.pathParameters['id'] ?? '',
                    ),
                  ),
            ),
          ],
        ),
        GoRoute(
          path: AppRoutes.todos,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: TodosPage()),
          routes: <RouteBase>[
            GoRoute(
              path: 'new',
              pageBuilder: (BuildContext context, GoRouterState state) =>
                  const NoTransitionPage<void>(child: TodoNewPage()),
            ),
            GoRoute(
              path: ':id',
              pageBuilder: (BuildContext context, GoRouterState state) =>
                  NoTransitionPage<void>(
                    child: TodoDetailPage(todoId: state.pathParameters['id']!),
                  ),
            ),
          ],
        ),
        GoRoute(
          path: AppRoutes.notes,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(
                child: DocumentsPage(initialKind: ContentKind.note),
              ),
        ),
        GoRoute(
          path: AppRoutes.links,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(
                child: KnowledgePage(mode: KnowledgeMode.links),
              ),
        ),
        GoRoute(
          path: AppRoutes.tagsManage,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(
                child: KnowledgePage(mode: KnowledgeMode.tags),
              ),
        ),
        GoRoute(
          path: AppRoutes.recentNotes,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: RecentNotesPage()),
        ),
        GoRoute(
          path: AppRoutes.attachments,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: AttachmentsPage()),
        ),
        GoRoute(
          path: AppRoutes.trash,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: TrashPage()),
        ),
        GoRoute(
          path: AppRoutes.dataTransfer,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: DataTransferPage()),
        ),
        GoRoute(
          path: AppRoutes.search,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: SearchPage()),
        ),
        GoRoute(
          path: AppRoutes.spaces,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: SpacesPage()),
        ),
        GoRoute(
          path: AppRoutes.settings,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: SettingsPage(
                  initialSection: state.uri.queryParameters['section'] == 'ai'
                      ? SettingsSection.ai
                      : SettingsSection.appearance,
                ),
              ),
        ),
        GoRoute(
          path: AppRoutes.library,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: LibraryPage()),
        ),
        GoRoute(
          path: AppRoutes.assistantMemoryGraph,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: AssistantMemoryGraphPage(
                  projectId: state.uri.queryParameters['projectId'],
                  onOpenConversation: (String id) =>
                      context.go(AppRoutes.assistantConversation(id)),
                ),
              ),
        ),
        GoRoute(
          path: AppRoutes.recentMessages,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: RecentMessagesPage(
                  onOpenConversation: (String id) =>
                      context.go(AppRoutes.assistantConversation(id)),
                ),
              ),
        ),
        GoRoute(
          path: AppRoutes.files,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: FilesPage(
                  // 桌面中央只渲染具体文件的编辑区；带 path 的地址才是内容页。
                  editorOnly: true,
                  projectId: state.uri.queryParameters['projectId'],
                  initialPath: state.uri.queryParameters['path'],
                ),
              ),
        ),
        GoRoute(
          path: AppRoutes.terminal,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: TerminalPage()),
        ),
        GoRoute(
          path: AppRoutes.remoteFiles,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              const NoTransitionPage<void>(child: RemoteFilesPage()),
        ),
        GoRoute(
          path: AppRoutes.noteGraph,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: NoteGraphPage(
                  // 从笔记进入的地址带 contentId；其它入口不带，页面保持未选中。
                  contentId: state.uri.queryParameters['contentId'],
                ),
              ),
        ),
        GoRoute(
          path: AppRoutes.conversations,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: AssistantPage(
                  showConversationList: false,
                  projectId: state.uri.queryParameters['projectId'],
                ),
              ),
          routes: <RouteBase>[
            GoRoute(
              path: ':id',
              pageBuilder: (BuildContext context, GoRouterState state) =>
                  NoTransitionPage<void>(
                    child: AssistantPage(
                      key: ValueKey<String>(
                        'conversation-${state.pathParameters['id']}',
                      ),
                      conversationId: state.pathParameters['id'],
                      showConversationList: false,
                      projectId: state.uri.queryParameters['projectId'],
                    ),
                  ),
            ),
          ],
        ),
        GoRoute(
          path: '${AppRoutes.aiRemote}/:id',
          pageBuilder: (BuildContext context, GoRouterState state) =>
              NoTransitionPage<void>(
                child: AssistantPage(
                  key: ValueKey<String>(
                    'conversation-${state.pathParameters['id']}',
                  ),
                  conversationId: state.pathParameters['id'],
                  showConversationList: false,
                  projectId: state.uri.queryParameters['projectId'],
                ),
              ),
        ),
      ],
    ),
  ],
);
