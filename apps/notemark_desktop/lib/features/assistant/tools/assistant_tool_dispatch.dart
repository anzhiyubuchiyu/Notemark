part of '../assistant_tools.dart';

extension _AssistantToolDispatch on DesktopToolExecutor {
  Future<String> _dispatchHostTool(
    AssistantToolCall call,
    NotemarkDatabase database,
    NotemarkDatabase aiDatabase,
    SqliteContentRepository content,
    SqliteSearchRepository search,
    SqliteTodoRepository todos,
    SqliteTagRepository tags,
    SqliteLinkRepository links,
    SqliteAssistantRepository conversations,
  ) async {
    final Map<String, dynamic> args = call.arguments;
    switch (call.name) {
      case 'read_library_items':
        final int limit = ((args['limit'] as num?)?.toInt() ?? 50).clamp(
          1,
          200,
        );
        // 文件夹供移动文档时选择父级，不占文档条数。
        final List<ContentEntity> documents = await content.list(
          kind: ContentKind.document,
          limit: limit,
        );
        final List<ContentEntity> folders = await content.list(
          kind: ContentKind.folder,
          limit: 200,
        );
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'scope': 'library',
          'count': documents.length,
          'items': <Map<String, dynamic>>[
            for (final ContentEntity item in documents)
              <String, dynamic>{
                'id': item.id,
                'title': item.title,
                'kind': item.kind.wireName,
                'parentId': item.parentId,
                'updatedMs': item.updatedMs,
              },
          ],
          'folders': <Map<String, dynamic>>[
            for (final ContentEntity folder in folders)
              <String, dynamic>{
                'id': folder.id,
                'title': folder.title,
                'parentId': folder.parentId,
              },
          ],
        });
      case 'search_library':
      case 'search_notes':
        final String query = (args['query'] as String?) ?? '';
        final notes = call.name == 'search_notes';
        final List<ContentSearchHit> hits = await search.search(
          query,
          kinds: {notes ? ContentKind.note : ContentKind.document},
          limit: ((args['limit'] as num?)?.toInt() ?? 10).clamp(
            1,
            notes ? 50 : 10,
          ),
        );
        return jsonEncode(<Map<String, dynamic>>[
          for (final ContentSearchHit hit in hits)
            <String, dynamic>{
              'id': hit.content.id,
              'title': hit.content.title,
              'snippet': _truncate(hit.snippet, 1200),
            },
        ]);
      case 'read_todos':
        final bool includeCompleted = args['includeCompleted'] != false;
        final int limit = ((args['limit'] as num?)?.toInt() ?? 200).clamp(
          1,
          500,
        );
        final int offset = max(0, (args['offset'] as num?)?.toInt() ?? 0);
        // 多取一条判断是否还有下一页，避免为 hasMore 再发一次 COUNT 查询。
        final List<TodoItem> items = await todos.list(
          includeCompleted: includeCompleted,
          limit: limit + 1,
          offset: offset,
        );
        final bool hasMore = items.length > limit;
        final List<TodoItem> page = hasMore ? items.sublist(0, limit) : items;
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'scope': 'todo',
          'count': page.length,
          'offset': offset,
          'hasMore': hasMore,
          if (hasMore) 'nextOffset': offset + page.length,
          'items': <Map<String, dynamic>>[
            for (final TodoItem item in page) _todoJson(item),
          ],
        });
      case 'append_note':
        final String id = (args['id'] as String?) ?? '';
        final String text = (args['text'] as String?) ?? '';
        final String result = await _editText(
          content,
          args,
          (String body) => body.isEmpty ? text : '$body\n$text',
        );
        if (jsonDecode(result)['ok'] == false) return result;
        return jsonEncode(<String, dynamic>{'id': id, 'appended': text.length});
      case 'current_time':
        return _clock().toIso8601String();
      case 'read_notes':
        final int limit = (args['limit'] as num?)?.toInt() ?? 50;
        final List<ContentEntity> notes = await content.list(
          kind: ContentKind.note,
          limit: limit.clamp(1, 200),
        );
        return _entitiesJson(notes);
      case 'create_note':
      case 'create_library_item':
        return await _createContent(
          content,
          call.name == 'create_note' ? ContentKind.note : ContentKind.document,
          (args['title'] as String?) ?? '',
          (args['body'] as String?) ?? '',
        );
      case 'write_note':
      case 'write_library_item':
        if (args['body'] is! String) {
          return toolFailure('invalid_arguments', '整篇替换必须提供 body。');
        }
        return await _writeBody(
          content,
          (args['id'] as String?) ?? '',
          args['body'] as String,
          call.name == 'write_note' ? ContentKind.note : ContentKind.document,
          args,
        );
      case 'rename_content':
        final String id = (args['id'] as String?) ?? '';
        final String title = ((args['title'] as String?) ?? '').trim();
        final ContentEntity? entity = await content.findById(id);
        if (entity == null) {
          return toolFailure('not_found', '未找到内容：$id');
        }
        if (title.isEmpty) {
          return toolFailure('invalid_arguments', '重命名失败：标题不能为空。');
        }
        await content.update(
          entity.copyWith(
            title: title,
            updatedMs: _clock().millisecondsSinceEpoch,
          ),
        );
        return jsonEncode(<String, dynamic>{'id': id, 'title': title});
      case 'move_content':
        final String id = (args['id'] as String?) ?? '';
        final String? parentId = _nullable(args['parentId'] as String?);
        final ContentEntity? entity = await content.findById(id);
        if (entity == null) {
          return toolFailure('not_found', '未找到内容：$id');
        }
        // 目录结构只服务知识库文档：笔记没有层级，文件夹也不能搬动。
        if (entity.kind == ContentKind.folder) {
          return toolFailure('invalid_arguments', '移动失败：文件夹不支持移动。');
        }
        if (entity.kind != ContentKind.document) {
          return parentId == null
              ? jsonEncode(<String, dynamic>{'id': id, 'parentId': null})
              : toolFailure('type_mismatch', '移动失败：只有知识库文档能放到文件夹下。');
        }
        if (parentId != null) {
          final ContentEntity? parent = await content.findById(parentId);
          if (parent == null) {
            return toolFailure('not_found', '移动失败：目标文件夹不存在：$parentId');
          }
          if (parent.kind != ContentKind.folder) {
            return toolFailure('invalid_arguments', '移动失败：目标不是文件夹：$parentId');
          }
        }
        await content.update(
          entity.copyWith(
            parentId: parentId,
            clearParent: parentId == null,
            updatedMs: _clock().millisecondsSinceEpoch,
          ),
        );
        return jsonEncode(<String, dynamic>{'id': id, 'parentId': parentId});
      case 'delete_content':
        final String id = (args['id'] as String?) ?? '';
        final ContentEntity? doomed = await content.findById(id);
        if (doomed == null) {
          return toolFailure('not_found', '未找到内容：$id');
        }
        final int deleteNow = _clock().millisecondsSinceEpoch;
        // 删文件夹时把直接子项上提到它的父级：否则子项会挂在一个已删除的
        // parent_id 上，从列表与大纲里彻底消失而无法恢复。
        if (doomed.kind == ContentKind.folder) {
          // 只取直接子项：靠 parent_id 过滤，不把整个空间读进内存。
          final List<ContentEntity> children = await content.list(
            parentId: id,
            limit: 2000,
          );
          for (final ContentEntity child in children) {
            await content.update(
              child.copyWith(
                parentId: doomed.parentId,
                clearParent: doomed.parentId == null,
                updatedMs: deleteNow,
              ),
            );
          }
        }
        await content.softDelete(id, deletedAtMs: deleteNow);
        return jsonEncode(<String, dynamic>{'id': id, 'deleted': true});
      case 'read_todo':
        final String id = (args['id'] as String?) ?? '';
        final TodoItem? todo = await todos.findById(id);
        // 未命中时必须带上 id：空串让模型无法判断找错的是哪一条。
        if (todo == null || todo.isDeleted) {
          return _missingTodo(id);
        }
        final TodoDetailsSnapshot details = TodoDetailsStore(database).load(id);
        return jsonEncode(<String, dynamic>{
          ..._todoJson(todo),
          'noteCount': details.noteIds.length,
          'fileCount': details.fileIds.length,
          'issueCount': details.issues.length,
          'activityCount': details.activity.length,
        });
      case 'read_todo_notes':
        final String id = (args['id'] as String?) ?? '';
        final TodoItem? todo = await todos.findById(id);
        if (todo == null || todo.isDeleted) {
          return _missingTodo(id);
        }
        final TodoDetailsSnapshot details = TodoDetailsStore(database).load(id);
        final List<Map<String, dynamic>> notes = <Map<String, dynamic>>[];
        // 按每一项自己的数据域裁决：待办读权限不能顺带把笔记、知识库标题带出去。
        final Map<String, int> omitted = <String, int>{};
        for (final String noteId in details.noteIds) {
          final String kind = details.noteKinds[noteId] ?? '';
          final String? domain = _noteDomainOf(kind);
          if (domain == null || !_canReadDomain(domain)) {
            final String bucket = domain ?? (kind.isEmpty ? 'unknown' : kind);
            omitted.update(bucket, (int n) => n + 1, ifAbsent: () => 1);
            continue;
          }
          final String title = details.noteTitles[noteId] ?? '';
          notes.add(<String, dynamic>{
            'id': noteId,
            'title': title,
            'kind': kind,
            // 内容本身已删除（单个笔记进了回收站）时保留行但标明，与界面一致。
            'available': title.isNotEmpty,
          });
        }
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'scope': 'todo_note',
          'todoId': id,
          'count': notes.length,
          'items': notes,
          if (omitted.isNotEmpty) 'omitted': omitted,
        });
      case 'read_todo_note':
        final String id = (args['id'] as String?) ?? '';
        final String noteId = (args['noteId'] as String?) ?? '';
        final TodoItem? todo = await todos.findById(id);
        if (todo == null || todo.isDeleted) {
          return _missingTodo(id);
        }
        final TodoDetailsSnapshot details = TodoDetailsStore(database).load(id);
        if (!details.noteIds.contains(noteId)) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '这条待办没有关联笔记：$noteId',
            'code': 'note_not_attached',
            'retriable': false,
          });
        }
        final String kind = details.noteKinds[noteId] ?? '';
        final String? domain = _noteDomainOf(kind);
        if (domain == null) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '不支持的关联类型：${kind.isEmpty ? noteId : kind}',
            'code': 'unsupported_note_kind',
            'retriable': false,
          });
        }
        if (!_canReadDomain(domain)) {
          return _domainDenied(domain);
        }
        final ContentBody? noteBody = await content.readBody(noteId);
        return jsonEncode(<String, dynamic>{
          'id': noteId,
          'title': details.noteTitles[noteId] ?? '',
          'kind': kind,
          'body': _truncate(noteBody?.body ?? ''),
          'truncated': (noteBody?.body ?? '').length > 20000,
        });
      case 'create_todo':
        final int now = _clock().millisecondsSinceEpoch;
        final String title = ((args['title'] as String?) ?? '').trim();
        if (title.isEmpty) {
          return toolFailure('invalid_arguments', '创建失败：标题不能为空。');
        }
        final String projectId =
            _nullable(args['projectId'] as String?) ?? 'default';
        final String? projectError = await _todoProjectError(
          content,
          projectId,
        );
        if (projectError != null) return projectError;
        final String? parentId = _nullable(args['parentId'] as String?);
        final String? parentError = await _todoParentError(
          todos,
          parentId,
          projectId: projectId,
          selfId: null,
        );
        if (parentError != null) return parentError;
        // 与界面新建一致：新待办排在同级末尾，而不是沿用默认的 0。
        final List<TodoItem> siblings = await todos.list(
          projectId: projectId,
        );
        final int nextOrder = siblings
                .where((TodoItem item) => item.parentId == parentId)
                .fold<int>(
                  0,
                  (int max, TodoItem item) =>
                      item.orderIndex > max ? item.orderIndex : max,
                ) +
            1;
        final TodoItem todo = await todos.insert(
          TodoItem(
            id: _newId(now, prefix: 'todo'),
            projectId: projectId,
            parentId: parentId,
            title: title,
            orderIndex: nextOrder,
            createdMs: now,
            updatedMs: now,
          ),
        );
        return jsonEncode(<String, dynamic>{
          'id': todo.id,
          'title': todo.title,
          'parentId': ?parentId,
          'orderIndex': todo.orderIndex,
        });
      case 'delete_todo':
        final String id = (args['id'] as String?) ?? '';
        final TodoItem? doomed = await todos.findById(id);
        // 老实现不看行数就回 deleted:true，删一个不存在的 id 也算成功。
        if (doomed == null || doomed.isDeleted) {
          return _missingTodo(id);
        }
        await todos.softDelete(
          id,
          deletedAtMs: _clock().millisecondsSinceEpoch,
        );
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'id': id,
          'deleted': true,
        });
      case 'restore_todo':
        final String id = (args['id'] as String?) ?? '';
        final TodoItem? target = await todos.findById(id);
        if (target == null) {
          return _missingTodo(id);
        }
        if (!target.isDeleted) {
          return jsonEncode(<String, dynamic>{
            'ok': true,
            'id': id,
            'restored': false,
            'note': '该待办未在回收站中。',
          });
        }
        await todos.restore(id, restoredAtMs: _clock().millisecondsSinceEpoch);
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'id': id,
          'restored': true,
        });
      case 'list_tags':
        final List<Tag> tagsList = await tags.listTags();
        return _listJson('tag', tagsList.length, <Map<String, dynamic>>[
          for (final Tag tag in tagsList)
            <String, dynamic>{'id': tag.id, 'name': tag.name},
        ]);
      case 'read_backlinks':
        final String id = (args['id'] as String?) ?? '';
        final List<ContentLink> backlinks = await links.backlinks(id);
        return _listJson('backlink', backlinks.length, <Map<String, dynamic>>[
          for (final ContentLink link in backlinks)
            <String, dynamic>{
              'sourceId': link.sourceId,
              'targetId': link.targetId,
              'kind': link.kind,
              'label': link.label,
            },
        ]);
      case 'list_conversations':
      case 'search_conversations':
      case 'search_conversation_history':
      case 'read_conversation_history':
        return _readConversations(conversations, call);
      case 'read_content_outline':
        final String outlineId = (args['id'] as String?) ?? '';
        final ContentEntity? outlineEntity = await content.findById(outlineId);
        if (outlineEntity == null) {
          return toolFailure('not_found', '未找到内容：$outlineId');
        }
        // 大纲按块结构取：富文本正文是块 JSON，按行扫 # 只会得到空结果。
        final _EditorContentState outlineState = await _editorState(
          content,
          outlineEntity,
        );
        return jsonEncode(<String, dynamic>{
          'id': outlineId,
          'title': outlineEntity.title,
          'outline': _outline(outlineState.document),
        });
      case 'replace_text':
        final String oldText = (args['oldText'] as String?) ?? '';
        final String newText = (args['newText'] as String?) ?? '';
        if (oldText.isEmpty) {
          return toolFailure('invalid_arguments', '替换失败：oldText 不能为空。');
        }
        return await _editText(
          content,
          args,
          (String before) => args['all'] == true
              ? before.replaceAll(oldText, newText)
              : before.replaceFirst(oldText, newText),
        );

      case 'web_fetch':
        final String url = (args['url'] as String?) ?? '';
        // 抓取失败（TLS、非 200、超时）不应中断整个 Agent 循环，
        // 而是把错误作为结构化结果交回模型判断。
        try {
          final AssistantWebPage page = await const AssistantWebPageFetcher()
              .fetch(url);
          return jsonEncode(page.toJson());
        } catch (error) {
          return _toolError('web_page', error);
        }
      case 'todo_update':
        final String todoWriteId = (args['id'] as String?) ?? '';
        final Set<String> seenTodoIds = <String>{};
        final List<String> todoWriteIds = <String>[
          if (todoWriteId.isNotEmpty) todoWriteId,
          for (final Object? item
              in (args['ids'] as List<dynamic>?) ?? <dynamic>[])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ].where(seenTodoIds.add).toList(growable: false);
        if (todoWriteIds.isEmpty) {
          return toolFailure('invalid_arguments', '更新待办失败：必须提供 id 或 ids。');
        }
        final String? newTitle = _nullable(args['title'] as String?);
        if (newTitle != null && todoWriteIds.length > 1) {
          return toolFailure('invalid_arguments', '更新待办失败：改标题一次只能处理一条。');
        }
        final bool? newCompleted = args.containsKey('completed')
            ? args['completed'] == true
            : null;
        // 移动（换父级 / 换项目）只对单条生效：批量移动语义不清且容易成环。
        final bool moves =
            args.containsKey('parentId') || args.containsKey('projectId');
        if (moves && todoWriteIds.length > 1) {
          return toolFailure('invalid_arguments', '更新待办失败：移动父级或项目一次只能处理一条。');
        }
        if (newTitle == null && newCompleted == null && !moves) {
          return toolFailure(
            'invalid_arguments',
            '请提供 title、completed、parentId 或 projectId。',
          );
        }
        final int nowMs = _clock().millisecondsSinceEpoch;
        // 提前校验移动目标：项目存在，父项必须存在、未删除、同项目，且不能落到自己的子树里。
        String? moveProjectId;
        String? moveParentId;
        bool clearParent = false;
        TodoItem? moveSelf;
        if (moves) {
          final TodoItem? self = await todos.findById(todoWriteIds.single);
          moveSelf = self;
          final String? requestedProject = _nullable(
            args['projectId'] as String?,
          );
          final String? projectError = requestedProject == null
              ? null
              : await _todoProjectError(content, requestedProject);
          if (projectError != null) return projectError;
          final String? requested = _nullable(args['parentId'] as String?);
          clearParent = args.containsKey('parentId') && requested == null;
          moveProjectId = requestedProject ?? self?.projectId;
          if (self != null) {
            // 换项目时未显式指定父项：原父项不在新项目里就回到顶层，
            // 避免把子项带进一个不存在于新项目的父级。
            String? effectiveParent = requested ?? self.parentId;
            if (requested == null && !clearParent && effectiveParent != null) {
              final TodoItem? oldParent = await todos.findById(effectiveParent);
              if (oldParent == null ||
                  oldParent.isDeleted ||
                  oldParent.projectId != (moveProjectId ?? self.projectId)) {
                effectiveParent = null;
              }
            }
            final String? parentError = await _todoParentError(
              todos,
              effectiveParent,
              projectId: moveProjectId ?? self.projectId,
              selfId: self.id,
            );
            if (parentError != null) return parentError;
            moveParentId = clearParent ? null : effectiveParent;
          }
        }
        int updatedCount = 0;
        final List<String> missingIds = <String>[];
        String? resolvedTitle;
        for (final String itemId in todoWriteIds) {
          final TodoItem? item = await todos.findById(itemId);
          // 已在回收站里的待办不参与普通字段更新，否则模型会以为改成功了。
          if (item == null || item.isDeleted) {
            missingIds.add(itemId);
            continue;
          }
          final bool itemMoves = moves && itemId == todoWriteIds.single;
          if (itemMoves && moveSelf != null) {
            // 与界面移动一致：整棵子树跟着换项目，只改根节点的父级。
            final List<TodoItem> projectItems = await todos.list(
              projectId: item.projectId,
            );
            final Set<String> descendants = <String>{item.id};
            bool changed = true;
            while (changed) {
              changed = false;
              for (final TodoItem candidate in projectItems) {
                if (descendants.contains(candidate.parentId) &&
                    descendants.add(candidate.id)) {
                  changed = true;
                }
              }
            }
            for (final TodoItem child in projectItems) {
              if (child.id == item.id || !descendants.contains(child.id)) {
                continue;
              }
              await todos.update(
                TodoItem(
                  id: child.id,
                  projectId: moveProjectId ?? child.projectId,
                  parentId: child.parentId,
                  title: child.title,
                  orderIndex: child.orderIndex,
                  completed: child.completed,
                  createdMs: child.createdMs,
                  updatedMs: nowMs,
                  metadata: child.metadata,
                ),
              );
              updatedCount++;
            }
          }
          await todos.update(
            itemMoves
                ? TodoItem(
                    id: item.id,
                    projectId: moveProjectId ?? item.projectId,
                    parentId: moveParentId,
                    title: newTitle ?? item.title,
                    orderIndex: item.orderIndex,
                    completed: newCompleted ?? item.completed,
                    createdMs: item.createdMs,
                    updatedMs: nowMs,
                    metadata: item.metadata,
                  )
                : item.copyWith(
                    title: newTitle,
                    completed: newCompleted,
                    updatedMs: nowMs,
                  ),
          );
          updatedCount++;
          resolvedTitle ??= newTitle ?? item.title;
        }
        if (updatedCount == 0) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error':
                '更新待办失败：未找到 ${missingIds.map((String id) => '「$id」').join('、')}。',
            'code': 'missing_todo',
            'retriable': false,
            'missing': missingIds,
          });
        }
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'updated': updatedCount,
          if (missingIds.isNotEmpty) 'missing': missingIds,
          if (todoWriteIds.length == 1) 'title': ?resolvedTitle,
          'completed': ?newCompleted,
        });
      case 'create_tag':
        final String tagName = ((args['name'] as String?) ?? '').trim();
        if (tagName.isEmpty) {
          return toolFailure('invalid_arguments', '创建失败：标签名不能为空。');
        }
        final int tagNow = _clock().millisecondsSinceEpoch;
        final Tag createdTag = await tags.createTag(
          Tag(
            id: _newId(tagNow, prefix: 'tag'),
            name: tagName,
            createdMs: tagNow,
            color: _nullable(args['color'] as String?),
          ),
        );
        return jsonEncode(<String, dynamic>{
          'id': createdTag.id,
          'name': createdTag.name,
        });
      case 'assign_tag':
        await tags.attachTag(
          (args['entityId'] as String?) ?? '',
          (args['tagId'] as String?) ?? '',
          createdMs: _clock().millisecondsSinceEpoch,
        );
        return jsonEncode(<String, dynamic>{'attached': true});
      case 'remove_tag':
        await tags.detachTag(
          (args['entityId'] as String?) ?? '',
          (args['tagId'] as String?) ?? '',
        );
        return jsonEncode(<String, dynamic>{'attached': false});
      case 'create_link':
        await links.addLink(
          ContentLink(
            sourceId: (args['sourceId'] as String?) ?? '',
            targetId: (args['targetId'] as String?) ?? '',
            createdMs: _clock().millisecondsSinceEpoch,
            label: _nullable(args['label'] as String?),
          ),
        );
        return jsonEncode(<String, dynamic>{'linked': true});
      case 'delete_link':
        await links.removeLink(
          (args['sourceId'] as String?) ?? '',
          (args['targetId'] as String?) ?? '',
        );
        return jsonEncode(<String, dynamic>{'linked': false});
      case 'search_links':
        final String linkId = (args['id'] as String?) ?? '';
        final List<ContentLink> outgoing = await links.linksFrom(linkId);
        final List<ContentLink> incoming = await links.backlinks(linkId);
        return jsonEncode(<String, dynamic>{
          'outgoing': _linksJson(outgoing),
          'backlinks': _linksJson(incoming),
        });
      case 'create_conversation':
        final int conversationNow = _clock().millisecondsSinceEpoch;
        final String conversationTitle = ((args['title'] as String?) ?? '')
            .trim();
        final AssistantConversation createdConversation = await conversations
            .createConversation(
              id: _newId(conversationNow, prefix: 'conversation'),
              title: conversationTitle.isEmpty ? '新会话' : conversationTitle,
              nowMs: conversationNow,
            );
        onConversationChanged?.call();
        return jsonEncode(<String, dynamic>{
          'id': createdConversation.id,
          'title': createdConversation.title,
        });
      case 'rename_conversation':
        final String renameId = (args['id'] as String?) ?? '';
        final String renameTitle = ((args['title'] as String?) ?? '').trim();
        if (renameTitle.isEmpty) {
          return toolFailure('invalid_arguments', '重命名失败：标题不能为空。');
        }
        if (await conversations.findConversation(renameId) == null) {
          return toolFailure('not_found', '未找到会话：$renameId');
        }
        await conversations.renameConversation(
          renameId,
          renameTitle,
          nowMs: _clock().millisecondsSinceEpoch,
        );
        onConversationChanged?.call();
        return jsonEncode(<String, dynamic>{
          'id': renameId,
          'title': renameTitle,
        });
      case 'create_goal':
        final String conversation = conversationId ?? '';
        if (conversation.isEmpty) {
          return toolFailure('no_conversation', '创建目标失败：当前没有会话。');
        }
        final SqliteAssistantGoalStore goalStore = SqliteAssistantGoalStore(
          aiDatabase,
        );
        final int activeGoals = await goalStore.activeGoalCount(conversation);
        if (!const AssistantGoalGuard().canCreateGoal(activeGoals)) {
          return toolFailure('state_conflict', '已有进行中的目标，请先完成或放弃。');
        }
        final String objective = ((args['objective'] as String?) ?? '').trim();
        if (objective.isEmpty) {
          return toolFailure('invalid_arguments', '创建目标失败：objective 不能为空。');
        }
        final int goalNow = _clock().millisecondsSinceEpoch;
        final AssistantGoal goal = AssistantGoal(
          id: _newId(goalNow, prefix: 'goal'),
          title: objective,
          description: '',
          createdMs: goalNow,
          updatedMs: goalNow,
        );
        await goalStore.saveGoal(conversation, goal);
        return jsonEncode(goal.toJson());
      case 'get_goal':
        final String readConversation = conversationId ?? '';
        if (readConversation.isEmpty) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '当前没有会话，读不到目标。',
            'code': 'missing_conversation',
            'retriable': false,
          });
        }
        // 只暴露进行中的目标：已结束的目标不再参与续跑，作为当前目标返回会误导模型。
        final AssistantGoal? current = await SqliteAssistantGoalStore(
          aiDatabase,
        ).activeGoal(readConversation);
        return jsonEncode(<String, dynamic>{
          'ok': true,
          if (current == null) 'goal': null else 'goal': current.toJson(),
        });
      case 'update_goal':
        final String targetConversation = conversationId ?? '';
        if (targetConversation.isEmpty) {
          return toolFailure('no_conversation', '更新目标失败：当前没有会话。');
        }
        final String goalId = (args['goal_id'] as String?) ?? '';
        final SqliteAssistantGoalStore targetStore = SqliteAssistantGoalStore(
          aiDatabase,
        );
        final List<AssistantGoal> goals = await targetStore.listGoals(
          targetConversation,
        );
        AssistantGoal? target;
        for (final AssistantGoal item in goals) {
          if (item.id == goalId) {
            target = item;
            break;
          }
        }
        if (target == null) {
          return toolFailure('not_found', '未找到目标：$goalId');
        }
        final int? expectedRevision = (args['revision'] as num?)?.toInt();
        if (expectedRevision == null) {
          return toolFailure(
            'invalid_arguments',
            '更新目标失败：必须提供 get_goal 返回的 revision。',
          );
        }
        if (expectedRevision != target.revision) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '修订号已过期：请重新 get_goal 后按最新 revision 重试。',
            'code': 'revision_conflict',
            'expected_revision': target.revision,
            'got_revision': expectedRevision,
          });
        }
        final String action = (args['action'] as String? ?? '').trim();
        if (!<String>{
          'edit',
          'pause',
          'resume',
          'complete',
          'abandon',
          'block',
          'blocked',
        }.contains(action)) {
          return toolFailure(
            'invalid_arguments',
            '动作无效：仅支持 edit、pause、resume、complete、abandon 或 block。',
          );
        }
        // 动作 → 目标状态：blocked 可恢复，abandoned 不可恢复，两者都保留可区分的 wire 名。
        final AssistantGoalStatus nextStatus = switch (action) {
          'pause' => AssistantGoalStatus.paused,
          'resume' => AssistantGoalStatus.active,
          'complete' => AssistantGoalStatus.completed,
          'abandon' => AssistantGoalStatus.abandoned,
          'block' || 'blocked' => AssistantGoalStatus.blocked,
          _ => target.status,
        };
        if (target.isTerminal) {
          return toolFailure('state_conflict', '目标已结束，不能重新激活。');
        }
        if ((nextStatus == AssistantGoalStatus.active) &&
            target.status != AssistantGoalStatus.active &&
            await targetStore.activeGoalCount(targetConversation) > 0) {
          return toolFailure('state_conflict', '已有进行中的目标，请先暂停、完成或放弃。');
        }
        final String? nextObjective = (args['objective'] as String?)?.trim();
        final String blockedReason = (args['blocked_reason'] as String? ?? '')
            .trim();
        if (nextStatus == AssistantGoalStatus.blocked &&
            blockedReason.isEmpty) {
          return toolFailure(
            'invalid_arguments',
            '把目标标记为 blocked 时必须给出 blocked_reason。',
          );
        }
        final AssistantGoal updatedGoal = target.copyWith(
          title: nextObjective == null || nextObjective.isEmpty
              ? target.title
              : nextObjective,
          status: nextStatus,
          blockedReason: nextStatus == AssistantGoalStatus.blocked
              ? blockedReason
              : '',
          updatedMs: _clock().millisecondsSinceEpoch,
          revision: target.revision + 1,
        );
        // 上面的校验只是给模型的可读提示；真正的并发保护在存储层的事务里：
        // 读、比对 revision、写入原子完成，两个并发更新不会都通过。
        final AssistantGoal? committed = await targetStore.updateGoalCas(
          conversationId: targetConversation,
          goalId: goalId,
          expectedRevision: expectedRevision,
          transform: (_) => updatedGoal,
        );
        if (committed == null) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '修订号已过期：请重新 get_goal 后按最新 revision 重试。',
            'code': 'revision_conflict',
            'retriable': false,
          });
        }
        return jsonEncode(committed.toJson());
      case 'worklist_write':
        final String worklistConversation = conversationId ?? '';
        if (worklistConversation.isEmpty) {
          return toolFailure('no_conversation', '更新工作清单失败：当前没有会话。');
        }
        final List<AssistantWorkItem> workItems = <AssistantWorkItem>[
          for (final Object? item
              in (args['items'] as List<dynamic>?) ?? <dynamic>[])
            if (item is Map<String, dynamic>) AssistantWorkItem.fromJson(item),
        ];
        final String? worklistError = const AssistantGoalGuard()
            .validateWorklist(workItems);
        if (worklistError != null) {
          return toolFailure('invalid_arguments', worklistError);
        }
        final SqliteAssistantGoalStore worklistStore = SqliteAssistantGoalStore(
          aiDatabase,
        );
        final AssistantGoal? activeGoal = await worklistStore.activeGoal(
          worklistConversation,
        );
        final AssistantWorklist worklist = AssistantWorklist(
          // goalId 是弱引用：没有进行中目标时留空，不伪造目标。
          goalId: activeGoal?.id ?? '',
          items: workItems,
          updatedMs: _clock().millisecondsSinceEpoch,
        );
        await worklistStore.saveWorklist(worklistConversation, worklist);
        final int pending = workItems
            .where(
              (AssistantWorkItem item) =>
                  item.status == AssistantWorkStatus.pending,
            )
            .length;
        final int inProgress = workItems
            .where(
              (AssistantWorkItem item) =>
                  item.status == AssistantWorkStatus.inProgress,
            )
            .length;
        final int completed = workItems
            .where(
              (AssistantWorkItem item) =>
                  item.status == AssistantWorkStatus.completed,
            )
            .length;
        return jsonEncode(<String, dynamic>{
          'items': <Map<String, dynamic>>[
            for (final AssistantWorkItem item in workItems)
              <String, dynamic>{
                'title': item.title,
                'status': item.status.toolWireName,
              },
          ],
          'counts': <String, dynamic>{
            'pending': pending,
            'inProgress': inProgress,
            'completed': completed,
          },
          if (worklist.goalId.isNotEmpty) 'goal_id': worklist.goalId,
        });
      case 'worklist_read':
        final String readWorklistConversation = conversationId ?? '';
        if (readWorklistConversation.isEmpty) {
          return toolFailure('no_conversation', '读取工作清单失败：当前没有会话。');
        }
        final AssistantWorklist? current = await SqliteAssistantGoalStore(
          aiDatabase,
        ).worklist(readWorklistConversation);
        final List<AssistantWorkItem> readItems =
            current?.items ?? const <AssistantWorkItem>[];
        final int readPending = readItems
            .where(
              (AssistantWorkItem item) =>
                  item.status == AssistantWorkStatus.pending,
            )
            .length;
        final int readInProgress = readItems
            .where(
              (AssistantWorkItem item) =>
                  item.status == AssistantWorkStatus.inProgress,
            )
            .length;
        final int readCompleted = readItems
            .where(
              (AssistantWorkItem item) =>
                  item.status == AssistantWorkStatus.completed,
            )
            .length;
        return jsonEncode(<String, dynamic>{
          'items': <Map<String, dynamic>>[
            for (final AssistantWorkItem item in readItems)
              <String, dynamic>{
                'title': item.title,
                'status': item.status.toolWireName,
              },
          ],
          'counts': <String, dynamic>{
            'pending': readPending,
            'inProgress': readInProgress,
            'completed': readCompleted,
          },
          if ((current?.goalId ?? '').isNotEmpty) 'goal_id': current!.goalId,
        });
      case 'write_instructions':
        final Future<void> Function(String value)? writer = instructionsWriter;
        if (writer == null) {
          return toolFailure('tool_unavailable', '当前运行时不支持写入系统提示词。');
        }
        final String instructions = ((args['instructions'] as String?) ?? '')
            .trim();
        if (instructions.isEmpty) {
          return toolFailure('invalid_arguments', '写入失败：提示词不能为空。');
        }
        await writer(instructions);
        return jsonEncode(<String, dynamic>{'saved': true});
      case 'team.snapshot':
      case 'team.create_team':
      case 'team.manage_member':
      case 'team.create_task':
      case 'team.update_task':
      case 'team.update_goal':
      case 'team.mode':
        return _collaborate(call, database);
      case 'remember_memory':
        return await _rememberMemory(args, call.id, aiDatabase);
      case 'read_memory_graph':
        final SqliteAssistantMemoryStore memoryStore =
            SqliteAssistantMemoryStore(aiDatabase);
        final String? id = _nullable(args['id'] as String?);
        final ({String? module, bool unclassified}) moduleFilter =
            _memoryModuleFilter(args['module']);
        final List<AssistantMemoryRecord> records;
        if (id != null) {
          final AssistantMemoryRecord? record = await memoryStore.read(id);
          records =
              record != null &&
                  (projectId == null || record.projectId == projectId)
              ? <AssistantMemoryRecord>[record]
              : <AssistantMemoryRecord>[];
        } else {
          final int limit = ((args['limit'] as num?)?.toInt() ?? 20).clamp(
            1,
            100,
          );
          records = await memoryStore.search(
            query: '',
            // 只查未归类记忆时先多取一些，过滤后仍能满足 limit。
            limit: moduleFilter.unclassified ? 100 : limit,
            offset: moduleFilter.unclassified
                ? 0
                : ((args['offset'] as num?)?.toInt() ?? 0).clamp(0, 0x7fffffff),
            order: 'recent',
            projectId: projectId,
            conversationId: args['conversationId'] as String?,
            module: moduleFilter.module,
          );
        }
        final List<AssistantMemoryRecord> kept = moduleFilter.unclassified
            ? <AssistantMemoryRecord>[
                    for (final AssistantMemoryRecord record in records)
                      if (record.module.isEmpty) record,
                  ]
                  .take(((args['limit'] as num?)?.toInt() ?? 20).clamp(1, 100))
                  .toList()
            : records;
        for (final AssistantMemoryRecord record in kept) {
          if (turnId != null &&
              record.turnId == turnId &&
              record.conversationId == memoryConversation) {
            _confirmedTurnMemoryIds.add(record.id);
          }
        }
        return jsonEncode(<Map<String, dynamic>>[
          for (final AssistantMemoryRecord record in kept) record.toJson(),
        ]);
      case 'search_memory_graph':
        if (args['query'] is! String) {
          return toolFailure('invalid_arguments', '检索失败：query 必填且必须是字符串。');
        }
        final SqliteAssistantMemoryStore searchStore =
            SqliteAssistantMemoryStore(aiDatabase);
        final Set<AssistantMemoryKind> kinds = <AssistantMemoryKind>{};
        for (final Object? kind
            in (args['kinds'] as List<dynamic>?) ?? <dynamic>[]) {
          if (kind is! String ||
              !<String>{
                'module',
                'fact',
                'preference',
                'decision',
              }.contains(kind)) {
            return toolFailure('invalid_arguments', '检索失败：kinds 包含未知类型。');
          }
          kinds.add(AssistantMemoryKind.fromWire(kind));
        }
        final String order = (args['order'] as String?) ?? 'score';
        if (order != 'score' && order != 'recent') {
          return toolFailure(
            'invalid_arguments',
            '检索失败：order 仅支持 score 或 recent。',
          );
        }
        final ({String? module, bool unclassified}) searchFilter =
            _memoryModuleFilter(args['module']);
        final List<AssistantMemorySearchMatch> results = await searchStore
            .searchMatches(
              query: args['query'] as String,
              kinds: kinds.isEmpty ? null : kinds,
              order: order,
              projectId: projectId,
              conversationId: args['conversationId'] as String?,
              module: searchFilter.module,
              offset: searchFilter.unclassified
                  ? 0
                  : ((args['offset'] as num?)?.toInt() ?? 0).clamp(
                      0,
                      0x7fffffff,
                    ),
              // 只查未归类记忆时先多取一些，过滤后仍能满足 limit。
              limit: searchFilter.unclassified
                  ? 100
                  : ((args['limit'] as num?)?.toInt() ?? 20).clamp(1, 100),
            );
        final List<AssistantMemorySearchMatch> keptMatches =
            searchFilter.unclassified
            ? <AssistantMemorySearchMatch>[
                    for (final AssistantMemorySearchMatch match in results)
                      if (match.record.module.isEmpty) match,
                  ]
                  .take(((args['limit'] as num?)?.toInt() ?? 20).clamp(1, 100))
                  .toList()
            : results;
        return jsonEncode(<Map<String, dynamic>>[
          for (final AssistantMemorySearchMatch match in keptMatches)
            match.toJson(),
        ]);
      case 'write_memory_graph':
        final String id = ((args['id'] as String?) ?? '').trim();
        final String module = ((args['module'] as String?) ?? '')
            .trim()
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'/+$'), '');
        if (id.isEmpty || module.isEmpty) {
          return toolFailure('invalid_arguments', '归属失败：id 和模块完整路径不能为空。');
        }
        final SqliteAssistantMemoryStore writeStore =
            SqliteAssistantMemoryStore(aiDatabase);
        final AssistantMemoryRecord? record = await writeStore.read(id);
        if (record == null ||
            turnId == null ||
            record.turnId != turnId ||
            record.conversationId != memoryConversation ||
            !_confirmedTurnMemoryIds.contains(id)) {
          return toolFailure('invalid_arguments', '归属失败：id 必须是已读取确认的本轮记忆节点。');
        }
        if (record.module == module) {
          return jsonEncode(<String, dynamic>{
            ...record.toJson(),
            'unchanged': true,
          });
        }
        final bool userRequestedChange = RegExp(
          r'(更改|修改|重新|调整|移到|移动|改为|更换|放到).*(记忆|模块|归属)|(记忆|模块|归属).*(更改|修改|重新|调整|移到|移动|改为|更换|放到)|(change|move|reassign).*(memory|module)|(memory|module).*(change|move|reassign)',
          caseSensitive: false,
        ).hasMatch(currentUserRequest);
        if (record.manualAssignment &&
            record.module.isNotEmpty &&
            !userRequestedChange) {
          return jsonEncode(<String, dynamic>{
            ...record.toJson(),
            'unchanged': true,
            'reason': '保留用户手动归属',
          });
        }
        final AssistantMemoryRecord updated = record.copyWith(module: module);
        await writeStore.write(updated);
        onMemoryChanged?.call();
        return jsonEncode(updated.toJson());
      case 'initialize_memory_modules':
        final String moduleProject = (projectId ?? '').trim();
        if (moduleProject.isEmpty) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '当前会话没有项目归属，无法初始化模块节点。',
            'code': 'missing_project',
            'retriable': false,
          });
        }
        final List<MemoryModuleEntry> modules;
        try {
          final parsed = MemoryModuleInit.parse(
            args['modules'],
            objectLimit: null,
          );
          final valid = await _validRefs(
            aiDatabase,
            moduleProject,
            parsed.expand((m) => m.objectRefs),
          );
          modules = [
            for (final m in parsed)
              (
                name: m.name,
                summary: m.summary,
                objectRefs: m.objectRefs
                    .where(valid.contains)
                    .take(MemoryModuleInit.maxObjectsPerModule)
                    .toList(),
              ),
          ];
        } on MemoryModuleInitException catch (error) {
          // 校验失败整份拒绝：返回可重试的结构化错误，让模型按提示修正后重交。
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': error.message,
            'retriable': true,
          });
        }
        final SqliteAssistantMemoryModuleStore moduleStore =
            SqliteAssistantMemoryModuleStore(aiDatabase);
        final List<AssistantMemoryModule> previous = await moduleStore
            .listForProject(moduleProject);
        final List<AssistantMemoryModule> saved = await moduleStore
            .replaceForProject(
              projectId: moduleProject,
              modules:
                  <({String name, String summary, List<String> objectRefs})>[
                    for (final MemoryModuleEntry entry in modules)
                      (
                        name: entry.name,
                        summary: entry.summary,
                        objectRefs: entry.objectRefs,
                      ),
                  ],
              nowMs: _clock().millisecondsSinceEpoch,
            );
        onMemoryChanged?.call();
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'previous': previous.length,
          'saved': saved.length,
          'modules': <String>[
            for (final AssistantMemoryModule module in saved) module.name,
          ],
        });
      case 'list_memory_modules':
        final String listProject = (projectId ?? '').trim();
        if (listProject.isEmpty) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '当前会话没有项目归属，无法读取模块清单。',
            'code': 'missing_project',
            'retriable': false,
          });
        }
        final List<AssistantMemoryModule> listed =
            await SqliteAssistantMemoryModuleStore(aiDatabase)
                .listForProject(listProject);
        return jsonEncode(<String, dynamic>{
          'ok': true,
          'count': listed.length,
          'modules': <Map<String, dynamic>>[
            for (final AssistantMemoryModule module in listed)
              <String, dynamic>{
                'path': module.name,
                'summary': module.summary,
                'objectRefs': module.objectRefs,
              },
          ],
        });
      case 'skill':
        return await skillCatalog.readByName(
          (args['name'] as String?) ?? '',
          roots: skillRoots,
          disabledPaths: disabledSkillPaths,
          offset: (args['offset'] as int?) ?? 0,
        );
      case 'list_attachments':
        final int attachmentLimit = ((args['limit'] as num?)?.toInt() ?? 50)
            .clamp(1, 200);
        // 附件类工具都按 id 工作，这里同时给出文件名，省掉一次 read_attachment。
        final ResultSet attachmentRows = database.select(
          'SELECT id, mime_type, byte_size, sha256, created_at, local_path '
          'FROM file_objects WHERE deleted_at IS NULL '
          'ORDER BY created_at DESC LIMIT ?',
          <Object?>[attachmentLimit],
        );
        final List<Map<String, dynamic>> attachments = <Map<String, dynamic>>[
          for (final Row row in attachmentRows)
            <String, dynamic>{
              'id': row['id'],
              'mimeType': row['mime_type'],
              'bytes': row['byte_size'],
              'sha256': row['sha256'],
              'createdMs': row['created_at'],
              if ((row['local_path'] as String?)?.isNotEmpty ?? false)
                'name': p.basename(row['local_path'] as String),
            },
        ];
        return _listJson('attachment', attachments.length, attachments);
      case 'read_attachment':
        final String attachmentId = (args['id'] as String?) ?? '';
        final ResultSet attachmentResult = database.select(
          'SELECT id, mime_type, byte_size, sha256, created_at, local_path '
          'FROM file_objects WHERE id=? AND deleted_at IS NULL',
          <Object?>[attachmentId],
        );
        if (attachmentResult.isEmpty) {
          return toolFailure('not_found', '未找到附件：$attachmentId');
        }
        final Row attachmentRow = attachmentResult.first;
        return _imagePayload(
          <String, dynamic>{
            'id': attachmentRow['id'],
            'mimeType': attachmentRow['mime_type'],
            'bytes': attachmentRow['byte_size'],
            'sha256': attachmentRow['sha256'],
            'createdMs': attachmentRow['created_at'],
          },
          attachmentResult,
          (args['image_offset'] as num?)?.toInt() ?? 0,
        );
      case 'read_library_item':
      case 'read_note':
        return await _readContent(
          content,
          (args['id'] as String?) ?? '',
          call.name == 'read_note' ? ContentKind.note : ContentKind.document,
          database: database,
          imageOffset: (args['image_offset'] as num?)?.toInt() ?? 0,
        );
      case 'write_notes':
        final items = args['items'];
        if (items is! List || items.isEmpty) {
          return toolFailure('invalid_arguments', '请提供要写入的笔记。');
        }
        final results = <Map<String, dynamic>>[];
        var failed = false;
        for (final item in items) {
          final id = item is Map ? item['id'] : null;
          final String result;
          if (item is! Map<String, dynamic> ||
              id is! String ||
              item['body'] is! String) {
            result = toolFailure('invalid_arguments', '整篇替换必须提供 id 和 body。');
          } else {
            result = await _writeBody(
              content,
              id,
              item['body'] as String,
              ContentKind.note,
              item,
            );
          }
          if (jsonDecode(result)['ok'] == false) failed = true;
          results.add({'id': id, 'result': result});
        }
        if (failed) {
          return jsonEncode({
            'ok': false,
            'code': 'batch_failed',
            'error': '存在写入失败的笔记，请逐项核对。',
            'retriable': false,
            'items': results,
          });
        }
        return jsonEncode(results);
      case 'insert_block':
        return await _mutateBlocks(
          content,
          (args['id'] as String?) ?? '',
          args,
          (List<BlockNode> blocks) {
            final int index = (args['index'] as num?)?.toInt() ?? 0;
            if (index < 0 || index > blocks.length) {
              throw const FormatException('块索引超出范围。');
            }
            final RichTextDocument inserted = const MarkdownCodec().decode(
              (args['text'] as String?) ?? '',
            );
            if (inserted.length != 1) {
              throw const FormatException('每次只能插入一个块。');
            }
            blocks.insert(index, inserted.blockAt(0));
            return index;
          },
        );
      case 'delete_block':
        return await _mutateBlocks(
          content,
          (args['id'] as String?) ?? '',
          args,
          (List<BlockNode> blocks) {
            final int index = (args['index'] as num?)?.toInt() ?? 0;
            if (index < 0 || index >= blocks.length) {
              throw const FormatException('块索引超出范围。');
            }
            blocks.removeAt(index);
            return index;
          },
        );
      case 'move_block':
        return await _mutateBlocks(
          content,
          (args['id'] as String?) ?? '',
          args,
          (List<BlockNode> blocks) {
            final int from = (args['from'] as num?)?.toInt() ?? 0;
            final int to = (args['to'] as num?)?.toInt() ?? 0;
            if (from < 0 ||
                from >= blocks.length ||
                to < 0 ||
                to >= blocks.length) {
              throw const FormatException('块索引超出范围。');
            }
            final BlockNode block = blocks.removeAt(from);
            blocks.insert(to, block);
            return to;
          },
        );
      case 'insert_attachment':
        final String attachContentId =
            (args['id'] ?? args['contentId']) as String? ?? '';
        final String attachFileId = (args['fileId'] as String?) ?? '';
        final ContentEntity? attachEntity = await content.findById(
          attachContentId,
        );
        if (attachEntity == null) {
          return toolFailure('not_found', '未找到内容：$attachContentId');
        }
        final ResultSet fileRows = database.select(
          'SELECT id FROM file_objects WHERE id=? AND deleted_at IS NULL',
          <Object?>[attachFileId],
        );
        if (fileRows.isEmpty) {
          return toolFailure('not_found', '未找到附件：$attachFileId');
        }
        database.execute(
          'INSERT OR REPLACE INTO file_usages(file_id, entity_type, entity_id) '
          'VALUES (?,?,?)',
          <Object?>[attachFileId, 'content', attachContentId],
        );
        return jsonEncode(<String, dynamic>{
          'contentId': attachContentId,
          'fileId': attachFileId,
          'attached': true,
        });
      case 'read_richtext_editor':
      case 'read_library_editor':
        return await _readEditor(content, args);
      case 'apply_patch':
        return await _editText(
          content,
          args,
          (String before) =>
              _applyUnifiedPatch(before, (args['patch'] as String?) ?? ''),
        );
      case 'move_file':
        final String? moveFrom = _workspacePath(
          (args['from'] as String?) ?? '',
          mustExist: true,
        );
        final String? moveTo = _workspacePath((args['to'] as String?) ?? '');
        if (moveFrom == null || moveTo == null) {
          return toolFailure('invalid_path', '路径无效或不安全：仅允许在空间附件目录内移动。');
        }
        final Directory moveParent = Directory(p.dirname(moveTo));
        await moveParent.create(recursive: true);
        final File moved = await File(moveFrom).rename(moveTo);
        return jsonEncode(<String, dynamic>{'path': moved.path});
      case 'delete_file':
        final String? deletePath = _workspacePath(
          (args['path'] as String?) ?? '',
          mustExist: true,
        );
        if (deletePath == null) {
          return toolFailure('invalid_path', '路径无效或不安全：仅允许删除空间附件目录内的文件。');
        }
        await File(deletePath).delete();
        return jsonEncode(<String, dynamic>{'deleted': true});
      case 'show_result_card':
        return jsonEncode(<String, dynamic>{
          'card': <String, dynamic>{
            'title': (args['title'] as String?) ?? '',
            'body': (args['body'] as String?) ?? '',
          },
        });
      case 'wait_agent':
      case 'send_message':
      case 'interrupt_agent':
      case 'list_agents':
      case 'agent_result':
      case 'sub_agent':
        return _collaborate(call, database);
      default:
        return toolFailure('unknown_tool', '未知工具：${call.name}');
    }
  }

  /// 记忆类工具的结构化失败返回。
  ///
  /// 参数校验类失败不可通过重试解决：模型换个措辞再调用仍是同一个错误，
  /// 因此显式标注 retriable=false，避免形成重试循环。
  /// 记忆查询的模块过滤：传「未分类」表示只查没有模块归属的记录。
  ///
  /// 记忆没有模块归属时 module 存的是空串，「未分类」只是图谱合成出来的节点名，
  /// 按路径精确匹配永远查不到，所以这里把它翻译成「module 为空」。
  /// 传具体路径时仍走精确匹配，空值不过滤。
  ({String? module, bool unclassified}) _memoryModuleFilter(Object? raw) {
    if (raw is! String) return (module: null, unclassified: false);
    final String value = normalizeMemoryModulePath(raw);
    if (value.isEmpty) return (module: null, unclassified: false);
    if (value == MemoryModuleInit.unclassifiedModuleName) {
      return (module: null, unclassified: true);
    }
    return (module: value, unclassified: false);
  }

  static String _memoryError(String message) => jsonEncode(<String, dynamic>{
    'ok': false,
    'error': message,
    'retriable': false,
  });

  /// 记忆模块归属：只接受本项目已初始化的模块完整路径。
  ///
  /// 未指定模块时沿用会话所属模块（宿主注入）；路径不在模块清单、会话没有
  /// 项目或项目还没初始化模块时，记忆归入未分类。
  Future<({String module, String note})> _resolveMemoryModule(
    String? requested,
    NotemarkDatabase aiDatabase,
  ) async {
    final String project = (projectId ?? '').trim();
    final String wanted = normalizeMemoryModulePath(requested ?? '');
    final String session = normalizeMemoryModulePath(memoryModule);
    if (project.isEmpty) {
      return (
        module: '',
        note: wanted.isEmpty
            ? '当前会话没有所属项目，本条记忆已归入未分类。'
            : '当前会话没有所属项目，「$wanted」不可用，本条记忆已归入未分类。',
      );
    }
    final Set<String> available = <String>{
      for (final AssistantMemoryModule module
          in await SqliteAssistantMemoryModuleStore(aiDatabase)
              .listForProject(project))
        module.name,
    };
    if (available.isEmpty) {
      return (module: '', note: '本项目尚未初始化模块节点，本条记忆已归入未分类。');
    }
    if (wanted.isNotEmpty) {
      return available.contains(wanted)
          ? (module: wanted, note: '已归入模块「$wanted」。')
          : (module: '', note: '「$wanted」不在本项目模块清单中，本条记忆已归入未分类。');
    }
    if (session.isNotEmpty) {
      return available.contains(session)
          ? (module: session, note: '已归入会话所属模块「$session」。')
          : (module: '', note: '会话所属模块「$session」不在本项目模块清单中，本条记忆已归入未分类。');
    }
    return (module: '', note: '未指定模块，本条记忆已归入未分类。');
  }

  /// 模型自主运行时记忆：身份与绑定会话由宿主执行器注入，id 由 turnId + call.id 决定，
  /// 同 call 重试不会重复写入，也不会覆盖已有的人工归属或首次保存的 objectRefs。
  Future<String> _rememberMemory(
    Map<String, dynamic> args,
    String callId,
    NotemarkDatabase aiDatabase,
  ) async {
    if (!allowRuntimeMemory) return DesktopToolExecutor._unauthorized;
    final String turn = (turnId ?? '').trim();
    if (turn.isEmpty || callId.trim().isEmpty) {
      return _memoryError('记忆保存失败：缺少当前轮次或调用标识。');
    }
    // 先按稳定 id 读取已有记录：同一调用重试必须返回首次写入，不能因重试参数
    // 改变而重新校验、覆盖或丢失首次保存的 objectRefs。
    final String callDigest = sha256
        .convert(utf8.encode(callId))
        .bytes
        .map((int byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join()
        .substring(0, 16);
    final String existingId = 'mem-runtime-$turn-$callDigest';
    final SqliteAssistantMemoryStore store = SqliteAssistantMemoryStore(
      aiDatabase,
    );
    final AssistantMemoryRecord? existing = await store.read(existingId);
    if (existing != null) {
      onMemoryChanged?.call();
      return jsonEncode(<String, dynamic>{
        ...existing.toJson(),
        'moduleNote':
            '同一次调用已保存过，本条记忆保持原有归属：'
            '${existing.module.isEmpty ? '未分类' : '「${existing.module}」'}。',
      });
    }
    final Object? rawKind = args['kind'];
    if (rawKind is! String ||
        !<String>{'fact', 'preference', 'decision'}.contains(rawKind)) {
      return _memoryError('记忆保存失败：kind 仅支持 fact、preference、decision。');
    }
    final Object? rawText = args['text'];
    if (rawText is! String) return _memoryError('记忆保存失败：text 必须是字符串。');
    final String text = rawText.trim();
    if (text.isEmpty) return _memoryError('记忆保存失败：text 不能为空。');
    final String boundedText = text.runes.length > 500
        ? '${String.fromCharCodes(text.runes.take(500))}…'
        : text;
    final Object? rawEntities = args['entities'];
    if (rawEntities != null && rawEntities is! List) {
      return _memoryError('记忆保存失败：entities 必须是字符串数组。');
    }
    final Object? rawObjectRefs = args['objectRefs'];
    if (rawObjectRefs != null && rawObjectRefs is! List) {
      return _memoryError('记忆保存失败：objectRefs 必须是字符串数组。');
    }
    final Object? rawModule = args['module'];
    if (rawModule != null && rawModule is! String) {
      return _memoryError('记忆保存失败：module 必须是字符串。');
    }
    final List<String> entities = <String>[];
    for (final Object? entity
        in (rawEntities as List<dynamic>?) ?? const <dynamic>[]) {
      if (entity is! String) {
        return _memoryError('记忆保存失败：entities 的每一项都必须是字符串。');
      }
      final String trimmed = entity.trim();
      if (trimmed.isEmpty) continue;
      entities.add(
        trimmed.runes.length > 64
            ? String.fromCharCodes(trimmed.runes.take(64))
            : trimmed,
      );
    }
    final List<String> objectRefs = <String>[];
    for (final Object? value
        in (rawObjectRefs as List<dynamic>?) ?? const <dynamic>[]) {
      if (value is! String) {
        return _memoryError('记忆保存失败：objectRefs 的每一项都必须是字符串。');
      }
      final String objectRef = value.trim();
      if (objectRef.isEmpty) continue;
      if (!isProjectFileRef(objectRef)) {
        return _memoryError('记忆保存失败，objectRefs 必须是 code:仓库相对路径。');
      }
      if (objectRef.runes.length > 200) {
        return _memoryError('记忆保存失败：单个 objectRef 不能超过 200 个字符。');
      }
      if (objectRefs.contains(objectRef)) continue;
      if (objectRefs.length >= 8) {
        return _memoryError('记忆保存失败：objectRefs 最多只能有 8 个。');
      }
      objectRefs.add(objectRef);
    }

    final String memoryProject = (projectId ?? '').trim();
    if (objectRefs.isNotEmpty) {
      if (memoryProject.isEmpty) return _memoryError('没有项目归属时不能保存文件引用。');
      final valid = await _validRefs(aiDatabase, memoryProject, objectRefs);
      if (valid.length != objectRefs.length) {
        return _memoryError('objectRefs 必须引用当前项目内存在的文件。');
      }
    }
    final ({String module, String note}) resolvedModule =
        await _resolveMemoryModule(rawModule as String?, aiDatabase);
    final int now = _clock().millisecondsSinceEpoch;
    final AssistantMemoryRecord record = AssistantMemoryRecord(
      id: 'mem-runtime-$turn-$callDigest',
      conversationId: memoryConversation,
      kind: AssistantMemoryKind.fromWire(rawKind),
      module: resolvedModule.module,
      text: boundedText,
      createdMs: now,
      entities: entities.toSet().take(8).toList(),
      objectRefs: List<String>.unmodifiable(objectRefs),
      turnId: turn,
      projectId: memoryProject,
    );
    final AssistantMemoryRecord saved = await store.writeOnce(record);
    onMemoryChanged?.call();
    // 同一调用重试时沿用首次写入的记录，归属说明按实际落库结果给出。
    final String moduleNote = saved.module == resolvedModule.module
        ? resolvedModule.note
        : '同一次调用已保存过，本条记忆保持原有归属：'
              '${saved.module.isEmpty ? '未分类' : '「${saved.module}」'}。';
    return jsonEncode(<String, dynamic>{
      ...saved.toJson(),
      'moduleNote': moduleNote,
    });
  }

  Future<Set<String>> _validRefs(
    NotemarkDatabase db,
    String projectId,
    Iterable<String> refs,
  ) async {
    final valid = <String>{};
    if (refs.isEmpty || projectId == ProjectDescriptor.defaultId) return valid;
    final project = await SqliteProjectStore(db).read(projectId);
    final root = project?.rootPath.trim() ?? '';
    if (!p.isAbsolute(root)) return valid;
    final String base;
    try {
      base = await Directory(root).resolveSymbolicLinks();
    } on FileSystemException {
      return valid;
    }
    for (final ref in refs.toSet()) {
      try {
        final file = File(p.join(base, ref.substring('code:'.length)));
        if (await file.exists() &&
            p.isWithin(base, await file.resolveSymbolicLinks())) {
          valid.add(ref);
        }
      } on FileSystemException {
        continue;
      }
    }
    return valid;
  }
}
