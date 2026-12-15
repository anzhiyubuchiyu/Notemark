import 'package:meta/meta.dart';

/// 分区沿水平方向（左右）或垂直方向（上下）排列。
enum WorkbenchSplitAxis {
  horizontal('horizontal'),
  vertical('vertical');

  const WorkbenchSplitAxis(this.wireName);

  /// 布局 JSON 里持久化的取值。
  ///
  /// 必须显式声明而不能取 [Enum.name]：启用 `--obfuscate` 后枚举名会被改写，
  /// 已保存的用户布局将无法再被解析。
  final String wireName;
}

/// 工作台分区树。叶子引用标签容器，分支只保存方向和分隔位置。
@immutable
class WorkbenchLayoutNode {
  const WorkbenchLayoutNode.leaf(String id)
    : columnId = id,
      axis = null,
      first = null,
      second = null,
      fraction = 0.5;

  const WorkbenchLayoutNode.split({
    required WorkbenchSplitAxis direction,
    required WorkbenchLayoutNode leading,
    required WorkbenchLayoutNode trailing,
    this.fraction = 0.5,
  }) : columnId = null,
       axis = direction,
       first = leading,
       second = trailing;

  final String? columnId;
  final WorkbenchSplitAxis? axis;
  final WorkbenchLayoutNode? first;
  final WorkbenchLayoutNode? second;
  final double fraction;

  bool get isLeaf => columnId != null;

  Iterable<String> get columnIds sync* {
    if (isLeaf) {
      yield columnId!;
    } else {
      yield* first!.columnIds;
      yield* second!.columnIds;
    }
  }

  WorkbenchLayoutNode replaceColumn(
    String id,
    WorkbenchLayoutNode replacement,
  ) {
    if (isLeaf) return columnId == id ? replacement : this;
    return WorkbenchLayoutNode.split(
      direction: axis!,
      leading: first!.replaceColumn(id, replacement),
      trailing: second!.replaceColumn(id, replacement),
      fraction: fraction,
    );
  }

  WorkbenchLayoutNode mapColumnIds(String Function(String) map) {
    if (isLeaf) return WorkbenchLayoutNode.leaf(map(columnId!));
    return WorkbenchLayoutNode.split(
      direction: axis!,
      leading: first!.mapColumnIds(map),
      trailing: second!.mapColumnIds(map),
      fraction: fraction,
    );
  }

  WorkbenchLayoutNode resizeAt(List<int> path, double value) {
    if (isLeaf) return this;
    if (path.isEmpty) {
      return WorkbenchLayoutNode.split(
        direction: axis!,
        leading: first!,
        trailing: second!,
        fraction: value.isFinite ? value.clamp(0.1, 0.9) : fraction,
      );
    }
    return WorkbenchLayoutNode.split(
      direction: axis!,
      leading: path.first == 0
          ? first!.resizeAt(path.sublist(1), value)
          : first!,
      trailing: path.first == 1
          ? second!.resizeAt(path.sublist(1), value)
          : second!,
      fraction: fraction,
    );
  }

  /// 移除已经关闭的分区并折叠空分支，避免重排其余分区。
  WorkbenchLayoutNode? retainColumns(
    Set<String> valid, [
    Set<String>? visited,
  ]) {
    final Set<String> seen = visited ?? <String>{};
    if (isLeaf) {
      return valid.contains(columnId) && seen.add(columnId!) ? this : null;
    }
    final WorkbenchLayoutNode? leading = first!.retainColumns(valid, seen);
    final WorkbenchLayoutNode? trailing = second!.retainColumns(valid, seen);
    if (leading == null) return trailing;
    if (trailing == null) return leading;
    return WorkbenchLayoutNode.split(
      direction: axis!,
      leading: leading,
      trailing: trailing,
      fraction: fraction.isFinite ? fraction.clamp(0.1, 0.9) : 0.5,
    );
  }

  Map<String, dynamic> toJson() => isLeaf
      ? <String, dynamic>{'column': columnId}
      : <String, dynamic>{
          'axis': axis!.wireName,
          'fraction': fraction,
          'first': first!.toJson(),
          'second': second!.toJson(),
        };

  factory WorkbenchLayoutNode.fromJson(Map<String, dynamic> json) =>
      _decode(json, 0);

  static WorkbenchLayoutNode _decode(Map<String, dynamic> json, int depth) {
    if (depth > 32) throw const FormatException('工作台分区层级过深');
    final Object? id = json['column'];
    if (id is String && id.isNotEmpty) return WorkbenchLayoutNode.leaf(id);
    final Object? first = json['first'];
    final Object? second = json['second'];
    if (first is! Map<String, dynamic> ||
        second is! Map<String, dynamic> ||
        (json['axis'] != 'horizontal' && json['axis'] != 'vertical')) {
      throw const FormatException('工作台分区结构无效');
    }
    final num fraction = json['fraction'] is num
        ? json['fraction'] as num
        : 0.5;
    return WorkbenchLayoutNode.split(
      direction: json['axis'] == 'vertical'
          ? WorkbenchSplitAxis.vertical
          : WorkbenchSplitAxis.horizontal,
      leading: _decode(first, depth + 1),
      trailing: _decode(second, depth + 1),
      fraction: fraction.isFinite ? fraction.toDouble().clamp(0.1, 0.9) : 0.5,
    );
  }
}
