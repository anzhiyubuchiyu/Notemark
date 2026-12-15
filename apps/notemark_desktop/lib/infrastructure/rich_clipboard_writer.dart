import 'dart:async';

import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart' as na show Clipboard, ClipboardData;

/// 把复制内容写入系统剪贴板：同时写 HTML 与纯文本。
///
/// HTML 让外部应用（Word、浏览器、聊天框等）粘贴时保留标题、列表、粗体等格式；
/// 纯文本给不支持 HTML 的目标兜底，也便于再粘回本应用时至少保留文字。
///
/// Windows 上走宿主提供的原生通道 [channel]：它在同一个
/// `OpenClipboard` / `EmptyClipboard` / `SetClipboardData` 序列里把纯文本与
/// CF_HTML 一次写入。不直接只依赖库的两点原因：
///
/// 1. 分两次写（先纯文本、再补 HTML）会在两次 `EmptyClipboard` 之间留一个空档，
///    外部应用正好在空档读就是「没内容」，表现为复制时灵时不灵；
/// 2. 宿主通道由本仓库的 runner 维护，写入时机与内容完全可控。
///
/// 原生通道不可用（非 Windows 宿主、通道未注册）时退回 [nativeWrite]，它同样
/// 在一次写入里提交纯文本与 HTML，不会先清空再补写。
class RichClipboardWriter {
  const RichClipboardWriter({this.nativeWrite = _writeThroughLibrary});

  /// 兜底写入；测试里替换成可断言实现。
  final bool Function({required String? html, required String? text})
  nativeWrite;

  /// 宿主原生剪贴板通道；见 `windows/runner/clipboard_writer.cpp`。
  static const MethodChannel channel = MethodChannel('notemark/clipboard');

  Future<void> write({required String html, required String text}) async {
    if (text.isEmpty && html.isEmpty) {
      return;
    }
    if (await _writeNative(html: html, text: text)) {
      return;
    }
    nativeWrite(
      html: html.isEmpty ? null : html,
      text: text.isEmpty ? null : text,
    );
  }

  /// 尝试走原生原子写入；成功返回 true。
  ///
  /// 通道未注册时抛 [MissingPluginException]，剪贴板被占用时抛
  /// [PlatformException]，两种都退回兜底实现而不是让整次复制失败。
  Future<bool> _writeNative({
    required String html,
    required String text,
  }) async {
    try {
      await channel.invokeMethod<void>('write', <String, String>{
        'text': text,
        'html': html,
      });
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static bool _writeThroughLibrary({
    required String? html,
    required String? text,
  }) {
    try {
      return na.Clipboard.instance.write(
        na.ClipboardData(text: text, html: html),
      );
    } catch (_) {
      // 剪贴板不可用（无原生库、被其它程序占住）：不影响业务流程。
      return false;
    }
  }
}
