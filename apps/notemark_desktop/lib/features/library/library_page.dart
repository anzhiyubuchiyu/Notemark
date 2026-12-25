import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import 'theme_library.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<NotemarkThemeProfile> _defaultProfile() async =>
      NotemarkThemeProfile.parse(
        await rootBundle.loadString(
          'packages/notemark_design_system/assets/themes/notemark_v1.json',
        ),
      );

  Future<void> _edit(NotemarkThemeProfile? profile) async {
    final NotemarkThemeProfile original = profile ?? await _defaultProfile();
    final Map<String, dynamic> data = <String, dynamic>{
      ...original.data,
      if (profile == null) 'id': ref.read(appDependenciesProvider).ids.newId(),
      if (profile == null) 'name': '新主题',
    };
    if (!mounted) return;
    final NotemarkThemeProfile? edited =
        await showNotemarkDialog<NotemarkThemeProfile>(
          context: context,
          builder: (context) =>
              CustomThemeEditor(profile: NotemarkThemeProfile.fromJson(data)),
        );
    if (edited != null) {
      await ref.read(themeLibraryProvider.notifier).save(edited);
    }
  }

  Future<void> _import() async {
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: '主题 JSON', extensions: <String>['json']),
      ],
    );
    if (file == null) return;
    NotemarkThemeProfile profile = NotemarkThemeProfile.parse(
      await file.readAsString(),
    );
    if (isBuiltInTheme(profile.id)) {
      profile = NotemarkThemeProfile.fromJson(<String, dynamic>{
        ...profile.data,
        'id': ref.read(appDependenciesProvider).ids.newId(),
      });
    }
    if (ref.read(themeLibraryProvider).any((e) => e.id == profile.id)) {
      if (!mounted || !await _confirm('读取主题', '已有同 ID 的主题，是否替换？')) return;
    }
    await ref.read(themeLibraryProvider.notifier).save(profile);
  }

  Future<void> _export(NotemarkThemeProfile? profile) async {
    final NotemarkThemeProfile value = profile ?? await _defaultProfile();
    final FileSaveLocation? location = await getSaveLocation(
      suggestedName:
          '${value.name.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')}.json',
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: '主题 JSON', extensions: <String>['json']),
      ],
    );
    if (location == null) return;
    await XFile.fromData(
      utf8.encode(value.encode()),
      mimeType: 'application/json',
    ).saveTo(location.path);
  }

  Future<bool> _confirm(String title, String message) async =>
      await showNotemarkDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确定'),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final List<NotemarkThemeProfile> profiles = ref.watch(themeLibraryProvider);
    final String active =
        ref.watch(activeThemeProfileProvider)?.id ?? defaultThemeId;
    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.wide,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          NotemarkPageHeader(
            title: '主题库',
            actions: <Widget>[
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _run(_import),
                icon: const LucideIcon('folder-input'),
                label: const Text('读取主题'),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : () => _run(() => _edit(null)),
                icon: const LucideIcon('plus'),
                label: const Text('新主题'),
              ),
            ],
          ),
          // 读取、错误提示按状态纵向展开。
          NotemarkAnimatedExpand(
            expanded: _busy,
            duration: AppDuration.fast,
            fade: false,
            child: const LinearProgressIndicator(),
          ),
          NotemarkAnimatedExpand(
            expanded: _error != null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: AppSelectableText(
                _error ?? '',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = AppSpacing.lg;
              final width = constraints.maxWidth >= 720
                  ? (constraints.maxWidth - gap) / 2
                  : constraints.maxWidth;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final profile in [null, classicTheme, ...profiles])
                    SizedBox(
                      width: width,
                      child: _tile(
                        context,
                        profile,
                        (profile?.id ?? defaultThemeId) == active,
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    NotemarkThemeProfile? profile,
    bool selected,
  ) {
    final String id = profile?.id ?? defaultThemeId;
    final bool builtIn = isBuiltInTheme(id);
    final scheme = Theme.of(context).colorScheme;
    final apply = _busy || selected
        ? null
        : () => _run(() => ref.read(themeLibraryProvider.notifier).apply(id));
    return NotemarkCard(
      key: ValueKey('theme-$id'),
      onTap: apply,
      highlighted: selected,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  profile?.name ?? defaultThemeName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (builtIn) const NotemarkPill(label: '内置'),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: _PaletteSample(
                  profile: profile,
                  brightness: Brightness.light,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _PaletteSample(
                  profile: profile,
                  brightness: Brightness.dark,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: AppControlHeight.listRow,
                ),
                child: Center(
                  widthFactor: 1,
                  child: selected
                      ? NotemarkPill(
                          icon: const LucideIcon('check', size: 13),
                          label: '使用中',
                          tone: scheme.primary,
                          toned: true,
                        )
                      : OutlinedButton(
                          onPressed: apply,
                          child: const Text('应用主题'),
                        ),
                ),
              ),
              Wrap(
                spacing: AppSpacing.xs,
                children: [
                  if (profile != null && !builtIn)
                    IconButton(
                      tooltip: '编辑主题',
                      onPressed: _busy
                          ? null
                          : () => _run(() => _edit(profile)),
                      icon: const LucideIcon('pencil'),
                    ),
                  IconButton(
                    tooltip: '导出主题',
                    onPressed: _busy
                        ? null
                        : () => _run(() => _export(profile)),
                    icon: const LucideIcon('download'),
                  ),
                  if (profile != null && !builtIn)
                    IconButton(
                      tooltip: '删除主题',
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              if (await _confirm(
                                '删除主题',
                                '删除“${profile.name}”？',
                              )) {
                                await ref
                                    .read(themeLibraryProvider.notifier)
                                    .remove(profile.id);
                              }
                            }),
                      icon: const LucideIcon('trash-2'),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 独立解析两种亮度的样色，当前应用的主题不会覆盖其他主题的预览。
class _PaletteSample extends StatelessWidget {
  const _PaletteSample({required this.profile, required this.brightness});
  final NotemarkThemeProfile? profile;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final dark = brightness == Brightness.dark;
    final base = dark ? AppPalette.darkScheme() : AppPalette.lightScheme();
    final colors = profile?.scheme(brightness, base) ?? base;
    final canvas = dark ? AppPalette.darkCanvas : AppPalette.lightCanvas;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: profile?.color(brightness, 'background', canvas) ?? canvas,
        border: Border.all(
          color: colors.onSurface.withValues(alpha: dark ? 0.08 : 0.07),
        ),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              LucideIcon(
                dark ? 'moon' : 'sun',
                size: 14,
                color: colors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Text(
                  dark ? '深色' : '浅色',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.onSurface),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Row(
              children: [
                for (final color in [
                  colors.primary,
                  colors.primaryContainer,
                  colors.surface,
                  colors.onSurfaceVariant,
                  colors.onSurface,
                ])
                  Expanded(
                    child: ColoredBox(
                      color: color,
                      child: const SizedBox(height: 26),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CustomThemeEditor extends StatefulWidget {
  const CustomThemeEditor({required this.profile, super.key});
  final NotemarkThemeProfile profile;

  @override
  State<CustomThemeEditor> createState() => _CustomThemeEditorState();
}

class _CustomThemeEditorState extends State<CustomThemeEditor> {
  late Map<String, dynamic> _data;
  late final TextEditingController _name;
  late final TextEditingController _font;
  late final TextEditingController _fontPath;
  late final TextEditingController _size;
  late final TextEditingController _json;
  String _mode = 'light';
  String? _error;
  bool _advanced = false;
  String? _previewFontFamily;

  @override
  void initState() {
    super.initState();
    _data = Map<String, dynamic>.from(
      jsonDecode(widget.profile.encode()) as Map,
    );
    _mode = _data['mode'] == 'dark' ? 'dark' : 'light';
    _name = TextEditingController(text: widget.profile.name);
    _font = TextEditingController(
      text: widget.profile.text('typography', 'fontFamilyName') ?? 'NotoSansSC',
    );
    _fontPath = TextEditingController(
      text: widget.profile.text('typography', 'fontFilePath') ?? '',
    );
    _size = TextEditingController(
      text: (14 * widget.profile.number('typography', 'fontScale', 1))
          .toString(),
    );
    _json = TextEditingController(text: widget.profile.encode());
  }

  @override
  void dispose() {
    for (final controller in <TextEditingController>[
      _name,
      _font,
      _fontPath,
      _size,
      _json,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  NotemarkThemeProfile _profile() {
    if (_advanced) {
      return NotemarkThemeProfile.fromJson(<String, dynamic>{
        ...Map<String, dynamic>.from(jsonDecode(_json.text) as Map),
        'id': widget.profile.id,
      });
    }
    final Map<String, dynamic> data = Map<String, dynamic>.from(_data);
    if (_name.text.trim().isEmpty) throw const FormatException('请输入主题名称。');
    final double? size = double.tryParse(_size.text);
    if (size == null || !size.isFinite || size < 8 || size > 40) {
      throw const FormatException('界面字号应在 8 到 40 之间。');
    }
    data['id'] = widget.profile.id;
    data['name'] = _name.text.trim();
    data['mode'] = _mode;
    data['typography'] = <String, dynamic>{
      ...Map<String, dynamic>.from(
        data['typography'] as Map? ?? <String, dynamic>{},
      ),
      'fontFamilyName': _font.text.trim(),
      'fontScale': size / 14,
      if (_fontPath.text.trim().isNotEmpty)
        'fontFilePath': _fontPath.text.trim(),
    };
    if (_fontPath.text.trim().isEmpty) {
      (data['typography'] as Map).remove('fontFilePath');
    }
    return NotemarkThemeProfile.fromJson(data);
  }

  void _save() {
    try {
      Navigator.pop(context, _profile());
    } catch (error) {
      setState(() => _error = '$error');
    }
  }

  Future<void> _pickFont() async {
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: '字体文件', extensions: <String>['ttf', 'otf']),
      ],
    );
    if (file != null && mounted) {
      setState(() => _fontPath.text = file.path);
      await _loadFont();
    }
  }

  Future<void> _pickColor(String key, String current) async {
    final RichTextColorSelection? selection =
        await showNotemarkDialog<RichTextColorSelection>(
          context: context,
          builder: (context) => RichTextColorPickerDialog(
            initialColor: NotemarkThemeProfile.parseColor(current)?.toARGB32(),
          ),
        );
    if (selection?.color != null && mounted) {
      setState(
        () => (_data['colors'] as Map)[_mode][key] =
            '#${selection!.color!.toRadixString(16).padLeft(8, '0').toUpperCase()}',
      );
    }
  }

  Future<void> _loadFont() async {
    try {
      final Uint8List bytes = await File(_fontPath.text.trim()).readAsBytes();
      final String family =
          'NotemarkThemePreview-${DateTime.now().microsecondsSinceEpoch}';
      await (FontLoader(
        family,
      )..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)))).load();
      if (mounted) {
        setState(() {
          _previewFontFamily = family;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '字体文件加载失败：$error');
    }
  }

  void _setAdvanced(bool value) {
    try {
      final NotemarkThemeProfile profile = _profile();
      if (value) {
        _json.text = profile.encode();
      } else {
        _data = Map<String, dynamic>.from(jsonDecode(profile.encode()) as Map);
        _name.text = profile.name;
        _font.text =
            profile.text('typography', 'fontFamilyName') ?? 'NotoSansSC';
        _fontPath.text = profile.text('typography', 'fontFilePath') ?? '';
        _size.text = (14 * profile.number('typography', 'fontScale', 1))
            .toString();
        _mode = profile.data['mode'] == 'dark' ? 'dark' : 'light';
      }
      setState(() {
        _advanced = value;
        _error = null;
      });
    } catch (error) {
      setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    NotemarkThemeProfile preview;
    try {
      preview = _profile();
    } catch (_) {
      preview = widget.profile;
    }
    final ThemeData theme = preview.data['mode'] == 'dark'
        ? NotemarkTheme.dark(profile: preview, fontFamily: _previewFontFamily)
        : NotemarkTheme.light(profile: preview, fontFamily: _previewFontFamily);
    final Map<dynamic, dynamic> colors =
        (_data['colors'] as Map)[_mode] as Map<dynamic, dynamic>;
    return AlertDialog(
      title: Text(widget.profile.name == '新主题' ? '新建主题' : '编辑主题'),
      content: SizedBox(
        width: 860,
        height: 590,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              flex: 3,
              child: NotemarkScrollbar(
                child: ListView(
                  padding: const EdgeInsets.only(right: AppScrollbar.gap),
                  children: <Widget>[
                    // 可视编辑与 JSON 配置之间交叉淡入，切换时布局高度平滑变化。
                    NotemarkFadeSwitcher(
                      duration: AppDuration.fast,
                      alignment: Alignment.topCenter,
                      child: KeyedSubtree(
                        key: ValueKey<bool>(!_advanced),
                        child: !_advanced
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  TextField(
                                    controller: _name,
                                    decoration: const InputDecoration(
                                      labelText: '主题名称',
                                    ),
                                    onChanged: (_) => setState(() {}),
                                  ),
                                  const SizedBox(height: 14),
                                  DropdownButtonFormField<String>(
                                    key: ValueKey<String>('theme-mode-$_mode'),
                                    initialValue: _mode,
                                    decoration: const InputDecoration(
                                      labelText: '主题模式',
                                    ),
                                    items: const <DropdownMenuItem<String>>[
                                      DropdownMenuItem(
                                        value: 'light',
                                        child: Text('浅色主题'),
                                      ),
                                      DropdownMenuItem(
                                        value: 'dark',
                                        child: Text('深色主题'),
                                      ),
                                    ],
                                    onChanged: (value) {
                                      if (value != null) {
                                        setState(() => _mode = value);
                                      }
                                    },
                                  ),
                                  const SizedBox(height: 14),
                                  TextField(
                                    controller: _font,
                                    decoration: const InputDecoration(
                                      labelText: '界面字体',
                                    ),
                                    onChanged: (_) => setState(() {}),
                                  ),
                                  const SizedBox(height: 14),
                                  TextField(
                                    controller: _size,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: '界面字号',
                                    ),
                                    onChanged: (_) => setState(() {}),
                                  ),
                                  const SizedBox(height: 14),
                                  TextField(
                                    controller: _fontPath,
                                    decoration: InputDecoration(
                                      labelText: '字体文件',
                                      suffixIcon: IconButton(
                                        tooltip: '导入字体',
                                        onPressed: _pickFont,
                                        icon: const LucideIcon('folder-input'),
                                      ),
                                    ),
                                  ),
                                  TextButton.icon(
                                    onPressed: _loadFont,
                                    icon: const LucideIcon('type'),
                                    label: const Text('加载字体'),
                                  ),
                                ],
                              )
                            : const SizedBox(width: double.infinity),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('JSON 配置'),
                      value: _advanced,
                      onChanged: _setAdvanced,
                    ),
                    NotemarkFadeSwitcher(
                      duration: AppDuration.fast,
                      alignment: Alignment.topCenter,
                      child: KeyedSubtree(
                        key: ValueKey<bool>(_advanced),
                        child: _advanced
                            ? NotemarkTextArea(
                                controller: _json,
                                minLines: 18,
                                maxLines: 30,
                                style: const TextStyle(
                                  fontFamily: 'Cascadia Mono',
                                  fontSize: 12,
                                ),
                                decoration: const InputDecoration(
                                  labelText: '主题 JSON',
                                ),
                                onChanged: (_) => setState(() {}),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  for (final entry in colors.entries)
                                    ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      dense: true,
                                      leading: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color:
                                              NotemarkThemeProfile.parseColor(
                                                '${entry.value}',
                                              ),
                                          border: Border.all(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurface
                                                .withValues(
                                                  alpha:
                                                      Theme.of(
                                                        context,
                                                      ).brightness ==
                                                          Brightness.light
                                                      ? 0.08
                                                      : 0.1,
                                                ),
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            AppRadius.xs,
                                          ),
                                        ),
                                        child: const SizedBox(
                                          width: 24,
                                          height: 24,
                                        ),
                                      ),
                                      title: Text(
                                        _colorLabels['${entry.key}'] ??
                                            '${entry.key}',
                                      ),
                                      subtitle: Text('${entry.value}'),
                                      trailing: const LucideIcon('pencil'),
                                      onTap: () => _pickColor(
                                        '${entry.key}',
                                        '${entry.value}',
                                      ),
                                    ),
                                ],
                              ),
                      ),
                    ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 24),
            Expanded(
              flex: 2,
              child: Theme(
                data: theme,
                child: Builder(
                  builder: (context) => Material(
                    color: context.surfaces.canvas,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            preview.name,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            '主题预览',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 16),
                          const TextField(
                            decoration: InputDecoration(
                              labelText: '界面字体',
                              hintText: '开始记录…',
                            ),
                          ),
                          const SizedBox(height: 16),

                          Text(
                            '自定义文字颜色（混合）',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存主题')),
      ],
    );
  }
}

const Map<String, String> _colorLabels = <String, String>{
  'background': '背景',
  'chrome': '侧栏背景',
  'selection': '选中背景',
  'onSelection': '选中文字',
  'surface': '内容表面',
  'surfaceSubtle': '次级表面',
  'surfaceSunken': '下沉表面',
  'titleBar': '标题栏',
  'titleBarInactive': '非活动标题栏',
  'border': '边框',
  'borderStrong': '强调边框',
  'text': '文字',
  'textSecondary': '次级文字',
  'textTertiary': '辅助文字',
  'brand': '强调色',
  'brandHover': '悬停强调色',
  'brandSoft': '强调色背景',
  'onBrand': '强调色上文字',
  'success': '成功',
  'warning': '警告',
  'danger': '错误',
  'violet': '紫色',
  'terminal': '终端背景',
  'shadow': '阴影',
  'scrim': '遮罩',
};
