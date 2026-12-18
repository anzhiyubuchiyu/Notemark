import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

/// 添加或编辑单个 MCP 服务的二级界面。
class AssistantMcpServerEditorDialog extends StatefulWidget {
  const AssistantMcpServerEditorDialog({
    super.key,
    required this.service,
    this.server,
  });

  final AssistantService service;
  final AssistantMcpServer? server;

  @override
  State<AssistantMcpServerEditorDialog> createState() =>
      _AssistantMcpServerEditorDialogState();
}

class _AssistantMcpServerEditorDialogState
    extends State<AssistantMcpServerEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _target;
  late final TextEditingController _details;
  late final TextEditingController _environment;
  late AssistantMcpTransportKind _transport;
  bool _testing = false;
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();
    final AssistantMcpServer? server = widget.server;
    _name = TextEditingController(text: server?.name ?? '');
    _transport = server?.transport ?? AssistantMcpTransportKind.stdio;
    _target = TextEditingController(
      text: _transport == AssistantMcpTransportKind.stdio
          ? (server?.command ?? '')
          : (server?.baseUrl ?? ''),
    );
    _details = TextEditingController(
      text: _transport == AssistantMcpTransportKind.stdio
          ? (server?.arguments ?? const <String>[]).join('\n')
          : (server?.headers ?? const <String, String>{}).entries
                .map(
                  (MapEntry<String, String> entry) =>
                      '${entry.key}: ${entry.value}',
                )
                .join('\n'),
    );
    _environment = TextEditingController(
      text: (server?.environment ?? const <String, String>{}).entries
          .map(
            (MapEntry<String, String> entry) => '${entry.key}=${entry.value}',
          )
          .join('\n'),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    _details.dispose();
    _environment.dispose();
    super.dispose();
  }

  ({AssistantMcpServer? server, String? error}) _compose() {
    final String name = _name.text.trim();
    final String target = _target.text.trim();
    if (name.isEmpty || target.isEmpty) {
      return (server: null, error: '请填写名称与命令或地址。');
    }
    final List<String> details = const LineSplitter()
        .convert(_details.text)
        .map((String line) => line.trim())
        .where((String line) => line.isNotEmpty)
        .toList();
    final Map<String, String> headers = <String, String>{};
    if (_transport == AssistantMcpTransportKind.http) {
      for (final String line in details) {
        final int colon = line.indexOf(':');
        if (colon <= 0) {
          return (server: null, error: 'HTTP 请求头请按每行「名称: 值」填写。');
        }
        headers[line.substring(0, colon).trim()] = line
            .substring(colon + 1)
            .trim();
      }
    }
    final Map<String, String> environment = <String, String>{};
    if (_transport == AssistantMcpTransportKind.stdio) {
      final List<String> lines = const LineSplitter()
          .convert(_environment.text)
          .map((String line) => line.trim())
          .where((String line) => line.isNotEmpty)
          .toList();
      for (final String line in lines) {
        final int equals = line.indexOf('=');
        final String key = equals <= 0 ? '' : line.substring(0, equals).trim();
        if (key.isEmpty) {
          return (server: null, error: '环境变量请按每行「名称=值」填写。');
        }
        environment[key] = line.substring(equals + 1).trim();
      }
    }
    final AssistantMcpServer? existing = widget.server;
    return (
      server: AssistantMcpServer(
        id: existing?.id ?? 'mcp-${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        transport: _transport,
        command: _transport == AssistantMcpTransportKind.stdio ? target : '',
        arguments: _transport == AssistantMcpTransportKind.stdio
            ? details
            : const <String>[],
        baseUrl: _transport == AssistantMcpTransportKind.http ? target : '',
        headers: _transport == AssistantMcpTransportKind.http
            ? headers
            : const <String, String>{},
        environment: environment,
        fullAccess: existing?.fullAccess ?? false,
        exposure: existing?.exposure ?? AssistantMcpExposure.direct,
      ),
      error: null,
    );
  }

  Future<void> _test() async {
    final ({AssistantMcpServer? server, String? error}) result = _compose();
    final AssistantMcpServer? server = result.server;
    if (server == null) {
      setState(() => _error = result.error);
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _message = null;
    });
    try {
      final List<AssistantMcpTool> tools = await widget.service.testMcpServer(
        server,
      );
      if (!mounted) return;
      setState(() => _message = '连接成功：${tools.length} 个工具');
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _save() {
    final ({AssistantMcpServer? server, String? error}) result = _compose();
    final AssistantMcpServer? server = result.server;
    if (server == null) {
      setState(() => _error = result.error);
      return;
    }
    Navigator.of(context).pop(server);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool editing = widget.server != null;
    return AlertDialog(
      title: Text(editing ? '编辑 MCP' : '添加 MCP'),
      content: SizedBox(
        width: 520,
        child: NotemarkScrollbar(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: AppScrollbar.gap),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '启动本地进程请选择 STDIO，已有服务地址请选择 HTTP。工具调用方式可在服务列表中设置。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _name,
                  decoration: const InputDecoration(
                    labelText: '名称',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<AssistantMcpTransportKind>(
                  initialValue: _transport,
                  decoration: const InputDecoration(
                    labelText: '连接方式',
                    border: OutlineInputBorder(),
                  ),
                  items: const <DropdownMenuItem<AssistantMcpTransportKind>>[
                    DropdownMenuItem<AssistantMcpTransportKind>(
                      value: AssistantMcpTransportKind.stdio,
                      child: Text('STDIO · 本地进程'),
                    ),
                    DropdownMenuItem<AssistantMcpTransportKind>(
                      value: AssistantMcpTransportKind.http,
                      child: Text('HTTP · 服务地址'),
                    ),
                  ],
                  onChanged: (AssistantMcpTransportKind? value) {
                    if (value == null) return;
                    setState(() {
                      _transport = value;
                      _target.clear();
                      _details.clear();
                      _environment.clear();
                      _error = null;
                    });
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _target,
                  decoration: InputDecoration(
                    labelText: _transport == AssistantMcpTransportKind.stdio
                        ? '可执行程序'
                        : '服务地址',
                    hintText: _transport == AssistantMcpTransportKind.stdio
                        ? '例如 npx'
                        : '例如 https://example.com/mcp',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                NotemarkTextArea(
                  controller: _details,
                  minLines: 2,
                  maxLines: 4,
                  contentPadding: const EdgeInsets.fromLTRB(
                    10,
                    8,
                    AppScrollbar.gap,
                    8,
                  ),
                  decoration: InputDecoration(
                    labelText: _transport == AssistantMcpTransportKind.stdio
                        ? '启动参数（每行一个，可选）'
                        : 'HTTP 请求头（每行名称: 值，可选）',
                    hintText: _transport == AssistantMcpTransportKind.stdio
                        ? null
                        : '例如 Authorization: Bearer <令牌>',
                    border: const OutlineInputBorder(),
                  ),
                ),
                // 环境变量只对 stdio 有意义：HTTP 服务不启动进程。
                if (_transport == AssistantMcpTransportKind.stdio) ...<Widget>[
                  const SizedBox(height: 12),
                  NotemarkTextArea(
                    key: const ValueKey<String>('mcp-editor-env'),
                    controller: _environment,
                    minLines: 2,
                    maxLines: 4,
                    contentPadding: const EdgeInsets.fromLTRB(
                      10,
                      8,
                      AppScrollbar.gap,
                      8,
                    ),
                    decoration: const InputDecoration(
                      labelText: '环境变量（每行名称=值，可选）',
                      hintText: '例如 API_KEY=abc123',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
                // 测试结果与错误按行展开收起：出现时对话框高度平滑变化。
                NotemarkAnimatedExpand(
                  expanded: _message != null,
                  duration: AppDuration.fast,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      _message ?? '',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
                NotemarkAnimatedExpand(
                  expanded: _error != null,
                  duration: AppDuration.fast,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      _error ?? '',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _testing ? null : _test,
          child: _testing
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('测试连接'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _testing ? null : _save,
          child: Text(editing ? '保存' : '添加'),
        ),
      ],
    );
  }
}
