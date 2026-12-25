import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../remote_files/remote_files_launch.dart';
import '../remote_files/remote_files_providers.dart';
import 'terminal_launch.dart';
import 'terminal_page_session_list.dart';
import 'terminal_providers.dart';
import 'terminal_reconnect.dart';
import 'terminal_session.dart';
import 'terminal_view.dart';

/// 终端页：会话画面与工具条。
///
/// 会话列表由外壳的左侧导航面板承载（[TerminalSessionList]），这里只渲染
/// 当前会话的画面；没有会话时给出新建入口。会话保存在全局 provider 里，
/// 切换工作台标签、离开页面都不会结束进程，只有「关闭会话」或退出应用才结束。
class TerminalPage extends ConsumerStatefulWidget {
  const TerminalPage({super.key});

  @override
  ConsumerState<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends ConsumerState<TerminalPage> {
  final GlobalKey _emptyStateAnchor = GlobalKey();

  Future<void> _newTerminal() =>
      TerminalLaunch.openTypeMenu(context, ref, anchorKey: _emptyStateAnchor);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TerminalSessionsState sessions = ref.watch(terminalSessionsProvider);
    final TerminalSession? active = sessions.active;
    return ColoredBox(
      color: scheme.surfaceContainerLowest,
      child: active == null
          ? _buildEmptyState(theme)
          : _buildMain(active, sessions),
    );
  }

  Widget _buildMain(TerminalSession active, TerminalSessionsState sessions) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SessionToolbar(
          session: active,
          onFiles: active.sshHost == null
              ? null
              : () => unawaited(
                  RemoteFilesLaunch.connectSaved(
                    context,
                    ref,
                    connectionFromSshHost(active.sshHost!),
                  ),
                ),
          onClear: () {
            active.clearScreen();
          },
          onCopyAll: () async {
            final String text = active.copyText.trimRight();
            if (text.trim().isEmpty) {
              NotemarkToast.show(context, '当前终端没有可复制的输出。');
              return;
            }
            await Clipboard.setData(ClipboardData(text: text));
            if (mounted) {
              NotemarkToast.show(
                context,
                '已复制全部输出（${text.length} 个字符）',
                tone: NotemarkTone.success,
              );
            }
          },
          onClose: () =>
              ref.read(terminalSessionsProvider.notifier).close(active.id),
          onReconnect: () => unawaited(active.reconnectNow()),
        ),
        // 失败提示收起时高度归零、展开时淡入，不抢占终端画面。
        NotemarkAnimatedExpand(
          expanded: active.status == TerminalSessionStatus.failed,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              0,
            ),
            child: NotemarkBanner(
              tone: NotemarkTone.danger,
              icon: const LucideIcon('circle-alert'),
              message: active.errorMessage ?? '启动失败。',
            ),
          ),
        ),
        Expanded(
          // 会话切换时整块画面淡入；所有会话仍挂载在同一个 IndexedStack 里，
          // 只做透明度过渡，不重建终端视图、不打断 VT 渲染。
          child: _ActiveSessionFade(
            sessionId: active.id,
            child: IndexedStack(
              index: sessions.sessions.indexOf(active),
              sizing: StackFit.expand,
              children: <Widget>[
                for (final TerminalSession session in sessions.sessions)
                  TerminalView(
                    key: ValueKey<String>(session.id),
                    session: session,
                    selected: session.id == active.id,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
    return NotemarkEmptyState(
      icon: const LucideIcon('terminal'),
      title: '还没有终端',
      message: '从左侧新建终端或在已保存的连接里选一台主机；也可在这里选择一种终端类型开始。',
      action: FilledButton.icon(
        key: _emptyStateAnchor,
        onPressed: _newTerminal,
        icon: const LucideIcon('plus', size: 16),
        label: const Text('新建终端'),
      ),
    );
  }
}

enum _SessionAction { clear, copy, close }

class _SessionToolbar extends StatelessWidget {
  const _SessionToolbar({
    required this.session,
    required this.onClear,
    required this.onFiles,
    required this.onCopyAll,
    required this.onClose,
    required this.onReconnect,
  });

  final TerminalSession session;
  final VoidCallback onClear;
  final VoidCallback? onFiles;
  final Future<void> Function() onCopyAll;
  final VoidCallback onClose;

  /// SSH 会话断线后的手动重连：自动重连用尽次数或用户不想等待时使用。
  final VoidCallback onReconnect;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    // 重连优先于退出状态：断线时 ssh 已经退出，但用户看到的关键信息是
    // 「正在第几次重连」，否则会以为终端再也起不来了。
    final TerminalReconnectState reconnect = session.reconnectState;
    final Color tone = reconnect.phase == TerminalReconnectPhase.failed
        ? scheme.error
        : switch (reconnect.phase) {
            TerminalReconnectPhase.waiting ||
            TerminalReconnectPhase.connecting => scheme.tertiary,
            _ => switch (session.status) {
              TerminalSessionStatus.running => AppPalette.darkSuccess,
              TerminalSessionStatus.failed => scheme.error,
              TerminalSessionStatus.starting => scheme.tertiary,
              TerminalSessionStatus.exited => scheme.onSurfaceVariant,
            },
          };
    final String statusLabel = switch (reconnect.phase) {
      TerminalReconnectPhase.waiting => '等待重连 · 第 ${reconnect.attempt} 次',
      TerminalReconnectPhase.connecting => '重连中',
      TerminalReconnectPhase.failed => '重连失败',
      TerminalReconnectPhase.idle => switch (session.status) {
        TerminalSessionStatus.running => '运行中',
        TerminalSessionStatus.failed => '启动失败',
        TerminalSessionStatus.starting => '启动中',
        TerminalSessionStatus.exited =>
          session.exitCode == null ? '已退出' : '已退出 · 代码 ${session.exitCode}',
      },
    };
    final owner = session.agentControlled
        ? 'AI 控制 · 只读'
        : session.isAgentOwned
        ? '用户控制 · AI 可查看'
        : session.origin == TerminalOrigin.agent
        ? '用户独立控制'
        : '';
    final label = owner.isEmpty ? statusLabel : '$statusLabel · $owner';
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      decoration: BoxDecoration(
        color: context.surfaces.chrome,
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.onSurface.withValues(
              alpha: Theme.of(context).brightness == Brightness.light
                  ? 0.07
                  : 0.06,
            ),
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact =
              constraints.maxWidth <
              MediaQuery.textScalerOf(context).scale(540);
          return Row(
            children: <Widget>[
              if (compact)
                Expanded(
                  child: Tooltip(
                    message: '${session.title} · $label',
                    child: Text(
                      owner.isEmpty ? statusLabel : owner,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: tone),
                    ),
                  ),
                )
              else ...[
                LucideIcon(
                  session.kind.icon,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    session.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    session.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFamily: NotemarkTheme.monoFont,
                      fontFamilyFallback: NotemarkTheme.monoFallback,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                NotemarkFadeSwitcher(
                  alignment: Alignment.centerLeft,
                  slideOffset: 0.08,
                  child: KeyedSubtree(
                    key: ValueKey<String>(label),
                    child: NotemarkPill(
                      label: label,
                      tone: tone,
                      toned: true,
                      icon: const LucideIcon('circle'),
                    ),
                  ),
                ),
                const Spacer(),
              ],
              if (session.agentControlled &&
                  (!session.hasEnded || session.isSsh))
                Tooltip(
                  message: '接管后程序继续运行，AI 仍可查看屏幕。可随时断开 AI 关联。',
                  child: FilledButton(
                    key: const ValueKey<String>('terminal-take-over'),
                    onPressed: session.markUserControl,
                    child: const Text('接管'),
                  ),
                ),
              if (session.userControlled && session.isAgentOwned)
                IconButton(
                  tooltip: '断开 AI 关联',
                  onPressed: session.releaseToUser,
                  icon: const LucideIcon('unlink', size: 16),
                ),
              if (session.userControlled &&
                  session.isSsh &&
                  (session.status == TerminalSessionStatus.exited ||
                      session.status == TerminalSessionStatus.failed))
                TextButton.icon(
                  key: const ValueKey<String>('terminal-reconnect'),
                  onPressed: onReconnect,
                  icon: const LucideIcon('refresh-cw', size: 14),
                  label: const Text('重连'),
                ),
              if (onFiles != null)
                IconButton(
                  key: const ValueKey<String>('terminal-remote-files'),
                  tooltip: '远程文件',
                  onPressed: onFiles,
                  icon: const LucideIcon('folder-open', size: 16),
                ),
              if (session.userControlled)
                PopupMenuButton<Object>(
                  tooltip: compact ? '终端操作' : '输入法与剪贴板',
                  icon: LucideIcon(compact ? 'ellipsis' : 'keyboard', size: 16),
                  onSelected: (value) {
                    if (value is _SessionAction) {
                      switch (value) {
                        case _SessionAction.clear:
                          onClear();
                        case _SessionAction.copy:
                          unawaited(onCopyAll());
                        case _SessionAction.close:
                          onClose();
                      }
                    } else if (value is TerminalImeMode) {
                      session.setInputOptions(mode: value);
                    } else if (value is bool) {
                      session.setInputOptions(clipboard: value);
                    }
                  },
                  itemBuilder: (context) => [
                    if (compact) ...[
                      const PopupMenuItem<Object>(
                        value: _SessionAction.copy,
                        child: Text('复制全部输出'),
                      ),
                      const PopupMenuItem<Object>(
                        value: _SessionAction.clear,
                        child: Text('清空屏幕'),
                      ),
                      const PopupMenuItem<Object>(
                        value: _SessionAction.close,
                        child: Text('关闭会话'),
                      ),
                      const PopupMenuDivider(),
                    ],
                    const PopupMenuItem<Object>(
                      enabled: false,
                      child: Text('输入法候选窗位置'),
                    ),
                    for (final mode in TerminalImeMode.values)
                      CheckedPopupMenuItem<Object>(
                        value: mode,
                        checked: session.imeMode == mode,
                        child: Text(mode.label),
                      ),
                    const PopupMenuDivider(),
                    CheckedPopupMenuItem<Object>(
                      value: !session.allowClipboardWrite,
                      checked: session.allowClipboardWrite,
                      child: const Text('允许当前会话写入剪贴板'),
                    ),
                  ],
                ),
              if (!compact && session.userControlled)
                IconButton(
                  tooltip: '清空屏幕',
                  onPressed: onClear,
                  icon: const LucideIcon('eraser', size: 16),
                ),
              if (!compact || session.agentControlled)
                IconButton(
                  tooltip: '复制全部输出',
                  onPressed: () => onCopyAll(),
                  icon: const LucideIcon('copy', size: 16),
                ),
              if ((!compact && session.userControlled) ||
                  (session.agentControlled && session.hasEnded))
                IconButton(
                  tooltip: '关闭会话',
                  onPressed: onClose,
                  icon: const LucideIcon('x', size: 16),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// 会话切换的淡入容器：会话 id 变化时从透明过渡到不透明。
///
/// 子件（IndexedStack）不被重新挂载，终端视图的滚动、光标与 VT 状态都不受影响，
/// 过渡只改透明度；减少动态效果时直接跳到终态。
class _ActiveSessionFade extends StatefulWidget {
  const _ActiveSessionFade({required this.sessionId, required this.child});

  final String sessionId;
  final Widget child;

  @override
  State<_ActiveSessionFade> createState() => _ActiveSessionFadeState();
}

class _ActiveSessionFadeState extends State<_ActiveSessionFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: AppDuration.easeEnter,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = AppMotion.of(context, AppDuration.fast);
  }

  @override
  void didUpdateWidget(covariant _ActiveSessionFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionId == widget.sessionId) return;
    _controller.duration = AppMotion.of(context, AppDuration.fast);
    if (_controller.duration == Duration.zero) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(opacity: _curve, child: widget.child);
  }
}
