import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 页面拥有控制器的生命周期；AI 工具仅按空间和内容 ID 读取或受控应用。
final ActiveEditorBridge activeEditorBridge = ActiveEditorBridge();

class ActiveEditorSnapshot {
  const ActiveEditorSnapshot({
    required this.document,
    required this.selection,
    required this.readOnly,
    required this.snapshotToken,
  });

  final RichTextDocument document;
  final DocumentSelection selection;
  final bool readOnly;
  final String snapshotToken;

  String get body => const RichTextJsonCodec().encode(document);
}

class ActiveEditorBridge {
  final Map<(String, String), _EditorEntry> _entries =
      <(String, String), _EditorEntry>{};
  int _generation = 0;

  /// 返回幂等注销闭包；旧页面注销不会移除同一内容的新控制器。
  void Function() register({
    required String spaceId,
    required String contentId,
    required NotemarkRichTextController controller,
  }) {
    final (String, String) key = (spaceId, contentId);
    _entries.remove(key)?.detach();
    final _EditorEntry entry = _EditorEntry(controller, ++_generation);
    _entries[key] = entry;
    controller.addListener(entry.changed);
    return () {
      if (identical(_entries[key], entry)) {
        _entries.remove(key);
        entry.detach();
      }
    };
  }

  ActiveEditorSnapshot? read(String spaceId, String contentId) =>
      _entries[(spaceId, contentId)]?.snapshot();

  /// 当前打开内容的控制器：用于全局撤销/重做在无光标时也能定位到真实编辑器。
  NotemarkRichTextController? controllerFor(String spaceId, String contentId) =>
      _entries[(spaceId, contentId)]?.controller;

  /// 校验和命令执行之间不让出事件循环；保存由页面既有控制器监听触发。
  bool apply({
    required String spaceId,
    required String contentId,
    required String expectedSnapshotToken,
    required RichTextDocument document,
  }) {
    final _EditorEntry? entry = _entries[(spaceId, contentId)];
    if (entry == null ||
        entry.controller.readOnly ||
        entry.snapshot().snapshotToken != expectedSnapshotToken) {
      return false;
    }
    return entry.controller.executeCommand(_ApplyDocumentCommand(document));
  }
}

class _EditorEntry {
  _EditorEntry(this.controller, this.generation);

  final NotemarkRichTextController controller;
  final int generation;
  int revision = 0;

  void changed() => revision++;

  void detach() => controller.removeListener(changed);

  ActiveEditorSnapshot snapshot() {
    final DocumentSelection selection = controller.selection;
    final String token = sha256
        .convert(
          utf8.encode(
            jsonEncode(<Object?>[
              generation,
              revision,
              controller.serialize(),
              selection.anchor.blockIndex,
              selection.anchor.offset,
              selection.extent.blockIndex,
              selection.extent.offset,
              controller.readOnly,
            ]),
          ),
        )
        .toString();
    return ActiveEditorSnapshot(
      document: controller.document,
      selection: selection,
      readOnly: controller.readOnly,
      snapshotToken: token,
    );
  }
}

class _ApplyDocumentCommand extends EditorCommand {
  const _ApplyDocumentCommand(this.document);

  final RichTextDocument document;

  @override
  String get label => '应用 AI 修改';

  @override
  CommandResult execute(CommandContext context) =>
      CommandResult(document: document, selection: context.selection);
}
