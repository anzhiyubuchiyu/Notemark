import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('附件引用元数据 JSON 往返', () {
    const AssistantAttachmentReference reference = AssistantAttachmentReference(
      id: 'f1',
      name: '说明.txt',
      mimeType: 'text/plain',
      byteSize: 12,
      sha256: 'abc',
    );
    final AssistantAttachmentReference restored =
        AssistantAttachmentReference.fromJson(reference.toJson());
    expect(restored.mimeType, 'text/plain');
    expect(restored.byteSize, 12);
  });
}
