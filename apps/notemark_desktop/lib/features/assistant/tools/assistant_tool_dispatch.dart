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
        if (!result.startsWith('{')) return result;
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
        if (args['body'] is! String) return '整篇替换必须提供 body。';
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
          return '未找到内容：$id';
        }
        if (title.isEmpty) {
          return '重命名失败：标题不能为空。';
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
          return '未找到内容：$id';
        }
        // 目录结构只服务知识库文档：笔记没有层级，文件夹也不能搬动。
        if (entity.kind == ContentKind.folder) {
          return '移动失败：文件夹不支持移动。';
        }
        if (entity.kind != ContentKind.document) {
          return parentId == null
              ? jsonEncode(<String, dynamic>{'id': id, 'parentId': null})
              : '移动失败：只有知识库文档能放到文件夹下。';
        }
        if (parentId != null) {
          final ContentEntity? parent = await content.findById(parentId);
          if (parent == null) {
            return '移动失败：目标文件夹不存在：$parentId';
          }
          if (parent.kind != ContentKind.folder) {
            return '移动失败：目标不是文件夹：$parentId';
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
          return '未找到内容：$id';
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
          return '创建失败：标题不能为空。';
        }
        final String projectId =
            _nullable(args['projectId'] as String?) ?? 'default';
        final String? parentId = _nullable(args['parentId'] as String?);
        final String? parentError = await _todoParentError(
          todos,
          parentId,
          projectId: projectId,
          selfId: null,
        );
        if (parentError != null) return parentError;
        final TodoItem todo = await todos.insert(
          TodoItem(
            id: _newId(now, prefix: 'todo'),
            projectId: projectId,
            parentId: parentId,
            title: title,
            createdMs: now,
            updatedMs: now,
          ),
        );
        return jsonEncode(<String, dynamic>{
          'id': todo.id,
          'title': todo.title,
          'parentId': ?parentId,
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
        final List<AssistantConversation> items = await conversations
            .listConversations(
              limit: ((args['limit'] as num?)?.toInt() ?? 30).clamp(1, 100),
            );
        return _listJson('conversation', items.length, <Map<String, dynamic>>[
          for (final AssistantConversation item in items)
            <String, dynamic>{
              'id': item.id,
              'title': item.title,
              'updatedMs': item.updatedMs,
            },
        ]);
      case 'read_conversation_history':
        final String target =
            _nullable(args['conversationId'] as String?) ??
            conversationId ??
            '';
        if (target.isEmpty) {
          return '当前没有可读取的会话。';
        }
        final List<AssistantMessage> messages = await conversations
            .listMessages(target);
        return jsonEncode(<Map<String, dynamic>>[
          for (final AssistantMessage message in messages)
            <String, dynamic>{
              'role': message.role.wireName,
              'content': _truncate(message.content, 4000),
            },
        ]);
      case 'read_content_outline':
        final String outlineId = (args['id'] as String?) ?? '';
        final ContentEntity? outlineEntity = await content.findById(outlineId);
        if (outlineEntity == null) {
          return '未找到内容：$outlineId';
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
      case 'replace_all':
        final String oldText = (args['oldText'] as String?) ?? '';
        final String newText = (args['newText'] as String?) ?? '';
        if (oldText.isEmpty) return '替换失败：oldText 不能为空。';
        return await _editText(
          content,
          args,
          (String before) => call.name == 'replace_all' || args['all'] == true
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
      case 'write_todo':
      case 'write_todos':
      case 'set_todo_completed':
        final String todoWriteId = (args['id'] as String?) ?? '';
        final Set<String> seenTodoIds = <String>{};
        final List<String> todoWriteIds = <String>[
          if (todoWriteId.isNotEmpty) todoWriteId,
          for (final Object? item
              in (args['ids'] as List<dynamic>?) ?? <dynamic>[])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ].where(seenTodoIds.add).toList(growable: false);
        if (todoWriteIds.isEmpty) {
          return '更新待办失败：必须提供 id 或 ids。';
        }
        final String? newTitle = _nullable(args['title'] as String?);
        if (newTitle != null && todoWriteIds.length > 1) {
          return '更新待办失败：改标题一次只能处理一条。';
        }
        final bool? newCompleted = args.containsKey('completed')
            ? args['completed'] == true
            : null;
        // 移动（换父级 / 换项目）只对单条生效：批量移动语义不清且容易成环。
        final bool moves =
            args.containsKey('parentId') || args.containsKey('projectId');
        if (moves && todoWriteIds.length > 1) {
          return '更新待办失败：移动父级或项目一次只能处理一条。';
        }
        if (newTitle == null && newCompleted == null && !moves) {
          return '请提供 title、completed、parentId 或 projectId。';
        }
        final int nowMs = _clock().millisecondsSinceEpoch;
        // 提前校验移动目标：父项必须存在、未删除、同项目，且不能落到自己的子树里。
        String? moveProjectId;
        String? moveParentId;
        bool clearParent = false;
        if (moves) {
          final TodoItem? self = await todos.findById(todoWriteIds.single);
          final String? requested = _nullable(args['parentId'] as String?);
          clearParent = args.containsKey('parentId') && requested == null;
          moveProjectId =
              _nullable(args['projectId'] as String?) ?? self?.projectId;
          if (self != null) {
            final String? parentError = await _todoParentError(
              todos,
              requested,
              projectId: moveProjectId ?? self.projectId,
              selfId: self.id,
            );
            if (parentError != null) return parentError;
            // 子项跟着父级换项目：和界面一致，不留下跨项目的父子关系。
            moveParentId = clearParent ? null : (requested ?? self.parentId);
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
          return '创建失败：标签名不能为空。';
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
      case 'search_conversations':
        final String conversationQuery = ((args['query'] as String?) ?? '')
            .toLowerCase();
        final List<AssistantConversation> allConversations = await conversations
            .listConversations(limit: 100);
        return jsonEncode(<Map<String, dynamic>>[
          for (final AssistantConversation item in allConversations)
            if (item.title.toLowerCase().contains(conversationQuery))
              <String, dynamic>{
                'id': item.id,
                'title': item.title,
                'updatedMs': item.updatedMs,
              },
        ]);
      case 'rename_conversation':
        final String renameId = (args['id'] as String?) ?? '';
        final String renameTitle = ((args['title'] as String?) ?? '').trim();
        if (renameTitle.isEmpty) {
          return '重命名失败：标题不能为空。';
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
          return '创建目标失败：当前没有会话。';
        }
        final SqliteAssistantGoalStore goalStore = SqliteAssistantGoalStore(
          aiDatabase,
        );
        final int activeGoals = await goalStore.activeGoalCount(conversation);
        if (!const AssistantGoalGuard().canCreateGoal(activeGoals)) {
          return '已有进行中的目标，请先完成或放弃。';
        }
        final String objective = ((args['objective'] as String?) ?? '').trim();
        if (objective.isEmpty) {
          return '创建目标失败：objective 不能为空。';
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
          return '更新目标失败：当前没有会话。';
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
          return '未找到目标：$goalId';
        }
        final int? expectedRevision = (args['revision'] as num?)?.toInt();
        if (expectedRevision == null) {
          return '更新目标失败：必须提供 get_goal 返回的 revision。';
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
          return '动作无效：仅支持 edit、pause、resume、complete、abandon 或 block。';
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
          return '目标已结束，不能重新激活。';
        }
        if ((nextStatus == AssistantGoalStatus.active) &&
            target.status != AssistantGoalStatus.active &&
            await targetStore.activeGoalCount(targetConversation) > 0) {
          return '已有进行中的目标，请先暂停、完成或放弃。';
        }
        final String? nextObjective = (args['objective'] as String?)?.trim();
        final String blockedReason = (args['blocked_reason'] as String? ?? '')
            .trim();
        if (nextStatus == AssistantGoalStatus.blocked &&
            blockedReason.isEmpty) {
          return '把目标标记为 blocked 时必须给出 blocked_reason。';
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
      case 'todo_write':
        final String worklistConversation = conversationId ?? '';
        if (worklistConversation.isEmpty) {
          return '更新工作清单失败：当前没有会话。';
        }
        final List<AssistantWorkItem> workItems = <AssistantWorkItem>[
          for (final Object? item
              in (args['items'] ?? args['todos']) as List<dynamic>? ??
                  <dynamic>[])
            if (item is Map<String, dynamic>) AssistantWorkItem.fromJson(item),
        ];
        final String? worklistError = const AssistantGoalGuard()
            .validateWorklist(workItems);
        if (worklistError != null) {
          return worklistError;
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
          return '读取工作清单失败：当前没有会话。';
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
          return '当前运行时不支持写入系统提示词。';
        }
        final String instructions = ((args['instructions'] as String?) ?? '')
            .trim();
        if (instructions.isEmpty) {
          return '写入失败：提示词不能为空。';
        }
        await writer(instructions);
        return jsonEncode(<String, dynamic>{'saved': true});
      case 'team.snapshot':
      case 'team.create_team':
      case 'team.create_task':
      case 'team.update_task':
      case 'team.update_goal':
      case 'team.mode':
        return await _dispatchTeamTool(call, args);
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
        if (args['query'] is! String) return '检索失败：query 必填且必须是字符串。';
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
            return '检索失败：kinds 包含未知类型。';
          }
          kinds.add(AssistantMemoryKind.fromWire(kind));
        }
        final String order = (args['order'] as String?) ?? 'score';
        if (order != 'score' && order != 'recent') {
          return '检索失败：order 仅支持 score 或 recent。';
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
        if (id.isEmpty || module.isEmpty) return '归属失败：id 和模块完整路径不能为空。';
        final SqliteAssistantMemoryStore writeStore =
            SqliteAssistantMemoryStore(aiDatabase);
        final AssistantMemoryRecord? record = await writeStore.read(id);
        if (record == null ||
            turnId == null ||
            record.turnId != turnId ||
            record.conversationId != memoryConversation ||
            !_confirmedTurnMemoryIds.contains(id)) {
          return '归属失败：id 必须是已读取确认的本轮记忆节点。';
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
          modules = MemoryModuleInit.parse(
            args['modules'],
            objectIds: await _indexObjectIds(aiDatabase, moduleProject),
          );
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
        return await const AssistantSkillCatalog().readByName(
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
          return '未找到附件：$attachmentId';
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
        final List<Map<String, dynamic>> results = <Map<String, dynamic>>[];
        for (final Object? item
            in (args['items'] as List<dynamic>?) ?? <dynamic>[]) {
          if (item is! Map<String, dynamic>) {
            continue;
          }
          final String itemId = (item['id'] as String?) ?? '';
          if (item['body'] is! String) {
            results.add({'id': itemId, 'result': '整篇替换必须提供 body。'});
            continue;
          }
          results.add(<String, dynamic>{
            'id': itemId,
            'result': await _writeBody(
              content,
              itemId,
              (item['body'] as String?) ?? '',
              ContentKind.note,
              item,
            ),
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
          return '未找到内容：$attachContentId';
        }
        final ResultSet fileRows = database.select(
          'SELECT id FROM file_objects WHERE id=? AND deleted_at IS NULL',
          <Object?>[attachFileId],
        );
        if (fileRows.isEmpty) {
          return '未找到附件：$attachFileId';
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
          return '路径无效或不安全：仅允许在空间附件目录内移动。';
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
          return '路径无效或不安全：仅允许删除空间附件目录内的文件。';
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
        final Future<String> Function(String, int, String, bool)? waiter =
            waitAgent;
        if (waiter == null) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': '当前执行器不支持等待后台运行。',
            'retriable': false,
          });
        }
        final int timeoutMs = ((args['timeout_ms'] as num?)?.toInt() ?? 60000)
            .clamp(0, 300000);
        final String until = (args['until'] as String?) == 'progress'
            ? 'progress'
            : 'settled';
        final Future<String> waited = waiter(
          args['agent_id'] as String? ?? '',
          timeoutMs,
          until,
          args['include_text'] == true,
        );
        final AssistantRunCancellation? cancellation = waitCancellation;
        if (cancellation == null) return waited;
        // 用户停止本轮时立即结束等待，不再占用到超时。
        final Future<String> cancelled = cancellation.whenCancelled.then(
          (_) => jsonEncode(<String, dynamic>{
            'ok': false,
            'cancelled': true,
            'timed_out': true,
            'error': '运行已取消，等待结束。',
          }),
        );
        return Future.any<String>(<Future<String>>[waited, cancelled]);
      case 'send_message':
        final String targetRef = (args['agent'] as String? ?? '').trim();
        final String outbound = (args['message'] as String? ?? '').trim();
        if (targetRef.isEmpty) return '发送失败：agent 不能为空。';
        if (outbound.isEmpty) return '发送失败：message 不能为空。';
        // `all` 是团队的扇出写法，不是树上某个节点：先拦下来，不参与名称解析。
        final bool fanOut = targetRef == 'all';
        final String treeConversationId = teamConversationId.isNotEmpty
            ? teamConversationId
            : conversationId ?? '';
        final String treeRootId = AssistantSubAgentRegistry.rootIdFor(
          treeConversationId,
        );
        final String? resolvedTargetId = fanOut
            ? ''
            : subAgentRegistry?.resolveAgent(
                rootId: treeRootId,
                reference: targetRef,
              );
        // 团队快照里的成员标识（包括 lead 的稳定标识）不一定存在子代理运行表里；
        // 团队作用域内先交给宿主的团队收件箱校验，普通子代理必须解析成功。
        if (resolvedTargetId == null && !(teamId.isNotEmpty && !fanOut)) {
          return '发送失败：子代理树里没有「$targetRef」。';
        }
        final String targetAgentId = fanOut
            ? ''
            : resolvedTargetId ?? targetRef;
        final String senderId = agentId.trim();
        if (!fanOut && senderId.isNotEmpty && senderId == targetAgentId) {
          return '发送失败：不能给自己发消息。';
        }
        // 一次性子代理跑完就结束了，发给它的消息只会留在未读报告里，调用方要的
        // 往往是「催它继续」，必须明确拒绝而不是给一个投递成功。团队成员相反：
        // 它是常驻的，投递会落进团队收件箱并重新唤醒它，允许直接发。
        //
        // 团队负责人没有自己的运行记录（它就是本会话），所以「存在性」不能只看
        // 运行表：这里只拦「已结束的一次性子代理」，其余交给宿主投递判别。
        if (!fanOut &&
            resolvedTargetId != null &&
            targetAgentId != treeRootId) {
          final Map<String, dynamic> target =
              subAgentRegistry?.activity(targetAgentId) ??
              const <String, dynamic>{};
          final bool finished = target['finished'] == true;
          final bool persistent =
              target['kind'] == AssistantSubAgentKind.team.wireName;
          if (finished && !persistent) {
            return jsonEncode(<String, dynamic>{
              'ok': false,
              'delivered': false,
              'finished': true,
              'error': '目标「$targetRef」已结束，不会重跑；需要继续请重新派发一个子代理。',
            });
          }
        }
        final Future<int> Function(
          String,
          String,
          List<String>,
          AssistantTeamMessageKind,
        )?
        messenger = agentMessenger;
        if (messenger == null) {
          return '发送失败：当前不允许给其他 agent 发消息。';
        }
        final Object? rawAttachments = args['attachments'];
        if (rawAttachments != null &&
            (rawAttachments is! List ||
                rawAttachments.any((Object? item) => item is! String))) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'delivered': false,
            'error': 'attachments 必须是附件 id 字符串数组。',
            'retriable': false,
          });
        }
        final List<String> attachmentIds = <String>[
          for (final Object? item
              in (rawAttachments as List?) ?? const <dynamic>[])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ];
        if (attachmentIds.length > maxAssistantImagesPerMessage) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'delivered': false,
            'error': '每条消息最多 $maxAssistantImagesPerMessage 张图片。',
            'retriable': false,
          });
        }
        final AssistantTeamMessageKind kind = AssistantTeamMessageKind.fromWire(
          args['kind'] as String?,
        );
        // `all` 只对团队成员有意义：扇出给除自己以外的全部成员。
        try {
          if (targetRef == 'all') {
            final int sent = await messenger(
              'all',
              outbound,
              attachmentIds,
              kind,
            );
            if (sent == 0) {
              return jsonEncode(<String, dynamic>{
                'ok': false,
                'delivered': false,
                'recipients': 0,
                'error': '当前没有其他团队成员可接收：先建团并添加成员。',
                'retriable': false,
              });
            }
            return jsonEncode(<String, dynamic>{
              'messageId': 'msg-${DateTime.now().microsecondsSinceEpoch}',
              'delivered': true,
              'recipients': sent,
              'text': '已扇出给 $sent 名成员',
            });
          }
          await messenger(targetAgentId, outbound, attachmentIds, kind);
        } on StateError catch (error) {
          // 投递侧的「目标不存在」以 StateError 表达：转成结构化失败，
          // 与其它工具错误保持同一形态，而不是裸异常冒到网关。
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'delivered': false,
            'error': error.message,
            'retriable': false,
          });
        }
        return jsonEncode(<String, dynamic>{
          'messageId': 'msg-${DateTime.now().microsecondsSinceEpoch}',
          'delivered': true,
          'text': '已投递给 $targetRef',
        });
      case 'interrupt_agent':
        final String interruptRef = (args['agent'] as String? ?? '').trim();
        if (interruptRef.isEmpty) return '中断失败：agent 不能为空。';
        final String interruptConversationId = teamConversationId.isNotEmpty
            ? teamConversationId
            : conversationId ?? '';
        final String interruptRootId = AssistantSubAgentRegistry.rootIdFor(
          interruptConversationId,
        );
        final String? interruptTargetId = subAgentRegistry?.resolveAgent(
          rootId: interruptRootId,
          reference: interruptRef,
        );
        if (interruptTargetId == null) {
          return '中断失败：子代理树里没有「$interruptRef」。';
        }
        if (interruptTargetId == interruptRootId) {
          return '中断失败：不能中断根代理。';
        }
        // 祖先授权：只有根能中断，且只停当前轮；子代理仍可继续收消息。
        if (agentId.trim().isNotEmpty) {
          return '中断失败：只有根代理可以中断子代理。';
        }
        subAgentRegistry?.cancel(interruptTargetId);
        return jsonEncode(<String, dynamic>{
          'accepted': true,
          'text': 'interrupt requested for agent $interruptRef',
        });
      case 'list_agents':
        // 子代理树的完整快照：容量 + 根 + 可达后代；状态只表达轮次活动。
        final AssistantSubAgentRegistry? tree = subAgentRegistry;
        final String treeConversationId = teamConversationId.isNotEmpty
            ? teamConversationId
            : conversationId ?? '';
        final String rootId = AssistantSubAgentRegistry.rootIdFor(
          treeConversationId,
        );
        final ({int running, int limit}) capacity =
            tree?.capacity(rootId) ??
            (
              running: 0,
              limit: AssistantSubAgentRegistry.defaultConcurrencyLimit,
            );
        final List<Map<String, dynamic>> rows =
            tree?.descendants(rootId) ?? const <Map<String, dynamic>>[];
        return jsonEncode(<String, dynamic>{
          'running': capacity.running,
          'limit': capacity.limit,
          'agents': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': AssistantSubAgentRegistry.rootAgentName,
              'status': 'running',
              'description': 'root agent',
            },
            for (final Map<String, dynamic> row in rows)
              <String, dynamic>{
                'name': row['name'],
                'status': row['status'],
                if ((row['description'] as String).isNotEmpty)
                  'description': row['description'],
              },
          ],
          'text': <String>[
            'Subagent capacity: running=${capacity.running}, '
                'limit=${capacity.limit}',
            '${AssistantSubAgentRegistry.rootAgentName} [running] — root agent',
            for (final Map<String, dynamic> row in rows)
              '${row['name']} [${row['status']}]'
                  '${(row['description'] as String).isEmpty ? '' : ' — ${row['description']}'}',
          ].join('\n'),
        });
      case 'sub_agent':
        final String action = args['action'] as String? ?? 'run';
        if (action == 'run' || action == 'delegate') {
          if (agentId.trim().isNotEmpty) {
            return _subAgentError(
              'Delegation depth for `sub_agent`: current 1, maximum 1, '
              'remaining levels 0. Do not call `sub_agent` at this depth; '
              'carry out the work directly.',
            );
          }
          final Future<String> Function(
            String,
            Set<String>,
            List<String>,
            String?,
            String?,
            String?,
          )?
          starter = subAgentStarter;
          if (starter == null) return _subAgentError('当前不允许递归派发子代理。');
          // 上下文来源：省略＝沿用默认（继承父会话）；none＝空上下文；
          // 其它值按 agent 名取该代理的已完成轮次。
          final String? forkFrom =
              (args['fork_from'] as String?)?.trim().isEmpty ?? true
              ? null
              : (args['fork_from'] as String).trim();
          final rawTasks = action == 'run' ? [args] : args['tasks'];
          if (rawTasks is! List || rawTasks.isEmpty) {
            return _subAgentError('子任务不能为空。');
          }
          if (rawTasks.any((task) => task is! Map<String, dynamic>)) {
            return _subAgentError('tasks 中每项都必须是任务对象。');
          }
          final tasks = rawTasks.cast<Map<String, dynamic>>();
          for (final Map<String, dynamic> task in tasks) {
            final body = task['task'];
            if (body is! String || body.trim().isEmpty) {
              return _subAgentError('子任务内容不能为空。');
            }
            if (task['name'] != null && task['name'] is! String) {
              return _subAgentError('子代理名称必须是字符串。');
            }
            final Object? rawAttachments =
                task['attachments'] ?? args['attachments'];
            if (rawAttachments != null &&
                (rawAttachments is! List ||
                    rawAttachments.any((Object? item) => item is! String))) {
              return jsonEncode(<String, dynamic>{
                'ok': false,
                'error': 'attachments 必须是附件 id 字符串数组。请勿重试同一参数。',
                'retriable': false,
              });
            }
            final int attachmentCount = <String>{
              for (final Object? item
                  in (rawAttachments as List?) ?? const <dynamic>[])
                if (item is String && item.trim().isNotEmpty) item.trim(),
            }.length;
            if (attachmentCount > maxAssistantImagesPerMessage) {
              return jsonEncode(<String, dynamic>{
                'ok': false,
                'error':
                    '每条消息最多 $maxAssistantImagesPerMessage 张图片，'
                    '请减少 attachments 数量。',
                'retriable': false,
              });
            }
          }
          // 附件 id 必须属于当前空间。模型拿到其他空间或已删除的 id 时，图片会在
          // 入模时被静默跳过，子代理只收到一段没有素材的任务文本：这里提前报错。
          final Set<String> requestedAttachments = <String>{
            for (final Map<String, dynamic> task in tasks)
              for (final Object? item
                  in (task['attachments'] ?? args['attachments']) as List? ??
                      const <dynamic>[])
                if (item is String && item.trim().isNotEmpty) item.trim(),
          };
          final List<String> missingAttachments = <String>[];
          int imageAttachments = 0;
          int fileAttachments = 0;
          for (final String attachmentId in requestedAttachments) {
            final ResultSet rows = database.select(
              'SELECT mime_type FROM file_objects '
              'WHERE id=? AND deleted_at IS NULL',
              <Object?>[attachmentId],
            );
            if (rows.isEmpty) {
              missingAttachments.add(attachmentId);
              continue;
            }
            final String mimeType = (rows.first['mime_type'] as String?) ?? '';
            if (assistantImageMimeTypes.contains(mimeType)) {
              imageAttachments += 1;
            } else {
              fileAttachments += 1;
            }
          }
          if (missingAttachments.isNotEmpty) {
            return jsonEncode(<String, dynamic>{
              'ok': false,
              'error':
                  '这些附件在当前空间不存在或已删除：'
                  '${missingAttachments.join('、')}。'
                  '先用 list_attachments 取当前空间的附件 id 再重试；'
                  '不要重复提交同一组 id。',
              'retriable': false,
              'missing': missingAttachments,
            });
          }
          final AssistantSubAgentRegistry? dispatchRegistry = subAgentRegistry;
          final String dispatchConversationId = teamConversationId.isNotEmpty
              ? teamConversationId
              : conversationId ?? '';
          final String dispatchTurnId = turnId ?? '';
          // 去重与单轮上限依赖本轮标识；没有标识时（如外部直接调用执行器）
          // 不做统计，但仍允许派发，避免把合法调用误判为错误。
          final bool trackDispatches =
              dispatchRegistry != null && dispatchTurnId.isNotEmpty;
          // persistent 表示把这个子代理注册成常驻团队成员：它落进团队名册，
          // 名字可被 create_task / send_message 复用，运行结束后仍可再被唤醒。
          // 只允许单任务派发时设置，多任务各自归属会混淆。
          final bool persistent = args['persistent'] == true;
          if (persistent && action != 'run') {
            return jsonEncode(<String, dynamic>{
              'ok': false,
              'error': 'persistent 只支持 action=run 的单任务派发。',
              'code': 'invalid_persistent',
              'retriable': false,
            });
          }
          // 常驻成员由团队收件箱唤醒，使用自己的会话与团队权限。
          if (persistent &&
              (args['allowed_tools'] != null || forkFrom != null)) {
            return jsonEncode(<String, dynamic>{
              'ok': false,
              'error':
                  '常驻成员沿用团队权限和自己的会话。指定 allowed_tools 或 fork_from 时请用临时子代理。',
              'code': 'invalid_persistent',
              'retriable': false,
            });
          }
          if (persistent && teamCallbacks == null) {
            return jsonEncode(<String, dynamic>{
              'ok': false,
              'error': '当前执行器没有团队上下文，无法注册常驻成员。',
              'code': 'missing_team',
              'retriable': false,
            });
          }
          if (persistent && agentMessenger == null) {
            return jsonEncode(<String, dynamic>{
              'ok': false,
              'error': '当前执行器无法给成员投递消息，不能派工。',
              'code': 'missing_messenger',
              'retriable': false,
            });
          }
          // 先验证整批，区分在途复用、批内重复与真正的新运行，再统一检查额度。
          final plan =
              <
                ({
                  String body,
                  String? name,
                  Set<String> allowed,
                  List<String> attachments,
                  String? reusable,
                  int? duplicate,
                })
              >[];
          final firstIndex = <String, int>{};
          for (final Map<String, dynamic> task in tasks) {
            final String body = task['task'] as String;
            final Object? rawAllowed = task['allowed_tools'];
            // 模型可能把数组传成字符串：显式校验并给出可修正的错误，
            // 避免运行期类型异常被兜成不可读的 isError。
            if (rawAllowed != null &&
                (rawAllowed is! List ||
                    rawAllowed.any((Object? item) => item is! String))) {
              return jsonEncode(<String, dynamic>{
                'ok': false,
                'error': 'allowed_tools 必须是字符串数组。请勿重试同一参数。',
                'retriable': false,
              });
            }
            final Set<String> allowed = rawAllowed == null
                ? <String>{
                    for (final String name
                        in subAgentToolNames.isEmpty
                            ? <String>{
                                for (final AssistantTool tool
                                    in desktopAssistantTools)
                                  tool.name,
                              }
                            : subAgentToolNames)
                      if (!AssistantSubAgentRuntime.isNonDelegatable(name) ||
                          (persistent &&
                              AssistantSubAgentRuntime.isTeamMemberTool(name)))
                        name,
                  }
                : (rawAllowed as List).cast<String>().toSet();
            // 同一轮内相同任务、相同授权、相同附件且仍在运行的子代理直接复用，
            // 避免模型重试产生重复会话。
            final List<String> attachmentIds = <String>[
              for (final Object? item
                  in (task['attachments'] ?? args['attachments']) as List? ??
                      const <dynamic>[])
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ];
            final String? reusable = !trackDispatches || persistent
                ? null
                : dispatchRegistry.findReusableRun(
                    conversationId: dispatchConversationId,
                    turnId: dispatchTurnId,
                    task: body,
                    forkFrom: forkFrom,
                    allowedTools: allowed,
                    attachmentIds: attachmentIds,
                  );
            final key = jsonEncode([
              body.trim(),
              allowed.toList()..sort(),
              attachmentIds.toList()..sort(),
            ]);
            plan.add((
              body: body,
              name: (task['name'] as String?)?.trim(),
              allowed: allowed,
              attachments: attachmentIds,
              reusable: reusable,
              duplicate: trackDispatches ? firstIndex[key] : null,
            ));
            firstIndex[key] ??= plan.length - 1;
          }
          final newTasks = plan.where(
            (item) => item.reusable == null && item.duplicate == null,
          );
          final newCount = newTasks.length;
          if (trackDispatches && newCount > 0) {
            final existingIds = [
              ..._dispatchedMembers,
              for (final id in dispatchRegistry.idsFor(
                conversationId: dispatchConversationId,
                turnId: dispatchTurnId,
              ))
                if (dispatchRegistry.kindOf(id) ==
                    AssistantSubAgentKind.subAgent)
                  id,
            ];
            final remaining = max(
              0,
              maxSubAgentDispatchesPerTurn - existingIds.length,
            );
            if (newCount > remaining) {
              return jsonEncode(<String, dynamic>{
                'ok': false,
                'error': remaining == 0
                    ? '本轮子代理派发额度已用尽'
                          '（上限 $maxSubAgentDispatchesPerTurn 个）。'
                          '请直接使用已有子代理的结果，不要再派发。'
                    : '本轮剩余派发额度 $remaining 个，本次请求 $newCount 个超限。'
                          '请减少单次派发数量，或使用已有子代理的结果。',
                'retriable': false,
                'remaining': remaining,
                'already_dispatched': existingIds,
              });
            }
          }
          if (dispatchRegistry != null && newCount > 0) {
            final rootId = AssistantSubAgentRegistry.rootIdFor(
              dispatchConversationId,
            );
            if (!persistent) {
              try {
                dispatchRegistry.validateAgentNames(
                  rootId,
                  newTasks.map((item) => item.name),
                );
              } on FormatException catch (error) {
                return _subAgentError(error.message);
              }
            }
            final capacity = dispatchRegistry.capacity(rootId);
            if (capacity.running + newCount > capacity.limit) {
              return _subAgentError(
                '子代理并发上限为 ${capacity.limit} 个，当前运行 ${capacity.running} 个，'
                '本次需新增 $newCount 个。请减少派发数量或等待已有子代理结束。',
              );
            }
          }
          final ids = <String>[];
          final reused = <String>[];
          for (final item in plan) {
            final reusable = item.duplicate == null
                ? item.reusable
                : ids[item.duplicate!];
            if (reusable != null) {
              reused.add(reusable);
              ids.add(reusable);
              continue;
            }
            try {
              final requestedName = item.name;
              if (persistent) {
                // 成员是子代理，不另起一套运行：这里只建名册并投一条消息，
                // 由成员自己被消息唤醒。任务完成、状态与授权全部落在同一条
                // 消息驱动路径上，不再有“派发直跑”这个旁路。
                final String raw = await teamCallbacks!.addMember(
                  requestedName ?? '',
                );
                final Map<String, dynamic> member =
                    jsonDecode(raw) as Map<String, dynamic>;
                final String memberId = '${member['id'] ?? ''}';
                if (memberId.isEmpty) return _subAgentError(raw);
                ids.add(memberId);
                _dispatchedMembers.add(memberId);
                await agentMessenger!(
                  memberId,
                  item.body,
                  item.attachments,
                  AssistantTeamMessageKind.taskAssignment,
                );
                continue;
              }
              ids.add(
                await starter(
                  item.body,
                  item.allowed,
                  item.attachments,
                  requestedName,
                  null,
                  forkFrom,
                ),
              );
            } on FormatException catch (error) {
              return _subAgentError(error.message);
            }
          }
          return jsonEncode(<String, dynamic>{
            'ids': ids,
            if (reused.isNotEmpty) 'reused': reused,
            'status': 'running',
            if (requestedAttachments.isNotEmpty)
              'attachments': <String, dynamic>{
                'images': imageAttachments,
                'files': fileAttachments,
                'note': fileAttachments > 0
                    ? '图片作为视觉输入随任务送达；其它附件以磁盘路径写进任务正文，'
                          '子代理用自己的文件工具读取。'
                    : '图片作为视觉输入随任务送达。',
              },
            'names': <String>[
              for (final String itemId in ids)
                subAgentRegistry?.addressOf(itemId) ?? itemId,
            ],
            'text': ids.length == 1
                ? 'started subagent '
                      '${subAgentRegistry?.addressOf(ids.single) ?? ids.single}'
                : 'started subagents '
                      '${<String>[for (final String itemId in ids) subAgentRegistry?.addressOf(itemId) ?? itemId].join(', ')}',
          });
        }

        // 派发之外的读、等、停、发消息各有独立工具：list_agents / wait_agent /
        // interrupt_agent / send_message。这里只负责启动子代理。
        return '不支持的子代理操作：$action（仅 run 与 delegate）。';
      default:
        return '未知工具：${call.name}';
    }
  }

  /// team.* 工具：身份由宿主固定，args 只含业务参数。
  Future<String> _dispatchTeamTool(
    AssistantToolCall call,
    Map<String, dynamic> args,
  ) async {
    final AssistantTeamCallbacks? callbacks = teamCallbacks;
    if (callbacks == null || teamSpaceId.isEmpty) {
      return '团队工具不可用：缺少团队上下文。';
    }
    switch (call.name) {
      case 'team.create_team':
        if (!teamIsLead) return '创建团队失败：仅团队负责人可调用。';
        final String name = ((args['name'] as String?) ?? '').trim();
        if (name.isEmpty) return '创建团队失败：name 不能为空。';
        final String goal = ((args['goal'] as String?) ?? '').trim();
        // 伪造的 team_id / from_member_id 一律忽略：身份只取宿主字段。
        return callbacks.createTeam(name, goal);
      case 'team.snapshot':
        return callbacks.snapshot();
      case 'team.create_task':
        final String title = ((args['title'] as String?) ?? '').trim();
        if (title.isEmpty) return '创建任务失败：title 不能为空。';
        final List<String> dependsOn = <String>[
          for (final Object? item
              in (args['depends_on'] as List<dynamic>?) ?? const <dynamic>[])
            if (item is String) item,
        ];
        final List<String> writeScopes = <String>[
          for (final Object? item
              in (args['write_scopes'] as List<dynamic>?) ?? const <dynamic>[])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ];
        return callbacks.createTask(
          title,
          ((args['description'] as String?) ?? '').trim(),
          dependsOn,
          ((args['assigned_to'] as String?) ?? '').trim(),
          writeScopes,
        );
      case 'team.update_task':
        final String id = ((args['task_id'] as String?) ?? '').trim();
        final int? expected = (args['expected_revision'] as num?)?.toInt();
        if (id.isEmpty || expected == null) {
          return '更新任务失败：task_id 与 expected_revision 必填。';
        }
        final String action = ((args['action'] as String?) ?? '').trim();
        // 认领是 updateTask 的固定参数特例：owner 给自己、状态进 inProgress。
        if (action == 'claim') return callbacks.claimTask(id, expected);
        final AssistantTeamTaskStatus? status = switch (action) {
          'start' => AssistantTeamTaskStatus.inProgress,
          'complete' => AssistantTeamTaskStatus.completed,
          'release' || 'reopen' => AssistantTeamTaskStatus.pending,
          _ => null,
        };
        // owner：null 不动、空串清空（释放）、非空改派。
        final String? owner = switch (action) {
          'release' => '',
          'reassign' => ((args['owner'] as String?) ?? '').trim(),
          _ => null,
        };
        if (action == 'edit' || status != null || owner != null) {
          return callbacks.updateTask(
            id,
            expected,
            status,
            args['title'] as String?,
            args['description'] as String?,
            owner,
          );
        }
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'error': 'action 必须是 claim/start/complete/release/reopen/edit/reassign 之一。',
          'code': 'invalid_action',
          'retriable': false,
        });
      case 'team.update_goal':
        final String id = ((args['goal_id'] as String?) ?? '').trim();
        final int? expected = (args['expected_revision'] as num?)?.toInt();
        if (id.isEmpty || expected == null) {
          return '更新目标失败：goal_id 与 expected_revision 必填。';
        }
        final String? status = args['status'] as String?;
        return callbacks.updateGoal(
          id,
          expected,
          args['title'] as String?,
          args['description'] as String?,
          status == null ? null : AssistantGoalStatus.fromWire(status),
        );
      case 'team.mode':
        final String mode = ((args['action'] as String?) ?? '').trim();
        final AssistantTeamStatus? target = switch (mode) {
          'pause' => AssistantTeamStatus.paused,
          'resume' => AssistantTeamStatus.active,
          'close' => AssistantTeamStatus.completed,
          _ => null,
        };
        if (target == null) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'error': 'action 必须是 pause/resume/close 之一。',
            'code': 'invalid_action',
            'retriable': false,
          });
        }
        return callbacks.updateStatus(target);
      default:
        return '未知团队工具：${call.name}';
    }
  }

  /// 子代理类工具的结构化失败返回。
  ///
  /// 与记忆工具保持一致：成功返回 JSON、失败返回 {ok:false,...}，
  /// 让模型能判定终态而不是把失败当成功继续重试。
  static String _subAgentError(String message, {bool retriable = false}) =>
      jsonEncode(<String, dynamic>{
        'ok': false,
        'error': message,
        'retriable': retriable,
      });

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
      if (RegExp(r'^(code:.+|database://\S.*)$').hasMatch(trimmed)) {
        return _memoryError('记忆保存失败：AOCI 对象 id 必须放在 objectRefs，不得放在 entities。');
      }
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
      if (!RegExp(r'^(code:.+|database://\S.*)$').hasMatch(objectRef)) {
        return _memoryError('记忆保存失败：objectRefs 必须是完整 AOCI 对象 id。');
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
    final AociGraphSnapshot? cognition =
        rawKind == 'fact' || objectRefs.isNotEmpty
        ? await _readAociIndex(aiDatabase, memoryProject)
        : null;
    if (objectRefs.isNotEmpty) {
      if (memoryProject.isEmpty) {
        return _memoryError('记忆保存失败：没有项目归属时不能保存 AOCI 对象引用。');
      }
      if (cognition == null) {
        return _memoryError('记忆保存失败：当前项目的 AOCI 索引不可读，无法校验 objectRefs。');
      }
      final Set<String> available = <String>{
        for (final AociGraphEntry entry in cognition.entries) entry.id,
      };
      final List<String> missing = <String>[
        for (final String objectRef in objectRefs)
          if (!available.contains(objectRef)) objectRef,
      ];
      if (missing.isNotEmpty) {
        return _memoryError(
          '记忆保存失败：objectRefs 不属于当前项目 AOCI 索引：${missing.join('、')}。',
        );
      }
    }
    if (rawKind == 'fact' && cognition != null) {
      final String normalized = _normalizeMemoryClaim(text);
      final bool repeatsCognition = cognition.entries.any(
        (AociGraphEntry entry) =>
            <String>[entry.purpose, entry.access, entry.constraint].any(
              (String value) =>
                  value.trim().isNotEmpty &&
                  _normalizeMemoryClaim(value) == normalized,
            ),
      );
      if (repeatsCognition) {
        return _memoryError('记忆保存失败：这段 fact 已属于当前 AOCI 项目认知，请改为用户决策、偏好或异议。');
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

  /// 读取当前项目的 AOCI 索引；项目目录优先，其次看会话工作目录。
  Future<AociGraphSnapshot?> _readAociIndex(
    NotemarkDatabase aiDatabase,
    String projectId,
  ) async {
    final List<String> roots = <String>[];
    if (projectId.isNotEmpty) {
      final ProjectDescriptor? project = await SqliteProjectStore(aiDatabase)
          .read(projectId);
      final String projectRoot = project?.rootPath.trim() ?? '';
      if (projectRoot.isNotEmpty) roots.add(projectRoot);
      final String workspace = (workspaceDirectory ?? '').trim();
      if (workspace.isNotEmpty && workspace != projectRoot) {
        roots.add(workspace);
      }
    }
    for (final String root in roots) {
      final File manifest = File(p.join(root, 'aoci.txt'));
      if (!await manifest.exists()) continue;
      try {
        return await AociGraphSource.read(manifest.path);
      } on Object {
        continue;
      }
    }
    return null;
  }

  /// 项目目录里 AOCI 索引的真实对象 id；没有索引或读取失败时返回 null。
  Future<Set<String>?> _indexObjectIds(
    NotemarkDatabase aiDatabase,
    String projectId,
  ) async {
    final AociGraphSnapshot? index = await _readAociIndex(
      aiDatabase,
      projectId,
    );
    if (index == null) return null;
    return <String>{for (final AociGraphEntry entry in index.entries) entry.id};
  }
}

String _normalizeMemoryClaim(String value) => value
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'[。！？.!?]+$'), '')
    .toLowerCase();
