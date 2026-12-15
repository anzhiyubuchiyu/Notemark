import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/format.dart';
import 'assistant_message_images.dart';
import 'assistant_service.dart';

/// 最近消息条目最多预览的图片数量；与单条消息的图片上限一致。
const int maxRecentMessageImages = 8;

/// 最近消息的筛选条件。
enum RecentMessageFilter {
  all('全部消息'),
  failed('失败');

  const RecentMessageFilter(this.label);

  final String label;
}

/// 最近消息：按「一次用户发送」汇总当前数据空间全部 AGENT 会话。
///
/// 每次用户消息算一条，其后直到下一条用户消息之前的助手回复都归入这一条，
/// 工具与系统消息不参与统计；失败运行记录按发生时间挂到覆盖它的那次发送上。
/// 因此条目数等于用户发送次数，失败计数可能让状态计数之和大于总数。
class RecentMessagesPage extends ConsumerStatefulWidget {
  const RecentMessagesPage({super.key, this.onOpenConversation});

  /// 点击消息时打开它所属的会话；为 null 时消息不可点击。
  final ValueChanged<String>? onOpenConversation;

  @override
  ConsumerState<RecentMessagesPage> createState() => _RecentMessagesPageState();
}

class _RecentMessagesPageState extends ConsumerState<RecentMessagesPage> {
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  StreamSubscription<String>? _subscription;
  Timer? _reloadDebounce;

  List<_RecentMessageEntry> _entries = const <_RecentMessageEntry>[];
  RecentMessageFilter _filter = RecentMessageFilter.all;
  bool _searchVisible = false;
  bool _loading = true;
  bool _reading = false;
  bool _dirty = false;
  String? _spaceId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _subscription = ref.read(assistantServiceProvider).messageChanges.listen((
      String spaceId,
    ) {
      if (spaceId != _spaceId) return;
      // 一轮运行会连续写入大量消息；重读整表要合并成一次，避免每个工具结果
      // 都触发一次全空间消息查询。
      _reloadDebounce?.cancel();
      _reloadDebounce = Timer(const Duration(milliseconds: 300), () {
        unawaited(_load());
      });
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _reloadDebounce?.cancel();
    _subscription?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// 读取当前空间的会话、消息与状态记录；读取期间再次请求会合并为一次重读。
  Future<void> _load() async {
    if (!mounted) return;
    if (_reading) {
      _dirty = true;
      return;
    }
    _reading = true;
    try {
      do {
        _dirty = false;
        final String? spaceId = ref.read(activeSpaceProvider)?.id;
        if (!mounted) return;
        if (_spaceId != spaceId) {
          setState(() {
            _spaceId = spaceId;
            _entries = const <_RecentMessageEntry>[];
            _loading = true;
            _error = null;
          });
        }
        if (spaceId == null) {
          setState(() => _loading = false);
          return;
        }
        try {
          final AssistantService service = ref.read(assistantServiceProvider);
          final List<AssistantConversation> conversations = await service
              .listConversations(spaceId, limit: -1);
          final Map<String, List<AssistantMessage>> messages = await service
              .allConversationMessages(spaceId, includeTools: false);
          final List<AssistantFailedRun> failures = await service.failedRuns(
            spaceId,
          );
          if (!mounted) return;
          if (ref.read(activeSpaceProvider)?.id != spaceId) {
            _dirty = true;
            continue;
          }
          setState(() {
            _entries = _buildEntries(
              conversations: conversations,
              messages: messages,
              failures: failures,
            );
            _loading = false;
            _error = null;
          });
        } catch (error) {
          if (!mounted) return;
          if (ref.read(activeSpaceProvider)?.id != spaceId) {
            _dirty = true;
            continue;
          }
          setState(() {
            _loading = false;
            _error = '最近消息读取失败。$error';
          });
        }
      } while (_dirty && mounted);
    } finally {
      _reading = false;
    }
  }

  /// 会话消息与状态记录合成消息流：单位是「一次用户发送」。
  ///
  /// 每次用户消息开启一个条目，其后直到下一条用户消息之前的助手回复都归入
  /// 这一条；工具与系统消息不参与统计。失败运行记录按发生时间挂到覆盖它的
  /// 那次发送上，因此条目数就是用户发送次数。
  List<_RecentMessageEntry> _buildEntries({
    required List<AssistantConversation> conversations,
    required Map<String, List<AssistantMessage>> messages,
    required List<AssistantFailedRun> failures,
  }) {
    final Map<String, List<AssistantFailedRun>> failuresByConversation =
        <String, List<AssistantFailedRun>>{};
    for (final AssistantFailedRun failure in failures) {
      (failuresByConversation[failure.conversationId] ??=
              <AssistantFailedRun>[])
          .add(failure);
    }

    final List<_RecentMessageEntry> entries = <_RecentMessageEntry>[];
    for (final AssistantConversation conversation in conversations) {
      final List<AssistantMessage> timeline =
          <AssistantMessage>[
            for (final AssistantMessage message
                in messages[conversation.id] ?? const <AssistantMessage>[])
              if (message.role == AssistantRole.user ||
                  message.role == AssistantRole.assistant ||
                  message.role == AssistantRole.tool)
                message,
          ].toList()..sort(
            (AssistantMessage a, AssistantMessage b) =>
                a.createdMs.compareTo(b.createdMs),
          );
      if (timeline.isEmpty) continue;

      /// 按用户消息切分：每个用户消息开一条，助手回复归到当前这条之后。
      /// 工具消息不单独成条，只把读取到的图片挂到当前这条发送上。
      final List<_RecentMessageEntry> turns = <_RecentMessageEntry>[];
      int currentIndex = -1;
      for (final AssistantMessage message in timeline) {
        if (message.role == AssistantRole.user) {
          turns.add(
            _RecentMessageEntry(
              conversation: conversation,
              userMessage: message,
              images: message.images,
            ),
          );
          currentIndex = turns.length - 1;
        } else if (currentIndex >= 0) {
          if (message.images.isEmpty) {
            if (message.role == AssistantRole.assistant) {
              turns[currentIndex] = turns[currentIndex].withReply();
            }
          } else {
            turns[currentIndex] = turns[currentIndex].withImages(
              message.images,
            );
          }
        }
      }
      if (turns.isEmpty) continue;

      for (final AssistantFailedRun failure
          in failuresByConversation[conversation.id] ??
              const <AssistantFailedRun>[]) {
        final int index = _turnIndexFor(turns, failure.finishedMs);
        if (index < 0) continue;
        turns[index] = turns[index].withFailure(failure.error);
      }
      entries.addAll(turns);
    }

    entries.sort((_RecentMessageEntry a, _RecentMessageEntry b) {
      final int byTime = b.userMessage.createdMs.compareTo(
        a.userMessage.createdMs,
      );
      if (byTime != 0) return byTime;
      final int byConversation = b.conversation.updatedMs.compareTo(
        a.conversation.updatedMs,
      );
      if (byConversation != 0) return byConversation;
      return a.conversation.id.compareTo(b.conversation.id);
    });
    return entries;
  }

  /// 事件时间落在哪一次用户发送里：取时间不晚于事件的最后一次发送。
  int _turnIndexFor(List<_RecentMessageEntry> turns, int createdMs) {
    int index = -1;
    for (int i = 0; i < turns.length; i += 1) {
      if (turns[i].userMessage.createdMs <= createdMs) {
        index = i;
      } else {
        break;
      }
    }
    return index >= 0 ? index : (turns.isEmpty ? -1 : 0);
  }

  void _toggleSearch() {
    final bool visible = !_searchVisible;
    setState(() => _searchVisible = visible);
    if (visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    } else {
      _search.clear();
      setState(() {});
    }
  }

  void _clearSearch() {
    _search.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SpaceDescriptor?>(activeSpaceProvider, (
      SpaceDescriptor? previous,
      SpaceDescriptor? next,
    ) {
      if (next?.id != _spaceId) unawaited(_load());
    });
    final ThemeData theme = Theme.of(context);
    final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
    final Map<RecentMessageFilter, int> counts = <RecentMessageFilter, int>{
      for (final RecentMessageFilter filter in RecentMessageFilter.values)
        filter: _entries.where((entry) => entry.matches(filter)).length,
    };
    final String query = _search.text.trim();
    final String normalizedQuery = query.toLowerCase();
    final List<_RecentMessageEntry> visible = <_RecentMessageEntry>[
      for (final _RecentMessageEntry entry in _entries)
        if (entry.matches(_filter))
          if (normalizedQuery.isEmpty || entry.matchesQuery(normalizedQuery))
            entry,
    ];

    return Material(
      color: theme.colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _titleBar(theme),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NotemarkFilterBar<RecentMessageFilter>(
                options: RecentMessageFilter.values,
                selected: _filter,
                onSelected: (RecentMessageFilter value) =>
                    setState(() => _filter = value),
                labelOf: (RecentMessageFilter filter) =>
                    '${filter.label} ${counts[filter] ?? 0}',
              ),
            ),
          ),
          if (_searchVisible)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              child: TextField(
                key: const ValueKey<String>('recent-messages-search'),
                controller: _search,
                focusNode: _searchFocus,
                autofocus: true,
                style: theme.textTheme.bodyMedium,
                decoration: InputDecoration(
                  hintText: '搜索消息正文或会话标题',
                  prefixIcon: const LucideIcon('search', size: 16),
                  isDense: true,
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          padding: EdgeInsets.zero,
                          icon: const LucideIcon('x', size: 15),
                          onPressed: _clearSearch,
                        ),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? NotemarkEmptyState(
                    icon: const LucideIcon('circle-alert'),
                    title: '最近消息加载失败',
                    message: _error,
                    tone: AppTone.red,
                    action: FilledButton.tonalIcon(
                      onPressed: () => unawaited(_load()),
                      icon: const LucideIcon('refresh-cw', size: 15),
                      label: const Text('重试'),
                    ),
                  )
                : visible.isEmpty
                ? _emptyState(space, query)
                : _messages(theme, visible),
          ),
        ],
      ),
    );
  }

  /// 标题行：未读指示圆点、标题、搜索开关与「更多」菜单。
  Widget _titleBar(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          // 未读指示占位：当前没有未读数据来源，这里只显示品牌色圆点。
          NotemarkStatusDot(color: scheme.primary, size: 7),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '最近消息',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleLarge,
            ),
          ),
          IconButton(
            tooltip: _searchVisible ? '关闭搜索' : '搜索消息',
            constraints: const BoxConstraints.tightFor(
              width: AppControlHeight.iconButton,
              height: AppControlHeight.iconButton,
            ),
            padding: EdgeInsets.zero,
            icon: LucideIcon(_searchVisible ? 'x' : 'search', size: 17),
            onPressed: _toggleSearch,
          ),
          PopupMenuButton<String>(
            tooltip: '更多',
            padding: EdgeInsets.zero,
            iconSize: 17,
            icon: const LucideIcon('more-horizontal', size: 17),
            onSelected: (String value) {
              if (value == 'refresh') unawaited(_load());
            },
            itemBuilder: (BuildContext context) =>
                const <PopupMenuEntry<String>>[
                  PopupMenuItem<String>(value: 'refresh', child: Text('刷新')),
                ],
          ),
        ],
      ),
    );
  }

  Widget _messages(ThemeData theme, List<_RecentMessageEntry> visible) {
    return NotemarkScrollbar(
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppScrollbar.gap,
          AppSpacing.md,
        ),
        itemCount: visible.length,
        itemBuilder: (BuildContext context, int index) {
          final _RecentMessageEntry entry = visible[index];
          final ValueChanged<String>? open = widget.onOpenConversation;
          // 消息条目单位是「一次用户发送」：用户消息与它后面的助手回复合成一条。
          return NotemarkListRow(
            order: index,
            icon: const LucideIcon('user'),
            tone: AppTone.blue,
            title: entry.title,
            subtitle: entry.subtitle,
            meta: formatTimestamp(entry.userMessage.createdMs),
            trailing: _trailing(entry),
            showChevron: open != null,
            onTap: open == null ? null : () => open(entry.conversation.id),
          );
        },
      ),
    );
  }

  /// 行尾：图片缩略图（最多两张，可点开放大）与状态胶囊。
  Widget? _trailing(_RecentMessageEntry entry) {
    final Widget? pill = _statusPill(entry);
    if (entry.images.isEmpty) return pill;
    final Widget thumbs = AssistantMessageImages(
      images: entry.images.take(2).toList(),
      thumbWidth: 40,
      thumbHeight: 40,
      padding: EdgeInsets.zero,
    );
    if (pill == null) return thumbs;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        thumbs,
        const SizedBox(width: AppSpacing.xs),
        pill,
      ],
    );
  }

  /// 状态胶囊：条目带失败标记时展示失败。
  Widget? _statusPill(_RecentMessageEntry entry) {
    final Brightness brightness = Theme.of(context).brightness;
    if (entry.failed) {
      final Widget pill = NotemarkPill(
        label: '失败',
        tone: AppToneColor.of(AppTone.red, brightness),
      );
      final String? message = entry.failureMessage;
      return message == null || message.isEmpty
          ? pill
          : Tooltip(message: message, child: pill);
    }
    return null;
  }

  Widget _emptyState(SpaceDescriptor? space, String query) {
    final String message;
    if (space == null) {
      message = '请先打开数据空间。';
    } else if (query.isNotEmpty) {
      message = '没有匹配「$query」的消息。';
    } else if (_filter != RecentMessageFilter.all) {
      message = '当前筛选（${_filter.label}）下没有消息。';
    } else {
      message = 'AGENT 会话里每一次用户发送的消息会出现在这里。';
    }
    return NotemarkEmptyState(
      icon: const LucideIcon('message-square'),
      title: '暂无用户消息',
      message: message,
    );
  }
}

/// 最近消息里的一条：一次用户发送，以及它之后的助手回复与状态标记。
class _RecentMessageEntry {
  const _RecentMessageEntry({
    required this.conversation,
    required this.userMessage,
    this.images = const <AssistantImage>[],
    this.hasReply = false,
    this.failed = false,
    this.failureMessage,
  });

  final AssistantConversation conversation;

  /// 这一次发送对应的用户消息。
  final AssistantMessage userMessage;

  /// 这一次发送相关的图片：用户发出的图片与该轮工具读取的图片。
  final List<AssistantImage> images;

  /// 这次发送之后、下一条用户消息之前是否出现过助手回复。
  final bool hasReply;

  /// 这次发送期间有失败的运行记录。
  final bool failed;

  /// 失败记录的错误文本，用于悬停说明。
  final String? failureMessage;

  _RecentMessageEntry withReply() => hasReply
      ? this
      : _RecentMessageEntry(
          conversation: conversation,
          userMessage: userMessage,
          images: images,
          hasReply: true,
          failed: failed,
          failureMessage: failureMessage,
        );

  /// 追加该轮工具读取到的图片；与已有图片按到达顺序合并，最多保留 8 张。
  _RecentMessageEntry withImages(List<AssistantImage> more) {
    if (more.isEmpty) return this;
    return _RecentMessageEntry(
      conversation: conversation,
      userMessage: userMessage,
      images: <AssistantImage>[
        ...images,
        ...more,
      ].take(maxRecentMessageImages).toList(),
      hasReply: hasReply,
      failed: failed,
      failureMessage: failureMessage,
    );
  }

  _RecentMessageEntry withFailure(String error) => _RecentMessageEntry(
    conversation: conversation,
    userMessage: userMessage,
    images: images,
    hasReply: hasReply,
    failed: true,
    failureMessage: failureMessage ?? error,
  );

  bool matches(RecentMessageFilter filter) => switch (filter) {
    RecentMessageFilter.all => true,
    RecentMessageFilter.failed => failed,
  };

  /// 按这次发送的正文或会话标题匹配搜索词；查询词已转小写。
  bool matchesQuery(String normalizedQuery) =>
      userMessage.content.toLowerCase().contains(normalizedQuery) ||
      conversation.title.toLowerCase().contains(normalizedQuery);

  /// 列表标题：这一次发送的内容压成单行；没有正文时说明消息形态。
  String get title {
    final String text = userMessage.content
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.isNotEmpty) return text;
    if (userMessage.attachments.isEmpty) return '（空白消息）';
    return '（附件消息：${userMessage.attachments.map((AssistantAttachmentReference reference) => reference.name).join('、')}）';
  }

  /// 列表副标题：来源会话与这次发送是否已经得到回复。
  String get subtitle {
    final String conversationTitle = conversation.title.trim().isEmpty
        ? AssistantService.defaultConversationTitle
        : conversation.title.trim();
    return '$conversationTitle · ${hasReply ? '已回复' : '等待回复'}';
  }
}
