import 'dart:convert';
import 'dart:io';

import 'package:notemark_application/notemark_application.dart';
import 'package:path/path.dart' as p;

/// 数据根内的正文恢复快照，文件名分别编码空间和内容 ID。
class FileDocumentDraftStore implements DocumentDraftStore {
  FileDocumentDraftStore(this.dataRoot);

  final Directory dataRoot;

  File _file(String spaceId, String contentId) => File(
    p.join(
      dataRoot.path,
      'global',
      'editor-drafts',
      base64Url.encode(utf8.encode(spaceId)),
      '${base64Url.encode(utf8.encode(contentId))}.json',
    ),
  );

  @override
  Future<DocumentDraft?> read(String spaceId, String contentId) async {
    final File file = _file(spaceId, contentId);
    if (!await file.exists()) return null;
    final DocumentDraft draft = DocumentDraft.fromJson(
      jsonDecode(await file.readAsString(encoding: utf8))
          as Map<String, dynamic>,
    );
    if (draft.spaceId != spaceId || draft.contentId != contentId) {
      throw const FormatException('草稿与当前文档不匹配');
    }
    return draft;
  }

  @override
  Future<void> write(DocumentDraft draft) async {
    final File file = _file(draft.spaceId, draft.contentId);
    await file.parent.create(recursive: true);
    final File pending = File('${file.path}.pending');
    await pending.writeAsString(
      jsonEncode(draft.toJson()),
      encoding: utf8,
      flush: true,
    );
    await pending.rename(file.path);
  }

  @override
  Future<void> remove(String spaceId, String contentId) async {
    final File file = _file(spaceId, contentId);
    if (await file.exists()) await file.delete();
  }
}
