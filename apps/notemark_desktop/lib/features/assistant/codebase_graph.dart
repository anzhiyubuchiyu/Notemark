import 'dart:convert';

import 'package:path/path.dart' as p;

import 'codebase_runtime.dart';

class CodeEntry {
  const CodeEntry(
    this.id,
    this.title,
    this.path, {
    this.line = 0,
    this.type = '文件',
  });
  final String id, title, path, type;
  final int line;
  bool get symbol => id.startsWith('symbol:');
  bool get folder => id.startsWith('folder:');
}

typedef CodeRelation = ({String from, String to, String label});

/// 每次只投影当前目录、搜索结果或一个符号附近的调用关系。
class CodeSnapshot {
  const CodeSnapshot(this.entries, this.links, {this.summary = ''});
  final List<CodeEntry> entries;
  final List<CodeRelation> links;
  final String summary;
}

class CodeGraph {
  CodeGraph(this.project);
  final CodebaseProject project;
  final _files = <String>{};
  bool contains(String path) => _files.contains(path);
  String _summary = '';

  Stream<List> _rows(String query, {int? limit}) async* {
    String? cursor;
    final seen = <String>{};
    var count = 0;
    do {
      final result = await project.query('query_graph', {
        'query': limit == null ? query : '$query LIMIT $limit',
        'max_rows': limit ?? 1000,
        'cursor': ?cursor,
      });
      for (final row in (result['rows'] as List).cast<List>()) {
        yield row;
        if (++count == limit) return;
      }
      if (result['has_more'] != true) return;
      cursor = result['next_cursor'] as String?;
      if (cursor == null || cursor.isEmpty || !seen.add(cursor)) {
        throw const FormatException('项目图谱分页游标无效，请刷新索引。');
      }
    } while (true);
  }

  Future<CodeSnapshot> load() async {
    final status = await project.query('index_status');
    const query = 'MATCH (n:File) RETURN n.file_path ORDER BY n.file_path';
    final paths = <String>{};
    await for (final row in _rows(query)) {
      paths.add(row[0] as String);
    }
    _files
      ..clear()
      ..addAll(paths);
    _summary =
        '${paths.length} 文件 · ${status['nodes']} 节点 · ${status['edges']} 关系';
    return explore();
  }

  Future<CodeSnapshot> explore({
    CodeEntry? focus,
    String search = '',
    bool changes = false,
  }) async {
    final nodes = <String, CodeEntry>{};
    final links = <CodeRelation>{};
    void link(String from, String to, String label) {
      links.add((from: from, to: to, label: label));
    }

    CodeEntry file(String path) {
      final id = 'code:$path';
      return nodes.putIfAbsent(
        id,
        () => CodeEntry(id, p.posix.basename(path), path),
      );
    }

    CodeEntry folder(String path) {
      final id = 'folder:$path';
      return nodes.putIfAbsent(
        id,
        () => CodeEntry(
          id,
          path.isEmpty ? p.basename(project.root) : p.posix.basename(path),
          path,
          type: '目录',
        ),
      );
    }

    CodeEntry? symbol(List row) {
      final path = row[2] as String? ?? '';
      if (!_files.contains(path)) return null;
      final type = (jsonDecode(row[4] as String) as List).first as String;
      if (type == 'File' || type == 'Module') return null;
      final id = 'symbol:${row[0]}';
      final entry = nodes.putIfAbsent(
        id,
        () => CodeEntry(
          id,
          row[1] as String,
          path,
          line: int.tryParse('${row[3]}') ?? 0,
          type: type,
        ),
      );
      link(file(path).id, id, '定义');
      return entry;
    }

    const fields = 'n.qualified_name,n.name,n.file_path,n.start_line,labels(n)';
    if (changes) {
      final diff = await project.query('detect_changes', {
        'scope': 'files',
        'changed_limit': 100,
      });
      for (final path in (diff['changed_files'] as List).cast<String>()) {
        if (_files.contains(path)) file(path);
      }
    } else if (search.isNotEmpty) {
      final term = search.toLowerCase();
      for (final path
          in _files.where((s) => s.toLowerCase().contains(term)).take(80)) {
        file(path);
      }
      final result = await project.query('search_graph', {
        'name_pattern': '(?i)${RegExp.escape(search)}',
        'limit': 60,
      });
      for (final group in result['groups'] as List? ?? []) {
        for (final row in group['rows'] as List) {
          final prefix = group['qn_prefix'] as String;
          final name = row[0] as String;
          symbol([
            prefix.isEmpty ? name : '$prefix.$name',
            name,
            group['file'],
            row[2].toString().split('-').first,
            jsonEncode([row[1]]),
          ]);
        }
      }
    } else if (focus == null || focus.folder) {
      final dir = focus?.path ?? '';
      final prefix = dir.isEmpty ? '' : '$dir/';
      final parent = folder(dir);
      if (dir.isNotEmpty) {
        final up = p.posix.dirname(dir);
        link(folder(up == '.' ? '' : up).id, parent.id, '包含');
      }
      for (final path in _files) {
        if (!path.startsWith(prefix)) continue;
        final rest = path.substring(prefix.length);
        final child = rest.contains('/')
            ? folder(prefix + rest.split('/').first)
            : file(path);
        link(parent.id, child.id, '包含');
      }
    } else if (focus.symbol) {
      nodes[focus.id] = focus;
      link(file(focus.path).id, focus.id, '定义');
      for (final outgoing in [true, false]) {
        final match = outgoing ? '(a)-[:CALLS]->(n)' : '(n)-[:CALLS]->(a)';
        final key = jsonEncode(focus.id.substring(7));
        await for (final row in _rows(
          'MATCH $match WHERE a.qualified_name = $key RETURN $fields',
          limit: 40,
        )) {
          final target = symbol(row);
          if (target != null) {
            link(
              outgoing ? focus.id : target.id,
              outgoing ? target.id : focus.id,
              '调用',
            );
          }
        }
      }
    } else {
      final dir = p.posix.dirname(focus.path);
      link(folder(dir == '.' ? '' : dir).id, file(focus.path).id, '包含');
      await for (final row in _rows(
        'MATCH (n) WHERE n.file_path = ${jsonEncode(focus.path)} RETURN $fields',
        limit: 160,
      )) {
        symbol(row);
      }
    }
    return CodeSnapshot(
      nodes.values.toList(),
      links.toList(),
      summary: changes ? '变更文件 · ${nodes.length} 项（最多 100）' : _summary,
    );
  }
}
