import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../assistant/assistant_service.dart';
import '../assistant/codebase_runtime.dart';

/// 应用数据页的「代码索引」面板：列出本机 Codebase Memory 保存的索引项目，
/// 支持刷新与删除。
///
/// 删除会先移除引擎里的索引记录，再清理项目根目录下的 `.codebase-memory`；
/// 项目文件本身不受影响。
class CodebaseIndexPanel extends ConsumerStatefulWidget {
  const CodebaseIndexPanel({super.key});

  @override
  ConsumerState<CodebaseIndexPanel> createState() => _CodebaseIndexPanelState();
}

class _CodebaseIndexPanelState extends ConsumerState<CodebaseIndexPanel> {
  List<CodebaseIndexedProject>? _projects;
  String? _error;
  bool _loading = true;
  final Set<String> _deleting = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_load(initial: true));
  }

  Future<void> _load({bool initial = false}) async {
    if (!initial) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final List<CodebaseIndexedProject> projects = await ref
          .read(assistantServiceProvider)
          .codebase
          .listIndexedProjects();
      if (!mounted) return;
      setState(() {
        _projects = projects;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取索引项目失败：$error';
      });
    }
  }

  Future<void> _delete(CodebaseIndexedProject project) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除代码索引'),
        content: Text(
          '将删除「${project.label}」在本机的代码索引，'
          '并清理项目根目录下的 .codebase-memory 目录。项目文件不受影响。\n\n'
          '${project.rootPath}',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey<String>('codebase-index-delete-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deleting.add(project.name));
    try {
      await ref
          .read(assistantServiceProvider)
          .codebase
          .deleteIndexedProject(project);
      if (!mounted) return;
      setState(() {
        _deleting.remove(project.name);
        _projects = _projects
            ?.where((CodebaseIndexedProject item) => item.name != project.name)
            .toList(growable: false);
      });
      NotemarkToast.show(
        context,
        '已删除「${project.label}」的代码索引',
        tone: NotemarkTone.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _deleting.remove(project.name));
      NotemarkToast.show(
        context,
        '删除失败：$error',
        tone: NotemarkTone.danger,
      );
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<CodebaseIndexedProject>? projects = _projects;
    final String subtitle = _loading
        ? '正在读取索引项目'
        : projects == null
        ? '本机 Codebase Memory 保存的索引项目'
        : '本机 Codebase Memory 保存 ${projects.length} 个索引项目；'
              '删除后项目文件不变，项目根目录下的 .codebase-memory 会一并清理';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '代码索引',
          subtitle: subtitle,
          trailing: OutlinedButton.icon(
            key: const ValueKey<String>('codebase-index-refresh'),
            onPressed: _loading ? null : _load,
            icon: const LucideIcon('refresh-cw', size: 14),
            label: const Text('刷新'),
          ),
        ),
        NotemarkPanel(
          children: <Widget>[
            if (_loading && projects == null)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.xl),
                child: Center(child: NotemarkLoading()),
              )
            else if (_error != null && projects == null)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: NotemarkBanner(
                  title: '代码索引不可用',
                  message: _error!,
                  tone: NotemarkTone.danger,
                ),
              )
            else if (projects == null || projects.isEmpty)
              const NotemarkEmptyState(
                compact: true,
                icon: LucideIcon('code'),
                tone: AppTone.teal,
                title: '本机还没有代码索引',
                message: '在项目会话或 AI 记忆图谱中打开项目后，应用会在后台建立代码索引。',
              )
            else ...<Widget>[
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: NotemarkBanner(
                    message: _error!,
                    tone: NotemarkTone.danger,
                  ),
                ),
              for (final CodebaseIndexedProject project in projects)
                _row(theme, scheme, project),
            ],
          ],
        ),
      ],
    );
  }

  Widget _row(
    ThemeData theme,
    ColorScheme scheme,
    CodebaseIndexedProject project,
  ) {
    final bool deleting = _deleting.contains(project.name);
    final String meta =
        '${project.nodes} 节点 · ${project.edges} 关系 · '
        '${_formatBytes(project.sizeBytes)}';
    return Padding(
      key: ValueKey<String>('codebase-index-${project.name}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const NotemarkIconTile(
            icon: LucideIcon('code', size: 15),
            tone: AppTone.teal,
            size: 28,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      project.label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (project.branch.isNotEmpty)
                      NotemarkPill(label: project.branch),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  project.rootPath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  meta,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (deleting)
            const Padding(
              padding: EdgeInsets.all(AppSpacing.sm),
              child: SizedBox.square(
                dimension: 18,
                child: NotemarkLoading(),
              ),
            )
          else
            IconButton(
              key: ValueKey<String>('codebase-index-delete-${project.name}'),
              tooltip: '删除索引',
              onPressed: () => _delete(project),
              visualDensity: VisualDensity.compact,
              icon: const LucideIcon('trash-2', size: 16),
            ),
        ],
      ),
    );
  }
}
