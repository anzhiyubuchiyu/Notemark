import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import '../../infrastructure/notification_service.dart';
import '../../infrastructure/rich_clipboard_reader.dart';
import '../../shared/file_drop_target.dart';
import '../../shared/format.dart';

import 'assistant_goal_panel.dart';
import 'assistant_wire_history_dialog.dart';
import 'assistant_navigation_pane.dart';
import 'assistant_activity_sidebar.dart';
import 'assistant_team_panel.dart';
import 'assistant_agent_runs_panel.dart';
import 'assistant_conversation_list.dart';
import 'assistant_transcript.dart';
import 'assistant_transcript_view.dart';
import 'assistant_message_view.dart';
import 'assistant_run_activity.dart';
import 'assistant_composer_capsule.dart';
import 'assistant_model_menu.dart';
import 'assistant_slash_menu.dart';
import 'assistant_service.dart';
import 'assistant_settings_dialogs.dart';
import 'assistant_turn_runner.dart';
import 'assistant_user_question_dialog.dart';
import 'assistant_worklist_card.dart';
import 'assistant_aoci_dialog.dart';
import '../workbench/workbench_controller.dart';

import 'assistant_preferences_dialog.dart';

import 'assistant_memory_settings_dialog.dart';
import 'assistant_permission_panel.dart';

/// 达到运行轮次上限时的界面提示：本轮被截断，已生成的内容与记录照常保留。
const String _turnLimitTruncatedNotice = '本轮达到运行轮次上限，已停止；已生成的内容与工具记录已保留。';

/// 只有思考、没有正文时的提示：思考已保留，但本轮没有可读回答。
const String _noAnswerTruncatedNotice = '本轮只产出了思考，没有正文；思考与工具记录已保留。';

/// 剪贴板读不到内容时的提示：这是短暂的粘贴反馈，应以浮窗出现，不占正文布局。
const String _clipboardPasteNotice = '未读到可粘贴的文件、图片或文本，请重新复制后再试。';

/// 判断一条错误是否为剪贴板空提示，决定是否走浮窗而不是行内占位。
bool isClipboardPasteNotice(String? message) => message == _clipboardPasteNotice;

/// 提前收尾的提示文案：按结束种类给出不同说明，未分类时回落到通用句式。
String _earlyStopNotice(String reason, {String kind = ''}) {
  if (kind == 'no-answer') return _noAnswerTruncatedNotice;
  if (kind == 'max-tokens') {
    return '本轮输出 token 上限已被耗尽（思考与正文共用该预算）；'
        '已生成的内容与工具记录已保留。';
  }
  return '本轮因「$reason」提前收尾，已生成的内容与工具记录已保留。';
}

/// AGENT：会话列表、流式对话与供应商设置。
class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({
    this.conversationId,
    this.showConversationList = true,
    this.projectId,
    super.key,
  });

  final String? conversationId;
  final bool showConversationList;
  final String? projectId;

  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

/// 桌面端自带的会话命令：由界面直接执行，不发给模型。
///
/// 与 Pi 的提示词模板、技能并列出现在输入框补全里，用户不必记哪条命令由谁实现。
const List<AssistantSlashCommand> assistantSessionSlashCommands =
    <AssistantSlashCommand>[
      AssistantSlashCommand(
        name: 'compact',
        description: '压缩当前上下文，可附说明',
        kind: AssistantSlashCommandKind.session,
      ),
    ];

class _AssistantPageState extends ConsumerState<AssistantPage> {
  final TextEditingController _input = TextEditingController();

  /// 输入框的斜杠命令状态：会话命令常驻，Pi 的模板与技能按需拉取。
  late final AssistantSlashController _slash = AssistantSlashController(
    sessionCommands: assistantSessionSlashCommands,
    availabilityOf: _slashUnavailableReason,
  );

  AiProviderConfig? _config;
  List<AssistantConversation> _conversations = <AssistantConversation>[];
  List<AssistantMessage> _messages = <AssistantMessage>[];

  /// 输入区模型弹层：开关状态由页面持有，入口与浮层在胶囊外层组合。
  final AssistantModelMenuController _modelMenu =
      AssistantModelMenuController();
  List<AiProviderProfile> _modelProfiles = const <AiProviderProfile>[];
  String _modelActiveProfileId = '';
  bool _loadingModelProfiles = false;

  /// 模型选择代次：用户主动切换供应商或切换会话时递增。
  ///
  /// 打开弹层触发的异步读档完成时若代次已变，就不再回写 active，避免把用户
  /// 刚切好的会话供应商或新会话的选择刷回原来的值。
  int _modelSelectionGeneration = 0;

  String? _spaceId;
  String? _conversationId;
  bool _loading = true;
  bool _sending = false;

  /// 正在为即将显示的会话加载消息：数据到达前消息区显示骨架占位，
  /// 不显示上一会话内容或“暂无消息”空态，避免进入/切换时的闪现。
  bool _messagesLoading = false;

  /// 会话打开令牌：并发打开只让最后一次结果生效，避免旧会话晚到的读取覆盖新会话。
  int _openToken = 0;
  AssistantRunCancellation? _cancellation;

  /// 当前接管的会话运行：运行托管在服务层，页面只订阅与显示。
  ///
  /// 关闭标签页只取消订阅，生成继续到结束并照常落库；重新打开会话时
  /// 用服务层的进行中运行恢复流式视图与停止入口。
  AssistantTurnRunner? _turnRunner;

  /// 正在进行的手动压缩；为空表示当前没有压缩在跑。
  ///
  /// 压缩不是一轮模型生成，但占用同一个「忙」状态：用户停止时通过它中止
  /// worker 侧的压缩，避免停止按钮形同虚设。
  AssistantRunCancellation? _compactionCancellation;

  /// 压缩后 Pi 报告的上下文占用。
  ///
  /// 侧栏默认取最近一条助手消息的输入用量，但压缩不产生新回复，
  /// 占用会停在压缩前的旧值；这里暂存 Pi 给出的新占用，等下一轮模型请求
  /// 带回真实用量后再失效。
  int? _contextTokensOverride;

  /// 已拿到远端斜杠命令的工作区（空字符串代表未指定工作区）。
  String? _slashLoadedWorkspace;

  /// 正在拉取远端命令：避免多次输入斜杠时并发重复请求。
  bool _slashLoading = false;

  /// 缓存服务实例：dispose 阶段不再通过 ref 读取。
  AssistantService? _service;
  Map<String, String> _toolResults = <String, String>{};

  /// 工具结果里的图片，按 toolCallId 归并到发起该调用的回复上。
  Map<String, List<AssistantImage>> _toolImages =
      <String, List<AssistantImage>>{};

  /// 模型主动提问：在 composer 位置显示底部问答面板，由页面持有整批等待。
  _QuestionBatch? _pendingQuestion;

  /// 被「重试」替换掉的旧回复时间戳：会话存储里仍保留这些消息，
  /// 但当前对话视图不再重复显示它们，直到重新打开会话。
  final Set<int> _suppressedReplyMs = <int>{};
  List<AssistantAttachmentReference> _attachments =
      <AssistantAttachmentReference>[];

  /// 附件浮层：挂在输入框上方，不占布局高度，添加附件不会顶偏输入区与主界面。
  final OverlayPortalController _attachmentOverlay = OverlayPortalController();
  // 分栏重排可能在同一帧重新挂载输入区。浮层跟随页面移动，保持控制器绑定。
  final GlobalKey _attachmentOverlayKey = GlobalKey();
  final LayerLink _attachmentLink = LayerLink();

  /// 正在读取剪贴板：避免长按或连续按键重复导入。
  bool _pastingClipboard = false;

  bool _dragging = false;
  bool _showConversationList = true;

  /// 消息区滚动：跟随贴底、实测台账与宽度锚点都由它持有。
  final AssistantConversationScroll _scrollState =
      AssistantConversationScroll();

  /// 活动栏浮层是否展开；默认收起，悬停贴边徽标或点击时打开。
  bool _showActivities = false;

  /// 悬停展开后指针离开浮层的延迟收起计时器：在徽标与浮层间移动时不闪关。
  Timer? _activityCloseTimer;

  /// 活动栏浮层要展示的用量：每次构建时按当前消息重算后写入。
  int _activityPromptTokens = 0;
  int _activityCompletionTokens = 0;
  int _activityContextTokens = 0;

  /// 与 [_activityContextTokens] 同一次请求的缓存命中量。
  int _activityCachedTokens = 0;

  String _status = '';

  /// 流式快照：只驱动最后一条气泡重建，避免整页每帧刷新。
  final ValueNotifier<AssistantStreamSnapshot> _stream =
      ValueNotifier<AssistantStreamSnapshot>(const AssistantStreamSnapshot());

  /// 是否已为「后台/排队轮次」安排过一次接管，避免每帧重复排队。
  bool _attachScheduled = false;

  /// 内容代次：换会话、重建消息区时自增，让新一屏的历史直接入场而不重播动效。
  int _contentEpoch = 0;

  /// 会话滚动位置记忆；由消息区统一读写，页面只负责把它传下去。
  AssistantConversationScrollMemory? _scrollMemory;

  /// 本轮发送序号：流式气泡随每次发送重新进场，同一轮内不重复播放。
  int _streamEpoch = 0;

  /// 团队后台变更订阅：成员消息让 lead 会话在后台续跑并落盘后，据此刷新当前会话。
  StreamSubscription<AssistantTeamChange>? _teamChangesSub;
  StreamSubscription<AssistantPendingQueueChange>? _pendingQueueSub;
  StreamSubscription<AssistantSteerDelivery>? _steerDeliverySub;

  /// 消息落库变更订阅：排队项、代理唤醒轮、后台终端唤醒轮不是本页面发起的，
  /// 它们的用户消息与回复同样要显示在当前会话里。
  StreamSubscription<String>? _messagesSub;

  /// 后台消息变化的重读去抖：同一轮落库会连续通知多次（每条消息一次），
  /// 合并为停顿后的一次重读，避免逐条中间快照反复覆盖消息区。
  Timer? _backgroundReloadTimer;
  int _teamRefreshGeneration = 0;
  bool _teamRefreshDirty = false;

  /// 本帧是否已安排流式刷新，避免同一帧内重复调度。
  String _instructions = AssistantService.defaultSystemPrompt;
  String? _error;

  /// 进行中引导/排队待发送项（只读快照，由 service 流驱动刷新）。
  List<AssistantPendingTurn> _pendingTurns = <AssistantPendingTurn>[];

  /// 排队轮次最近一次失败的原因；为空表示没有失败。
  String _pendingError = '';

  @override
  void initState() {
    super.initState();
    _showConversationList = widget.showConversationList;
    // 滚动位置记忆是进程内单例：缓存实例，元素失活后不再通过 ref 读取。
    _scrollMemory = ref.read(assistantConversationScrollMemoryProvider);
    _scrollState.attach();
    // 位置写回与恢复由消息区统一负责：主对话与只读详情共用同一套记忆。
    final AssistantService service = ref.read(assistantServiceProvider);
    _service = service;
    // 页面级回调在这里注册：页面销毁后注销，运行中的提问由服务挂起等页面回来。
    service.confirmationPrompter = _confirmCommand;
    _teamChangesSub = service.teamChanges.listen(_onTeamChange);
    _pendingQueueSub = service.pendingQueueChanges.listen(
      _onPendingQueueChange,
    );
    _steerDeliverySub = service.steerDeliveries.listen(_onSteerDelivered);
    _messagesSub = service.messageChanges.listen(_onMessageChange);
    Future<void>.microtask(_bootstrap);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
  }

  @override
  void dispose() {
    // 滚动位置由消息区在每次滚动时写回记忆，销毁时无需再写一次。
    _activityCloseTimer?.cancel();
    // 运行托管在服务层：这里只取消订阅，生成继续到最后并照常落库。
    _detachTurnRunner();
    // 先注销页面回调再交回未答提问：注销后再挂起，服务不会把提问重新交给
    // 正在销毁的页面（那会得到一个再也显示不出来的面板）。
    final AssistantService? service = _service;
    if (service != null) {
      final String? spaceId = _spaceId;
      final String? conversationId = _conversationId;
      if (spaceId != null && conversationId != null) {
        service.setConfirmationPrompter(
          spaceId: spaceId,
          conversationId: conversationId,
          prompter: null,
        );
        service.unregisterQuestionPresenter(
          spaceId: spaceId,
          conversationId: conversationId,
        );
      } else {
        service.unregisterQuestionPresenter();
      }
      service.confirmationPrompter = null;
    }
    // 还没答完的提问交回服务挂起，页面重开后面板会重新出现。
    _detachQuestionToService();
    _teamChangesSub?.cancel();
    _pendingQueueSub?.cancel();
    _steerDeliverySub?.cancel();
    _messagesSub?.cancel();
    _backgroundReloadTimer?.cancel();
    _stream.dispose();
    _input.dispose();
    _slash.dispose();
    _scrollState.dispose();
    super.dispose();
  }

  @override
  void deactivate() {
    // 元素在本帧被移出树：关闭标签、跨栏搬移或布局重排都会走到这里。
    // 跨栏移动标签时同一个页面元素会立刻被重新挂载到新分栏，此时不能清除
    // 运行态，否则正在流式输出的会话会失去标签旋转指示；元素失活期间也不能
    // 改 provider（构建期间修改 provider 会报错）。因此把运行态收尾推迟到
    // 帧末：元素确实没有回到树上才收尾，控制器使用失活前缓存的实例。
    //
    // 运行托管在服务层：关闭标签页后生成继续，标签旋转指示由服务层上报的
    // 运行态集合统一维护，页面失活/跨栏搬移都不在这里改动它。
    super.deactivate();
  }

  /// 消息区滚动到底部：用户交互期间与宽度调整期间不写滚动位置。
  void _scrollToEnd({bool force = false}) =>
      _scrollState.scrollToEnd(force: force);

  /// 运行态由服务层统一上报（含后台唤醒等非页面发起的轮次），页面不再重复同步。
  void _reportSending() {}

  /// 接管一轮运行：订阅流式快照与工具活动，页面只做展示。
  void _attachTurnRunner(AssistantTurnRunner runner) {
    if (identical(_turnRunner, runner)) {
      _onRunnerStream();
      return;
    }
    _detachTurnRunner();
    _turnRunner = runner;
    _cancellation = runner.cancellation;
    runner.stream.addListener(_onRunnerStream);
    _onRunnerStream();
  }

  /// 流式快照到达：正文与工具卡都走 [_stream] 单独通知，不重建整页。
  ///
  /// 工具卡的参数、结果与状态随快照一起下发（消息区只从快照读取），页面构建
  /// 不读工具活动，因此这里无需整页重建。按工具事件逐次重建会把整段会话（含
  /// 所有 Markdown 正文）重新装配一遍，流式调工具期间足以拖住主线程。
  void _onRunnerStream() {
    final AssistantTurnRunner? runner = _turnRunner;
    if (runner == null || !mounted) return;
    _stream.value = runner.stream.value;
    _scrollToEnd();
  }

  /// 取消订阅（页面销毁或运行结束）；运行本身继续。
  void _detachTurnRunner() {
    _turnRunner?.stream.removeListener(_onRunnerStream);
    _turnRunner = null;
  }

  /// 当前会话在跑、且本页自己没有发起发送时，接管这条后台/排队轮次的实时流。
  ///
  /// 与普通发送走同一套 runner 展示路径（逐字流式、工具卡、停止），因此不再
  /// 另做「正在生成…」占位。先重读已落库的触发消息，再接管，正文顺序与普通对话一致。
  void _maybeScheduleAttach(Set<String> running) {
    if (_attachScheduled) return;
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    if (_sending || _turnRunner != null) return;
    if (!running.contains(conversationId)) return;
    _attachScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted || _sending || _turnRunner != null) return;
        if (_conversationId != conversationId || _spaceId != spaceId) return;
        final AssistantService service = ref.read(assistantServiceProvider);
        final AssistantTurnRunner? runner = service.activeTurn(
          spaceId,
          conversationId,
        );
        if (runner == null || !runner.isRunning) return;
        // 先把已落库的触发消息（如完成后台任务通知）载入正文，再接管实时流。
        await _reloadConversationMessages(spaceId, conversationId);
        if (!mounted || _sending || _turnRunner != null) return;
        if (_conversationId != conversationId || _spaceId != spaceId) return;
        _attachRunningTurn(spaceId, conversationId);
      } finally {
        // 整段接管完成后再允许下一次调度，避免重读期间每帧重复排队。
        _attachScheduled = false;
      }
    });
  }

  /// 重新打开会话时接管仍在后台运行的一轮：恢复流式视图与停止入口。
  void _attachRunningTurn(String spaceId, String conversationId) {
    final AssistantService? service = _service;
    if (service == null) return;
    final AssistantTurnRunner? runner = service.activeTurn(
      spaceId,
      conversationId,
    );
    if (runner == null || !runner.isRunning) return;
    // 已接管同一条运行：避免重复追加占位气泡。
    if (identical(_turnRunner, runner)) return;
    final int nowMs = ref.read(appDependenciesProvider).clock.nowMs();
    setState(() {
      _sending = true;
      _reportSending();
      _stream.value = runner.stream.value;
      // 从库历史重建消息区：气泡从完整时间线重放，不保留任何冻结前缀。
      _messages = <AssistantMessage>[
        ..._messages,
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '',
          model: runner.model,
          createdMs: nowMs,
        ),
      ];
    });
    _attachTurnRunner(runner);
    // 重接管一轮后台运行：会话历史里已经有回显的引导留痕，
    // 流式气泡不再重复画一遍。
    runner.clearSteers();
    unawaited(_watchRestoredTurn(runner, spaceId, conversationId, nowMs));
  }

  /// 已接管的后台运行结束后收尾：回到空闲并重新载入会话。
  Future<void> _watchRestoredTurn(
    AssistantTurnRunner runner,
    String spaceId,
    String conversationId,
    int turnStartedMs,
  ) async {
    final AssistantTurnOutcome outcome = await runner.done;
    if (!mounted || !identical(_turnRunner, runner)) return;
    _detachTurnRunner();
    _cancellation = null;
    final String? notice = outcome.stoppedEarly
        ? (outcome.stopReason.isEmpty
              ? _turnLimitTruncatedNotice
              : _earlyStopNotice(outcome.stopReason, kind: outcome.stopKind))
        : outcome.runError;
    setState(() {
      _sending = false;
      _reportSending();
      _stream.value = const AssistantStreamSnapshot();
      if (_messages.isNotEmpty &&
          _messages.last.role == AssistantRole.assistant &&
          _messages.last.content.isEmpty &&
          _messages.last.reasoning.isEmpty &&
          _messages.last.toolCalls.isEmpty) {
        _messages = _messages.take(_messages.length - 1).toList();
      }
      // 失败/截断原因改为落库的系统提示，先在时间线里展示；
      // 仅在写库失败时退回内存提示条。
      _error = null;
    });
    bool recorded = false;
    if (notice != null && notice.trim().isNotEmpty) {
      recorded = await _persistErrorNotice(
        spaceId,
        conversationId,
        notice,
        turnStartedMs,
        truncated: outcome.stoppedEarly,
      );
    }
    if (!recorded && notice != null && mounted) {
      setState(() => _error = notice);
    }
    await _reloadAfterTurn(spaceId, conversationId, turnStartedMs);
  }

  /// 页面销毁时把未答完的提问交回服务挂起，等页面重开再回答。
  void _detachQuestionToService() {
    final _QuestionBatch? batch = _pendingQuestion;
    _pendingQuestion = null;
    final AssistantService? service = _service;
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (batch == null ||
        service == null ||
        spaceId == null ||
        conversationId == null) {
      return;
    }
    unawaited(
      service
          .holdQuestions(
            spaceId: spaceId,
            conversationId: conversationId,
            questions: batch.questions,
          )
          .then(
            (List<AssistantQuestionAnswer> answers) =>
                _completeQuestionBatch(batch, answers),
            onError: (Object error) => _completeQuestionBatch(
              batch,
              const <AssistantQuestionAnswer>[],
            ),
          ),
    );
  }

  Future<void> _bootstrap() async {
    final SpaceDescriptor? space = ref.read(activeSpaceProvider);
    if (space == null) {
      setState(() => _loading = false);
      return;
    }
    // 进入/切换空间先回到加载占位，避免旧会话内容与新空间数据交替闪现。
    if (mounted && !_loading) setState(() => _loading = true);
    _spaceId = space.id;
    _teamRefreshGeneration++;
    final AssistantService service = ref.read(assistantServiceProvider);
    final String? requestedId = widget.conversationId;
    // 设置、会话列表与首屏会话的消息相互独立，并行读取：进入时不再先等会话
    // 列表、再单独发一次会话读取。预取失败当作没有预取，由 _open 重读并报错。
    final Future<List<AssistantMessage>?>? prefetchedMessages =
        requestedId == null
        ? null
        : service
              .messages(space.id, requestedId)
              .then<List<AssistantMessage>?>(
                (List<AssistantMessage> messages) => messages,
              )
              .catchError((Object _) => null);
    // 子代理历史也给一并预取；失败只当作没预取，由 _open 重取。
    final Future<bool>? prefetchedSubAgents = requestedId == null
        ? null
        : service
              .restoreSubAgents(space.id, requestedId)
              .then<bool>((_) => true)
              .catchError((Object _) => false);
    final AiProviderConfig config;
    final String instructions;
    final List<AssistantConversation> conversations;
    List<AssistantMessage>? firstMessages;
    bool firstSubAgentsRestored = false;
    try {
      final List<Object?> results =
          await Future.wait<Object?>(<Future<Object?>>[
            ref.read(assistantSettingsProvider.future),
            service.listConversations(space.id),
            ?prefetchedMessages,
            ?prefetchedSubAgents,
          ]);
      final AssistantSettingsSnapshot settings =
          results[0]! as AssistantSettingsSnapshot;
      config = settings.config;
      instructions = settings.instructions;
      conversations = results[1]! as List<AssistantConversation>;
      if (prefetchedMessages != null) {
        firstMessages = results[2] as List<AssistantMessage>?;
      }
      if (prefetchedSubAgents != null) {
        firstSubAgentsRestored = results[3] as bool;
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (!mounted) {
      return;
    }
    // 先落到布局（加载态转到消息区占位）：会话列表与消息骨架同帧出现，
    // 不再经过“整页 spinner → 空态 → 内容”的跳变。
    setState(() {
      _config = config;
      _instructions = instructions;
      _conversations = conversations;
      _loading = false;
    });
    if (requestedId != null) {
      // 已经在列表里的会话不必再单独查一次；列表没包含时才回退到直读。
      AssistantConversation? requested;
      for (final AssistantConversation item in conversations) {
        if (item.id == requestedId) {
          requested = item;
          break;
        }
      }
      requested ??= await service.findConversation(space.id, requestedId);
      if (!mounted) return;
      if (requested == null) {
        setState(() => _error = '会话不存在或已被删除。');
      } else {
        if (!_conversations.any(
          (AssistantConversation item) => item.id == requested!.id,
        )) {
          setState(
            () => _conversations = <AssistantConversation>[
              requested!,
              ..._conversations,
            ],
          );
        }
        await _open(
          requested,
          prefetchedMessages: firstMessages,
          subAgentsRestored: firstSubAgentsRestored,
        );
      }
    } else if (conversations.isNotEmpty) {
      await _open(conversations.first);
    }
  }

  Future<void> _open(
    AssistantConversation conversation, {
    List<AssistantMessage>? prefetchedMessages,
    bool subAgentsRestored = false,
  }) async {
    final String? spaceId = _spaceId;
    if (spaceId == null) {
      return;
    }
    // 生成中不切换到别的会话：运行收尾按当前页面回填消息，切走会把旧会话的
    // 回复并进新会话的消息区，同时旧的发送态会挡住新会话的输入。
    if (_sending && conversation.id != _conversationId && mounted) {
      NotemarkToast.show(
        context,
        '当前会话正在生成，结束后再切换',
        tone: NotemarkTone.warning,
      );
      return;
    }
    final AssistantService service = ref.read(assistantServiceProvider);
    final int openToken = ++_openToken;
    // 标记消息区为加载态：数据到达前显示骨架占位，而不是上一会话内容或空态。
    if (mounted && !_messagesLoading) {
      setState(() => _messagesLoading = true);
    }
    final List<AssistantMessage> messages;
    try {
      if (prefetchedMessages != null) {
        // 首屏会话已在进页时与设置、会话列表并行读完，这里不再重读；
        // 子代理历史若也预取过了就直接用。
        messages = prefetchedMessages;
        if (!subAgentsRestored) {
          await service.restoreSubAgents(spaceId, conversation.id);
        }
      } else {
        // 子代理历史与消息相互独立，并行读取以缩短进入会话的等待。
        final List<Object?> results =
            await Future.wait<Object?>(<Future<Object?>>[
              service
                  .restoreSubAgents(spaceId, conversation.id)
                  .then<Object?>((_) => null),
              service.messages(spaceId, conversation.id),
            ]);
        messages = results[1]! as List<AssistantMessage>;
      }
    } catch (_) {
      if (mounted && openToken == _openToken) {
        setState(() {
          _messagesLoading = false;
          _error = '加载会话失败，请稍后重试。';
        });
      }
      return;
    }
    if (!mounted || openToken != _openToken) {
      return;
    }
    // 切换会话：结束仍在等待的提问，避免回答落到新会话。
    _abandonQuestion();
    setState(() {
      if (_conversationId != conversation.id &&
          conversation.initialDraft.isNotEmpty) {
        _input.value = TextEditingValue(
          text: conversation.initialDraft,
          selection: TextSelection.collapsed(
            offset: conversation.initialDraft.length,
          ),
        );
      }
      _conversationId = conversation.id;
      _teamRefreshGeneration++;
      _suppressedReplyMs.clear();
      // 换会话重新登记条目：该会话的历史直接入场，其后新增的消息才播进场动效。
      _contentEpoch++;
      final ({
        List<AssistantMessage> messages,
        Map<String, String> toolResults,
        Map<String, List<AssistantImage>> toolImages,
      })
      projection = _projectConversationMessages(messages);
      _messages = projection.messages;
      _toolResults = projection.toolResults;
      _toolImages = projection.toolImages;
      _messagesLoading = false;
      _error = null;
      _pendingTurns = ref
          .read(assistantServiceProvider)
          .pendingItems(spaceId, conversation.id);
      _pendingError = ref
          .read(assistantServiceProvider)
          .pendingQueueError(spaceId, conversation.id);
    });
    ref
        .read(assistantCurrentConversationProvider.notifier)
        .setCurrent(conversation.id);
    // 模型与推理档位随会话：切换到该会话时用它的选择，不沿用上一个会话的。
    await _applyConversationModel(spaceId, conversation.id);
    // 该会话在关闭标签页期间仍在后台运行：重新接管流式视图与停止入口。
    _attachRunningTurn(spaceId, conversation.id);
    // 提问展示器绑定到当前会话：其他会话的提问继续挂起，等它们的页面回来。
    _service?.registerQuestionPresenter(
      spaceId: spaceId,
      conversationId: conversation.id,
      presenter: _askUser,
    );
    _service?.setConfirmationPrompter(
      spaceId: spaceId,
      conversationId: conversation.id,
      prompter: _confirmCommand,
    );
  }

  /// 读取会话自己的模型与档位并落到界面状态；会话未选定时跟随当前使用的供应商。
  Future<void> _applyConversationModel(
    String spaceId,
    String conversationId,
  ) async {
    final AssistantService service = ref.read(assistantServiceProvider);
    try {
      final AiProviderConfig config = await service.configForConversation(
        spaceId,
        conversationId,
      );
      final List<AiProviderProfile> profiles =
          service.cachedProviderProfiles ??
          await service.loadProviderProfiles();
      final AssistantConversation? conversation = await service
          .findConversation(spaceId, conversationId);
      final String profileId = conversation?.providerProfileId.trim() ?? '';
      if (!mounted || _conversationId != conversationId) return;
      _modelSelectionGeneration++;
      setState(() {
        _config = config;
        _modelProfiles = profiles;
        _modelActiveProfileId = profileId.isEmpty
            ? service.cachedActiveProviderId ?? ''
            : profileId;
      });
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '读取会话模型失败：$error', tone: NotemarkTone.danger);
    }
  }

  /// 后台轮次落库：排队项、代理唤醒轮、后台终端唤醒轮都会走到这里。
  ///
  /// 这些轮次由服务层自己发送，页面没有发起也没有订阅流，只能靠消息变更重读；
  /// 否则用户看到的是“排队消息发出去了但什么也没出现”。
  void _onMessageChange(String changedSpaceId) {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    if (changedSpaceId != spaceId) return;
    if (_sending) {
      // 本轮流式期间的后台落库：等本轮结束统一补刷新，避免被吞。
      _teamRefreshDirty = true;
      return;
    }
    _scheduleBackgroundReload();
  }

  /// 去抖合并：等这一串落库/团队变更通知停顿后再重读一次稳定历史，
  /// 不用逐条通知的中间快照反复覆盖消息区（那会让正文短暂消失/回退）。
  ///
  /// 团队活动会同时触发消息变更与团队变更，统一走这里去抖，避免重复读取。
  void _scheduleBackgroundReload() {
    _backgroundReloadTimer?.cancel();
    _backgroundReloadTimer = Timer(const Duration(milliseconds: 160), () {
      final String? currentSpace = _spaceId;
      final String? currentConversation = _conversationId;
      if (!mounted || currentSpace == null || currentConversation == null) {
        return;
      }
      if (_sending) {
        _teamRefreshDirty = true;
        return;
      }
      unawaited(_reloadConversationMessages(currentSpace, currentConversation));
    });
  }

  /// 团队后台变更：lead 会话被后台续跑并落盘后刷新本会话消息。
  ///
  /// 只动 `_messages` / `_toolResults`，不触碰 `_input`、`_stream`、`_sending`。
  /// 切换 space/conversation 后通过 generation 丢弃过期请求，避免显示上一会话结果。
  void _onTeamChange(AssistantTeamChange change) {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null ||
        conversationId == null ||
        change.spaceId != spaceId ||
        change.conversationId != conversationId) {
      return;
    }
    if (_sending) {
      // 后台回复刚好落在当前流式期间：标记脏，等本轮结束后补刷新，避免被吞。
      _teamRefreshDirty = true;
      return;
    }
    // 与消息变更共用去抖：团队活动会连环触发团队变更与消息变更，合并成一次重读。
    _scheduleBackgroundReload();
  }

  /// 从存储重读当前会话的消息、工具结果与图片投影。
  ///
  /// 后台轮次（团队续跑、排队项、唤醒轮）与页面自己的轮次都通过它刷新视图；
  /// 期间用户又开始了新一轮时只标记脏，由本轮收尾补刷新。
  Future<void> _reloadConversationMessages(
    String spaceId,
    String conversationId,
  ) async {
    final int generation = ++_teamRefreshGeneration;
    final AssistantService service = ref.read(assistantServiceProvider);
    final List<AssistantMessage> messages;
    try {
      messages = await service.messages(spaceId, conversationId);
    } catch (_) {
      return;
    }
    if (!mounted ||
        generation != _teamRefreshGeneration ||
        spaceId != _spaceId ||
        conversationId != _conversationId) {
      return;
    }
    // 读取期间用户开始了新一轮流式回复：保留 placeholder 流，标记脏等结束后补刷新。
    if (_sending) {
      _teamRefreshDirty = true;
      return;
    }
    setState(() {
      final ({
        List<AssistantMessage> messages,
        Map<String, String> toolResults,
        Map<String, List<AssistantImage>> toolImages,
      })
      projection = _projectConversationMessages(messages);
      // 后台刷新只做增量：若读到的是更少或更短的历史（后台轮次仍在落库、
      // 快照尚未包含刚显示的内容），保留当前更完整的消息区，避免正文短暂
      // 消失后又恢复。
      if (_isTranscriptRegression(projection.messages)) {
        return;
      }
      _messages = projection.messages;
      _toolResults = projection.toolResults;
      _toolImages = projection.toolImages;
    });
  }

  /// 判断后台刷新后的历史是否比当前已显示的更少/更短。
  ///
  /// 后台唤醒轮会逐条落库并多次通知；中间快照可能还没包含刚显示出来的正文。
  /// 这种“回退”不应覆盖界面。
  bool _isTranscriptRegression(List<AssistantMessage> next) {
    final List<AssistantMessage> current = _messages;
    if (next.length < current.length) return true;
    if (next.length > current.length) return false;
    return _transcriptChars(next) < _transcriptChars(current);
  }

  int _transcriptChars(List<AssistantMessage> list) {
    var total = 0;
    for (final AssistantMessage message in list) {
      total += message.content.length + message.reasoning.length;
      total += message.toolCalls.length;
    }
    return total;
  }

  /// 把本轮失败原因写进会话历史（系统提示）。失败时不中断收尾流程；
  /// 写库失败时返回 false，调用方回退到内存 `_error` 提示。
  Future<bool> _persistErrorNotice(
    String spaceId,
    String conversationId,
    String notice,
    int nowMs, {
    bool truncated = false,
  }) async {
    if (notice.trim().isEmpty) return false;
    try {
      final AssistantService service = ref.read(assistantServiceProvider);
      if (truncated) {
        await service.recordTruncationNotice(
          spaceId,
          conversationId,
          notice,
          nowMs: nowMs,
        );
      } else {
        await service.recordErrorNotice(
          spaceId,
          conversationId,
          notice,
          nowMs: nowMs,
        );
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 本轮流式收尾后重新载入会话消息：存储中每个模型响应各自成条，
  /// 正文与工具调用都留在各自的时间位置，界面据此恢复真实发生顺序。
  ///
  /// 返回本轮是否有助手消息或错误提示落库；没有落库时保持流式结束时拼出的
  /// 聚合结果，避免界面回退。失败与轮次上限截断的收尾同样调用它，已落库的
  /// 内容不随收尾异常从消息区消失。
  Future<bool> _reloadAfterTurn(
    String spaceId,
    String conversationId,
    int turnStartedMs,
  ) async {
    final List<AssistantMessage> messages;
    try {
      messages = await ref
          .read(assistantServiceProvider)
          .messages(spaceId, conversationId);
    } catch (_) {
      return false;
    }
    if (!mounted || spaceId != _spaceId || conversationId != _conversationId) {
      return false;
    }
    final bool persistedThisTurn = messages.any(
      (AssistantMessage message) =>
          message.createdMs >= turnStartedMs &&
          (message.role == AssistantRole.assistant ||
              message.isErrorNotice ||
              message.isTruncationNotice),
    );
    if (!persistedThisTurn) {
      return false;
    }
    setState(() {
      final ({
        List<AssistantMessage> messages,
        Map<String, String> toolResults,
        Map<String, List<AssistantImage>> toolImages,
      })
      projection = _projectConversationMessages(messages);
      _messages = projection.messages;
      _toolResults = projection.toolResults;
      _toolImages = projection.toolImages;
    });
    _scrollToEnd();
    return true;
  }

  /// 本轮确实没有任何可展示的助手内容时补回空回复占位提示。
  ///
  /// 已有正文、思考或工具调用时一律不改动消息内容：占位只用于完全没有
  /// 助手输出的情况，绝不覆盖本轮已落库或已流式显示的内容。
  void _showEmptyReplyPlaceholder() {
    if (!mounted || _messages.isEmpty) return;
    final AssistantMessage last = _messages.last;
    if (last.role != AssistantRole.assistant ||
        last.content.isNotEmpty ||
        last.reasoning.isNotEmpty ||
        last.toolCalls.isNotEmpty) {
      return;
    }
    setState(() {
      _messages = <AssistantMessage>[
        ..._messages.take(_messages.length - 1),
        last.copyWith(content: '（本次未返回内容）'),
      ];
    });
  }

  /// 会话存储的原始消息 → 消息区展示序列与工具结果索引。
  ///
  /// 工具消息只在工具卡里展示结果，不单独成行。
  ///
  /// 工具结果的图片按 toolCallId 归并到发起该调用的回复上，由回复气泡预览。
  ({
    List<AssistantMessage> messages,
    Map<String, String> toolResults,
    Map<String, List<AssistantImage>> toolImages,
  })
  _projectConversationMessages(List<AssistantMessage> messages) {
    final artifacts = assistantToolArtifacts(messages);
    return (
      messages: messages
          .where(
            (AssistantMessage message) =>
                message.role != AssistantRole.tool &&
                (!message.isErrorNotice ||
                    !_suppressedReplyMs.contains(message.createdMs)) &&
                (message.role != AssistantRole.assistant ||
                    (!_suppressedReplyMs.contains(message.createdMs) &&
                        (message.content.isNotEmpty ||
                            message.reasoning.isNotEmpty ||
                            message.toolCalls.isNotEmpty))),
          )
          .toList(),
      toolResults: artifacts.results,
      toolImages: artifacts.images,
    );
  }

  Future<AssistantConversation?> _createConversation() async {
    final String? spaceId = _spaceId;
    if (spaceId == null) {
      return null;
    }
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final AssistantConversation conversation = await ref
        .read(assistantServiceProvider)
        .createConversation(
          spaceId,
          id: dependencies.ids.newId(),
          nowMs: dependencies.clock.nowMs(),
        );
    ref.invalidate(assistantNavigationConversationsProvider);
    if (!mounted) {
      return conversation;
    }
    setState(() {
      // 新建会话使任何进行中的会话打开作废，避免旧读取晚到覆盖新会话。
      _openToken++;
      _messagesLoading = false;
      _conversations = <AssistantConversation>[conversation, ..._conversations];
      _conversationId = conversation.id;
      _teamRefreshGeneration++;
      _suppressedReplyMs.clear();
      _contentEpoch++;
      _messages = <AssistantMessage>[];
      _toolResults = {};
      _toolImages = {};
      _error = null;
      _pendingTurns = <AssistantPendingTurn>[];
      _scrollState.setFollowBottom(true);
    });
    ref
        .read(assistantCurrentConversationProvider.notifier)
        .setCurrent(conversation.id);
    return conversation;
  }

  Future<void> _delete(AssistantConversation conversation) async {
    final String? spaceId = _spaceId;
    if (spaceId == null) {
      return;
    }
    // 先取出标签控制器：删除后重建的导航面板会让旧 ref 失效，
    // 失效后再去关闭标签会抛异常，标签就留在编辑区里。
    final WorkbenchTabsController tabs = ref.read(
      workbenchTabsProvider.notifier,
    );
    final AssistantService service = ref.read(assistantServiceProvider);
    // 分组由目录登记派生：删掉最后一条会话前先登记目录，分组才会留成空分组。
    final String directory = conversation.workspaceDirectory.trim();
    if (directory.isNotEmpty) {
      try {
        await service.ensureWorkspaceProject(spaceId, directory);
      } on Object {
        // 登记失败照常删除：分组可能随之消失，但不阻断用户的删除意图。
      }
    }
    await service.delete(spaceId, conversation.id);
    // 会话已删除，编辑区里指向它的标签同步关闭；若关掉的是活动标签，
    // 工作台外壳会把路由落到新的活动标签。
    tabs.closeConversationTabs(conversation.id);
    ref.invalidate(assistantNavigationConversationsProvider);
    ref.invalidate(assistantNavigationWorkspaceProjectsProvider);
    if (!mounted) {
      return;
    }
    final List<AssistantConversation> remaining = _conversations
        .where((AssistantConversation item) => item.id != conversation.id)
        .toList();
    setState(() {
      _conversations = remaining;
      if (_conversationId == conversation.id) {
        _conversationId = null;
        _teamRefreshGeneration++;
        _messages = <AssistantMessage>[];
        _toolResults = {};
        _toolImages = {};
        _scrollState.setFollowBottom(true);
      }
    });
  }

  /// 待发送项变化：只刷新列表，不触碰正在流式输出的内容与用户输入框。
  void _onPendingQueueChange(AssistantPendingQueueChange change) {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null ||
        conversationId == null ||
        change.spaceId != spaceId ||
        change.conversationId != conversationId) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _pendingTurns = change.items;
      _pendingError = change.error;
    });
  }

  /// 对话进行中发送按钮的行为；未配置时按排队。
  AssistantSendWhileRunning get _sendWhileRunning =>
      _config?.sendWhileRunning ?? AssistantSendWhileRunning.queue;

  /// 生成中按下发送：按设置把当前输入作为引导注入或排队轮次。
  void _submitWhileRunning() {
    if (_sendWhileRunning == AssistantSendWhileRunning.steer) {
      _steer();
    } else {
      _queue();
    }
  }

  /// Cmd/Ctrl+Enter：生成中使用与设置相反的行为，空闲时等同于发送。
  void _submitWhileRunningAlternate() {
    if (!_sending) {
      unawaited(_send());
      return;
    }
    if (_sendWhileRunning == AssistantSendWhileRunning.steer) {
      _queue();
    } else {
      _steer();
    }
  }

  /// 生成中的引导：把当前输入投递给正在跑的会话，等下一步骤边界注入。
  ///
  /// 这条引导先进入待发送区，投递后标为「已投递」：此时 Pi 只是把它收进待
  /// 注入队列，模型还没收到，用户仍可删除。Pi 在步骤边界把它写进会话并回显
  /// 后才由 [_onSteerDelivered] 插入正文，位置落在前后两次模型请求之间。
  void _steer() {
    final String text = _input.text.trim();
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    // 纯附件输入同样是用户的一次真实投递：只带图片、不写字时不得被当成空输入丢掉。
    if ((text.isEmpty && _attachments.isEmpty) ||
        spaceId == null ||
        conversationId == null) {
      return;
    }
    if (_runLocalSlashCommand(text)) {
      _input.clear();
      return;
    }
    final String pendingId = ref
        .read(assistantServiceProvider)
        .steer(
          spaceId: spaceId,
          conversationId: conversationId,
          text: text,
          attachments: _attachments,
        );
    if (pendingId.isEmpty) return;
    // 只清空已投递的输入，不动流式输出；附件随这条引导一起离开输入区。
    _input.clear();
    setState(() => _attachments = <AssistantAttachmentReference>[]);
  }

  /// 引导回显：Pi 已把它写进会话，模型真正收到，此时才把「引导」写进正文。
  ///
  /// 回显前引导一直留在待发送区（可删除），不进消息流；本轮仍生成时把它插进
  /// 流式时间线的当前时刻，把前后两段输出分开，后续请求就出现在引导之后。
  /// 页面未接管这一轮（后台轮次）时按送达时刻插到正文。
  void _onSteerDelivered(AssistantSteerDelivery delivery) {
    if (delivery.spaceId != _spaceId ||
        delivery.conversationId != _conversationId) {
      return;
    }
    if (!mounted) return;
    final List<AssistantMessage> arrived = <AssistantMessage>[
      for (int index = 0; index < delivery.items.length; index++)
        AssistantMessage(
          role: AssistantRole.user,
          content: delivery.items[index].text,
          // 送达留痕与落库记录保持同一份附件引用：界面据此显示随引导发出的
          // 图片，重开会话时由历史里的同一条引用重建预览。
          attachments: delivery.items[index].attachments,
          isSteer: true,
          createdMs: delivery.deliveredMs + index,
          providerMetadata: <String, dynamic>{
            'steerPendingId': delivery.items[index].id,
          },
        ),
    ];
    final AssistantTurnRunner? runner = _turnRunner;
    if (_sending && runner != null) {
      for (final AssistantMessage message in arrived) {
        runner.recordSteer(message);
      }
      _scrollToEnd();
      return;
    }
    final List<AssistantMessage> next = List<AssistantMessage>.of(_messages);
    for (final AssistantMessage message in arrived) {
      final int existing = next.indexWhere(
        (AssistantMessage item) =>
            _steerPendingIdOf(item) == _steerPendingIdOf(message),
      );
      if (existing >= 0) continue;
      final int insertAt =
          next.isNotEmpty &&
              next.last.role == AssistantRole.assistant &&
              next.last.content.isEmpty
          ? next.length - 1
          : next.length;
      next.insert(insertAt, message);
    }
    setState(() => _messages = next);
  }

  /// 一条引导真正回显后的待发送 id；普通消息为空串。
  static String _steerPendingIdOf(AssistantMessage message) {
    final Object? value = message.providerMetadata['steerPendingId'];
    return value is String ? value : '';
  }

  /// 生成中的排队：当前 run 结束后作为新的用户轮次自动发送。
  void _queue() {
    final String text = _input.text.trim();
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    // 纯附件输入同样是用户的一次真实投递：只带图片、不写字时不得被当成空输入丢掉。
    if ((text.isEmpty && _attachments.isEmpty) ||
        spaceId == null ||
        conversationId == null) {
      return;
    }
    if (_runLocalSlashCommand(text)) {
      _input.clear();
      return;
    }
    ref
        .read(assistantServiceProvider)
        .enqueue(
          spaceId: spaceId,
          conversationId: conversationId,
          text: text,
          attachments: _attachments,
        );
    // 附件已随排队项入队，输入区同步清空。
    _input.clear();
    setState(() => _attachments = <AssistantAttachmentReference>[]);
  }

  /// 取消一条待发送项。
  void _cancelPending(AssistantPendingTurn item) {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    ref
        .read(assistantServiceProvider)
        .cancelPending(spaceId, conversationId, item.id);
  }

  /// 待发送区的「发送」：立刻把排队项交给服务层发出。
  ///
  /// 会话仍在生成时服务只记下请求，本轮一结束立刻推进；停止本轮后也能用
  /// 它把之前排队的输入发出去，不需要再手打一条新消息。
  void _resumePendingQueue() {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    ref.read(assistantServiceProvider).resumeQueue(spaceId, conversationId);
  }

  /// 拉取 Pi 侧的斜杠命令（提示词模板与技能），合并进补全候选。
  ///
  /// 清单按工作区去重：同一工作区不会重复拉取；首次弹出时 worker 尚未启动，
  /// 服务会直接扫描技能目录，通常仍能看到技能。
  Future<void> _loadSlashCommands() async {
    final String? spaceId = _spaceId;
    final AssistantService? service = _service;
    if (spaceId == null || service == null || _slashLoading) return;
    final String workspaceKey = _currentWorkspace ?? '';
    if (_slashLoadedWorkspace == workspaceKey) return;
    _slashLoading = true;
    // 在候选末尾显示「正在载入」提示，晚到的技能不再凭空冒出。
    _slash.setLoading(true);
    try {
      final List<AssistantSlashCommand> remote = await service.slashCommands(
        spaceId,
        workspace: _currentWorkspace,
      );
      if (!mounted) return;
      _slash.updateRemote(remote);
      // 只有拿到过模板（非技能）才算 worker 侧清单已就绪；否则下次输入斜杠
      // 还要再拉一次，等 worker 启动后补上提示词模板。
      _slashLoadedWorkspace =
          remote.any((AssistantSlashCommand command) => !command.isSkill)
          ? workspaceKey
          : null;
    } on Object {
      // 命令清单只是补全提示：取不到就只保留会话命令，下次再试。
    } finally {
      _slashLoading = false;
      if (mounted) _slash.setLoading(false);
    }
  }

  /// 当前会话的工作目录：补全时用来带出该工作区的技能。
  String? get _currentWorkspace {
    final String? conversationId = _conversationId;
    if (conversationId == null) return null;
    for (final AssistantConversation conversation in _conversations) {
      if (conversation.id != conversationId) continue;
      final String workspace = conversation.workspaceDirectory.trim();
      return workspace.isEmpty ? null : workspace;
    }
    return null;
  }

  /// 桌面端自带的会话命令：由界面直接执行，不发给模型。
  ///
  /// 发送、排队与插话三条提交路径都先经过这里：生成中把 `/compact` 当成
  /// 普通文本排队发给模型既无意义，也会让用户以为命令无效。
  bool _runLocalSlashCommand(String text) {
    final AssistantSlashInvocation? invocation = AssistantSlashInvocation.parse(
      text,
    );
    if (invocation == null) return false;
    if (invocation.name == 'compact') {
      unawaited(_compact(instructions: invocation.arguments));
      return true;
    }
    return false;
  }

  /// 宿主命令在菜单里的可用性：不可用时给出原因，菜单置灰并拒绝选择。
  String? _slashUnavailableReason(AssistantSlashCommand command) {
    if (command.name != 'compact') return null;
    if (_compactionCancellation != null) return '正在压缩，结束后可用';
    if (_sending) return '生成中，结束后再压缩';
    if (_config == null) return '请先配置模型';
    return null;
  }

  Future<void> _send({
    String? explicitText,
    bool retryFromHistory = false,
  }) async {
    final String text = explicitText ?? _input.text.trim();
    final String? spaceId = _spaceId;
    final AiProviderConfig? config = _config;
    if ((text.isEmpty && (explicitText != null || _attachments.isEmpty)) ||
        spaceId == null ||
        config == null ||
        _sending) {
      return;
    }
    _slash.dismiss();
    if (_runLocalSlashCommand(text)) {
      return;
    }
    if (_conversationId == null) {
      final AssistantConversation? created = await _createConversation();
      if (created == null) {
        return;
      }
    }
    final String conversationId = _conversationId!;
    // 新建会话不经过 _open：这里补一次提问展示器绑定，保证本轮提问落在
    // 当前会话的面板上。
    _service?.registerQuestionPresenter(
      spaceId: spaceId,
      conversationId: conversationId,
      presenter: _askUser,
    );
    _service?.setConfirmationPrompter(
      spaceId: spaceId,
      conversationId: conversationId,
      prompter: _confirmCommand,
    );
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final int now = dependencies.clock.nowMs();
    // 本轮随消息提交的附件；改名用它做「纯附件」情况下的标题兜底。
    final List<AssistantAttachmentReference> sentAttachments =
        explicitText == null
        ? List<AssistantAttachmentReference>.of(_attachments)
        : const <AssistantAttachmentReference>[];
    late final AssistantMessage userMessage;
    setState(() {
      _sending = true;
      _reportSending();
      // 使进行中的团队消息刷新失效，避免其回包覆盖本轮 placeholder 流。
      _teamRefreshGeneration++;
    });
    try {
      userMessage = await ref
          .read(assistantServiceProvider)
          .prepareUserMessage(
            spaceId,
            text: text,
            createdMs: now,
            attachments: sentAttachments,
          );
    } catch (error) {
      if (mounted) {
        setState(() {
          _sending = false;
          _reportSending();
          _error = '$error';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _sending = true;
      _reportSending();
      _error = null;
      // 新的一轮发送：本轮流式气泡作为新条目进场一次。
      _streamEpoch++;
      // 新一轮请求会带回真实用量，压缩时的占用覆盖到此为止。
      _contextTokensOverride = null;
      if (explicitText == null) {
        _input.clear();
        _attachments = <AssistantAttachmentReference>[];
      }
      if (!retryFromHistory) {
        _messages = <AssistantMessage>[..._messages, userMessage];
      }
      // 新一轮从底部开始，重新跟随最新输出。
      _scrollState.setFollowBottom(true);
    });
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    _cancellation = cancellation;
    _scrollToEnd(force: true);
    final AssistantService service = ref.read(assistantServiceProvider);
    try {
      if (!retryFromHistory) {
        await service.append(spaceId, conversationId, userMessage, nowMs: now);
      }
      // 首条用户消息已经确定（重试时沿用原请求）：立即按这条输入改名。
      // 标题不等模型回复，模型报错或长任务未结束时也已经是首条输入。
      await _renameFromFirstMessage(
        spaceId,
        conversationId,
        text,
        sentAttachments,
      );
      final AssistantMessage placeholder = AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        model: config.model,
        createdMs: now,
      );
      setState(() {
        _messages = <AssistantMessage>[..._messages, placeholder];
        _stream.value = const AssistantStreamSnapshot();
      });
      final AssistantTurnRunner runner = service.startTurn(
        spaceId: spaceId,
        conversationId: conversationId,
        config: config,
        history: await service.messages(spaceId, conversationId),
        continueGoal: true,
        projectId: widget.projectId,
        cancellation: cancellation,
        onAociElicitation: (params) async {
          if (!mounted ||
              cancellation.isCancelled ||
              ref.read(activeSpaceProvider)?.id != spaceId ||
              _conversationId != conversationId) {
            return <String, dynamic>{'action': 'cancel'};
          }
          return showAociApproval(context, params);
        },
      );
      // 运行托管在服务层：页面只订阅快照，关闭标签页不会中断生成。
      _attachTurnRunner(runner);
      final AssistantTurnOutcome outcome = await runner.done;
      if (!mounted || !identical(_turnRunner, runner)) {
        return;
      }
      _detachTurnRunner();
      if (outcome.runError != null) {
        throw AssistantChatException(outcome.runError!);
      }
      final Map<String, String> toolResults = <String, String>{
        ..._toolResults,
        ...outcome.toolResults,
      };
      setState(() {
        _messages = <AssistantMessage>[
          ..._messages.take(_messages.length - 1),
          placeholder.copyWith(
            content: outcome.content,
            reasoning: outcome.reasoning,
            toolCalls: outcome.toolCalls,
          ),
        ];
        _toolResults = toolResults;
        if (outcome.toolImages.isNotEmpty) {
          _toolImages = {..._toolImages, ...outcome.toolImages};
        }
        _stream.value = const AssistantStreamSnapshot();
      });
      // 会话存储里按每次模型响应分别保存了正文与工具调用；重新载入后
      // 消息区按真实发生顺序展示，而不是把整轮压缩成正文+工具两段。
      final bool persisted = await _reloadAfterTurn(
        spaceId,
        conversationId,
        now,
      );
      if (outcome.stoppedEarly) {
        // 轮次上限与重复调用保护只是截断本轮：正文与历史保持原样，
        // 结束原因作为系统提示落库，重启后仍能看到。
        final String notice = outcome.stopReason.isEmpty
            ? _turnLimitTruncatedNotice
            : _earlyStopNotice(outcome.stopReason, kind: outcome.stopKind);
        final bool recorded = await _persistErrorNotice(
          spaceId,
          conversationId,
          notice,
          now,
          truncated: true,
        );
        if (!recorded && mounted) {
          setState(() => _error = notice);
        }
        await NotificationService.instance.show(
          title: 'AI 任务已截断',
          body: notice,
          enabled:
              ref.read(appSettingsProvider).value?.notificationsEnabled ?? true,
        );
        final bool persistedNotice = await _reloadAfterTurn(
          spaceId,
          conversationId,
          now,
        );
        if (!persisted && !persistedNotice) {
          _showEmptyReplyPlaceholder();
        }
        return;
      }
      await NotificationService.instance.show(
        title: 'AI 任务完成',
        body: outcome.content.isEmpty
            ? '助手已完成本轮回复。'
            : '助手已回复 ${outcome.content.length} 字符。',
        enabled:
            ref.read(appSettingsProvider).value?.notificationsEnabled ?? true,
      );
    } catch (error) {
      final bool truncated = isAssistantTurnLimitStop(error);
      final String notice = truncated ? _turnLimitTruncatedNotice : '$error';
      // 失败原因作为系统提示落库：重启应用后仍在，不再只剩一条用户消息。
      final bool recorded = await _persistErrorNotice(
        spaceId,
        conversationId,
        notice,
        now,
        truncated: truncated,
      );
      if (mounted) {
        setState(() {
          // 写库成功后由时间线提示承担，避免同一条错误两处重复显示。
          _error = recorded ? null : notice;
          _stream.value = const AssistantStreamSnapshot();
        });
      }
      // 收尾异常不是清空本轮的许可：先把会话库里已经落库的助手消息、
      // 思考、工具调用与错误提示载回消息区，再决定是否补空回复占位。
      final bool persisted = await _reloadAfterTurn(
        spaceId,
        conversationId,
        now,
      );
      if (!persisted) {
        _showEmptyReplyPlaceholder();
      }
    } finally {
      _detachTurnRunner();
      // 本轮结束仍未回答的提问按空回答结束，避免回调悬挂。
      _abandonQuestion();
      final bool shouldRefresh;
      if (mounted) {
        setState(() {
          _sending = false;
          _reportSending();
          _cancellation = null;
          _status = '';
        });
        _scrollToEnd();
        shouldRefresh = _teamRefreshDirty;
        _teamRefreshDirty = false;
      } else {
        shouldRefresh = false;
      }
      // 后台团队回复恰好落在本轮流式期间：结束后补一次刷新。
      if (shouldRefresh &&
          mounted &&
          _spaceId != null &&
          _conversationId != null) {
        unawaited(_reloadConversationMessages(_spaceId!, _conversationId!));
      }
    }
  }

  /// 请求停止当前生成或正在进行的压缩。
  void _stop() {
    // 压缩不是一轮模型生成：先中止它，worker 会丢弃本次压缩。
    final AssistantRunCancellation? compaction = _compactionCancellation;
    if (compaction != null) {
      compaction.cancel();
      if (mounted) setState(() => _status = '正在停止压缩…');
      return;
    }
    // 停止生成时结束仍在等待的提问，避免回调悬挂。
    _finishQuestion(const <AssistantQuestionAnswer>[]);
    _turnRunner?.stop();
    _cancellation?.cancel();
    if (mounted) {
      setState(() => _status = '正在停止…');
    }
  }

  /// 会话里最后一次用户输入；没有用户消息时返回空串。
  static String _lastUserRequestOf(List<AssistantMessage> messages) {
    for (int i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role == AssistantRole.user) {
        return messages[i].content;
      }
    }
    return '';
  }

  /// 重试：彻底删掉失败回合的残留（不完整回复 + 提示条），再用同一用户请求
  /// 重新生成，不新增用户消息。界面与数据库都不保留残留。
  Future<void> _retryLastReply() async {
    if (_sending) return;
    final String? spaceId = _spaceId;
    final String? model = _config?.model;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null || model == null) return;
    final AssistantService service = ref.read(assistantServiceProvider);
    // 数据库层面删除本轮残留，避免旧回复/错误条在重载后重新出现。
    await service.deleteTurnResiduals(spaceId, conversationId);
    final List<AssistantMessage> reloaded = await service.messages(
      spaceId,
      conversationId,
    );
    final String request = _lastUserRequestOf(reloaded);
    if (request.isEmpty) return;
    if (!mounted) return;
    setState(() {
      final projection = _projectConversationMessages(reloaded);
      _messages = projection.messages;
      _toolResults = projection.toolResults;
      _toolImages = projection.toolImages;
      _error = null;
    });
    await _send(explicitText: request, retryFromHistory: true);
  }

  /// 命令类工具的逐次授权；由服务在执行前回调。
  Future<bool> _confirmCommand(AssistantToolCall call) async {
    if (!mounted) {
      return false;
    }
    final bool? approved = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('允许执行该工具？'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('工具：${call.name}'),
              const SizedBox(height: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: NotemarkScrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(right: AppScrollbar.gap),
                    child: AppSelectableText(
                      call.argumentsJson.isEmpty ? '（无参数）' : call.argumentsJson,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('允许'),
          ),
        ],
      ),
    );
    return approved ?? false;
  }

  /// 模型提问：在 composer 位置嵌入底部问答面板，返回本批问题的回答。
  ///
  /// 模型可能在一轮里并行发起多个 `ask_user_question`：后到的问题追加到同一个面板，
  /// 已填内容按问题序号保留，一次提交把每个调用各自的答案分别返回。
  /// 跳过/关闭、停止生成、切换会话与页面销毁都以空结果结束当前等待，
  /// 避免回调一直悬挂。
  Future<List<AssistantQuestionAnswer>> _askUser(
    List<AssistantQuestionPrompt> questions,
  ) {
    if (questions.isEmpty) {
      return Future<List<AssistantQuestionAnswer>>.value(
        const <AssistantQuestionAnswer>[],
      );
    }
    if (!mounted) {
      return Future<List<AssistantQuestionAnswer>>.value(
        <AssistantQuestionAnswer>[
          for (int index = 0; index < questions.length; index++)
            AssistantQuestionAnswer.empty,
        ],
      );
    }
    final _QuestionBatch batch = _pendingQuestion ??= _QuestionBatch(
      <AssistantQuestionPrompt>[],
    );
    final _QuestionGroup group = _QuestionGroup(
      start: batch.questions.length,
      count: questions.length,
    );
    batch.questions.addAll(questions);
    batch.groups.add(group);
    setState(() => _pendingQuestion = batch);
    return group.completer.future;
  }

  /// 用整批回答结束当前面板；没有待回答提问时忽略。
  void _finishQuestion(List<AssistantQuestionAnswer> answers) {
    final _QuestionBatch? batch = _pendingQuestion;
    if (batch == null) return;
    _pendingQuestion = null;
    if (mounted) setState(() {});
    _recordQuestionAnswer(batch, answers);
    _completeQuestionBatch(batch, answers);
  }

  /// 按各自的切片完成每一组等待中的提问。
  void _completeQuestionBatch(
    _QuestionBatch batch,
    List<AssistantQuestionAnswer> answers,
  ) {
    for (final _QuestionGroup group in batch.groups) {
      if (group.completer.isCompleted) continue;
      group.completer.complete(<AssistantQuestionAnswer>[
        for (
          int index = group.start;
          index < group.start + group.count;
          index++
        )
          index < answers.length
              ? answers[index]
              : AssistantQuestionAnswer.empty,
      ]);
    }
  }

  /// 静默结束当前提问（不触发重建），用于销毁或会话切换等场景。
  void _abandonQuestion() {
    final _QuestionBatch? batch = _pendingQuestion;
    _pendingQuestion = null;
    if (batch == null) return;
    _completeQuestionBatch(batch, const <AssistantQuestionAnswer>[]);
  }

  /// 提问留痕：提问与回答一起写成一条用户消息，进入会话历史。
  void _recordQuestionAnswer(
    _QuestionBatch batch,
    List<AssistantQuestionAnswer> answers,
  ) {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    final String content = _questionAnswerText(batch.questions, answers);
    if (content.isEmpty) return;
    final int nowMs = ref.read(appDependenciesProvider).clock.nowMs();
    final List<AssistantAttachmentReference> attachments =
        <AssistantAttachmentReference>[
          for (final AssistantQuestionAnswer answer in answers)
            ...answer.attachments,
        ];
    final AssistantService service = ref.read(assistantServiceProvider);
    final AssistantMessage trail = AssistantMessage(
      role: AssistantRole.user,
      content: content,
      isQuestionAnswer: true,
      attachments: attachments,
      createdMs: nowMs,
    );
    // 回答发生在当前轮之内：插进流式时间线的当前时刻，位置就是提问发生的地方。
    // 本轮结束后它已经在会话历史里，重读时自然回到同一位置，不会重复。
    final AssistantTurnRunner? runner = _turnRunner;
    if (_sending && runner != null) {
      runner.recordInsertedMessage(trail);
      _scrollToEnd();
    } else {
      final List<AssistantMessage> next = List<AssistantMessage>.of(_messages);
      // 空闲时排在流式占位之前，占位仍显示流式气泡。
      final int insertAt =
          next.isNotEmpty &&
              next.last.role == AssistantRole.assistant &&
              next.last.content.isEmpty
          ? next.length - 1
          : next.length;
      next.insert(insertAt, trail);
      if (mounted) setState(() => _messages = next);
    }
    unawaited(
      service.appendQuestionAnswer(
        spaceId: spaceId,
        conversationId: conversationId,
        content: content,
        attachments: attachments,
        nowMs: nowMs,
      ),
    );
  }

  /// 拼出留痕文本：每问一行问题与回答，未作答的记为跳过。
  String _questionAnswerText(
    List<AssistantQuestionPrompt> questions,
    List<AssistantQuestionAnswer> answers,
  ) {
    if (questions.isEmpty) return '';
    final StringBuffer buffer = StringBuffer(
      questions.length > 1 ? '回答模型提问（${questions.length} 问）' : '回答模型提问',
    );
    for (int index = 0; index < questions.length; index++) {
      final AssistantQuestionPrompt prompt = questions[index];
      final AssistantQuestionAnswer answer = index < answers.length
          ? answers[index]
          : AssistantQuestionAnswer.empty;
      final String label = prompt.cleanHeader.isEmpty
          ? '问题 ${index + 1}'
          : prompt.cleanHeader;
      final String reply = answer.text.trim().isEmpty
          ? (answer.attachments.isEmpty ? '（跳过）' : '（仅图片）')
          : answer.text.trim();
      buffer
        ..write('\n\n')
        ..write(questions.length > 1 ? '${index + 1}. ' : '')
        ..write(label)
        ..write('：')
        ..write(prompt.question.trim())
        ..write('\n回答：')
        ..write(reply);
    }
    return buffer.toString();
  }

  /// 把提问面板粘贴的图片导入附件库，供面板预览并随回答提交。
  Future<QuestionPastedImage?> _importQuestionImage(Uint8List bytes) async {
    final String? spaceId = _spaceId;
    if (spaceId == null) return null;
    final AssistantService service = ref.read(assistantServiceProvider);
    final Directory temp = await Directory.systemTemp.createTemp(
      'notemark-question-',
    );
    final File file = File('${temp.path}/pasted.png');
    try {
      await file.writeAsBytes(bytes, flush: true);
      final AssistantAttachmentReference reference = await service
          .importAttachment(spaceId, file.path);
      return QuestionPastedImage(reference: reference, bytes: bytes);
    } on Object {
      return null;
    } finally {
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响已导入的附件。
      }
    }
  }

  /// 底部问答面板：与 composer 同位置、同宽度，不遮挡上方聊天滚动。
  Widget _buildQuestionPanel(ThemeData theme) {
    final _QuestionBatch batch = _pendingQuestion!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        AppSpacing.md,
      ),
      child: AssistantQuestionPanel(
        // 同一个面板持有整批问题：后到的提问追加在末尾，已填内容按序号保留。
        key: ObjectKey(batch),
        questions: List<AssistantQuestionPrompt>.unmodifiable(batch.questions),
        importImage: _importQuestionImage,
        onSubmit: _finishQuestion,
        onSkip: () => _finishQuestion(const <AssistantQuestionAnswer>[]),
        onClose: () => _finishQuestion(const <AssistantQuestionAnswer>[]),
      ),
    );
  }

  /// 首条用户消息发出后按输入自动改名：只对仍叫占位标题的会话生效。
  ///
  /// 写库失败静默（不影响发送，也不弹错误）；改名成功后刷新会话导航数据源
  /// （工作台标签标题与左侧会话面板都读它），并同步本地会话列表让页面标题栏
  /// 立即更新。
  Future<void> _renameFromFirstMessage(
    String spaceId,
    String conversationId,
    String text,
    List<AssistantAttachmentReference> attachments,
  ) async {
    String? title;
    try {
      title = await ref
          .read(assistantServiceProvider)
          .autoTitleFromFirstMessage(
            spaceId,
            conversationId,
            text: text,
            attachments: attachments,
            nowMs: ref.read(appDependenciesProvider).clock.nowMs(),
          );
    } catch (error) {
      debugPrint('会话自动改名失败（已忽略）：$error');
      return;
    }
    if (title == null || !mounted) return;
    final String renamed = title;
    setState(() {
      _conversations = _conversations
          .map(
            (AssistantConversation item) => item.id == conversationId
                ? item.copyWith(title: renamed)
                : item,
          )
          .toList();
    });
    ref.invalidate(assistantNavigationConversationsProvider);
  }

  String _modeLabel(AssistantPermissionMode mode) => switch (mode) {
    AssistantPermissionMode.readonly => '只读',
    AssistantPermissionMode.defaultMode => '默认（逐次确认）',
    AssistantPermissionMode.acceptEdits => '编辑',
    AssistantPermissionMode.bypassPermissions => '跳过确认',
    AssistantPermissionMode.fullAccess => '全部权限',
  };

  /// 手动压缩当前会话上下文；摘要与压缩条目由 Pi 会话文件持有。
  ///
  /// 压缩会占用「忙」状态并可被停止；成功后从会话里重新载入消息，
  /// 让服务写入的压缩回执出现在消息流里，同时把侧栏上下文换成压缩后的占用。
  Future<void> _compact({String instructions = ''}) async {
    final String? spaceId = _spaceId;
    final AiProviderConfig? config = _config;
    final String? conversationId = _conversationId;
    if (conversationId == null) {
      setState(() => _error = '当前没有可压缩的会话。');
      return;
    }
    if (_config == null) {
      setState(() => _error = '请先配置模型后再压缩上下文。');
      return;
    }
    if (_compactionCancellation != null) {
      return;
    }
    if (_sending) {
      setState(() => _error = '正在生成回复，结束或停止当前轮次后再压缩上下文。');
      return;
    }
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    setState(() {
      _compactionCancellation = cancellation;
      _sending = true;
      _reportSending();
      _error = null;
      _status = '正在压缩上下文…';
      _input.clear();
    });
    try {
      final AssistantPiCompaction result = await ref
          .read(assistantServiceProvider)
          .compactConversation(
            spaceId: spaceId!,
            conversationId: conversationId,
            config: config!,
            instructions: instructions,
            cancellation: cancellation,
          );
      if (!mounted) {
        return;
      }
      if (result.cancelled) {
        // 终态提示用浮窗，几秒后自动消失，不常驻在输入区上方。
        setState(() => _status = '');
        if (mounted) {
          NotemarkToast.show(context, '已取消压缩，上下文保持原样。');
        }
        return;
      }
      if (!result.compacted) {
        setState(() => _status = '');
        if (mounted) {
          NotemarkToast.show(
            context,
            result.error ?? '压缩未完成。',
            tone: NotemarkTone.danger,
          );
        }
        return;
      }
      final List<AssistantMessage> messages = await ref
          .read(assistantServiceProvider)
          .messages(spaceId, conversationId);
      if (!mounted) {
        return;
      }
      final ({
        List<AssistantMessage> messages,
        Map<String, String> toolResults,
        Map<String, List<AssistantImage>> toolImages,
      })
      projection = _projectConversationMessages(messages);
      setState(() {
        _messages = projection.messages;
        _toolResults = projection.toolResults;
        _toolImages = projection.toolImages;
        // 压缩是唯一不产生新回复的上下文变化：侧栏用 Pi 报的额度立即刷新；
        // Pi 未给出估算时保留原值，不把占用写成 0。
        _contextTokensOverride = result.tokensAfter > 0
            ? result.tokensAfter
            : null;
        // 成功提示同样用浮窗，压缩回执本身已作为一条消息进入时间线。
        _status = '';
      });
      _scrollToEnd();
      if (mounted) {
        NotemarkToast.show(
          context,
          result.summaryLabel ?? '上下文已压缩',
          tone: NotemarkTone.success,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = '');
        NotemarkToast.show(
          context,
          describeCompactionError('$error'),
          tone: NotemarkTone.danger,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _compactionCancellation = null;
        });
        _reportSending();
      }
    }
  }

  /// 打开某个团队成员的运行详情；lead 是主 agent，没有独立运行记录。
  ///
  /// 团队成员的 runId 就是 member.id，与普通子代理共用只读详情视图与注册表。
  void _openMemberDetail(AssistantTeamMember member) {
    if (member.role == AssistantTeamRole.lead) return;
    final AssistantService service = ref.read(assistantServiceProvider);
    final String? spaceId = _spaceId;
    if (spaceId == null || spaceId.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先选择数据空间。')));
      return;
    }
    if (!service.subAgentRegistry.contains(member.id)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('该成员暂无可查看的运行记录')));
      return;
    }
    unawaited(
      showNotemarkDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => AssistantAgentRunsPanel(
          service: service,
          spaceId: spaceId,
          conversationId: _conversationId ?? '',
          initialRunId: member.id,
          workspaceDirectory: _markdownWorkspace,
          attachmentsDirectory: _markdownAttachments,
        ),
      ),
    );
  }

  /// 团队协作面板的唯一固定入口挂在右侧活动栏，窄窗时由工具栏侧栏开关进入。
  Future<void> _openTeamPanel() async {
    final String? spaceId = _spaceId;
    if (spaceId == null) {
      setState(() => _error = '请先选择数据空间。');
      return;
    }
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) => AssistantTeamPanel(
        port: AssistantTeamServiceAdapter(ref.read(assistantServiceProvider)),
        spaceId: spaceId,
        conversationId: _conversationId ?? '',
        projectId: widget.projectId,
        spaceName: ref.read(activeSpaceProvider)?.name,
        config: _config,
        onOpenMemberDetail: _openMemberDetail,
      ),
    );
  }

  Future<void> _openSubAgent() async {
    final AiProviderConfig? config = _config;
    final String? spaceId = _spaceId;
    if (config == null || spaceId == null) {
      setState(() => _error = '请先配置模型并选择数据空间。');
      return;
    }
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) => AssistantSubAgentDialog(
        service: ref.read(assistantServiceProvider),
        config: config,
        spaceId: spaceId,
        conversationId: _conversationId ?? '',
        projectId: widget.projectId,
        workspaceDirectory: _markdownWorkspace,
        attachmentsDirectory: _markdownAttachments,
      ),
    );
  }

  /// 打开本会话的 Agent 运行详情；[runId] 指定初始选中项，为空时打开全部列表。
  ///
  /// 查看详情是纯只读行为，不要求先配置模型；只要已选数据空间即可。
  void _openAgentRunDetail({String? runId}) {
    final String? spaceId = _spaceId;
    if (spaceId == null || spaceId.isEmpty) {
      setState(() => _error = '请先选择数据空间。');
      return;
    }
    unawaited(
      showNotemarkDialog<void>(
        context: context,
        builder: (BuildContext context) => AssistantAgentRunsPanel(
          service: ref.read(assistantServiceProvider),
          spaceId: spaceId,
          conversationId: _conversationId ?? '',
          initialRunId: runId,
          workspaceDirectory: _markdownWorkspace,
          attachmentsDirectory: _markdownAttachments,
        ),
      ),
    );
  }

  Future<void> _handleDrop(NotemarkDropDetails details) async {
    final String? spaceId = _spaceId;
    if (spaceId == null) {
      setState(() => _error = '请先选择数据空间。');
      return;
    }
    final AssistantService service = ref.read(assistantServiceProvider);
    for (final file in details.files) {
      try {
        final AssistantAttachmentReference reference = await service
            .importAttachment(spaceId, file.path);
        if (!mounted) {
          return;
        }
        setState(() {
          _attachments = <AssistantAttachmentReference>[
            ..._attachments,
            reference,
          ];
          _dragging = false;
        });
      } catch (error) {
        if (mounted) {
          setState(() => _error = '$error');
        }
      }
    }
  }

  Future<void> _pickAttachments() async {
    final String? spaceId = _spaceId;
    if (spaceId == null) {
      setState(() => _error = '请先选择数据空间。');
      return;
    }
    final XFile? file = await openFile();
    if (file == null) {
      return;
    }
    try {
      final AssistantAttachmentReference reference = await ref
          .read(assistantServiceProvider)
          .importAttachment(spaceId, file.path);
      if (!mounted) {
        return;
      }
      setState(() {
        _attachments = <AssistantAttachmentReference>[
          ..._attachments,
          reference,
        ];
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = '$error');
      }
    }
  }

  /// 粘贴：剪贴板里有图片或本地文件就导入为附件，否则退回纯文本插入。
  ///
  /// 图片先落到临时文件再交给附件导入，复用与拖放、文件选择一致的登记路径；
  /// 纯文本由本方法插入，保证接管 Ctrl+V 后文本仍落入当前光标位置。
  Future<void> _pasteIntoComposer() async {
    if (_pastingClipboard) return;
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    bool stillCurrent() =>
        mounted && _spaceId == spaceId && _conversationId == conversationId;
    _pastingClipboard = true;
    Directory? pastedTemp;
    try {
      final RichClipboardReader reader = RichClipboardReader(
        importImage: (Uint8List bytes) async {
          final Directory temp = await Directory.systemTemp.createTemp(
            'notemark-paste-',
          );
          pastedTemp = temp;
          final File file = File('${temp.path}/pasted.png');
          await file.writeAsBytes(bytes, flush: true);
          return file.path;
        },
      );
      final RichClipboardData? data = await reader.read();
      if (!stillCurrent()) return;
      final List<String> paths = <String>[
        ...?data?.filePaths,
        if (data?.imageSource case final String imagePath) imagePath,
      ];
      if (paths.isNotEmpty && spaceId != null) {
        final AssistantService service = ref.read(assistantServiceProvider);
        final List<AssistantAttachmentReference> imported =
            <AssistantAttachmentReference>[];
        String? importError;
        for (final String path in paths) {
          try {
            imported.add(await service.importAttachment(spaceId, path));
          } on Object catch (error) {
            importError = '$error';
          }
          if (!stillCurrent()) return;
        }
        setState(() {
          _attachments = <AssistantAttachmentReference>[
            ..._attachments,
            ...imported,
          ];
          _error = importError;
        });
        return;
      }
      final String? text =
          data?.text ??
          (paths.isEmpty
              ? (await Clipboard.getData(Clipboard.kTextPlain))?.text
              : null);
      if (!stillCurrent()) return;
      if (text != null && text.isNotEmpty) {
        _insertComposerText(text);
        return;
      }
      final String notice = paths.isNotEmpty
          ? '请先选择数据空间。'
          : _clipboardPasteNotice;
      if (isClipboardPasteNotice(notice)) {
        // 粘贴空结果只是一瞬的操作反馈，浮窗呈现，不在输入区上方占位。
        if (mounted) {
          NotemarkToast.show(
            context,
            notice,
            tone: NotemarkTone.danger,
          );
        }
      } else {
        setState(() => _error = notice);
      }
    } on Object catch (error) {
      if (stillCurrent()) setState(() => _error = '$error');
    } finally {
      _pastingClipboard = false;
      final Directory? temp = pastedTemp;
      if (temp != null) {
        try {
          await temp.delete(recursive: true);
        } on FileSystemException {
          // 临时目录清理失败不影响已导入的附件。
        }
      }
    }
  }

  /// 把文本插入到输入框当前光标位置。
  void _insertComposerText(String text) {
    final TextSelection selection = _input.selection;
    final String current = _input.text;
    final int start = selection.isValid ? selection.start : current.length;
    final int end = selection.isValid ? selection.end : current.length;
    final String next = current.replaceRange(start, end, text);
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  Future<void> _openGoalPanel() async {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    final bool? resume = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AssistantGoalPanel(
        service: ref.read(assistantServiceProvider),
        spaceId: spaceId,
        conversationId: conversationId,
        running: _sending,
      ),
    );
    if (resume == true && mounted && !_sending) {
      await _send(explicitText: '继续当前目标，先读取目标状态与执行计划，再推进尚未完成的步骤。');
    }
  }

  Future<void> _openWireHistory() async {
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    if (spaceId == null || conversationId == null) return;
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) => AssistantWireHistoryDialog(
        service: ref.read(assistantServiceProvider),
        spaceId: spaceId,
        conversationId: conversationId,
      ),
    );
  }

  Future<void> _openPreferences() async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AiProviderConfig? updated =
        await showNotemarkDialog<AiProviderConfig>(
          context: context,
          builder: (BuildContext context) =>
              AssistantPreferencesDialog(config: config),
        );
    if (updated != null) {
      await ref
          .read(assistantServiceProvider)
          .saveConfigForConversation(_spaceId ?? '', _conversationId, updated);
      if (mounted) setState(() => _config = updated);
    }
  }

  /// 关闭输入区的模型弹层。
  void _closeModelMenu() => _modelMenu.close();

  Future<void> _loadModelProfiles({bool reportError = false}) async {
    if (_loadingModelProfiles) return;
    final int generation = _modelSelectionGeneration;
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    setState(() => _loadingModelProfiles = true);
    try {
      final AssistantService service = ref.read(assistantServiceProvider);
      final List<AiProviderProfile> profiles = await service
          .loadProviderProfiles();
      // 会话级模型记忆：active 取当前会话选定的供应商，会话未选时才跟随全局
      // 当前使用；否则打开弹层就会把会话的选择刷回全局那个，表现为“切不动”。
      String activeId =
          service.cachedActiveProviderId ?? await service.activeProviderId();
      if (spaceId != null && conversationId != null) {
        final AssistantConversation? conversation = await service
            .findConversation(spaceId, conversationId);
        final String profileId = conversation?.providerProfileId.trim() ?? '';
        if (profileId.isNotEmpty) activeId = profileId;
      }
      if (!mounted) return;
      setState(() {
        _modelProfiles = profiles;
        // 会话已切换或期间用户刚主动切换过供应商：这次读取已过期，不回写 active。
        if (spaceId == _spaceId &&
            conversationId == _conversationId &&
            generation == _modelSelectionGeneration) {
          _modelActiveProfileId = activeId;
        }
        _loadingModelProfiles = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _loadingModelProfiles = false);
      if (reportError) {
        NotemarkToast.show(
          context,
          '读取模型列表失败：$error',
          tone: NotemarkTone.danger,
        );
      }
    }
  }

  /// 在输入区切换当前供应商：只改本会话的选择，不切换全局当前使用。
  ///
  /// 模型与推理档位随会话保存，因此在另一个会话切换供应商不会影响本会话。
  Future<void> _selectModelProfile(String id) async {
    final AssistantService service = ref.read(assistantServiceProvider);
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    try {
      // 用户主动切换：让正在进行的 _loadModelProfiles 完成时不要覆盖这次选择。
      _modelSelectionGeneration++;
      if (spaceId == null || conversationId == null) {
        await service.setActiveProvider(id);
        final AiProviderConfig config = await service.loadConfig();
        if (!mounted) return;
        setState(() {
          _config = config;
          _modelActiveProfileId = id;
        });
        _closeModelMenu();
        return;
      }
      await service.setConversationModelSelection(
        spaceId,
        conversationId,
        providerProfileId: id,
      );
      final AiProviderConfig config = await service.configForConversation(
        spaceId,
        conversationId,
      );
      final List<AiProviderProfile>? profiles = service.cachedProviderProfiles;
      if (!mounted) return;
      setState(() {
        _config = config;
        _modelActiveProfileId = id;
        if (profiles != null) _modelProfiles = profiles;
      });
      _closeModelMenu();
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '切换模型失败：$error', tone: NotemarkTone.danger);
    }
  }

  /// 输入区选择思考档位：写入本会话记录并刷新胶囊文案。
  Future<void> _selectReasoningLevel(String level) async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AssistantService service = ref.read(assistantServiceProvider);
    final String? spaceId = _spaceId;
    final String? conversationId = _conversationId;
    final AiProviderConfig next = config.copyWith(reasoningEffort: level);
    setState(() => _config = next);
    try {
      if (spaceId == null || conversationId == null) {
        await service.saveConfig(next);
      } else {
        await service.setConversationModelSelection(
          spaceId,
          conversationId,
          reasoningEffort: level,
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _config = config);
      NotemarkToast.show(context, '保存思考档位失败：$error', tone: NotemarkTone.danger);
    }
  }

  /// 从模型弹层打开完整模型设置；保存后同步配置与系统提示词。
  Future<void> _openModelSettingsFromMenu() async {
    _closeModelMenu();
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final ({AiProviderConfig config, String instructions})? result =
        await showNotemarkDialog<
          ({AiProviderConfig config, String instructions})
        >(
          context: context,
          builder: (BuildContext context) => AssistantProviderSettingsDialog(
            config: config,
            instructions: _instructions,
            service: ref.read(assistantServiceProvider),
          ),
        );
    if (result == null || !mounted) return;
    final AssistantService service = ref.read(assistantServiceProvider);
    try {
      await ref
          .read(assistantServiceProvider)
          .saveConfigForConversation(
            _spaceId ?? '',
            _conversationId,
            result.config,
          );
      await service.saveInstructions(result.instructions);
      if (!mounted) return;
      setState(() {
        _config = result.config;
        _instructions = result.instructions;
      });
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '保存模型设置失败：$error', tone: NotemarkTone.danger);
    }
  }

  /// 打开应用权限面板：工作区权限三档与应用数据权限八项都在这里调整。
  ///
  /// 每次改动由面板直接落盘；这里只同步本地配置，让 chip 文案立即更新。
  /// 已撤销的授权立即收回，新增权限从下一轮生效。
  /// 尚未配置 AI 模型时面板照常打开，只显示配置说明。
  Future<void> _openPermissionPanel() async {
    final bool? openPreferences = await showNotemarkDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext context) => AssistantPermissionPanel(
        config: _config,
        onSave: (AiProviderConfig updated) => ref
            .read(assistantServiceProvider)
            .saveConfigForConversation(
              _spaceId ?? '',
              _conversationId,
              updated,
            ),
        onSaved: (AiProviderConfig updated) {
          if (mounted) setState(() => _config = updated);
        },
      ),
    );
    if (openPreferences == true && mounted) await _openPreferences();
  }

  Future<void> _openMemorySettings() async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AssistantService service = ref.read(assistantServiceProvider);
    final AiProviderConfig? updated =
        await showNotemarkDialog<AiProviderConfig>(
          context: context,
          builder: (BuildContext context) =>
              AssistantMemorySettingsDialog(config: config),
        );
    if (updated != null) {
      await service.saveConfigForConversation(
        _spaceId ?? '',
        _conversationId,
        updated,
      );
      if (mounted) setState(() => _config = updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 后台/排队轮次进入运行态时自动接管：与普通发送走同一条 runner 管线。
    _maybeScheduleAttach(ref.watch(assistantRunningConversationsProvider));
    ref.listen<AsyncValue<AssistantSettingsSnapshot>>(
      assistantSettingsProvider,
      (_, AsyncValue<AssistantSettingsSnapshot> next) {
        final AssistantSettingsSnapshot? settings = next.asData?.value;
        if (settings != null && mounted) {
          final String? spaceId = _spaceId;
          final String? conversationId = _conversationId;
          if (spaceId != null && conversationId != null) {
            // 会话已打开：按该会话选择的档案与档位重新解析，避免全局当前使用
            // 或其他会话的改动影响本会话；同时带上最新的全局偏好。
            setState(() => _instructions = settings.instructions);
            unawaited(_applyConversationModel(spaceId, conversationId));
          } else {
            setState(() {
              _config = settings.config;
              _instructions = settings.instructions;
            });
          }
        }
      },
    );
    final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
    ref.listen<SpaceDescriptor?>(activeSpaceProvider, (
      SpaceDescriptor? previous,
      SpaceDescriptor? next,
    ) {
      if (next != null && next.id != _spaceId) {
        _bootstrap();
      }
    });
    final ThemeData theme = Theme.of(context);
    if (_loading) {
      // 整体加载用与真实布局同形的骨架，避免整页 spinner 弹出后再重排。
      return _buildLoadingSkeleton(theme);
    }
    if (space == null) {
      return const Center(child: Text('尚未选择数据空间。'));
    }
    // 累计用量：本会话所有请求之和，仅作「累计消耗」展示。
    final int promptTokens = _messages.fold<int>(
      0,
      (int sum, AssistantMessage message) => sum + message.promptTokens,
    );
    final int completionTokens = _messages.fold<int>(
      0,
      (int sum, AssistantMessage message) => sum + message.completionTokens,
    );
    // 上下文占用：取最近一次请求的输入 token，而不是全程累加。供应商适配器把
    // 非缓存 input 放在 promptTokens，缓存读/写另存，总量与命中量由
    // [assistantContextUsage] 统一推导。
    _activityPromptTokens = promptTokens;
    _activityCompletionTokens = completionTokens;
    final ({int used, int cached}) contextUsage = assistantContextUsage(
      _messages,
    );
    // 压缩后、下一次模型请求之前，侧栏以 Pi 报告的新占用为准。
    _activityContextTokens = _contextTokensOverride ?? contextUsage.used;
    _activityCachedTokens = _contextTokensOverride != null
        ? 0
        : contextUsage.cached;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 浮层在窄窗下会盖掉过多正文，低于阈值时既不开浮层也不显示徽标，
        // 免得出现「点了没反应、放大后却已展开」的不一致。
        final bool canShowActivities = constraints.maxWidth >= 620;
        final bool showActivities = _showActivities && canShowActivities;
        // 会话索引用固定宽度列，窄窗下收起，避免正文被挤成一条。
        final bool showIndex =
            _showConversationList && constraints.maxWidth >= 620;
        return ColoredBox(
          color: theme.colorScheme.surfaceContainerLowest,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (showIndex) ...<Widget>[
                SizedBox(width: 228, child: _buildConversationIndex(theme)),
                VerticalDivider(
                  width: 1,
                  color: theme.colorScheme.outlineVariant,
                ),
              ],
              Expanded(
                child: Column(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        children: <Widget>[
                          Expanded(
                            child: Stack(
                              children: <Widget>[
                                Positioned.fill(child: _buildMessages()),
                                // 活动栏浮层：不占消息区宽度，收起时只留一枚贴边徽标。
                                // 右侧让出 [AppScrollbar.floatingInset]：消息滚动条的
                                // 拇指贴在最外缘，浮层只按通用留白摆会压在拇指上。
                                if (_config != null &&
                                    _spaceId != null &&
                                    showActivities)
                                  Positioned(
                                    top: AppSpacing.sm,
                                    right: AppScrollbar.floatingInset,
                                    // 拖拽感知的悬停区：拖动消息滚动条划过浮层不算
                                    // 离开，浮层不会被拖动带得闪关。
                                    child: NotemarkHoverRegion(
                                      onEnter: (_) =>
                                          _cancelCloseActivitiesSidebar(),
                                      onExit: (_) =>
                                          _scheduleCloseActivitiesSidebar(),
                                      child: TweenAnimationBuilder<double>(
                                        tween: Tween<double>(begin: 0, end: 1),
                                        duration: AppMotion.of(
                                          context,
                                          AppDuration.fast,
                                        ),
                                        curve: AppDuration.easeEnter,
                                        child: _buildActivitiesPanel(
                                          theme,
                                          space,
                                        ),
                                        builder:
                                            (
                                              BuildContext context,
                                              double value,
                                              Widget? child,
                                            ) => Opacity(
                                              opacity: value,
                                              child: Transform.translate(
                                                offset: Offset(
                                                  10 * (1 - value),
                                                  0,
                                                ),
                                                child: child,
                                              ),
                                            ),
                                      ),
                                    ),
                                  ),
                                if (_config != null &&
                                    _spaceId != null &&
                                    canShowActivities &&
                                    !showActivities)
                                  Positioned(
                                    top: AppSpacing.sm,
                                    right: AppScrollbar.floatingInset,
                                    child: _ActivitiesBadge(
                                      onPressed: () => _openActivitiesSidebar(),
                                      onHoverEnter: () =>
                                          _openActivitiesSidebar(
                                            armFallback: true,
                                          ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (_error != null &&
                              !isClipboardPasteNotice(_error))
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.xl,
                                vertical: AppSpacing.xs,
                              ),
                              child: Text(
                                _error!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            ),
                          if (_pendingQuestion == null)
                            _buildComposer(theme)
                          else
                            _buildQuestionPanel(theme),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 悬停或点击徽标：打开活动栏浮层。
  ///
  /// [armFallback] 只对「hover 徽标」为 true：浮层要下一帧才 mount，若指针在
  /// 这之前就已移走（hover 后快速划过的竞态），浮层的 MouseRegion 收不到
  /// onEnter，也就永远不会有 onExit 触发收起，浮层会一直停在屏幕上。因此
  /// hover 打开时先排一个兜底定时器覆盖这条路径；指针正常进入浮层后由
  /// onEnter 取消它，之后交给 onExit 收起。点击打开时鼠标稳定停在徽标上，
  /// 不走兜底，避免把有意打开的浮层误收起。
  void _openActivitiesSidebar({bool armFallback = false}) {
    if (!_showActivities) {
      setState(() => _showActivities = true);
      if (armFallback) {
        _scheduleCloseActivitiesSidebar(const Duration(milliseconds: 200));
      }
      return;
    }
    // 已展开：取消待定的收起（指针在徽标与浮层之间来回移动）。
    _cancelCloseActivitiesSidebar();
  }

  /// 指针离开浮层：延迟一小段时间再收起，避免在徽标与浮层之间移动时闪关。
  /// [delay] 只给打开时的兜底路径用更长的宽限；离开路径用默认短延迟。
  void _scheduleCloseActivitiesSidebar([Duration? delay]) {
    _activityCloseTimer?.cancel();
    _activityCloseTimer = Timer(delay ?? const Duration(milliseconds: 160), () {
      _activityCloseTimer = null;
      if (mounted && _showActivities) setState(() => _showActivities = false);
    });
  }

  /// 指针回到浮层：取消待定的收起。
  void _cancelCloseActivitiesSidebar() {
    _activityCloseTimer?.cancel();
    _activityCloseTimer = null;
  }

  /// 活动栏浮层：贴在内容右上缘，盖在消息区上方，不影响正文可用宽度。
  ///
  /// 高度随内容收缩，超出可用高度时内部滚动，因此短内容不会留下成片空白。
  Widget _buildActivitiesPanel(ThemeData theme, SpaceDescriptor space) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 520),
      child: Container(
        width: 292,
        decoration: BoxDecoration(
          color: context.surfaces.chrome,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: theme.colorScheme.outlineVariant),
          boxShadow: context.surfaces.popoverShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: AssistantActivitySidebar(
          config: _config!,
          spaceId: _spaceId!,
          conversationId: _conversationId ?? '',
          spaceName: space.name,
          service: ref.read(assistantServiceProvider),
          promptTokens: _activityPromptTokens,
          completionTokens: _activityCompletionTokens,
          contextTokens: _activityContextTokens,
          cachedTokens: _activityCachedTokens,
          onOpenGoals: () => unawaited(_openGoalPanel()),
          onOpenWire: () => unawaited(_openWireHistory()),
          onOpenSubAgent: () => unawaited(_openSubAgent()),
          onOpenTeam: () => unawaited(_openTeamPanel()),
          onOpenAgentDetail: (String runId) =>
              _openAgentRunDetail(runId: runId),
          onOpenMemberDetail: _openMemberDetail,
          onOpenMemory: () => unawaited(_openMemorySettings()),
          onClose: () {
            _cancelCloseActivitiesSidebar();
            setState(() => _showActivities = false);
          },
        ),
      ),
    );
  }

  Widget _buildConversationIndex(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      color: context.surfaces.chrome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            height: 40,
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              right: AppSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '会话索引',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                NotemarkPill(
                  label: _conversations.length.toString().padLeft(2, '0'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _conversations.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            '暂无会话',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          TextButton(
                            onPressed: () => unawaited(_createConversation()),
                            child: const Text('新建会话'),
                          ),
                        ],
                      ),
                    ),
                  )
                : NotemarkScrollbar(
                    child: ListView.builder(
                      // 会话索引是页面主列表：右侧留出滚动条间距。
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.xs,
                        0,
                        AppScrollbar.gap,
                        AppSpacing.sm,
                      ),
                      itemCount: _conversations.length,
                      itemBuilder: (BuildContext context, int index) {
                        final AssistantConversation conversation =
                            _conversations[index];
                        return _ConversationRow(
                          index: index + 1,
                          conversation: conversation,
                          selected: conversation.id == _conversationId,
                          onTap: () => _open(conversation),
                          onDelete: () => _delete(conversation),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildComposer(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    final AiProviderConfig? config = _config;
    final String modeLabel = config == null ? '只读' : _modeLabel(config.mode);
    // 应用数据权限被关闭的条目数：chip 上用次要文字提示，全部授权时不显示。
    final int closedPermissions = config?.dataPermissions.closedCount ?? 0;
    final String closedHint = closedPermissions > 0
        ? ' · $closedPermissions 项关闭'
        : '';
    final String status = _status.isNotEmpty ? _status : '';
    return NotemarkFileDropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: () => setState(() => _dragging = false),
      onDragDone: (details) => unawaited(_handleDrop(details)),
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.md,
          AppSpacing.xl,
          AppSpacing.md,
        ),
        decoration: _dragging
            ? BoxDecoration(color: scheme.primary.withValues(alpha: 0.08))
            : null,
        // 卡片宽度按内容区收敛并居中：窗口很宽时不再拉成一条通栏底栏。
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayout.assistantComposer,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (_pendingTurns.isNotEmpty || _pendingError.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: _PendingQueuePanel(
                      key: const ValueKey<String>('pending-queue-panel'),
                      items: _pendingTurns,
                      error: _pendingError,
                      onSend: _resumePendingQueue,
                      onCancel: _cancelPending,
                    ),
                  ),
                // 附件浮层的锚点放在工作清单卡片之前：浮层向上展开时底边贴卡片
                // 顶边，不会盖住卡片内容；斜杠浮层另贴输入框上沿，两者隔着卡片。
                _buildAttachmentOverlay(),
                if (_conversationId != null)
                  AssistantWorklistCard(
                    service: ref.read(assistantServiceProvider),
                    spaceId: _spaceId,
                    conversationId: _conversationId,
                    refreshKey: (_contentEpoch, _sending),
                    onOpen: _openGoalPanel,
                  ),
                _buildComposerCapsule(theme: theme, config: config),
                // 卡片下方一行极小的权限入口：保留原有功能，但不再挤占单行胶囊的正文宽度。
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: Center(
                    child: _buildPermissionChip(
                      theme: theme,
                      scheme: scheme,
                      modeLabel: modeLabel,
                      closedHint: closedHint,
                    ),
                  ),
                ),
                // 状态提示按行展开收起：出现时只显示状态，不顶开胶囊。
                NotemarkAnimatedExpand(
                  expanded: status.isNotEmpty || _config == null,
                  duration: AppDuration.fast,
                  child: Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs + 2),
                    child: Text(
                      status.isEmpty ? '未配置模型' : status,
                      key: const ValueKey<String>('assistant-composer-status'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 附件浮层：贴在输入框上方，读取浮层时不占 composer 的布局高度。
  ///
  /// 附件增删只翻动浮层显隐，不改变消息区与输入卡片的占位，避免选图、贴图的
  /// 瞬间主界面被顶开。浮层与输入框同宽，左缘对齐，向上展开。
  Widget _buildAttachmentOverlay() {
    // 浮层显隐跟随附件数量：有附件时显示，清空后收起。show/hide 不能在 build
    // 期间调用，排到帧末，与输入框的斜杠浮层用同一套做法。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bool shouldShow = _attachments.isNotEmpty;
      if (shouldShow == _attachmentOverlay.isShowing) return;
      if (shouldShow) {
        _attachmentOverlay.show();
      } else {
        _attachmentOverlay.hide();
      }
    });
    return OverlayPortal(
      key: _attachmentOverlayKey,
      controller: _attachmentOverlay,
      overlayChildBuilder: (BuildContext context) {
        if (_attachments.isEmpty) return const SizedBox.shrink();
        return CompositedTransformFollower(
          link: _attachmentLink,
          showWhenUnlinked: false,
          targetAnchor: Alignment.topLeft,
          followerAnchor: Alignment.bottomLeft,
          offset: const Offset(0, -AppSpacing.xs),
          child: Align(
            alignment: Alignment.bottomLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: AppLayout.assistantComposer),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.16),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: <Widget>[
                      for (final AssistantAttachmentReference attachment
                          in _attachments)
                        _AttachmentChip(
                          attachment: attachment,
                          onDeleted: () {
                            setState(() {
                              _attachments = _attachments
                                  .where(
                                    (AssistantAttachmentReference item) =>
                                        item.id != attachment.id,
                                  )
                                  .toList();
                            });
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: CompositedTransformTarget(
        link: _attachmentLink,
        child: const SizedBox(width: double.infinity, height: 0),
      ),
    );
  }

  /// 执行权限入口：卡片下方一行极小的文字标签，点击打开应用权限面板。
  ///
  /// 默认只有次要文字色、无底色也无图标，安静得像一行附注；悬停时才浮出
  /// 一层极淡底色并提亮文字。仅在「全部权限」档用警示色，因为它意味着
  /// 不再拦截任何写入。
  Widget _buildPermissionChip({
    required ThemeData theme,
    required ColorScheme scheme,
    required String modeLabel,
    required String closedHint,
  }) {
    final Color color = _modeColor(theme);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: Tooltip(
        message: '执行权限 · $modeLabel$closedHint',
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: InkWell(
            key: const ValueKey<String>('assistant-permission-chip'),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            // 显式悬停色优先于主题值，需自己过拖拽隔离，拖动划过的滚动条时
            // 不会把这行标签点亮。
            hoverColor: notemarkHoverColor(
              scheme.onSurface.withValues(alpha: 0.05),
            ),
            onTap: () => unawaited(_openPermissionPanel()),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xxs,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      modeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: color.withValues(alpha: 0.9),
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  if (closedHint.isNotEmpty)
                    Flexible(
                      child: Text(
                        closedHint,
                        key: const ValueKey<String>(
                          'assistant-permission-chip-closed',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 悬浮胶囊卡片：单行时「+」、输入、模型与发送同处一行；输入换行后正文占满
  /// 整条卡片宽度，工具栏（「+」与模型、发送）下沉到下一行。
  ///
  /// 模型弹层的入口与浮层在胶囊外层组合：入口在工具栏内，浮层挂在 Overlay 上
  /// 贴住入口向上展开，展开与收起都不改变胶囊的布局占位。
  Widget _buildComposerCapsule({
    required ThemeData theme,
    required AiProviderConfig? config,
  }) {
    // 胶囊里只显示模型与档位：供应商前缀（如「自定义/」）在窄宽度下会挤掉
    // 真正有信息量的模型名，供应商仍可在弹层里看到与切换。
    final String modelLabel = config == null
        ? '未配置模型'
        : (config.model.trim().isEmpty ? '未选择模型' : config.model);
    final String reasoningLabel = config == null
        ? ''
        : assistantReasoningLevelLabel(config.reasoningEffort);
    // 发送与中断共用一个按钮：生成中按输入框是否为空自然切换——有文字时是
    // 发送，无文字时是中断；空闲时恒为发送。
    final Widget send = ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (BuildContext context, TextEditingValue value, Widget? _) {
        // 「有输入」同时包含文字与已选附件：只贴图片不写字时仍是可发送状态，
        // 否则生成中会被误判为空输入而只显示中断按钮。
        final bool hasInput =
            value.text.trim().isNotEmpty || _attachments.isNotEmpty;
        if (_sending && !hasInput) {
          return AssistantComposerPrimaryButton(
            tooltip: '停止生成',
            icon: 'square',
            danger: true,
            onPressed: _stop,
          );
        }
        return AssistantComposerPrimaryButton(
          icon: 'arrow-up',
          filled: hasInput,
          tooltip: _sending
              ? (_sendWhileRunning == AssistantSendWhileRunning.steer
                    ? '发送 · 引导（本轮下一步生效）'
                    : '发送 · 排队（本轮结束后发送）')
              : '发送',
          onPressed: _sending ? _submitWhileRunning : _send,
        );
      },
    );
    return AssistantModelMenuAnchor(
      controller: _modelMenu,
      onOpen: () => unawaited(_loadModelProfiles()),
      menuBuilder: (BuildContext context) {
        final AiProviderConfig? current = _config;
        if (current == null) return const SizedBox.shrink();
        return AssistantModelMenu(
          config: current,
          profiles: _modelProfiles,
          activeProfileId: _modelActiveProfileId,
          loadingProfiles: _loadingModelProfiles,
          onProfileSelected: (String id) => unawaited(_selectModelProfile(id)),
          onReasoningLevelSelected: (String level) =>
              unawaited(_selectReasoningLevel(level)),
          onOpenSettings: () => unawaited(_openModelSettingsFromMenu()),
          onRefresh: () => unawaited(_loadModelProfiles(reportError: true)),
        );
      },
      child: AssistantComposerCapsule(
        controller: _input,
        hintText: _sending
            ? (_sendWhileRunning == AssistantSendWhileRunning.steer
                  ? '生成中：发送将插话（下一步生效），Ctrl+Enter 排队'
                  : '生成中：发送将排队，Ctrl+Enter 插话')
            : '随心输入，/ 唤起命令',
        onSubmit: _sending ? _submitWhileRunning : _send,
        onAlternateSubmit: _submitWhileRunningAlternate,
        onPickAttachments: _sending
            ? null
            : () => unawaited(_pickAttachments()),
        model: AssistantModelPill(
          controller: _modelMenu,
          modelLabel: modelLabel,
          reasoningLabel: reasoningLabel,
          enabled: config != null,
        ),
        modelLabel: modelLabel,
        reasoningLabel: reasoningLabel,
        send: send,
        slashController: _slash,
        onSlashQuery: () => unawaited(_loadSlashCommands()),
        onPasteClipboard: _pasteIntoComposer,
      ),
    );
  }

  /// 权限标签的颜色：全部权限用降饱和的警示色，其余走次要文字色。
  ///
  /// 这里不直接取满饱和度的危险红：这是一行安静的附注，不是错误提示，
  /// 满饱和色会在空旷的底部区域抢走视线。
  Color _modeColor(ThemeData theme) {
    final ColorScheme scheme = theme.colorScheme;
    if (_config?.mode != AssistantPermissionMode.fullAccess) {
      return scheme.onSurfaceVariant;
    }
    return Color.alphaBlend(
      AppToneColor.of(AppTone.red, theme.brightness).withValues(alpha: 0.62),
      scheme.onSurfaceVariant,
    );
  }

  /// 正文相对文件路径的解析根：当前会话工作目录；为空时只认绝对路径。
  String? get _markdownWorkspace {
    final String? conversationId = _conversationId;
    if (conversationId == null) return null;
    for (final AssistantConversation conversation in _conversations) {
      if (conversation.id != conversationId) continue;
      final String workspace = conversation.workspaceDirectory.trim();
      return workspace.isEmpty ? null : workspace;
    }
    return null;
  }

  /// 空间附件目录：正文相对路径的第二解析根。
  String? get _markdownAttachments {
    final String? spaceId = _spaceId;
    if (spaceId == null) return null;
    return ref.read(assistantServiceProvider).attachmentsDirectoryFor(spaceId);
  }

  Widget _buildSteerEntry(AssistantMessage message) =>
      AssistantSteerMessageTrail(message: message, spaceId: _spaceId);

  Widget _buildMessages() {
    // 正在载入即将显示的会话且尚无内容：显示骨架占位，
    // 不经过“暂无消息”空态，避免进入/切换会话时的一瞬间闪现。
    if (_messagesLoading && _messages.isEmpty) {
      return const _AssistantMessagesSkeleton();
    }
    // 条目装配、底部渐隐、贴底跟随与「回到最新」全部由 [AssistantTranscriptView]
    // 承担：子代理只读详情复用同一份实现，两处行为不会再分叉。
    return AssistantTranscriptView(
      scroll: _scrollState,
      messages: _messages,
      stream: _stream,
      toolResults: _toolResults,
      toolImages: _toolImages,
      sending: _sending,
      streamSignature: 'stream:$_streamEpoch',
      epoch: '${_conversationId ?? ''}:$_contentEpoch',
      onRetryLastReply: _retryLastReply,
      workspaceDirectory: _markdownWorkspace,
      attachmentsDirectory: _markdownAttachments,
      spaceId: _spaceId,
      scrollMemory: _scrollMemory,
      memoryKey: _conversationId == null
          ? null
          : AssistantConversationScrollMemory.keyOf(
              _spaceId ?? '',
              _conversationId!,
            ),
      steerBuilder: _buildSteerEntry,
      emptyState: const _AssistantEmptyState(),
      // 主页面底部是内联占位的工作清单卡片与胶囊输入区，正文不需要为
      // 悬浮覆盖留出 96px 的大片空白；收紧到一小段呼吸距离即可，
      // 渐隐带略高于内边距，保证正文仍是渐隐收尾而非硬切。
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        AppSpacing.xl,
      ),
      fadeExtent: 40,
    );
  }

  /// 整体加载骨架：与真实两栏布局同形（会话索引 + 消息区），
  /// 数据到达后直接填充内容，不再出现“整页 spinner → 重排”的跳变。
  Widget _buildLoadingSkeleton(ThemeData theme) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool showIndex = constraints.maxWidth >= 620;
        // 骨架使用静态占位（冻结骨架自身的呼吸动画）：避免加载期间的持续
        // 闪烁，也不让常驻动画影响其它帧调度。
        return TickerMode(
          enabled: false,
          child: ColoredBox(
            color: theme.colorScheme.surfaceContainerLowest,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (showIndex) ...<Widget>[
                  SizedBox(
                    width: 228,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(
                            AppSpacing.md,
                            AppSpacing.md,
                            AppSpacing.md,
                            AppSpacing.sm,
                          ),
                          child: NotemarkSkeleton(width: 96, height: 14),
                        ),
                        const Expanded(
                          child: SingleChildScrollView(
                            physics: NeverScrollableScrollPhysics(),
                            child: NotemarkSkeletonList(rows: 8),
                          ),
                        ),
                      ],
                    ),
                  ),
                  VerticalDivider(
                    width: 1,
                    color: theme.colorScheme.outlineVariant,
                  ),
                ],
                const Expanded(child: _AssistantMessagesSkeleton()),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 新会话空态：正文区域居中的大字标语。
class _AssistantEmptyState extends StatelessWidget {
  const _AssistantEmptyState();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: Text(
        '探索未至之境',
        textAlign: TextAlign.center,
        style: theme.textTheme.headlineLarge?.copyWith(
          fontWeight: FontWeight.w600,
          height: 1.3,
        ),
      ),
    );
  }
}

/// 已选附件：胶囊上方的一枚小胶囊，显示文件名并可一键移除。
///
/// 悬停时底色略微加深、移除按钮由暗转亮，让「可以去掉这一项」不必靠常驻的
/// 删除图标表达。
class _AttachmentChip extends StatefulWidget {
  const _AttachmentChip({required this.attachment, required this.onDeleted});

  final AssistantAttachmentReference attachment;
  final VoidCallback onDeleted;

  @override
  State<_AttachmentChip> createState() => _AttachmentChipState();
}

class _AttachmentChipState extends State<_AttachmentChip> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final double hover = _hovering ? 1 : 0;
    return NotemarkHoverRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppDuration.fast),
        curve: AppDuration.easeStandard,
        constraints: const BoxConstraints(maxWidth: 260),
        height: AppControlHeight.chip,
        padding: const EdgeInsets.only(
          left: AppSpacing.sm,
          right: AppSpacing.xxs,
        ),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: _hovering ? 0.09 : 0.05),
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            IconTheme(
              data: IconThemeData(size: 13, color: scheme.onSurfaceVariant),
              child: const LucideIcon('paperclip'),
            ),
            const SizedBox(width: AppSpacing.xs + 2),
            Flexible(
              child: Text(
                widget.attachment.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xxs),
            SizedBox.square(
              dimension: 20,
              child: NotemarkInteractive(
                onTap: widget.onDeleted,
                builder:
                    (BuildContext context, NotemarkInteractionState state) {
                      final double tint = math.max(hover, state.hover);
                      return Center(
                        child: LucideIcon(
                          'x',
                          size: 12,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.55 + 0.45 * tint,
                          ),
                        ),
                      );
                    },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 会话索引行：编号、标题、最近更新与删除。
class _ConversationRow extends StatelessWidget {
  const _ConversationRow({
    required this.index,
    required this.conversation,
    required this.selected,
    required this.onTap,
    required this.onDelete,
  });

  final int index;
  final AssistantConversation conversation;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return GestureDetector(
      onSecondaryTapDown: (TapDownDetails details) =>
          _showMenu(context, details.globalPosition),
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppDuration.fast),
        curve: AppDuration.easeStandard,
        margin: const EdgeInsets.symmetric(vertical: 1),
        decoration: AppSelectionStyle.rowDecoration(
          context,
          selected: selected,
          hovered: false,
          radius: AppRadius.sm,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            splashColor: Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xs,
                AppSpacing.xs + 2,
                AppSpacing.xs,
                AppSpacing.xs + 2,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  SizedBox(
                    width: 22,
                    child: Text(
                      index.toString().padLeft(2, '0'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant.withValues(alpha: 0.75),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs + 1),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          conversation.title.isEmpty
                              ? '新对话'
                              : conversation.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: selected ? scheme.primary : scheme.onSurface,
                          ),
                        ),
                        Text(
                          conversation.updatedMs > 0
                              ? formatTimestamp(conversation.updatedMs)
                              : '刚刚',
                          maxLines: 1,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (selected)
                    Tooltip(
                      message: '删除会话',
                      child: InkWell(
                        onTap: onDelete,
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: LucideIcon(
                            'x',
                            size: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showMenu(BuildContext context, Offset position) async {
    final RenderBox? overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) {
      return;
    }
    final String? selectedItem = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        overlay.size.width - position.dx,
        overlay.size.height - position.dy,
      ),
      items: const <PopupMenuEntry<String>>[
        PopupMenuItem<String>(value: 'delete', child: Text('删除会话')),
      ],
    );
    if (selectedItem == 'delete') {
      onDelete();
    }
  }
}

/// 活动栏收起后的贴边徽标：贴在内容右上缘，悬停或点击展开浮层。
///
/// 只在浮层收起时出现，是活动栏在窄窗下的唯一入口；展开后由浮层自身的
/// 关闭按钮或指针离开收起。
class _ActivitiesBadge extends StatefulWidget {
  const _ActivitiesBadge({required this.onPressed, this.onHoverEnter});

  final VoidCallback onPressed;

  /// 指针悬停徽标时触发：用于悬停即展开，点开仍可用。
  final VoidCallback? onHoverEnter;

  @override
  State<_ActivitiesBadge> createState() => _ActivitiesBadgeState();
}

class _ActivitiesBadgeState extends State<_ActivitiesBadge> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color background = _hovered
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerLowest;
    return Tooltip(
      message: '显示侧栏',
      child: NotemarkHoverRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          setState(() => _hovered = true);
          widget.onHoverEnter?.call();
        },
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: _hovered ? scheme.outline : scheme.outlineVariant,
            ),
            boxShadow: AppElevation.card,
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.md),
              onTap: widget.onPressed,
              child: IconTheme(
                data: IconThemeData(
                  size: 16,
                  color: _hovered ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
                child: const Center(child: LucideIcon('panel-right')),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 待发送区：引导与排队项的紧凑列表。
///
/// 引导投递后先停在这里（「已投递」），等 Pi 在步骤边界真正写进会话才离开并
/// 进入正文；这期间用户可以删除它。排队项在本轮结束后自动发出，「发送」显式
/// 推进队列。失败原因写在面板底部，项本身留在列表里，不会被静默丢弃。
class _PendingQueuePanel extends StatelessWidget {
  const _PendingQueuePanel({
    super.key,
    required this.items,
    required this.error,
    required this.onSend,
    required this.onCancel,
  });

  final List<AssistantPendingTurn> items;
  final String error;
  final VoidCallback onSend;
  final void Function(AssistantPendingTurn item) onCancel;

  /// 队列里是否有真正需要发送的用户轮次；引导直接交给当前轮，不需要发送。
  bool get _hasQueuedTurn => items.any(
    (AssistantPendingTurn item) => item.kind == AssistantPendingKind.queue,
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    return Container(
      decoration: BoxDecoration(
        color: surfaces.subtle,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: surfaces.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.xs + 1,
              6,
              2,
            ),
            child: Row(
              children: <Widget>[
                IconTheme(
                  data: IconThemeData(size: 12, color: scheme.onSurfaceVariant),
                  child: const LucideIcon('clock'),
                ),
                const SizedBox(width: 6),
                Text(
                  _hasQueuedTurn ? '待发送 ${items.length}' : '待发送 · 引导',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    letterSpacing: 0.2,
                  ),
                ),
                const Spacer(),
                if (_hasQueuedTurn)
                  TextButton(
                    onPressed: onSend,
                    style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: 2,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      '发送',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          for (final AssistantPendingTurn item in items)
            _PendingQueueRow(item: item, onCancel: () => onCancel(item)),
          if (error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                2,
                AppSpacing.sm,
                AppSpacing.xs + 1,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: IconTheme(
                      data: IconThemeData(size: 12, color: scheme.error),
                      child: const LucideIcon('triangle-alert'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '排队消息发送失败：$error',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: onSend,
                    borderRadius: BorderRadius.circular(AppRadius.xs),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                        vertical: 2,
                      ),
                      child: Text(
                        '重试',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.primary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 一条待发送项：类型标签 + 单行文本 + 取消。
class _PendingQueueRow extends StatelessWidget {
  const _PendingQueueRow({required this.item, required this.onCancel});

  final AssistantPendingTurn item;

  /// 取消这条待发送项。
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool steer = item.kind == AssistantPendingKind.steer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.md, 2, 6, 2),
      child: Row(
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: steer
                  ? scheme.primary.withValues(alpha: 0.12)
                  : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(AppRadius.xs),
            ),
            child: Text(
              steer ? (item.sent ? '引导 · 已投递' : '引导 · 待投递') : '排队',
              style: theme.textTheme.labelSmall?.copyWith(
                height: 1.3,
                color: steer && !item.sent
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              item.text.isEmpty ? _attachmentSummary(item) : item.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          ),
          // 附件数量单独标出来：只发图片不写字时正文为空，这一行不能只是空白，
          // 否则用户无法确认图片到底有没有进入待发送队列。
          if (item.attachments.isNotEmpty) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            Tooltip(
              message: _attachmentSummary(item),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconTheme(
                    data: IconThemeData(
                      size: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                    child: const LucideIcon('paperclip'),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '${item.attachments.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
          Tooltip(
            message: '取消',
            child: InkWell(
              onTap: onCancel,
              borderRadius: BorderRadius.circular(AppRadius.xs),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: IconTheme(
                  data: IconThemeData(size: 13, color: scheme.onSurfaceVariant),
                  child: const LucideIcon('x'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 待发送项的附件摘要：正文为空时用它充当这一行的说明。
  static String _attachmentSummary(AssistantPendingTurn item) => item
      .attachments
      .map((AssistantAttachmentReference reference) => reference.name)
      .join('、');
}

/// 子代理 / 团队成员共用的 Agent 运行详情弹窗。
///
/// 运行入口已移除；子代理派发统一由主对话工具与团队面板管理。
/// 列表与详情由 [AssistantAgentRunsPanel] 统一承载，团队面板的成员详情
/// 也从这里进入，避免出现两套并行的运行详情面板。
class AssistantSubAgentDialog extends StatelessWidget {
  const AssistantSubAgentDialog({
    super.key,
    required this.service,
    required this.config,
    required this.spaceId,
    required this.conversationId,
    this.projectId,
    this.initialRunId,
    this.workspaceDirectory,
    this.attachmentsDirectory,
  });

  final AssistantService service;
  final AiProviderConfig config;
  final String spaceId;
  final String conversationId;
  final String? projectId;
  final String? initialRunId;

  /// 正文里相对文件路径的解析根；为空时只认绝对路径。
  final String? workspaceDirectory;

  /// 空间附件目录，作为相对路径的第二解析根。
  final String? attachmentsDirectory;

  @override
  Widget build(BuildContext context) {
    return AssistantAgentRunsPanel(
      service: service,
      spaceId: spaceId,
      conversationId: conversationId,
      initialRunId: initialRunId,
      workspaceDirectory: workspaceDirectory,
      attachmentsDirectory: attachmentsDirectory,
    );
  }
}

/// 一批模型提问的页面级等待：面板一次展示全部问题，提交后逐组完成。
///
/// 模型并行发起多个 `ask_user_question` 时，后到的问题追加到 [questions] 并各自登记
/// 一组 [groups]：提交时按组切片，把各自那几问的答案返回给对应调用。
class _QuestionBatch {
  _QuestionBatch(this.questions);

  final List<AssistantQuestionPrompt> questions;
  final List<_QuestionGroup> groups = <_QuestionGroup>[];
}

/// 一次 `ask_user_question` 调用在面板问题列表里占用的切片。
class _QuestionGroup {
  _QuestionGroup({required this.start, required this.count});

  final int start;
  final int count;
  final Completer<List<AssistantQuestionAnswer>> completer =
      Completer<List<AssistantQuestionAnswer>>();
}

/// 会话消息区的加载骨架：用左右交替的占位块模拟真实消息排版，
/// 占位期间保持与内容一致的版式，避免进入/切换会话时“空态→内容”的闪现。
class _AssistantMessagesSkeleton extends StatelessWidget {
  const _AssistantMessagesSkeleton();

  @override
  Widget build(BuildContext context) {
    Widget assistantLine(double widthFactor, {double height = 12}) => Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        child: NotemarkSkeleton(height: height, radius: AppRadius.sm),
      ),
    );
    Widget userLine(double widthFactor) => Align(
      alignment: Alignment.centerRight,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        child: NotemarkSkeleton(height: 14, radius: AppRadius.lg),
      ),
    );
    return TickerMode(
      // 冻结骨架自身的呼吸动画：静态占位不闪烁。
      enabled: false,
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.md,
          AppSpacing.xl,
          AppSpacing.sm,
        ),
        children: <Widget>[
          const SizedBox(height: AppSpacing.lg),
          userLine(0.42),
          const SizedBox(height: AppSpacing.xl),
          assistantLine(0.9),
          const SizedBox(height: AppSpacing.sm),
          assistantLine(0.78),
          const SizedBox(height: AppSpacing.sm),
          assistantLine(0.52),
          const SizedBox(height: AppSpacing.xxl),
          userLine(0.3),
          const SizedBox(height: AppSpacing.xl),
          assistantLine(0.85),
          const SizedBox(height: AppSpacing.sm),
          assistantLine(0.66),
        ],
      ),
    );
  }
}
