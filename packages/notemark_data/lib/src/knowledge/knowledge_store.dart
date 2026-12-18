import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';
import '../repository/sqlite_content_repository.dart';
import '../repository/sqlite_auxiliary_repositories.dart';

class KnowledgeSnapshot {
  const KnowledgeSnapshot({
    required this.contents,
    required this.tags,
    required this.links,
    required this.sets,
    required this.members,
    required this.entityTags,
    required this.recentIds,
    this.todoTitles = const <String, String>{},
  });
  final List<ContentEntity> contents;
  final List<Tag> tags;
  final List<ContentLink> links;
  final List<LinkSet> sets;
  final Map<String, Set<String>> members;
  final Map<String, Set<String>> entityTags;
  final List<String> recentIds;

  /// 未删除待办的 id 与标题；标签关系同样覆盖待办，供知识组织页展示。
  final Map<String, String> todoTitles;
}

/// 当前空间的文字笔记、链接集、标签和最近访问记录。
class KnowledgeStore {
  KnowledgeStore(this.database);
  final NotemarkDatabase database;

  /// 生成知识快照。
  ///
  /// [preloadedContents] 由调用方传入已按相同规则读取的内容索引时，跳过
  /// `content_rows` 的第二次全量分页扫描；知识组织页与工作台共用同一份内容
  /// 索引，重复扫描在内容量增长后会成为明显的主线程与数据库开销。
  Future<KnowledgeSnapshot> snapshot({
    List<ContentEntity>? preloadedContents,
  }) async {
    final List<ContentEntity> contents = preloadedContents != null
        ? <ContentEntity>[
            for (final ContentEntity item in preloadedContents)
              if (item.kind != ContentKind.todoNote) item,
          ]
        : await _loadContents();
    // 软删除不触发外键级联，链接集成员与最近打开里会留下指向已删内容的行；
    // 这里按当前可见内容过滤，回收站里的东西不该出现在链接集计数与排序里。
    final Set<String> visible = <String>{
      for (final ContentEntity item in contents) item.id,
    };
    final Map<String, Set<String>> members = <String, Set<String>>{};
    for (final row in database.select(
      'SELECT set_id,content_id FROM link_set_members',
    )) {
      final String contentId = row['content_id'] as String;
      if (!visible.contains(contentId)) continue;
      (members[row['set_id'] as String] ??= <String>{}).add(contentId);
    }
    final Map<String, String> todoTitles = <String, String>{
      for (final row in database.select(
        'SELECT id,title FROM todo_rows WHERE deleted_at IS NULL',
      ))
        row['id'] as String: row['title'] as String? ?? '',
    };
    final Map<String, Set<String>> entityTags = <String, Set<String>>{};
    for (final row in database.select(
      'SELECT entity_id,tag_id FROM entity_tags',
    )) {
      final String entityId = row['entity_id'] as String;
      // 标签可挂在内容与待办上：待办不在 content_rows 里，单独按 todo_rows 判断。
      if (!visible.contains(entityId) && !todoTitles.containsKey(entityId)) {
        continue;
      }
      (entityTags[entityId] ??= <String>{}).add(row['tag_id'] as String);
    }
    return KnowledgeSnapshot(
      contents: contents,
      tags: await SqliteTagRepository(database).listTags(),
      links: await SqliteLinkRepository(database).allLinks(limit: 1000000),
      sets: <LinkSet>[
        for (final row in database.select(
          'SELECT * FROM link_sets ORDER BY name,id',
        ))
          LinkSet(
            id: row['id'] as String,
            name: row['name'] as String,
            createdMs: row['created_ms'] as int,
            description: row['description'] as String?,
          ),
      ],
      members: members,
      entityTags: entityTags,
      todoTitles: todoTitles,
      recentIds: <String>[
        for (final row in database.select(
          'SELECT content_id FROM recent_content_rows ORDER BY opened_ms DESC',
        ))
          if (visible.contains(row['content_id'] as String))
            row['content_id'] as String,
      ],
    );
  }

  /// 全量读取可见内容；待办附属笔记只在待办内维护，不进入知识组织视图与双链索引。
  Future<List<ContentEntity>> _loadContents() async {
    final List<ContentEntity> contents = <ContentEntity>[];
    int offset = 0;
    while (true) {
      final List<ContentEntity> page = await SqliteContentRepository(
        database,
      ).list(limit: 500, offset: offset);
      contents.addAll(
        page.where((ContentEntity item) => item.kind != ContentKind.todoNote),
      );
      if (page.length < 500) break;
      offset += page.length;
    }
    return contents;
  }

  void recordOpened(String id, int now) {
    database.execute(
      'INSERT INTO recent_content_rows(content_id,opened_ms) VALUES (?,?) ON CONFLICT(content_id) DO UPDATE SET opened_ms=excluded.opened_ms',
      <Object?>[id, now],
    );
  }

  /// 删除项目时保留待办及子树，转入未关联项目。
  void deleteTodoProject(String id, int now) {
    database.transaction(() {
      if (database.select(
        'SELECT id FROM content_rows WHERE id=? AND kind=? AND deleted_at IS NULL',
        <Object?>[id, ContentKind.todoProject.wireName],
      ).isEmpty) {
        throw StateError('项目已不存在。');
      }
      int next =
          (database
                  .select(
                    "SELECT COALESCE(MAX(order_index),-1)+1 AS next FROM todo_rows WHERE project_id='default' AND parent_id IS NULL",
                  )
                  .single['next']
              as int);
      for (final root in database.select(
        'SELECT id FROM todo_rows WHERE project_id=? AND parent_id IS NULL ORDER BY order_index,id',
        <Object?>[id],
      )) {
        database.execute(
          "UPDATE todo_rows SET project_id='default',order_index=?,updated_ms=? WHERE id=?",
          <Object?>[next++, now, root['id']],
        );
      }
      database.execute(
        "UPDATE todo_rows SET project_id='default',updated_ms=? WHERE project_id=?",
        <Object?>[now, id],
      );
      database.execute(
        'UPDATE content_rows SET deleted_at=?,updated_ms=? WHERE id=?',
        <Object?>[now, now, id],
      );
    });
  }

  void saveTag(Tag tag) {
    if (tag.name.trim().isEmpty) throw ArgumentError('标签名称不能为空。');
    database.execute(
      'INSERT INTO tags(id,name,color,created_ms,metadata_json) VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,color=excluded.color',
      <Object?>[
        tag.id,
        tag.name.trim(),
        tag.color,
        tag.createdMs,
        jsonEncode(tag.metadata),
      ],
    );
  }

  void deleteTag(String id) {
    database.transaction(() {
      database.execute('DELETE FROM entity_tags WHERE tag_id=?', <Object?>[id]);
      database.execute('DELETE FROM tags WHERE id=?', <Object?>[id]);
    });
  }

  void setTags(String entityId, Set<String> ids, int now) {
    database.transaction(() {
      database.execute('DELETE FROM entity_tags WHERE entity_id=?', <Object?>[
        entityId,
      ]);
      for (final String id in ids) {
        if (database.select('SELECT id FROM tags WHERE id=?', <Object?>[
          id,
        ]).isEmpty) {
          throw ArgumentError('标签已不存在。');
        }
        database.execute(
          'INSERT INTO entity_tags(entity_id,tag_id,created_ms) VALUES (?,?,?)',
          <Object?>[entityId, id, now],
        );
      }
    });
  }

  void saveSet(LinkSet set) {
    if (set.name.trim().isEmpty) throw ArgumentError('链接集名称不能为空。');
    database.execute(
      'INSERT INTO link_sets(id,name,description,created_ms) VALUES (?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,description=excluded.description',
      <Object?>[set.id, set.name.trim(), set.description, set.createdMs],
    );
  }

  void deleteSet(String id) =>
      database.execute('DELETE FROM link_sets WHERE id=?', <Object?>[id]);

  void setMembers(String setId, Set<String> members, int now) {
    database.transaction(() {
      database.execute('DELETE FROM link_set_members WHERE set_id=?', <Object?>[
        setId,
      ]);
      for (final String id in members) {
        database.execute(
          'INSERT INTO link_set_members(set_id,content_id,created_ms) VALUES (?,?,?)',
          <Object?>[setId, id, now],
        );
      }
    });
  }

  /// 正文索引只替换自动产生的 body 链接，保留手工关系。
  Future<int> rebuildLinks() async {
    final KnowledgeSnapshot current = await snapshot();
    final Map<String, String> ids = <String, String>{
      for (final item in current.contents) item.id: item.id,
    };
    final Map<String, List<String>> titles = <String, List<String>>{};
    for (final item in current.contents) {
      (titles[item.title] ??= <String>[]).add(item.id);
    }
    String? resolveTarget(String raw) {
      String value = raw.trim();
      if (value.isEmpty || value.startsWith('#')) return null;
      try {
        value = Uri.decodeComponent(value);
      } on Object {
        // 保留原始值，继续按标题匹配。
      }
      if (value.startsWith('<') && value.contains('>')) {
        value = value.substring(1, value.indexOf('>')).trim();
      }
      // markdown 链接可以带标题（`[x](foo.md "标题")`）：只取地址部分。
      if (value.contains('"')) value = value.split('"').first.trim();
      if (value.startsWith('notemark://')) {
        value = value.substring('notemark://'.length);
      } else if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(value)) {
        return null;
      }
      // 片段与查询串不属于目标内容标识：`[[标题#小节]]`、`[x](foo.md#小节)`。
      final int fragment = value.indexOf(RegExp('[#?]'));
      if (fragment >= 0) value = value.substring(0, fragment).trim();
      if (value.isEmpty) return null;
      value = value.replaceAll('\\', '/');
      if (value.startsWith('/')) value = value.substring(1);
      for (final String prefix in <String>['documents/', 'notes/']) {
        if (value.startsWith(prefix)) {
          value = value.substring(prefix.length);
          break;
        }
      }
      if (value.isEmpty) return null;
      final String? exact = ids[value];
      if (exact != null) return exact;
      // 相对/绝对路径只按末段匹配：`foo/bar.md`、`../bar.md`、`./bar.md`。
      final List<String> segments = <String>[
        for (final String part in value.split('/'))
          if (part.isNotEmpty && part != '.' && part != '..') part,
      ];
      if (segments.isEmpty) return null;
      final String last = segments.last;
      String? byTitle(String key) {
        final List<String>? matches = titles[key];
        return matches != null && matches.length == 1 ? matches.single : null;
      }

      final String? byLastId = ids[last];
      if (byLastId != null) return byLastId;
      final String? byLastTitle = byTitle(last);
      if (byLastTitle != null) return byLastTitle;
      // 知识库里的站内文件链接带 .md / .markdown 后缀：去掉后缀按文件名匹配标题。
      final String stem = last.replaceFirst(
        RegExp(r'\.(md|markdown|mdown)$', caseSensitive: false),
        '',
      );
      if (stem.isEmpty || stem == last) return null;
      return ids[stem] ?? byTitle(stem);
    }

    final List<ContentLink> found = <ContentLink>[];
    for (final item in current.contents) {
      final ContentBody? body = await SqliteContentRepository(
        database,
      ).readBody(item.id);
      if (body == null) continue;
      final Set<String> targets = <String>{};
      final Iterable<RegExpMatch> wiki = RegExp(
        r'\[\[([^\]|]+)(?:\|[^\]]+)?\]\]',
      ).allMatches(body.body);
      for (final match in wiki) {
        final String? target = resolveTarget(match.group(1)!);
        if (target != null) targets.add(target);
      }
      final Iterable<RegExpMatch> markdown = RegExp(
        r'\[[^\]]*\]\(([^)]+)\)',
      ).allMatches(body.body);
      for (final match in markdown) {
        if (match.start > 0 && body.body[match.start - 1] == '!') continue;
        final String? target = resolveTarget(match.group(1)!);
        if (target != null) targets.add(target);
      }
      for (final match in RegExp(
        r'(?:notemark://|/)(?:documents|notes)/([^\s)"<>?#]+)',
      ).allMatches(body.body)) {
        final String? target = resolveTarget(match.group(0)!);
        if (target != null) targets.add(target);
      }
      for (final String target in targets.where((String id) => id != item.id)) {
        found.add(
          ContentLink(
            sourceId: item.id,
            targetId: target,
            kind: 'body',
            createdMs: body.updatedMs,
          ),
        );
      }
    }
    database.transaction(() {
      database.execute("DELETE FROM links WHERE kind='body'");
      for (final link in found) {
        database.execute(
          'INSERT INTO links(source_id,target_id,kind,created_ms) VALUES (?,?,?,?)',
          <Object?>[link.sourceId, link.targetId, link.kind, link.createdMs],
        );
      }
    });
    return found.length;
  }
}
