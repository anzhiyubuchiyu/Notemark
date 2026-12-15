import 'package:meta/meta.dart';

import 'space_descriptor.dart';

/// 空间注册表文档：全部空间 + 当前激活空间 + revision（乐观并发）。
@immutable
class SpaceRegistryDocument {
  const SpaceRegistryDocument({
    required this.spaces,
    required this.activeId,
    required this.revision,
  });

  const SpaceRegistryDocument.empty()
      : spaces = const <SpaceDescriptor>[],
        activeId = null,
        revision = 0;

  final List<SpaceDescriptor> spaces;
  final String? activeId;
  final int revision;

  SpaceDescriptor? get activeSpace {
    final String? id = activeId;
    if (id == null) {
      return null;
    }
    for (final space in spaces) {
      if (space.id == id) {
        return space;
      }
    }
    return null;
  }

  SpaceDescriptor? findById(String id) {
    for (final space in spaces) {
      if (space.id == id) {
        return space;
      }
    }
    return null;
  }

  SpaceDescriptor? findByPath(String normalizedPath) {
    for (final space in spaces) {
      if (space.normalizedPath == normalizedPath) {
        return space;
      }
    }
    return null;
  }

  SpaceRegistryDocument copyWith({
    List<SpaceDescriptor>? spaces,
    String? activeId,
    bool clearActive = false,
    int? revision,
  }) {
    return SpaceRegistryDocument(
      spaces: spaces ?? this.spaces,
      activeId: clearActive ? null : (activeId ?? this.activeId),
      revision: revision ?? this.revision,
    );
  }
}

/// 空间注册表契约。
abstract interface class SpaceRegistry {
  Future<SpaceRegistryDocument> load();

  /// 以 `expectedRevision` 做乐观并发校验；冲突时抛 `SpaceRegistryConflict`。
  Future<SpaceRegistryDocument> save(SpaceRegistryDocument document, {required int expectedRevision});

  Future<SpaceRegistryDocument> register(SpaceDescriptor space);

  Future<SpaceRegistryDocument> remove(String spaceId);

  Future<SpaceRegistryDocument> setActive(String spaceId);

  Future<SpaceRegistryDocument> touch(String spaceId, {required int openedAtMs});
}