import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'aoci_graph_source.dart';
import 'assistant_memory_graph_projection.dart';

/// 图谱节点的中文种类名。
///
/// `aoci` 是还没有接入项目索引时合成的认知对象占位节点（只有对象 id）；
/// 接入索引后同名节点由 `aoci-code` / `aoci-database` 覆盖。
String memoryGraphKind(String kind) => switch (kind) {
  'project' => '项目',
  'fact' => '事实',
  'preference' => '偏好',
  'decision' => '决定',
  'module' => '模块',
  'entity' => '实体',
  'aoci-code' => '代码资产',
  'aoci-database' => '数据表',
  'aoci' => '认知对象',
  _ => '对象',
};

String memoryGraphIcon(String kind) => switch (kind) {
  'project' => 'list-tree',
  'fact' => 'file-text',
  'preference' => 'heart',
  'decision' => 'git-branch',
  'module' => 'folder',
  'entity' => 'tag',
  'aoci-code' => 'code',
  'aoci-database' => 'database',
  'aoci' => 'package',
  _ => 'circle',
};

/// 选中对象的证据与可继续探索的有向关系。
class AssistantMemoryGraphInspector extends StatelessWidget {
  const AssistantMemoryGraphInspector({
    super.key,
    required this.node,
    required this.projection,
    required this.projectLabel,
    required this.modules,
    required this.onFocus,
    required this.onClose,
    required this.onAssign,
    this.onOpenConversation,
    this.conversationTitle,
    this.conversationTargetId = '',
  });

  final AssistantMemoryGraphNode node;
  final AssistantMemoryGraphProjection projection;
  final String? projectLabel;
  final List<String> modules;
  final ValueChanged<AssistantMemoryGraphNode> onFocus;
  final VoidCallback onClose;
  final ValueChanged<String> onAssign;
  final ValueChanged<String>? onOpenConversation;

  /// 记忆绑定会话的标题；`null` 表示会话已删除（记忆仍保留会话绑定）。
  final String? conversationTitle;

  /// 打开来源会话时使用的会话 id：子代理子会话映射到父会话。
  final String conversationTargetId;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AociGraphEntry? entry = projection.entriesByNodeId[node.id];
    final List<AssistantMemoryGraphEdge> relations = projection.relationsOf(
      node.id,
    );
    final List<String> unresolved = projection.unresolvedOf(node.id);
    final AssistantMemoryRecord? record = node.record;
    final int outgoing = relations.where((edge) => edge.from == node.id).length;
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.lg),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text('证据详情', style: theme.textTheme.titleSmall),
                ),
                IconButton(
                  tooltip: '关闭详情',
                  onPressed: onClose,
                  icon: const LucideIcon('x', size: 16),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: NotemarkScrollbar(
              child: ListView.builder(
                key: ValueKey<String>(node.id),
                padding: const EdgeInsets.all(AppSpacing.lg),
                itemCount: 1 + relations.length,
                itemBuilder: (BuildContext context, int index) {
                  if (index > 0) {
                    final AssistantMemoryGraphEdge edge = relations[index - 1];
                    final bool isOutgoing = edge.from == node.id;
                    final AssistantMemoryGraphNode target =
                        projection.byId[isOutgoing ? edge.to : edge.from]!;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: LucideIcon(
                        isOutgoing ? 'arrow-right' : 'arrow-left',
                        size: 15,
                      ),
                      title: Text(
                        target.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${isOutgoing ? '指向' : '来自'} · ${edge.relation}',
                      ),
                      onTap: () => onFocus(target),
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          LucideIcon(memoryGraphIcon(node.kind), size: 15),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              memoryGraphKind(node.kind),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      AppSelectableText(
                        record?.text ?? node.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          height: 1.55,
                        ),
                      ),
                      if (entry != null) ...<Widget>[
                        _EvidenceField(
                          '对象标识',
                          entry.id,
                          mono: true,
                          copy: true,
                        ),
                        _EvidenceField('职责', entry.purpose),
                        if (entry.access.isNotEmpty && entry.access != '-')
                          _EvidenceField('公开契约', entry.access),
                        if (entry.constraint.isNotEmpty &&
                            entry.constraint != '-')
                          _EvidenceField('关键约束', entry.constraint),
                        _EvidenceField(
                          '索引出处',
                          '${entry.volumePath}:${entry.lineNumber}',
                          mono: true,
                        ),
                        if (entry.tag.isNotEmpty)
                          _EvidenceField('AOCI 标签', entry.tag, mono: true),
                        if (unresolved.isNotEmpty)
                          _EvidenceField(
                            '索引中未解析的关系',
                            unresolved.join('\n'),
                            mono: true,
                          ),
                      ] else ...<Widget>[
                        if (node.module.isNotEmpty)
                          _EvidenceField('记忆模块', node.module),
                        if (projectLabel?.isNotEmpty == true)
                          _EvidenceField('所属项目', projectLabel!),
                        if (record != null && record.entities.isNotEmpty)
                          _EvidenceField('记忆实体', record.entities.join('、')),
                        if (record != null && record.objectRefs.isNotEmpty)
                          _EvidenceField(
                            '项目认知对象引用',
                            record.objectRefs.join('、'),
                            mono: true,
                          ),
                        if (record?.kind == AssistantMemoryKind.decision &&
                            record!.objectRefs.isNotEmpty)
                          const _EvidenceField(
                            'AOCI 异议',
                            '这是针对项目认知对象的用户决定或异议。',
                          ),
                        if (record != null && record.createdMs > 0)
                          _EvidenceField(
                            '保存日期',
                            MaterialLocalizations.of(context).formatShortDate(
                              DateTime.fromMillisecondsSinceEpoch(
                                record.createdMs,
                              ),
                            ),
                          ),
                        if (record != null)
                          _EvidenceField('记忆标识', record.id, mono: true),
                        if (record != null) ...<Widget>[
                          if (node.conversationId.isEmpty)
                            const _EvidenceField('来源会话', '未绑定会话')
                          else ...<Widget>[
                            // 会话已删除时记忆仍保留绑定，但不再提供打开入口。
                            _EvidenceField(
                              '来源会话',
                              conversationTitle ?? '已删除会话',
                            ),
                            if (conversationTitle != null &&
                                onOpenConversation != null)
                              TextButton.icon(
                                onPressed: () => onOpenConversation!(
                                  conversationTargetId.isEmpty
                                      ? node.conversationId
                                      : conversationTargetId,
                                ),
                                icon: const LucideIcon(
                                  'message-circle',
                                  size: 15,
                                ),
                                label: const Text('打开来源会话'),
                              ),
                          ],
                        ],
                        if (record != null)
                          PopupMenuButton<String>(
                            tooltip: '手动调整记忆归属',
                            onSelected: onAssign,
                            itemBuilder: (BuildContext context) =>
                                <PopupMenuEntry<String>>[
                                  CheckedPopupMenuItem(
                                    value: '',
                                    checked: node.module.isEmpty,
                                    child: const Text('未归属'),
                                  ),
                                  for (final String module in modules)
                                    CheckedPopupMenuItem(
                                      value: module,
                                      checked: node.module == module,
                                      child: Text(
                                        module,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: AppSpacing.sm,
                              ),
                              child: Row(
                                children: <Widget>[
                                  LucideIcon('folder', size: 15),
                                  SizedBox(width: AppSpacing.sm),
                                  Expanded(child: Text('调整模块归属')),
                                  LucideIcon('chevron-down', size: 14),
                                ],
                              ),
                            ),
                          ),
                      ],
                      const SizedBox(height: AppSpacing.lg),
                      const Divider(),
                      const SizedBox(height: AppSpacing.md),
                      Text('关系', style: theme.textTheme.titleSmall),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        relations.isEmpty
                            ? '此对象没有可解析的关系。'
                            : '被指向 ${relations.length - outgoing} · 指向 $outgoing',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EvidenceField extends StatelessWidget {
  const _EvidenceField(
    this.label,
    this.value, {
    this.mono = false,
    this.copy = false,
  });

  final String label;
  final String value;
  final bool mono;
  final bool copy;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (copy)
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(label, style: theme.textTheme.labelMedium),
                ),
                IconButton(
                  tooltip: '复制对象标识',
                  visualDensity: VisualDensity.compact,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(const SnackBar(content: Text('已复制对象标识')));
                  },
                  icon: const LucideIcon('copy', size: 14),
                ),
              ],
            )
          else
            Text(label, style: theme.textTheme.labelMedium),
          const SizedBox(height: AppSpacing.xs),
          AppSelectableText(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.55,
              fontFamily: mono ? NotemarkTheme.monoFont : null,
              fontFamilyFallback: mono ? NotemarkTheme.monoFallback : null,
            ),
          ),
        ],
      ),
    );
  }
}
