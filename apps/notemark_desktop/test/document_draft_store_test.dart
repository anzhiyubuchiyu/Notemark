import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/documents/document_draft_store.dart';

void main() {
  late Directory root;
  late FileDocumentDraftStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_editor_drafts_');
    store = FileDocumentDraftStore(root);
  });

  tearDown(() => root.deleteSync(recursive: true));

  DocumentDraft draft(String spaceId, String contentId, String text) =>
      DocumentDraft(
        spaceId: spaceId,
        contentId: contentId,
        text: text,
        format: ContentFormats.richTextJson,
        baseSavedMs: 7,
        updatedMs: 9,
      );

  test('重建store后保留正文格式与恢复时间', () async {
    await store.write(draft('空间一', 'doc:1', '未保存的中文正文'));
    final DocumentDraft? restored = await FileDocumentDraftStore(
      root,
    ).read('空间一', 'doc:1');
    expect(restored?.text, '未保存的中文正文');
    expect(restored?.format, ContentFormats.richTextJson);
    expect(restored?.baseSavedMs, 7);
    expect(restored?.updatedMs, 9);
  });

  test('同ID草稿按空间和数据根隔离且删除仅影响目标', () async {
    await store.write(draft('s1', 'same', '甲'));
    await store.write(draft('s2', 'same', '乙'));
    await store.write(draft('s1', 'other', '丙'));
    final FileDocumentDraftStore otherRoot = FileDocumentDraftStore(
      Directory('${root.path}/other-root'),
    );
    expect(await otherRoot.read('s1', 'same'), isNull);
    await store.remove('s1', 'same');
    expect(await store.read('s1', 'same'), isNull);
    expect((await store.read('s2', 'same'))?.text, '乙');
    expect((await store.read('s1', 'other'))?.text, '丙');
  });

  test('正文覆盖保留最新快照且特殊ID不改变目录边界', () async {
    await store.write(draft('../空间/一', '../正文', '第一次'));
    await store.write(draft('../空间/一', '../正文', '最新输入'));
    expect((await store.read('../空间/一', '../正文'))?.text, '最新输入');
    final List<File> files = root
        .listSync(recursive: true)
        .whereType<File>()
        .toList();
    expect(files, hasLength(1));
    final List<int> bytes = await files.single.readAsBytes();
    expect(bytes.take(3), isNot(<int>[239, 187, 191]));
  });
}
