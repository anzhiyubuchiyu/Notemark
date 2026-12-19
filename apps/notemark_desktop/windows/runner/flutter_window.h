#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "clipboard_writer.h"
#include "input_gate.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // 从 Windows 消息补全注入按键缺失的扫描码（见 flutter_window.cpp）。
  LPARAM NormalizeKeyboardMessage(UINT message, WPARAM wparam, LPARAM lparam);

  // 紧随其后的 WM_CHAR 沿用最近一次按键补出的扫描码：WM_CHAR 的 lParam 是
  // 对应按键消息 lParam 的拷贝，注入输入缺失扫描码时同样缺失。
  UINT pending_char_scan_code_ = 0;
  bool pending_char_extended_ = false;

  // 仅在 Flutter 终端持焦时过滤划词工具的模拟复制按键。
  SimulatedCopyGate simulated_copy_gate_;
  bool ShouldDropSimulatedCopy(UINT message, WPARAM wparam);

  // 键盘焦点在 FLUTTERVIEW 子窗口，不在顶层窗口。
  static LRESULT CALLBACK ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                   LPARAM lparam, UINT_PTR id,
                                   DWORD_PTR ref_data);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // 一次原子写入剪贴板（见 clipboard_writer.h）。必须晚于引擎创建。
  std::unique_ptr<ClipboardWriter> clipboard_writer_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
