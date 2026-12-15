import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// Token 用量视图：总量构成、关键指标与按模型排行。
///
/// 自身不滚动，由外层滚动区包裹；数据来自当前数据空间仍然存在的会话，
/// 会话删除后它的用量会随聚合结果一起消失。
class AssistantTokenUsageView extends StatelessWidget {
  const AssistantTokenUsageView({super.key, required this.report});

  final AssistantTokenUsageReport report;

  @override
  Widget build(BuildContext context) {
    if (report.total.requests == 0) {
      return const NotemarkEmptyState(
        icon: LucideIcon('chart-no-axes-combined'),
        title: '还没有 Token 用量',
        message:
            '与 AI 对话产生用量后，这里会按总量、构成与模型汇总。'
            '删除会话时，它贡献的用量也会一并消失。',
        compact: true,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _UsageHero(
          total: report.total,
          usageConversations: report.usageConversations,
        ),
        const SizedBox(height: AppSpacing.lg),
        _UsageMetrics(report: report),
        const SizedBox(height: AppSpacing.lg),
        _ModelBreakdown(report: report),
      ],
    );
  }
}

/// 总览卡：总消耗大字、请求与会话覆盖，输入/输出构成条与图例。
class _UsageHero extends StatelessWidget {
  const _UsageHero({required this.total, required this.usageConversations});

  final AssistantTokenUsage total;
  final int usageConversations;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final int billable = total.totalTokens;
    final double promptShare = billable <= 0
        ? 0
        : total.promptTokens / billable;
    final double completionShare = billable <= 0
        ? 0
        : total.completionTokens / billable;
    final bool cacheReported =
        total.cachedTokens > 0 || total.cacheWriteTokens > 0;
    return NotemarkCard(
      elevated: true,
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final Widget heading = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const NotemarkIconTile(
                    icon: LucideIcon('chart-no-axes-combined'),
                    tone: AppTone.blue,
                    size: 38,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '总消耗',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: <Widget>[
                              Text(
                                _compactNumber(billable),
                                maxLines: 1,
                                style: theme.textTheme.displaySmall?.copyWith(
                                  fontSize: 34,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.6,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Text(
                                'tokens',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '${_formatInt(billable)} tokens · '
                          '${_formatInt(total.requests)} 次请求 · '
                          '$usageConversations 个会话',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: AppTextSize.footnote,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final Widget aside = NotemarkPill(
                label:
                    '平均 ${_compactNumber(total.averageTokensPerRequest.round())} / 次',
                toned: true,
              );
              if (constraints.maxWidth < 430) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    heading,
                    const SizedBox(height: AppSpacing.sm),
                    aside,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: heading),
                  const SizedBox(width: AppSpacing.md),
                  aside,
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.xl),
          _CompositionBar(promptShare: promptShare),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.xl,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              _UsageLegend(
                color: AppToneColor.of(AppTone.blue, theme.brightness),
                label: '输入',
                value: _compactNumber(total.promptTokens),
                share: _percent(promptShare),
              ),
              _UsageLegend(
                color: AppToneColor.of(AppTone.green, theme.brightness),
                label: '输出',
                value: _compactNumber(total.completionTokens),
                share: _percent(completionShare),
              ),
              if (cacheReported)
                _UsageLegend(
                  color: AppToneColor.of(AppTone.teal, theme.brightness),
                  label: '缓存命中',
                  value: _compactNumber(total.cachedTokens),
                  share: _percent(total.cacheHitRate),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 输入/输出构成条：品牌色占输入比例，绿色占输出比例。
class _CompositionBar extends StatelessWidget {
  const _CompositionBar({required this.promptShare});

  /// 输入占计费总量的比例，0–1。
  final double promptShare;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color promptColor = AppToneColor.of(AppTone.blue, theme.brightness);
    final Color completionColor = AppToneColor.of(
      AppTone.green,
      theme.brightness,
    );
    final double factor = promptShare.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.xs),
      child: SizedBox(
        height: 10,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ColoredBox(color: completionColor),
            if (factor > 0)
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: factor,
                child: ColoredBox(color: promptColor),
              ),
            if (factor <= 0) ColoredBox(color: context.surfaces.sunken),
          ],
        ),
      ),
    );
  }
}

/// 构成图例：色点、名称、数值与占比。
class _UsageLegend extends StatelessWidget {
  const _UsageLegend({
    required this.color,
    required this.label,
    required this.value,
    required this.share,
  });

  final Color color;
  final String label;
  final String value;
  final String share;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(AppRadius.xs),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: AppTextSize.footnote,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Text(
          value,
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Text(
          share,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: AppTextSize.footnote,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 三张关键指标卡：请求、上下文规模与缓存命中。
class _UsageMetrics extends StatelessWidget {
  const _UsageMetrics({required this.report});

  final AssistantTokenUsageReport report;

  @override
  Widget build(BuildContext context) {
    final AssistantTokenUsage total = report.total;
    final bool cacheReported =
        total.cachedTokens > 0 || total.cacheWriteTokens > 0;
    final List<Widget> cards = <Widget>[
      _UsageMetric(
        icon: const LucideIcon('activity'),
        tone: AppTone.indigo,
        label: '请求次数',
        value: _formatInt(total.requests),
        footnote:
            '平均 ${_compactNumber(total.averageTokensPerRequest.round())}'
            ' tokens / 次',
      ),
      _UsageMetric(
        icon: const LucideIcon('columns-3'),
        tone: AppTone.blue,
        label: '上下文 Tokens',
        value: _compactNumber(total.contextTokens),
        footnote: cacheReported
            ? '输入 ${_compactNumber(total.promptTokens)} · '
                  '缓存 ${_compactNumber(total.cachedTokens + total.cacheWriteTokens)}'
            : '非缓存输入 ${_compactNumber(total.promptTokens)}',
      ),
      _UsageMetric(
        icon: const LucideIcon('zap'),
        tone: AppTone.teal,
        label: '缓存命中率',
        value: cacheReported ? _percent(total.cacheHitRate) : '—',
        footnote: cacheReported
            ? '命中 ${_compactNumber(total.cachedTokens)} · '
                  '写入 ${_compactNumber(total.cacheWriteTokens)}'
            : '供应商未上报缓存',
      ),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth < 560) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int index = 0; index < cards.length; index += 1) ...<Widget>[
                if (index > 0) const SizedBox(height: AppSpacing.md),
                cards[index],
              ],
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int index = 0; index < cards.length; index += 1) ...<Widget>[
                if (index > 0) const SizedBox(width: AppSpacing.md),
                Expanded(child: cards[index]),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _UsageMetric extends StatelessWidget {
  const _UsageMetric({
    required this.icon,
    required this.tone,
    required this.label,
    required this.value,
    required this.footnote,
  });

  final Widget icon;
  final AppTone tone;
  final String label;
  final String value;
  final String footnote;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkCard(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              NotemarkIconTile(icon: icon, tone: tone, size: 26),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.2,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            footnote,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: AppTextSize.footnote,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 按模型排行：名次、占比、份额条与请求/输入/输出明细。
class _ModelBreakdown extends StatelessWidget {
  const _ModelBreakdown({required this.report});

  final AssistantTokenUsageReport report;

  @override
  Widget build(BuildContext context) {
    final List<MapEntry<String, AssistantTokenUsage>> entries = report
        .byModel
        .entries
        .toList(growable: false);
    final int total = report.total.totalTokens;
    return NotemarkSectionCard(
      title: '按模型',
      subtitle: '共 ${entries.length} 个模型 · 按消耗总量排序',
      contentPadding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int index = 0; index < entries.length; index += 1) ...<Widget>[
            if (index > 0) const SizedBox(height: AppSpacing.sm),
            _ModelRow(
              index: index,
              name: entries[index].key,
              usage: entries[index].value,
              totalTokens: total,
            ),
          ],
        ],
      ),
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    required this.index,
    required this.name,
    required this.usage,
    required this.totalTokens,
  });

  final int index;
  final String name;
  final AssistantTokenUsage usage;
  final int totalTokens;

  /// 名次色轮：同一行在深浅主题下保持可辨且不与含义色冲突。
  static const List<AppTone> _tones = <AppTone>[
    AppTone.blue,
    AppTone.purple,
    AppTone.teal,
    AppTone.green,
    AppTone.orange,
    AppTone.indigo,
    AppTone.pink,
    AppTone.red,
  ];

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    final AppTone tone = _tones[index % _tones.length];
    final Color color = AppToneColor.of(tone, theme.brightness);
    final double share = totalTokens <= 0 ? 0 : usage.totalTokens / totalTokens;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: surfaces.subtle,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: surfaces.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${index + 1}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: AppTextSize.footnote,
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              NotemarkPill(label: _percent(share), tone: color, toned: true),
              const SizedBox(width: AppSpacing.sm),
              Text(
                _compactNumber(usage.totalTokens),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'tokens',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: AppTextSize.footnote,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _ShareBar(share: share, color: color),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '${_formatInt(usage.requests)} 次 · '
            '输入 ${_compactNumber(usage.promptTokens)} · '
            '输出 ${_compactNumber(usage.completionTokens)}'
            '${usage.cachedTokens > 0 ? ' · 缓存 ${_compactNumber(usage.cachedTokens)}' : ''}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: AppTextSize.footnote,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 份额条：底色为色调浅层，前景按占比填充。
class _ShareBar extends StatelessWidget {
  const _ShareBar({required this.share, required this.color});

  final double share;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.xs),
      child: SizedBox(
        height: 6,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ColoredBox(color: color.withValues(alpha: 0.12)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: share.clamp(0.0, 1.0),
              child: ColoredBox(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// 千分位整数。
String _formatInt(int value) {
  final String digits = value.toString();
  final StringBuffer buffer = StringBuffer();
  for (int index = 0; index < digits.length; index += 1) {
    if (index > 0 && (digits.length - index) % 3 == 0) {
      buffer.write(',');
    }
    buffer.write(digits[index]);
  }
  return buffer.toString();
}

/// 大数简写：B / M / K，保留一位小数并去掉无意义的 .0。
String _compactNumber(num value) {
  final num abs = value.abs();
  if (abs >= 1000000000) {
    return '${_trimDecimal(value / 1000000000)}B';
  }
  if (abs >= 1000000) {
    return '${_trimDecimal(value / 1000000)}M';
  }
  if (abs >= 10000) {
    return '${_trimDecimal(value / 1000)}K';
  }
  return _formatInt(value.round());
}

String _trimDecimal(num value) {
  final String text = value.toDouble().toStringAsFixed(1);
  return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
}

/// 百分比：整数位保留、十位以下保留一位小数，极小值标为 <0.1%。
String _percent(double ratio) {
  if (!ratio.isFinite || ratio <= 0) return '0%';
  final double percent = ratio * 100;
  if (percent < 0.1) return '<0.1%';
  final String text = percent.toStringAsFixed(percent >= 10 ? 0 : 1);
  return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text}%';
}
