import 'package:material_ui/material_ui.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 与编辑器主题一致的 TeX 排版，错误时保留可编辑源码。
class FormulaView extends StatelessWidget {
  const FormulaView({
    super.key,
    required this.source,
    this.display = false,
    this.textStyle,
  });
  final String source;
  final bool display;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = DefaultTextStyle.of(context).style.merge(textStyle);
    final Widget formula = Math.tex(
      source.isEmpty ? r'\phantom{x}' : source,
      mathStyle: display ? MathStyle.display : MathStyle.text,
      textStyle: style,
      onErrorFallback: (FlutterMathException error) => Tooltip(
        message: '公式解析失败：${error.message}',
        child: Text(
          source,
          style: style.copyWith(color: Theme.of(context).colorScheme.error),
        ),
      ),
    );
    return display
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: formula,
          )
        : formula;
  }
}

class FormulaEditDialog extends StatefulWidget {
  const FormulaEditDialog({super.key, this.source = '', this.display = false});
  final String source;
  final bool display;

  @override
  State<FormulaEditDialog> createState() => _FormulaEditDialogState();
}

class _FormulaEditDialogState extends State<FormulaEditDialog> {
  late final TextEditingController _source;
  @override
  void initState() {
    super.initState();
    _source = TextEditingController(text: widget.source);
  }

  @override
  void dispose() {
    _source.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.display ? '块级公式' : '行内公式'),
    content: SizedBox(
      width: 480,
      // 对话框内容是一整块滚动区：贴边一条拇指，右侧留出滚动条间距。
      child: NotemarkScrollbar(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(right: AppScrollbar.gap),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              NotemarkTextArea(
                controller: _source,
                autofocus: true,
                minLines: 2,
                maxLines: 6,
                style: const TextStyle(fontFamily: 'Consolas'),
                contentPadding: const EdgeInsets.fromLTRB(
                  10,
                  8,
                  AppScrollbar.gap,
                  8,
                ),
                decoration: const InputDecoration(
                  labelText: 'LaTeX',
                  hintText: r'\frac{a}{b}',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 20),
              const Text('预览'),
              const SizedBox(height: 12),
              FormulaView(source: _source.text, display: true),
            ],
          ),
        ),
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _source.text),
        child: const Text('确定'),
      ),
    ],
  );
}
