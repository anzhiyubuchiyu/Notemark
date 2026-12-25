import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'codebase_graph.dart';
import 'assistant_memory_graph_2d.dart';
import 'assistant_memory_graph_details.dart';
import 'assistant_memory_graph_dialog.dart';
import 'assistant_memory_graph_levels.dart';
import 'assistant_memory_graph_mindmap.dart';
import 'assistant_memory_graph_projection.dart';
import 'assistant_memory_graph_view.dart';
import 'assistant_navigation_pane.dart';
import 'assistant_service.dart';
import 'memory_module_init.dart';

typedef _CognitionBinding = ({CodeSnapshot index, String projectId});

/// 兜底项目的显示名：没有项目归属的记忆与模块都归到「未关联项目」。
const String _unattributedProjectName = '未关联项目';

/// 标题栏定位键：切换项目时标题栏位置不变。
const Key _titleBarKey = ValueKey<String>('memory-graph-title-bar');

/// 顶部右侧「更多」菜单的定位键。
const Key _moreActionsKey = ValueKey<String>('memory-graph-more-actions');

typedef _ProjectionInput = ({
  AssistantMemoryGraphSnapshot memory,
  _CognitionBinding? cognition,
  String? projectId,
});

/// 工作空间的记忆关系、项目认知和来源证据。
class AssistantMemoryGraphPage extends ConsumerStatefulWidget {
  const AssistantMemoryGraphPage({
    super.key,
    this.projectId,
    this.onOpenConversation,
  });

  final String? projectId;
  final ValueChanged<String>? onOpenConversation;

  @override
  ConsumerState<AssistantMemoryGraphPage> createState() =>
      _AssistantMemoryGraphPageState();
}

class _AssistantMemoryGraphPageState
    extends ConsumerState<AssistantMemoryGraphPage> {
  AssistantMemoryGraphSnapshot _snapshot = const AssistantMemoryGraphSnapshot();
  final TextEditingController _search = TextEditingController();
  StreamSubscription<String>? _subscription;
  List<ProjectDescriptor> _projects = const <ProjectDescriptor>[];
  String? _spaceId;

  /// 空间里现存会话的标题：记忆节点据此显示「来源会话」。
  ///
  /// 不在表里的会话视为已删除：记忆保留绑定，但不再能打开。
  Map<String, String> _conversationTitles = const <String, String>{};

  /// 当前项目范围：页面始终只查看一个项目，没有「全部项目」这一档。
  /// 空串表示空间里还没有可用项目，此时不选区、图为空。
  String _projectId = '';
  String? _selectedId;
  String? _error;
  String? _cognitionError;
  _CognitionBinding? _cognition;
  Object? _cognitionRequest;
  _ProjectionInput? _projectionInput;
  Map<String, String> _projectionNames = const <String, String>{};
  late AssistantMemoryGraphProjection _projection;

  /// 来源轴：只看记忆条目，或只看索引里的认知对象。
  AssistantGraphLens _lens = AssistantGraphLens.memory;

  bool _showRelations = true;
  bool _loading = true;
  bool _reading = false;
  CodeGraph? _graph;
  Object? _exploration;
  Timer? _debounce;

  void _detach() {
    _debounce?.cancel();
    _exploration = null;
    _graph?.project.release();
    _graph = null;
    _search.clear();
  }

  bool _dirty = false;
  bool _openingModuleAgent = false;

  /// 记忆来源下的画布呈现方式：默认空间关系画布，可切到平铺点线视图或横向思维导图。
  /// 项目认知来源始终呈现 3D 空间关系画布，切回记忆时恢复这里的用户选择。
  _GraphViewMode _viewMode = _GraphViewMode.spatial;

  @override
  void initState() {
    super.initState();
    // 只有显式从会话跳转（路由带 projectId）时才定位到那个项目；
    // 其余情况一律停在「未关联项目」，不猜测 AGENT 当前会话。
    final String? routedProject = _routedProjectId();
    _projectId = routedProject ?? ProjectDescriptor.defaultId;
    _subscription = ref.read(assistantServiceProvider).memoryChanges.listen((
      String spaceId,
    ) {
      if (spaceId == _spaceId) unawaited(_load());
    });
    unawaited(_load());
  }

  /// 路由显式带入的项目 id；空串表示不是从会话跳转过来的。
  String? _routedProjectId() {
    final String? value = widget.projectId?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  @override
  void didUpdateWidget(covariant AssistantMemoryGraphPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectId != widget.projectId) {
      final String? routedProject = _routedProjectId();
      _applyProject(routedProject ?? ProjectDescriptor.defaultId);
      unawaited(_attachCognition(force: true));
    }
  }

  /// 切换项目范围：图谱内容、来源轴与选中项都按新项目重算。
  ///
  /// 「项目认知」数据、来源轴选择与选中对象都属于上一个项目，切换时一并清空：
  void _applyProject(String projectId) {
    setState(() {
      _detach();
      _projectId = projectId;
      _selectedId = null;
      _cognition = null;
      _cognitionRequest = null;
      _cognitionError = null;
      _lens = AssistantGraphLens.memory;
    });
  }

  /// 保证始终有一个项目被选中：当前项目失效时退回「未关联项目」。
  ///
  /// 页面不按 AGENT 当前会话猜项目：只有从会话显式跳转（路由带 projectId）
  /// 或用户在下拉里手动选过项目，才定位到具体项目。
  void _ensureProjectFallback() {
    if (!mounted) return;
    if (_projectId == ProjectDescriptor.defaultId) return;
    if (_projectId.isNotEmpty &&
        _projects.any((ProjectDescriptor item) => item.id == _projectId)) {
      return;
    }
    _applyProject(ProjectDescriptor.defaultId);
  }

  @override
  void dispose() {
    _detach();
    _subscription?.cancel();
    _search.dispose();
    super.dispose();
  }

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
        if (_spaceId != spaceId) {
          setState(() {
            _detach();
            _spaceId = spaceId;
            final String? routedProject = _routedProjectId();
            _projectId = routedProject ?? ProjectDescriptor.defaultId;
            _snapshot = const AssistantMemoryGraphSnapshot();
            _projects = const <ProjectDescriptor>[];
            _conversationTitles = const <String, String>{};
            _selectedId = null;
            _cognition = null;
            _cognitionRequest = null;
            _cognitionError = null;
            _lens = AssistantGraphLens.memory;
            _loading = true;
          });
        }
        if (spaceId == null) {
          setState(() {
            _loading = false;
            _error = null;
          });
          return;
        }
        try {
          final AssistantService service = ref.read(assistantServiceProvider);
          final AssistantMemoryGraphSnapshot data = await service
              .memoryGraphSnapshot(spaceId);
          final List<ProjectDescriptor> projects = await service.listProjects(
            spaceId,
          );
          // 会话标题只用于记忆节点的「来源会话」；已删除的会话不在清单里。
          // 标题读取失败不影响图谱本体，详情退化为「已删除会话」。
          Map<String, String> conversationTitles = const <String, String>{};
          try {
            final List<AssistantConversation> conversations = await service
                .listConversations(spaceId, limit: -1);
            conversationTitles = <String, String>{
              for (final AssistantConversation conversation in conversations)
                conversation.id: conversation.title,
            };
          } on Object catch (error) {
            debugPrint('读取会话标题失败（已忽略）：$error');
          }
          if (!mounted) return;
          if (ref.read(activeSpaceProvider)?.id != spaceId) {
            _dirty = true;
            continue;
          }
          final oldRoot = _projects
              .where((p) => p.id == _projectId)
              .firstOrNull
              ?.rootPath;
          final newRoot = projects
              .where((p) => p.id == _projectId)
              .firstOrNull
              ?.rootPath;
          if (oldRoot != null && oldRoot != newRoot) _applyProject(_projectId);
          setState(() {
            _snapshot = data;
            _projects = projects;
            _conversationTitles = conversationTitles;
            _loading = false;
            _error = null;
          });
          // 项目清单到齐后，只接入当前选中的已登记目录。
          _ensureProjectFallback();
          if (mounted) unawaited(_attachCognition());
        } catch (error) {
          if (!mounted) return;
          if (ref.read(activeSpaceProvider)?.id != spaceId) {
            _dirty = true;
            continue;
          }
          setState(() {
            _loading = false;
            _error = '记忆读取失败。$error';
          });
        }
      } while (_dirty && mounted);
    } finally {
      _reading = false;
    }
  }

  _CognitionBinding? get _visibleCognition {
    final _CognitionBinding? source = _cognition;
    if (source == null) return null;
    return _projectId.isEmpty || source.projectId == _projectId ? source : null;
  }

  Future<void> _attachCognition({bool force = false}) async {
    final String? spaceId = _spaceId;
    final String projectId = _projectId;
    if (spaceId == null ||
        projectId.isEmpty ||
        projectId == ProjectDescriptor.defaultId) {
      if (mounted && (_cognition != null || _cognitionError != null)) {
        setState(() {
          _cognition = null;
          _cognitionError = null;
        });
      }
      return;
    }
    final String root =
        _projects
            .where((ProjectDescriptor project) => project.id == projectId)
            .firstOrNull
            ?.rootPath
            .trim() ??
        '';
    if (root.isEmpty ||
        (!force && (_cognitionRequest != null || _graph != null))) {
      return;
    }
    final Object request = Object();
    setState(() {
      _cognitionRequest = request;
      _cognitionError = null;
    });
    bool isCurrent() =>
        mounted &&
        identical(request, _cognitionRequest) &&
        _projectId == projectId &&
        ref.read(activeSpaceProvider)?.id == spaceId;
    try {
      var graph = _graph;
      if (graph == null) {
        final client = await ref
            .read(assistantServiceProvider)
            .codebase
            .open(root);
        if (client == null) throw const FormatException('没有可用目录');
        if (!isCurrent()) {
          client.release();
          return;
        }
        graph = _graph = CodeGraph(client);
      } else if (force) {
        await graph.project.refresh();
      }
      final snapshot = await graph.load();
      if (isCurrent()) {
        setState(() {
          _cognition = (index: snapshot, projectId: projectId);
          if (_lens == AssistantGraphLens.cognition) _selectedId = null;
        });
      }
    } on Object {
      if (isCurrent()) {
        setState(() {
          _graph?.project.release();
          _graph = null;
          _cognitionError = '项目认知不可用，请检查目录和引擎版本，在更多菜单中刷新索引。';
        });
      }
    } finally {
      if (mounted && identical(request, _cognitionRequest)) {
        setState(() => _cognitionRequest = null);
      }
    }
  }

  Future<void> _explore({
    CodeEntry? focus,
    String search = '',
    bool changes = false,
  }) async {
    final graph = _graph;
    if (graph == null || _cognitionRequest != null) return;
    final request = _exploration = Object();
    try {
      final result = await graph.explore(
        focus: focus,
        search: search,
        changes: changes,
      );
      if (!mounted || _exploration != request) return;
      setState(() {
        _cognition = (index: result, projectId: _projectId);
        _cognitionError = null;
        _selectedId = focus == null ? null : 'object:${focus.id}';
        _lens = AssistantGraphLens.cognition;
      });
    } on Object {
      if (mounted && _exploration == request) {
        setState(() => _cognitionError = '未能查询项目，请检查索引或 Git 状态。');
      }
    }
  }

  /// 打开一个模型节点会话：归纳与写入都由 Agent 完成。
  ///
  /// [reinitializing] 决定提示词：初始化沿用首次归纳，重建沿用重新归纳并要求
  /// 覆盖现有模块清单。会话预填模块树规则，模型用 initialize_memory_modules
  /// 提交；写入后图谱经记忆变更流自动刷新。页面本身不跑模型，也不显示归纳错误。
  Future<void> _openModuleAgent({required bool reinitializing}) async {
    final String? spaceId = _spaceId;
    final String projectId = _projectId;
    final ValueChanged<String>? open = widget.onOpenConversation;
    if (spaceId == null ||
        projectId.isEmpty ||
        projectId == ProjectDescriptor.defaultId ||
        open == null ||
        _openingModuleAgent) {
      return;
    }
    final ProjectDescriptor? project = _projects
        .where((ProjectDescriptor item) => item.id == projectId)
        .firstOrNull;
    final hasIndex = _visibleCognition != null;
    setState(() {
      _openingModuleAgent = true;
      _error = null;
    });
    try {
      final AppDependencies dependencies = ref.read(appDependenciesProvider);
      final AssistantConversation conversation = await ref
          .read(assistantServiceProvider)
          .createConversation(
            spaceId,
            id: dependencies.ids.newId(),
            nowMs: dependencies.clock.nowMs(),
            workspaceDirectory: project?.rootPath ?? '',
            title:
                '模块 · ${project?.name ?? projectId} · '
                '${reinitializing ? '重建' : '初始化'}',
            projectId: projectId,
            initialDraft: MemoryModuleInit.prompt(
              projectName: project?.name ?? '',
              hasIndex: hasIndex,
              reinitializing: reinitializing,
            ),
          );
      if (!mounted || _spaceId != spaceId) return;
      ref.invalidate(assistantNavigationConversationsProvider);
      open(conversation.id);
    } catch (error) {
      if (mounted && _spaceId == spaceId) {
        setState(() => _error = '打开模型节点会话失败。$error');
      }
    } finally {
      if (mounted) setState(() => _openingModuleAgent = false);
    }
  }

  /// 项目 id 到中文显示名；项目根标题用它，拿不到名字时退回项目 id。
  ///
  /// 兜底项目（没有项目归属的数据桶）统一显示为「未关联项目」，不使用任何
  /// 登记名或裸 id。
  Map<String, String> _buildProjectNames() {
    final Map<String, String> labels = <String, String>{
      for (final ProjectDescriptor project in _projects)
        if (project.id != ProjectDescriptor.defaultId)
          project.id: project.name.trim().isEmpty
              ? project.id
              : project.name.trim(),
    };
    labels[ProjectDescriptor.defaultId] = _unattributedProjectName;
    if (_projectId.isNotEmpty) {
      labels.putIfAbsent(_projectId, () => _projectId);
    }
    return labels;
  }

  bool _sameProjectNames(Map<String, String> left, Map<String, String> right) {
    if (left.length != right.length) return false;
    for (final MapEntry<String, String> entry in left.entries) {
      if (right[entry.key] != entry.value) return false;
    }
    return true;
  }

  AssistantMemoryGraphProjection _project(
    _ProjectionInput input,
    Map<String, String> projectNames,
  ) {
    if (_projectionInput == input &&
        _sameProjectNames(_projectionNames, projectNames)) {
      return _projection;
    }
    final AssistantMemoryGraphSnapshot base = input.memory.withProjectNames(
      projectNames,
    );
    final AssistantMemoryGraphSnapshot scoped = base.scope(
      projectId: input.projectId,
    );
    _projection = AssistantMemoryGraphProjection(
      memory: scoped,
      cognition: input.cognition?.index,
    );
    _projectionInput = input;
    _projectionNames = projectNames;
    return _projection;
  }

  void _focus(AssistantMemoryGraphNode node) {
    _debounce?.cancel();
    _exploration = null;
    final entry = _projection.entriesByNodeId[node.id];
    if (entry != null) {
      _search.clear();
      unawaited(_explore(focus: entry));
    }
    if (entry == null && node.id.startsWith('object:code:') && _graph != null) {
      final path = node.id.substring('object:code:'.length);
      if (_graph!.contains(path)) {
        unawaited(_explore(focus: CodeEntry('code:$path', path, path)));
        return;
      }
    }
    setState(() {
      _selectedId = node.id;
      // 选中的对象来自另一条来源轴时来源轴跟着切，目录与就地选择保持一致。
      _lens = _projection.entriesByNodeId.containsKey(node.id)
          ? AssistantGraphLens.cognition
          : AssistantGraphLens.memory;
    });
  }

  Future<void> _searchGraph(
    AssistantMemoryGraphProjection projection,
    AssistantGraphLens lens,
  ) async {
    if (lens == AssistantGraphLens.cognition) {
      final term = await showNotemarkDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('搜索项目'),
          content: TextField(
            autofocus: true,
            decoration: const InputDecoration(hintText: '输入路径或符号，按回车搜索'),
            onSubmitted: (s) => Navigator.pop(context, s),
          ),
        ),
      );
      if (mounted && term != null) await _explore(search: term.trim());
      return;
    }
    String query = _search.text;
    final AssistantMemoryGraphNode? result =
        await showNotemarkDialog<AssistantMemoryGraphNode>(
          context: context,
          builder: (BuildContext context) => StatefulBuilder(
            builder: (BuildContext context, StateSetter update) {
              final List<AssistantMemoryGraphNode> matches = projection.browse(
                query: query,
                lens: lens,
              );
              void select(AssistantMemoryGraphNode node) =>
                  Navigator.of(context).pop(node);
              return AlertDialog(
                title: const Text('搜索图谱'),
                content: SizedBox(
                  width: 420,
                  height: 320,
                  child: Column(
                    children: <Widget>[
                      TextFormField(
                        initialValue: query,
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: '搜索记忆全文、模块或对象路径',
                        ),
                        onChanged: (String value) =>
                            update(() => query = value),
                        onFieldSubmitted: (_) {
                          if (matches.isNotEmpty) select(matches.first);
                        },
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Expanded(
                        child: _ObjectList(
                          nodes: matches,
                          selectedId: _selectedId,
                          onSelect: select,
                        ),
                      ),
                    ],
                  ),
                ),
                actions: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              );
            },
          ),
        );
    if (!mounted || result == null) return;
    final AssistantMemoryGraphNode? current = _projection.byId[result.id];
    if (current != null) _focus(current);
  }

  /// 当前来源下实际呈现的画布：项目认知只呈现 3D 空间关系画布。
  _GraphViewMode _viewModeFor(AssistantGraphLens lens) =>
      lens == AssistantGraphLens.cognition ? _GraphViewMode.spatial : _viewMode;

  Future<void> _manage() async {
    final String? spaceId = _spaceId;
    if (spaceId == null) return;
    final AssistantService service = ref.read(assistantServiceProvider);
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) =>
          AssistantMemoryGraphDialog(service: service, spaceId: spaceId),
    );
    await _load();
  }

  Future<void> _assign(
    AssistantMemoryGraphNode node,
    String module,
    String? spaceId,
  ) async {
    final AssistantMemoryRecord? record = node.record;
    if (!mounted ||
        spaceId == null ||
        record == null ||
        ref.read(activeSpaceProvider)?.id != spaceId) {
      return;
    }
    try {
      await ref
          .read(assistantServiceProvider)
          .assignMemoryRecord(spaceId, record.id, module);
      await _load();
    } catch (error) {
      if (mounted && _spaceId == spaceId) {
        setState(() => _error = '归属调整失败。$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
    ref.listen(activeSpaceProvider, (_, SpaceDescriptor? next) {
      if (next?.id != _spaceId) unawaited(_load());
    });
    final ThemeData theme = Theme.of(context);
    final bool currentSpace = space != null && space.id == _spaceId;
    final String projectId = _projectId;
    final bool attributedProject =
        projectId.isNotEmpty && projectId != ProjectDescriptor.defaultId;
    final source = currentSpace ? _visibleCognition : null;
    final hasCognitionIndex = source != null;
    final String selectedProject = _projectId;
    // 项目项只取已登记项目（含按工作目录补出的项目）。
    // 记忆里的裸项目标识不单独成项——它们由所属会话归到真实项目下。
    final Map<String, String> projectLabels = <String, String>{
      for (final ProjectDescriptor project in _projects)
        if (project.id != ProjectDescriptor.defaultId)
          project.id: project.name.trim().isEmpty ? project.id : project.name,
    };
    if (selectedProject.isNotEmpty &&
        selectedProject != ProjectDescriptor.defaultId) {
      projectLabels.putIfAbsent(selectedProject, () => selectedProject);
    }
    // 图谱里的项目根用同一份中文显示名；兜底项目没有登记，单独命名。
    final Map<String, String> projectNames = _buildProjectNames();
    final AssistantMemoryGraphProjection projection = _project((
      memory: currentSpace ? _snapshot : const AssistantMemoryGraphSnapshot(),
      cognition: source,
      projectId: _projectId.isEmpty ? null : _projectId,
    ), projectNames);
    final AssistantGraphLens lens = source == null
        ? AssistantGraphLens.memory
        : _lens;
    final _GraphViewMode viewMode = _viewModeFor(lens);
    final List<AssistantMemoryGraphNode> items = projection.browse(lens: lens);
    final AssistantMemoryGraphNode? selected = projection.byId[_selectedId];
    final bool focused = selected != null;
    // 标题：没有选中项时是全图总览，选中后显示该节点在归属链上的层级。
    final String heading = selected == null
        ? lens == AssistantGraphLens.cognition
              ? source!.index.summary
              : '关系总览'
        : projection.entriesByNodeId[selected.id]?.path ??
              memoryGraphLevelText(projection.graph, selected.id);
    final AssistantMemoryGraphSnapshot canvas = projection.canvas(
      candidates: items,
      focusId: selected?.id,
      limit: focused ? 19 : 64,
    );
    final String? message = _cognitionError != null && source != null
        ? '索引读取失败，仍显示已载入的快照。$_cognitionError'
        : _cognitionError ?? _error;

    return Material(
      color: theme.colorScheme.surface,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints bounds) {
          final bool wide = bounds.maxWidth >= 920;
          final bool dockInspector = bounds.maxWidth >= 680;
          final bool terse = bounds.maxHeight < 480;
          final Widget stage = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (!terse || selected != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  child: Row(
                    children: <Widget>[
                      // 标题只渲染层级文案；层级语义不做悬停说明，避免整行成为悬停热区。
                      Expanded(
                        child: Text(
                          heading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      // 聚焦后只保留这一个回全图的入口：清空选中项，右侧证据
                      // 侧栏与图上选中态一起消失，页面回到「关系总览」。
                      if (focused || lens == AssistantGraphLens.cognition)
                        TextButton(
                          onPressed: () {
                            _debounce?.cancel();
                            setState(() {
                              _selectedId = null;
                              _search.clear();
                            });
                            if (lens == AssistantGraphLens.cognition) {
                              unawaited(_explore());
                            }
                          },
                          child: const Text('查看总览'),
                        ),
                      if (selected != null && !dockInspector)
                        IconButton(
                          tooltip: '查看证据',
                          icon: const LucideIcon('panel-right', size: 16),
                          onPressed: () => _showInspector(
                            selected,
                            projection,
                            projectNames,
                          ),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: _loading || (space != null && !currentSpace)
                    ? const Center(child: NotemarkLoading())
                    : canvas.nodes.isEmpty
                    ? _emptyGraph(space, lens)
                    : viewMode == _GraphViewMode.flat
                    ? AssistantMemoryGraph2D(
                        graph: canvas,
                        showRelations: _showRelations,
                        selectedId: selected?.id,
                        onSelect: _focus,
                        onRefresh: () => unawaited(_load()),
                      )
                    : viewMode == _GraphViewMode.mindmap
                    ? AssistantMemoryGraphMindMap(
                        graph: canvas,
                        showRelations: _showRelations,
                        selectedId: selected?.id,
                        onSelect: _focus,
                        onRefresh: () => unawaited(_load()),
                      )
                    : AssistantMemoryGraph3D(
                        graph: canvas,
                        evidenceView: true,
                        focusLayout: focused,
                        showRelations: _showRelations,
                        selectedId: selected?.id,
                        onSelect: _focus,
                        onRefresh: () => unawaited(_load()),
                      ),
              ),
              if (!terse)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.xs,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: Text(
                    '画布 ${canvas.nodes.length} 个对象 · ${canvas.edges.length} 条关系 · 目录 ${items.length} 个对象',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // 进度条叠在标题栏底边，不参与布局，避免出现/消失时把下方视图顶下去。
              Stack(
                children: <Widget>[
                  Padding(
                    key: _titleBarKey,
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      AppSpacing.xs,
                      AppSpacing.md,
                      AppSpacing.xs,
                    ),
                    child: Row(
                      children: <Widget>[
                        // 中段控件在窄窗口放不下时只在自身横向滚动，绝不让标题栏换行。
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                _projectSelector(theme, projectLabels),
                                const SizedBox(width: AppSpacing.md),
                                _lensSelector(theme, source, lens),
                                const SizedBox(width: AppSpacing.md),
                                // 呈现方式与数据来源是两组维度：细分隔线在视觉上分组，
                                // 避免四组控件因同色边框拼成一条难以辨认的长条。
                                Container(
                                  width: 1,
                                  height: AppSpacing.lg,
                                  color: theme.colorScheme.onSurface.withValues(
                                    alpha:
                                        theme.brightness == Brightness.light
                                        ? 0.07
                                        : 0.08,
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.md),
                                _viewModeSelector(theme, lens, viewMode),
                              ],
                            ),
                          ),
                        ),
                        if (!wide) ...<Widget>[
                          const SizedBox(width: AppSpacing.xs),
                          _iconAction(
                            '搜索图谱',
                            'search',
                            () => unawaited(_searchGraph(projection, lens)),
                          ),
                        ],
                        const SizedBox(width: AppSpacing.xs),
                        _overflowMenu(
                          source: source,
                          hasIndex: hasCognitionIndex,
                          canManage: currentSpace && attributedProject,
                        ),
                      ],
                    ),
                  ),
                  if (_cognitionRequest != null)
                    const Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        minHeight: 2,
                        semanticsLabel: '正在建立项目索引',
                      ),
                    ),
                ],
              ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    0,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: Tooltip(
                    message: message,
                    child: Text(
                      message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ),
              const Divider(height: 1),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (wide) ...<Widget>[
                      SizedBox(
                        width: 208,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.all(AppSpacing.md),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '对象目录',
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  const SizedBox(height: AppSpacing.sm),
                                  TextField(
                                    controller: _search,
                                    decoration: InputDecoration(
                                      hintText:
                                          lens == AssistantGraphLens.cognition
                                          ? '搜索路径或符号'
                                          : '搜索对象',
                                      prefixIconConstraints:
                                          BoxConstraints.tightFor(
                                            width: 32,
                                            height: 32,
                                          ),
                                      prefixIcon: Center(
                                        child: LucideIcon('search', size: 14),
                                      ),
                                    ),
                                    onChanged: (term) {
                                      setState(() {});
                                      if (lens ==
                                          AssistantGraphLens.cognition) {
                                        _debounce?.cancel();
                                        _exploration = null;
                                        _debounce = Timer(
                                          const Duration(milliseconds: 300),
                                          () => unawaited(
                                            _explore(search: term.trim()),
                                          ),
                                        );
                                      }
                                    },
                                    onSubmitted: (String text) {
                                      if (lens ==
                                          AssistantGraphLens.cognition) {
                                        _debounce?.cancel();
                                        unawaited(
                                          _explore(search: text.trim()),
                                        );
                                        return;
                                      }
                                      final AssistantMemoryGraphNode? first =
                                          projection
                                              .browse(query: text, lens: lens)
                                              .firstOrNull;
                                      if (first != null) _focus(first);
                                    },
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: _ObjectList(
                                nodes: projection.browse(
                                  query: _search.text,
                                  lens: lens,
                                ),
                                selectedId: selected?.id,
                                onSelect: _focus,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const VerticalDivider(width: 1),
                    ],
                    Expanded(child: stage),
                    if (selected != null && dockInspector) ...<Widget>[
                      const VerticalDivider(width: 1),
                      SizedBox(
                        width: 292,
                        child: _inspector(
                          selected,
                          projection,
                          projectNames,
                          onClose: () => setState(() => _selectedId = null),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _emptyGraph(SpaceDescriptor? space, AssistantGraphLens lens) {
    final String message = space == null
        ? '请先打开工作空间。'
        : _projectId == ProjectDescriptor.defaultId
        ? '$_unattributedProjectName里还没有记忆。'
        : lens == AssistantGraphLens.cognition
        ? '索引中没有已载入的认知对象。'
        : '当前范围没有记忆对象。';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Text(message, textAlign: TextAlign.center),
      ),
    );
  }

  /// 项目范围选择：与视图分段同高、同圆角、同内边距的一行控件。
  ///
  /// 只列具体项目（没有「全部项目」这一档）；宽度固定，长项目名在控件内
  /// 单行省略，右侧箭头留出独立空间不被文字挤压。项目清单为空时禁用。
  Widget _projectSelector(ThemeData theme, Map<String, String> projectLabels) {
    // 具体项目在前，「未关联项目」作为兜底项固定排在最后。
    final Map<String, String> scopes = <String, String>{
      ...projectLabels,
      ProjectDescriptor.defaultId: _unattributedProjectName,
    };
    return Container(
      width: 168,
      height: AppControlHeight.regular,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
          ),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: scopes.containsKey(_projectId)
              ? _projectId
              : ProjectDescriptor.defaultId,
          hint: Text(
            _unattributedProjectName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          isExpanded: true,
          isDense: true,
          padding: EdgeInsets.zero,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          icon: const LucideIcon('chevron-down', size: 14),
          iconSize: 14,
          iconEnabledColor: theme.colorScheme.onSurfaceVariant,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface,
            fontWeight: FontWeight.w500,
          ),
          items: <DropdownMenuItem<String>>[
            for (final MapEntry<String, String> project in scopes.entries)
              DropdownMenuItem(
                value: project.key,
                child: Text(
                  project.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (String? value) {
            if (value == null ||
                value == _projectId ||
                !scopes.containsKey(value)) {
              return;
            }
            // 手动选过项目后不再跟随 AGENT 当前会话。
            _applyProject(value);
            unawaited(_attachCognition(force: true));
          },
        ),
      ),
    );
  }

  /// 视图呈现分段：3D 空间关系画布 / 2D 平铺点线 / 思维导图横向树。
  Widget _viewModeSelector(
    ThemeData theme,
    AssistantGraphLens lens,
    _GraphViewMode viewMode,
  ) {
    return SegmentedButton<_GraphViewMode>(
      style: _graphButtonStyle(theme),
      showSelectedIcon: false,
      // 项目认知只有 3D 一项，2D 与思维导图只在记忆来源可选。
      segments: lens == AssistantGraphLens.cognition
          ? const <ButtonSegment<_GraphViewMode>>[
              ButtonSegment(value: _GraphViewMode.spatial, label: Text('3D')),
            ]
          : const <ButtonSegment<_GraphViewMode>>[
              ButtonSegment(value: _GraphViewMode.flat, label: Text('2D')),
              ButtonSegment(value: _GraphViewMode.spatial, label: Text('3D')),
              ButtonSegment(value: _GraphViewMode.mindmap, label: Text('思维导图')),
            ],
      selected: <_GraphViewMode>{viewMode},
      onSelectionChanged: (Set<_GraphViewMode> value) {
        // 项目认知里点 3D 不改写记忆来源下的视图选择。
        if (lens == AssistantGraphLens.cognition) return;
        setState(() => _viewMode = value.single);
      },
    );
  }

  /// 来源轴分段：记忆 / 项目认知；没有索引时项目认知置灰。
  ///
  /// 这一行常驻渲染：没有接入索引时「项目认知」置灰、状态显示未接入，
  /// 切换项目不改变行高，页面不跳动。
  Widget _lensSelector(
    ThemeData theme,
    _CognitionBinding? source,
    AssistantGraphLens lens,
  ) {
    final bool available = source != null;
    return SegmentedButton<AssistantGraphLens>(
      style: _graphButtonStyle(theme),
      showSelectedIcon: false,
      segments: <ButtonSegment<AssistantGraphLens>>[
        const ButtonSegment(
          value: AssistantGraphLens.memory,
          label: Text('记忆'),
        ),
        ButtonSegment(
          value: AssistantGraphLens.cognition,
          label: const Text('项目认知'),
          enabled: available,
        ),
      ],
      selected: <AssistantGraphLens>{lens},
      onSelectionChanged: (Set<AssistantGraphLens> value) {
        final AssistantGraphLens next = value.single;
        if (next == AssistantGraphLens.cognition && !available) return;
        setState(() {
          _exploration = null;
          _debounce?.cancel();
          _search.clear();
          _lens = next;
          _selectedId = null;
        });
      },
    );
  }

  /// 模型节点操作的可用性与悬停说明（菜单项的禁用/启用与 tooltip 共用）。
  ({bool enabled, String tooltip}) _moduleActionState({
    required bool hasIndex,
  }) {
    final String? spaceId = _spaceId;
    final String projectId = _projectId;
    final List<String> blockers = <String>[
      if (spaceId == null) '请先打开工作空间',
      if (spaceId != null && projectId == ProjectDescriptor.defaultId)
        '未关联项目没有模块节点，先在 AGENT 左侧添加工作目录',
      if (spaceId != null && projectId.isEmpty)
        _projects.isEmpty ? '当前空间还没有项目' : '请先选择项目',
      if (spaceId != null &&
          projectId.isNotEmpty &&
          widget.onOpenConversation == null)
        '当前窗口不能打开 Agent 会话',
    ];
    final bool enabled = blockers.isEmpty && !_openingModuleAgent;
    final String tooltip = _openingModuleAgent
        ? '正在打开模型节点会话…'
        : blockers.isNotEmpty
        ? '模型节点操作：${blockers.join('；')}'
        : hasIndex
        ? '模型节点操作：初始化＝用本项目记忆与代码索引归纳模块清单；'
              '重建＝重新归纳并覆盖本项目现有模块；记忆记录不受影响'
        : '模型节点操作：初始化＝用本项目记忆归纳模块清单；'
              '重建＝重新归纳并覆盖本项目现有模块；'
              '该项目未接入代码索引';
    return (enabled: enabled, tooltip: tooltip);
  }

  Widget _overflowMenu({
    required _CognitionBinding? source,
    required bool hasIndex,
    required bool canManage,
  }) {
    final ThemeData theme = Theme.of(context);
    final statusLine = _cognitionRequest != null
        ? '正在建立项目索引'
        : source?.index.summary ?? '项目认知未接入';
    final statusHint = _graph?.project.root ?? '请选择项目目录';
    final ({bool enabled, String tooltip}) module = _moduleActionState(
      hasIndex: hasIndex,
    );
    void onSelected(String action) {
      switch (action) {
        case 'toggle-relations':
          setState(() => _showRelations = !_showRelations);
        case 'manage':
          unawaited(_manage());
        case 'changes':
          _debounce?.cancel();
          _search.clear();
          unawaited(_explore(changes: true));
        case 'module-init':
          unawaited(_openModuleAgent(reinitializing: false));
        case 'module-rebuild':
          unawaited(_openModuleAgent(reinitializing: true));
        case 'refresh':
          _exploration = null;
          _debounce?.cancel();
          _search.clear();
          unawaited(_attachCognition(force: true));
      }
    }

    return SizedBox(
      key: _moreActionsKey,
      height: AppControlHeight.regular,
      child: PopupMenuButton<String>(
        tooltip: '更多操作',
        padding: EdgeInsets.zero,
        onSelected: onSelected,
        itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
          PopupMenuItem<String>(
            enabled: false,
            child: Tooltip(
              message: statusHint,
              child: Text(
                statusLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'toggle-relations',
            child: Text(_showRelations ? '隐藏关系连线' : '显示关系连线'),
          ),
          PopupMenuItem<String>(
            value: 'manage',
            enabled: canManage && _spaceId != null,
            child: const Text('管理记忆模块'),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'refresh',
            enabled: canManage && _cognitionRequest == null,
            child: const Text('刷新项目索引'),
          ),
          PopupMenuItem<String>(
            value: 'changes',
            enabled: source != null,
            child: const Text('查看变更文件'),
          ),
          PopupMenuItem<String>(
            value: 'module-init',
            enabled: module.enabled,
            child: const Text('初始化模块清单'),
          ),
          PopupMenuItem<String>(
            value: 'module-rebuild',
            enabled: module.enabled,
            child: const Text('重建模块清单'),
          ),
        ],
        child: SizedBox(
          width: AppControlHeight.regular,
          height: AppControlHeight.regular,
          child: const Center(child: LucideIcon('more-horizontal', size: 17)),
        ),
      ),
    );
  }

  void _showInspector(
    AssistantMemoryGraphNode node,
    AssistantMemoryGraphProjection projection,
    Map<String, String> labels,
  ) {
    unawaited(
      showNotemarkDialog<void>(
        context: context,
        builder: (BuildContext context) => Dialog(
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 420,
            height: 530,
            child: _inspector(
              node,
              projection,
              labels,
              onClose: () => Navigator.of(context).pop(),
              onFocus: (AssistantMemoryGraphNode target) {
                Navigator.of(context).pop();
                _focus(target);
              },
              beforeOpenConversation: () => Navigator.of(context).pop(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _inspector(
    AssistantMemoryGraphNode node,
    AssistantMemoryGraphProjection projection,
    Map<String, String> labels, {
    required VoidCallback onClose,
    ValueChanged<AssistantMemoryGraphNode>? onFocus,
    VoidCallback? beforeOpenConversation,
  }) {
    final String? spaceId = _spaceId;
    // 子代理子会话按父会话算归属：标题取父会话标题，打开也落到父会话。
    final String conversationTarget = memoryConversationOwnerId(
      node.conversationId,
    );
    final String? conversationTitle = node.conversationId.isEmpty
        ? null
        : _conversationTitles[conversationTarget];
    return AssistantMemoryGraphInspector(
      node: node,
      projection: projection,
      projectLabel: labels[node.projectId] ?? node.projectId,
      conversationTitle: conversationTitle,
      conversationTargetId: conversationTarget,
      // 模块路径按项目隔离：只列同一项目下的模块，未分类模块没有可改挂的路径。
      modules: <String>{
        for (final AssistantMemoryGraphNode item in _snapshot.nodes)
          if (item.kind == 'module' &&
              item.module.isNotEmpty &&
              (node.projectId.isEmpty || item.projectId == node.projectId))
            item.module,
      }.toList()..sort(),
      onClose: onClose,
      onFocus: onFocus ?? _focus,
      onAssign: (String module) => unawaited(_assign(node, module, spaceId)),
      onOpenConversation: widget.onOpenConversation == null
          ? null
          : (String id) {
              if (!mounted || ref.read(activeSpaceProvider)?.id != spaceId) {
                return;
              }
              beforeOpenConversation?.call();
              widget.onOpenConversation!(id);
            },
    );
  }
}

/// 图谱画布的呈现方式：空间关系画布、平铺点线视图或横向思维导图。
///
/// 项目认知来源只呈现空间关系画布，平铺点线视图与思维导图只在记忆来源可选。
enum _GraphViewMode { flat, spatial, mindmap }

/// 标题栏分段的样式：未选中项铺成一条浅色轨道，选中项是浮在轨道上的实心块，
/// 白底页面上也能一眼看出当前档位；圆角与项目下拉框一致。
ButtonStyle _graphButtonStyle(ThemeData theme) {
  final ColorScheme scheme = theme.colorScheme;
  final bool isLight = theme.brightness == Brightness.light;
  return ButtonStyle(
    visualDensity: VisualDensity.compact,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
      EdgeInsets.symmetric(horizontal: AppSpacing.sm),
    ),
    backgroundColor: WidgetStateProperty.resolveWith<Color?>((
      Set<WidgetState> states,
    ) {
      if (states.contains(WidgetState.selected)) {
        return isLight
            ? scheme.surfaceContainerLowest
            : scheme.surfaceContainerHighest;
      }
      return scheme.surfaceContainerLow;
    }),
    foregroundColor: WidgetStateProperty.resolveWith<Color?>((
      Set<WidgetState> states,
    ) {
      if (states.contains(WidgetState.disabled)) {
        return scheme.onSurface.withValues(alpha: 0.32);
      }
      return states.contains(WidgetState.selected)
          ? scheme.onSurface
          : scheme.onSurfaceVariant;
    }),
    overlayColor: WidgetStateProperty.resolveWith<Color?>((
      Set<WidgetState> states,
    ) {
      if (states.contains(WidgetState.disabled)) return null;
      if (states.contains(WidgetState.pressed)) {
        return scheme.onSurface.withValues(alpha: 0.10);
      }
      if (states.contains(WidgetState.hovered)) {
        return scheme.onSurface.withValues(alpha: 0.06);
      }
      return null;
    }),
    side: WidgetStatePropertyAll<BorderSide>(
      BorderSide(
        color: scheme.onSurface.withValues(
          alpha: scheme.brightness == Brightness.light ? 0.07 : 0.08,
        ),
      ),
    ),
    shape: WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
    ),
  );
}

Widget _iconAction(String tooltip, String icon, VoidCallback onPressed) =>
    IconButton(
      tooltip: tooltip,
      constraints: const BoxConstraints.tightFor(
        width: AppControlHeight.iconButton,
        height: AppControlHeight.iconButton,
      ),
      padding: EdgeInsets.zero,
      icon: LucideIcon(icon, size: 16),
      onPressed: onPressed,
    );

class _ObjectList extends StatelessWidget {
  const _ObjectList({
    required this.nodes,
    required this.selectedId,
    required this.onSelect,
  });

  final List<AssistantMemoryGraphNode> nodes;
  final String? selectedId;
  final ValueChanged<AssistantMemoryGraphNode> onSelect;

  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) return const Center(child: Text('没有匹配的对象'));
    // ListTile 默认内容内边距左右各 16，等于 AppScrollbar.gap：列表滚动条贴在
    // 内容块最外缘，拇指正好落在右侧留白里，不压住标题与副标题的文字。
    return NotemarkScrollbar(
      child: ListView.builder(
        itemCount: nodes.length,
        itemBuilder: (BuildContext context, int index) {
          final AssistantMemoryGraphNode node = nodes[index];
          return ListTile(
            selected: node.id == selectedId,
            dense: true,
            leading: LucideIcon(memoryGraphIcon(node.kind), size: 16),
            title: Text(
              node.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              node.module.isEmpty || node.module == node.title
                  ? memoryGraphKind(node.kind)
                  : '${memoryGraphKind(node.kind)} · ${node.module}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => onSelect(node),
          );
        },
      ),
    );
  }
}
