import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

/// 同时查看协议原文与已持久化的原生消息链。
class AssistantWireHistoryDialog extends StatefulWidget {
  const AssistantWireHistoryDialog({
    required this.service,
    required this.spaceId,
    required this.conversationId,
    super.key,
  });
  final AssistantService service;
  final String spaceId;
  final String conversationId;

  @override
  State<AssistantWireHistoryDialog> createState() =>
      _AssistantWireHistoryDialogState();
}

class _AssistantWireHistoryDialogState
    extends State<AssistantWireHistoryDialog> {
  List<AssistantWireRecord>? _records;
  List<AssistantMessage> _messages = <AssistantMessage>[];
  String? _error;

  /// 单条报文只渲染这一段；报文正文可能随对话历史增长到 MB 级。
  static const int _maxPreviewChars = 64 * 1024;

  String _jsonPreview(Object value) {
    final String raw = jsonEncode(value);
    final String text = raw.length <= _maxPreviewChars
        ? const JsonEncoder.withIndent('  ').convert(value)
        : raw;
    if (text.length <= _maxPreviewChars) return text;
    return '${text.substring(0, _maxPreviewChars)}\n'
        '…（已截断 ${text.length - _maxPreviewChars} 字符；完整内容请使用「导出报文 JSONL」）';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final List<AssistantWireRecord> records = await widget.service
          .wireHistory(widget.spaceId, widget.conversationId);
      final List<AssistantMessage> messages = await widget.service.messages(
        widget.spaceId,
        widget.conversationId,
      );
      if (mounted) {
        setState(() {
          _records = records;
          _messages = messages;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _export() async {
    final FileSaveLocation? target = await getSaveLocation(
      suggestedName: 'assistant-wire.jsonl',
    );
    if (target == null) return;
    try {
      final String text = (_records ?? const <AssistantWireRecord>[])
          .map((AssistantWireRecord record) => jsonEncode(record.toJson()))
          .join('\n');
      await XFile.fromData(
        utf8.encode('$text\n'),
        mimeType: 'application/x-ndjson',
        name: 'assistant-wire.jsonl',
      ).saveTo(target.path);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('原始报文已导出：${target.path}')));
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _clear() async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('清空当前会话报文？'),
        content: const Text('删除已留存的 HTTP 请求和响应。会话消息、工具链和导出文件保留。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空报文'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.service.clearWireHistory(
        widget.spaceId,
        widget.conversationId,
      );
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('原始报文与调用记录'),
    content: SizedBox(
      width: 850,
      height: 560,
      child: _error != null
          ? AppSelectableText(_error!)
          : _records == null
          ? const Center(child: NotemarkLoading())
          : DefaultTabController(
              length: 2,
              child: Column(
                children: <Widget>[
                  const NotemarkTabBar(
                    isScrollable: false,
                    tabs: <Widget>[
                      Tab(height: 40, text: 'HTTP 原始报文'),
                      Tab(height: 40, text: '消息与工具链'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: <Widget>[
                        _records!.isEmpty
                            ? const Center(
                                child: Text('暂无协议报文。Pi 在本地留存有长度限制的请求正文和执行摘要。'),
                              )
                            : NotemarkScrollbar(
                                child: ListView.builder(
                                  // 内容右侧留出滚动条间距，拇指不压住展开箭头。
                                  padding: const EdgeInsets.only(
                                    right: AppScrollbar.gap,
                                  ),
                                  itemCount: _records!.length,
                                  itemBuilder: (BuildContext context, int index) {
                                    final AssistantWireRecord record =
                                        _records![index];
                                    return ExpansionTile(
                                      title: Text(
                                        '${index + 1}. ${record.method} · ${record.statusCode ?? record.diagnostics?['stopReason'] ?? '连接失败'}',
                                      ),
                                      subtitle: Text(record.url),
                                      children: <Widget>[
                                        Padding(
                                          padding: const EdgeInsets.all(12),
                                          child: Align(
                                            alignment: Alignment.centerLeft,
                                            child: AppSelectableText(
                                              _jsonPreview(record.toJson()),
                                              style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 12,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                        NotemarkScrollbar(
                          child: ListView.builder(
                            // 内容右侧留出滚动条间距，拇指不压住展开箭头。
                            padding: const EdgeInsets.only(
                              right: AppScrollbar.gap,
                            ),
                            itemCount: _messages.length,
                            itemBuilder: (BuildContext context, int index) {
                              final AssistantMessage message = _messages[index];
                              return ExpansionTile(
                                title: Text(
                                  '${index + 1}. ${message.role.name}${message.toolName.isEmpty ? '' : ' · ${message.toolName}'}',
                                ),
                                subtitle: Text(
                                  message.content,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                children: <Widget>[
                                  Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: AppSelectableText(
                                        _jsonPreview(message.toJson()),
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    ),
    actions: <Widget>[
      TextButton.icon(
        onPressed: _records == null || _records!.isEmpty ? null : _export,
        icon: const LucideIcon('download'),
        label: const Text('导出报文 JSONL'),
      ),
      TextButton.icon(
        onPressed: _records == null || _records!.isEmpty ? null : _clear,
        icon: const LucideIcon('download'),
        label: const Text('清空报文'),
      ),
      TextButton(onPressed: _load, child: const Text('刷新')),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}
