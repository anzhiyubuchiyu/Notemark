import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';
import '../repository/sqlite_auxiliary_repositories.dart';
import '../repository/sqlite_content_repository.dart';
import '../repository/sqlite_search_repository.dart';
import '../repository/sqlite_todo_repository.dart';
import '../space/notemark_v2_paths_impl.dart';

/// 一个数据空间的运行期会话：拥有独立 SQLite 数据库与仓储实例。
class SpaceSession {
  SpaceSession._({
    required this.space,
    required this.database,
    required this.content,
    required this.todos,
    required this.search,
    required this.auxiliary,
  });

  final SpaceDescriptor space;
  final NotemarkDatabase database;
  final ContentRepository content;
  final TodoRepository todos;
  final SearchRepository search;
  final AuxiliaryRepository auxiliary;

  TagRepository get tags => auxiliary.tags;

  LinkRepository get links => auxiliary.links;

  FileRepository get files => auxiliary.files;

  static SpaceSession open(SpaceDescriptor space, NotemarkV2PathsImpl paths) {
    final spacePaths = paths.forSpace(space);
    for (final String directory in <String>[
      spacePaths.spaceRoot(space.id),
      spacePaths.attachmentsDir(space.id),
      spacePaths.cacheDir(space.id),
      spacePaths.projectDir(space.id, ProjectDescriptor.defaultId),
    ]) {
      Directory(directory).createSync(recursive: true);
    }
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      spacePaths.databaseFile(space.id),
    );
    final SqliteTagRepository tags = SqliteTagRepository(database);
    final SqliteLinkRepository links = SqliteLinkRepository(database);
    final SqliteFileRepository files = SqliteFileRepository(database);
    return SpaceSession._(
      space: space,
      database: database,
      content: SqliteContentRepository(database),
      todos: SqliteTodoRepository(database),
      search: SqliteSearchRepository(database),
      auxiliary: _Auxiliary(tags: tags, links: links, files: files),
    );
  }

  void close() => database.close();
}

class _Auxiliary implements AuxiliaryRepository {
  const _Auxiliary({
    required this.tags,
    required this.links,
    required this.files,
  });

  @override
  final TagRepository tags;

  @override
  final LinkRepository links;

  @override
  final FileRepository files;
}
