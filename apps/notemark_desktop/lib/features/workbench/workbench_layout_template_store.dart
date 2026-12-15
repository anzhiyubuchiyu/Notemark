import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

/// 布局模板持久化：数据根下的 `layout-templates.json`。
class WorkbenchLayoutTemplateStore {
  WorkbenchLayoutTemplateStore(this.file);

  final File file;

  Future<List<DesktopLayoutTemplate>> load() async {
    try {
      if (!await file.exists()) {
        return const <DesktopLayoutTemplate>[];
      }
      final String raw = await file.readAsString();
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        return const <DesktopLayoutTemplate>[];
      }
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(DesktopLayoutTemplate.fromJson)
          .where((DesktopLayoutTemplate template) => template.id.isNotEmpty)
          .toList(growable: false);
    } on FormatException {
      return const <DesktopLayoutTemplate>[];
    } on FileSystemException {
      return const <DesktopLayoutTemplate>[];
    }
  }

  Future<void> save(List<DesktopLayoutTemplate> templates) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(
          templates
              .map((DesktopLayoutTemplate template) => template.toJson())
              .toList(),
        ),
      );
    } on FileSystemException {
      // 模板写入失败时保留内存中的列表，下次变更会重试。
    }
  }
}
