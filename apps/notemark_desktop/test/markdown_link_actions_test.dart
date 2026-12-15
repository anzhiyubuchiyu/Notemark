import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/assistant/markdown_link_actions.dart';

/// 正文文件标记的路径解析：渲染层据此决定标记与悬停提示。
void main() {
  test('站内链接解析为应用内文档路由', () {
    expect(
      notemarkInternalRoute(Uri.parse('notemark://documents/doc-1')),
      AppRoutes.document('doc-1'),
    );
    expect(
      notemarkInternalRoute(Uri.parse('notemark://notes/note-1')),
      AppRoutes.document('note-1'),
    );
    expect(notemarkInternalRoute(Uri.parse('notemark://files/f1')), isNull);
    expect(notemarkInternalRoute(Uri.parse('https://example.com')), isNull);
    expect(notemarkInternalRoute(Uri.parse('notemark://documents/')), isNull);
  });

  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('md_links_');
  });
  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('相对路径按工作目录与附件目录解析，找不到返回 null', () {
    final File file = File('${root.path}${Platform.pathSeparator}a.txt')
      ..writeAsStringSync('x');
    expect(
      resolveAssistantMarkdownFile('a.txt', workspaceDirectory: root.path),
      file.path,
    );
    expect(
      resolveAssistantMarkdownFile('a.txt', attachmentsDirectory: root.path),
      file.path,
    );
    expect(
      resolveAssistantMarkdownFile(
        'missing.txt',
        workspaceDirectory: root.path,
      ),
      isNull,
    );
    expect(resolveAssistantMarkdownFile('a.txt'), isNull);
  });

  test('绝对路径直接校验存在性', () {
    final File file = File('${root.path}${Platform.pathSeparator}b.txt')
      ..writeAsStringSync('x');
    expect(resolveAssistantMarkdownFile(file.path), file.path);
  });

  test('相同解析根复用同一个解析器实例', () {
    // 渲染层按实例判等决定 Markdown 渲染缓存是否失效：每次构建新建闭包会让
    // 整块正文反复重建，长会话即使内容没变也一直重建。
    final String? Function(String path) first = assistantMarkdownFileResolver(
      workspaceDirectory: root.path,
      attachmentsDirectory: root.path,
    );
    final String? Function(String path) again = assistantMarkdownFileResolver(
      workspaceDirectory: root.path,
      attachmentsDirectory: root.path,
    );
    expect(identical(first, again), isTrue);
    expect(
      identical(
        first,
        assistantMarkdownFileResolver(workspaceDirectory: root.path),
      ),
      isFalse,
      reason: '解析根不同就不能共用同一个解析器',
    );

    final File file = File('${root.path}${Platform.pathSeparator}c.txt')
      ..writeAsStringSync('x');
    expect(first('c.txt'), file.path);
  });
}
