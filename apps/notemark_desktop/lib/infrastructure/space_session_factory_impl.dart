import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';

/// 用数据层 `SpaceSession` 适配应用层 `SpaceSessionHandle`。
class SpaceSessionFactoryImpl implements SpaceSessionFactory {
  const SpaceSessionFactoryImpl(this.paths);

  final NotemarkV2PathsImpl paths;

  @override
  Future<SpaceSessionHandle> open(SpaceDescriptor space) async {
    return _SpaceSessionAdapter(SpaceSession.open(space, paths));
  }
}

class _SpaceSessionAdapter implements SpaceSessionHandle {
  _SpaceSessionAdapter(this._session);

  final SpaceSession _session;

  @override
  SpaceDescriptor get space => _session.space;

  @override
  ContentRepository get content => _session.content;

  @override
  TodoRepository get todos => _session.todos;

  @override
  SearchRepository get search => _session.search;

  @override
  TagRepository get tags => _session.tags;

  @override
  LinkRepository get links => _session.links;

  @override
  FileRepository get files => _session.files;

  @override
  void close() => _session.close();
}
