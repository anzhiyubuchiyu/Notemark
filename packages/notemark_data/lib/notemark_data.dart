/// Notemark 数据层：SQLite 数据库、空间注册表与仓储实现。
library;

export 'src/database/database.dart';
export 'src/knowledge/knowledge_store.dart';
export 'src/knowledge/todo_details_store.dart';
export 'src/knowledge/attachment_inventory.dart';
export 'src/knowledge/trash_store.dart';
export 'src/transfer/local_data_transfer.dart';

export 'src/database/schema.dart';
export 'src/database/schema_registry.dart';
export 'src/repository/sqlite_auxiliary_repositories.dart';
export 'src/repository/sqlite_content_repository.dart';
export 'src/repository/sqlite_search_repository.dart';
export 'src/repository/sqlite_todo_repository.dart';
export 'src/settings/sqlite_app_settings_repository.dart';
export 'src/settings/sqlite_assistant_preferences_repository.dart';
export 'src/security/sqlite_credential_vault.dart';
export 'src/space/space_session.dart';
export 'src/space/sqlite_space_registry.dart';
export 'src/space/notemark_ai_paths_impl.dart';
export 'src/space/notemark_v2_paths_impl.dart';
export 'src/assistant/sqlite_assistant_repository.dart';


export 'src/assistant/sqlite_assistant_goal_store.dart';
export 'src/assistant/sqlite_assistant_memory_store.dart';
export 'src/assistant/sqlite_assistant_memory_module_store.dart';
export 'src/assistant/sqlite_project_store.dart';
export 'src/assistant/sqlite_team_store.dart';
