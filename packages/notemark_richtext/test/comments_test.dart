import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  late NotemarkRichTextController controller;

  NotemarkRichTextController buildController({String text = 'abcdef'}) {
    final NotemarkRichTextController created = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    created.setCaret(0, 0);
    if (text.isNotEmpty) {
      created.insertText(text);
    }
    return created;
  }

  setUp(() {
    controller = buildController();
  });

  tearDown(() => controller.dispose());

  test('同块选区创建批注并可定位回锚点', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(0, 4)),
    );
    final CommentModel? comment = controller.addComment(
      body: '  这里是重点  ',
      author: '审阅者',
    );
    expect(comment, isNotNull);
    expect(controller.commentError, isNull);
    expect(controller.comments, hasLength(1));
    expect(comment!.blockId, 'b1');
    expect(comment.startOffset, 2);
    expect(comment.endOffset, 4);
    expect(comment.body, '这里是重点');
    expect(comment.author, '审阅者');
    expect(comment.resolved, isFalse);
    expect(controller.openComments, hasLength(1));
    expect(controller.commentsForBlock('b1'), hasLength(1));

    controller.setCaret(0, 0);
    expect(controller.focusComment(comment.id), isTrue);
    expect(controller.selection.start.offset, 2);
    expect(controller.selection.end.offset, 4);
    expect(controller.commentsAt('b1', 3), hasLength(1));
    expect(controller.commentsAt('b1', 4), isEmpty);
  });

  test('折叠选区、空正文与跨块选区拒绝创建批注', () {
    controller.setCaret(0, 2);
    expect(controller.addComment(body: '未选中'), isNull);
    expect(controller.commentError, '请先选中要批注的文本。');
    expect(controller.comments, isEmpty);

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 3)),
    );
    expect(controller.addComment(body: '   '), isNull);
    expect(controller.commentError, '批注内容不能为空。');

    controller.enter();
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(1, 1)),
    );
    expect(controller.addComment(body: '跨块'), isNull);
    expect(controller.commentError, '批注锚点需位于同一段落。');
  });

  test('解决、重开、更新正文与删除批注', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 3)),
    );
    final CommentModel comment = controller.addComment(body: '待确认')!;

    expect(controller.resolveComment(comment.id), isTrue);
    expect(controller.openComments, isEmpty);
    expect(controller.resolvedComments, hasLength(1));
    expect(controller.commentById(comment.id)!.resolved, isTrue);

    expect(controller.reopenComment(comment.id), isTrue);
    expect(controller.openComments, hasLength(1));

    expect(controller.updateCommentBody(comment.id, '已确认'), isTrue);
    expect(controller.commentById(comment.id)!.body, '已确认');

    expect(controller.deleteComment(comment.id), isTrue);
    expect(controller.comments, isEmpty);
    expect(controller.deleteComment(comment.id), isFalse);
    expect(controller.commentError, '批注不存在。');
  });

  test('文本前插后批注偏移随内容右移', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(0, 4)),
    );
    final CommentModel comment = controller.addComment(body: '中间两个字符')!;

    controller.setCaret(0, 0);
    controller.insertText('XX');
    expect(controller.document.blockAt(0).plainText, 'XXabcdef');
    expect(controller.commentById(comment.id)!.startOffset, 4);
    expect(controller.commentById(comment.id)!.endOffset, 6);
  });

  test('锚点文本被删光时批注被清理', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(0, 4)),
    );
    controller.addComment(body: '将被删除');
    expect(controller.comments, hasLength(1));

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 6)),
    );
    controller.deleteSelection();
    expect(controller.document.blockAt(0).plainText, isEmpty);
    expect(controller.comments, isEmpty);
  });

  test('图文 JSON 往返保留批注', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(0, 3)),
    );
    final CommentModel comment = controller.addComment(
      body: '保留我',
      author: '审阅者',
      createdMs: 1700000000000,
    )!;
    controller.resolveComment(comment.id);

    final String json = controller.serialize();
    final NotemarkRichTextController restored = NotemarkRichTextController();
    restored.loadJson(json);
    expect(restored.comments, hasLength(1));
    final CommentModel roundTrip = restored.comments.first;
    expect(roundTrip.id, comment.id);
    expect(roundTrip.blockId, 'b1');
    expect(roundTrip.startOffset, 1);
    expect(roundTrip.endOffset, 3);
    expect(roundTrip.body, '保留我');
    expect(roundTrip.author, '审阅者');
    expect(roundTrip.createdMs, 1700000000000);
    expect(roundTrip.resolved, isTrue);
    restored.dispose();
  });

  testWidgets('批注侧栏展示批注并可标记解决', (WidgetTester tester) async {
    controller = buildController(text: '段落文本');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );
    controller.addComment(body: '侧栏条目');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: <Widget>[
              Expanded(child: NotemarkRichTextEditor(controller: controller)),
              NotemarkCommentSidebar(controller: controller),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('侧栏条目'), findsOneWidget);
    expect(find.text('1 条待处理'), findsOneWidget);

    await tester.tap(find.byTooltip('标记已解决').first);
    await tester.pumpAndSettle();

    expect(controller.openComments, isEmpty);
    expect(find.text('0 条待处理'), findsOneWidget);
    expect(find.text('已解决 1 条'), findsOneWidget);
  });

  testWidgets('批注侧栏头部按钮调用新建批注回调', (WidgetTester tester) async {
    int calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 400,
            child: NotemarkCommentSidebar(
              controller: controller,
              onAddComment: () => calls++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('选中文本后点右上角「添加批注」新建批注。'), findsOneWidget);
    await tester.tap(find.byTooltip('添加批注'));
    expect(calls, 1);
  });

  testWidgets('没有新建回调时不显示添加批注按钮', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 400,
            child: NotemarkCommentSidebar(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('添加批注'), findsNothing);
    expect(find.text('选中文本后可从工具条添加批注。'), findsOneWidget);
  });
}
