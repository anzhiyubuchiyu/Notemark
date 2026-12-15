import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/external_link_launcher.dart';
import '../../infrastructure/file_manager_locator.dart';

/// 只读 Markdown 里网址与文件标记的打开动作。
///
/// 渲染层只做识别，能否打开由这里决定：网址交给系统默认程序，
/// 文件先解析成绝对路径再交给系统默认程序。

/// 站内链接对应的应用内路由。
///
/// 模型与编辑器写入的站内链接形如 `notemark://documents/<id>`；对话正文里的
/// 这种链接必须像 agent 页面其它链接一样可点击，直接打开对应笔记或知识库，
/// 而不是交给系统外部程序（`notemark:` 没有注册系统协议，会打开失败）。
String? notemarkInternalRoute(Uri uri) {
  if (uri.scheme != 'notemark') return null;
  final String kind = uri.host;
  if (kind != 'documents' && kind != 'notes') return null;
  final String id = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
  if (id.trim().isEmpty) return null;
  return AppRoutes.document(id);
}

/// 打开网址；站内链接走应用内路由，其余交给系统默认程序。
Future<void> openAssistantMarkdownLink(BuildContext context, Uri uri) async {
  final String? route = notemarkInternalRoute(uri);
  if (route != null) {
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go(route);
      return;
    }
    if (!context.mounted) return;
    _showHint(context, '无法在当前界面打开笔记或知识库。');
    return;
  }
  try {
    await ExternalLinkLauncher().open(uri);
  } on Object catch (error) {
    if (!context.mounted) return;
    _showHint(context, '打开链接失败：$error');
  }
}

/// 打开 Markdown 里的非网址标记：站内链接进应用内路由，其余按本地文件处理。
///
/// `notemark://documents/<id>` 这类目标不是磁盘路径；先按站内路由打开对应
/// 笔记或知识库，解析不到才回落到文件逻辑。
Future<void> openAssistantMarkdownTarget(
  BuildContext context,
  String target, {
  String? workspaceDirectory,
  String? attachmentsDirectory,
}) async {
  final Uri? uri = Uri.tryParse(target);
  final String? route = uri == null ? null : notemarkInternalRoute(uri);
  if (route != null) {
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go(route);
      return;
    }
    if (!context.mounted) return;
    _showHint(context, '无法在当前界面打开笔记或知识库。');
    return;
  }
  await openAssistantMarkdownFile(
    context,
    target,
    workspaceDirectory: workspaceDirectory,
    attachmentsDirectory: attachmentsDirectory,
  );
}

/// 解析器实例按解析根缓存。
///
/// 渲染层把解析器的「实例是否相同」当作缓存失效条件：每次构建都新建一个闭包，
/// 即使解析根与实现完全没变，也会让整块 Markdown 的渲染结果失效并重建。消息区
/// 在流式输出与后台刷新时每次都会重建，因此这里必须复用同一实例。
final Map<String, String? Function(String path)> _fileResolvers =
    <String, String? Function(String path)>{};

/// 取当前解析根的 Markdown 文件解析器；相同解析根返回同一个实例。
///
/// 渲染层用它决定是否把路径标成可点击文件，并把返回值作为悬停提示；
/// 点击打开也走同一解析，避免两处口径不一致。
String? Function(String path) assistantMarkdownFileResolver({
  String? workspaceDirectory,
  String? attachmentsDirectory,
}) {
  final String key =
      '${workspaceDirectory ?? ''}\u0000${attachmentsDirectory ?? ''}';
  final String? Function(String path)? cached = _fileResolvers[key];
  if (cached != null) return cached;
  // 同一项目下解析根有限，超过上限时丢弃最早登记的一个，避免长时间运行后累积。
  if (_fileResolvers.length >= _maxCachedFileResolvers) {
    _fileResolvers.remove(_fileResolvers.keys.first);
  }
  String? resolve(String path) => resolveAssistantMarkdownFile(
    path,
    workspaceDirectory: workspaceDirectory,
    attachmentsDirectory: attachmentsDirectory,
  );

  _fileResolvers[key] = resolve;
  return resolve;
}

const int _maxCachedFileResolvers = 32;

/// 把正文里的路径解析成真实存在的本地文件绝对路径；找不到返回 null。
///
/// 渲染层用它决定是否把内容标成可点击文件，并把返回值作为悬停提示；
/// 点击打开也走同一解析，避免两处口径不一致。
String? resolveAssistantMarkdownFile(
  String rawPath, {
  String? workspaceDirectory,
  String? attachmentsDirectory,
}) => _resolveFile(
  rawPath,
  workspaceDirectory: workspaceDirectory,
  attachmentsDirectory: attachmentsDirectory,
);

/// 打开文件路径。
///
/// 相对路径依次按 [workspaceDirectory]、[attachmentsDirectory] 解析；
/// 解析不到或文件不存在时只提示。默认在系统文件管理器中定位并选中该文件，
/// 而不是直接运行文件本身。
Future<void> openAssistantMarkdownFile(
  BuildContext context,
  String rawPath, {
  String? workspaceDirectory,
  String? attachmentsDirectory,
}) async {
  final String? path = resolveAssistantMarkdownFile(
    rawPath,
    workspaceDirectory: workspaceDirectory,
    attachmentsDirectory: attachmentsDirectory,
  );
  if (path == null) {
    if (!context.mounted) return;
    _showHint(context, '未找到文件：$rawPath');
    return;
  }
  try {
    await revealInFileManager(path);
  } on Object catch (error) {
    if (!context.mounted) return;
    _showHint(context, '在文件管理器中打开失败：$error');
  }
}

/// 把正文里的路径解析成真实存在的本地文件；找不到返回 null。
String? _resolveFile(
  String rawPath, {
  String? workspaceDirectory,
  String? attachmentsDirectory,
}) {
  final String value = rawPath.trim();
  if (value.isEmpty) return null;
  final String candidate = value.replaceAll('\\', p.separator);
  if (_isAbsolute(candidate)) {
    return File(candidate).existsSync() ? candidate : null;
  }
  for (final String? root in <String?>[
    workspaceDirectory,
    attachmentsDirectory,
  ]) {
    if (root == null || root.isEmpty) continue;
    final String resolved = p.normalize(p.join(root, candidate));
    if (File(resolved).existsSync()) return resolved;
  }
  return null;
}

bool _isAbsolute(String path) =>
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) ||
    path.startsWith(r'\\') ||
    path.startsWith('/');

void _showHint(BuildContext context, String message) {
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(SnackBar(content: Text(message)));
}
