#include "flutter_window.h"

#include <commctrl.h>
#include <flutter/basic_message_channel.h>
#include <flutter/standard_message_codec.h>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr char kTerminalFocusChannel[] = "notemark/terminalFocus";

// 这些虚拟键在真实键盘上属于扩展键（lParam 第 24 位为 1），但
// MapVirtualKeyEx 的 MAPVK_VK_TO_VSC_EX 在部分键盘布局下不会标出 0xE0 前缀，
// 需要按虚拟键补上，避免外部注入的方向键、编辑键落到错误的物理键。
bool IsExtendedVirtualKey(UINT virtual_key) {
  switch (virtual_key) {
    case VK_PRIOR:
    case VK_NEXT:
    case VK_END:
    case VK_HOME:
    case VK_LEFT:
    case VK_UP:
    case VK_RIGHT:
    case VK_DOWN:
    case VK_INSERT:
    case VK_DELETE:
    case VK_DIVIDE:
    case VK_NUMLOCK:
    case VK_RCONTROL:
    case VK_RMENU:
    case VK_LWIN:
    case VK_RWIN:
    case VK_APPS:
      return true;
    default:
      return false;
  }
}

// 给没有扫描码的按键消息补上扫描码。
//
// 自动化脚本、输入辅助与鼠标手势工具常用 SendInput 注入按键，但只填虚拟键、
// 把扫描码留成 0。Flutter 按扫描码推导物理按键：扫描码缺失时不同按键会被
// 映射成同一个未知物理键，按下 Ctrl 再按字母就被引擎当成同一物理键的重复，
// 先合成一次 Ctrl 抬起再派发字母，应用只收到一个不带 Ctrl 的字符；方向键、
// 编辑键也会落到错误的物理键上。
//
// 真实键盘的按键消息都带扫描码，所以只在扫描码为 0 时补齐：按虚拟键查当前
// 键盘布局的扫描码并标出扩展键，其余位（重复次数、上下文码、前次状态、
// 抬起标志）保持原样。
struct ScanCodeInfo {
  UINT scan_code;
  bool extended;
};

std::optional<ScanCodeInfo> ResolveMissingScanCode(WPARAM wparam,
                                                   LPARAM lparam) {
  const UINT scan_code =
      (static_cast<UINT>(static_cast<UINT_PTR>(lparam)) >> 16) & 0xFF;
  if (scan_code != 0) {
    return std::nullopt;
  }
  const UINT virtual_key = static_cast<UINT>(static_cast<UINT_PTR>(wparam));
  // VK_PACKET 是 Unicode 字符注入，没有对应扫描码；VK_PROCESSKEY 已被输入法
  // 消费。两者都不能按虚拟键补扫描码。
  if (virtual_key == 0 || virtual_key == VK_PACKET ||
      virtual_key == VK_PROCESSKEY) {
    return std::nullopt;
  }
  const UINT mapped = MapVirtualKeyExW(virtual_key, MAPVK_VK_TO_VSC_EX,
                                       GetKeyboardLayout(0));
  if (mapped == 0) {
    return std::nullopt;
  }
  return ScanCodeInfo{
      static_cast<UINT>(mapped & 0xFF),
      (mapped & 0xFF00) == 0xE000 || IsExtendedVirtualKey(virtual_key),
  };
}

LPARAM ApplyScanCode(LPARAM lparam, const ScanCodeInfo& info) {
  const UINT32 raw = static_cast<UINT32>(static_cast<UINT_PTR>(lparam));
  const UINT32 normalized = (raw & 0x0000FFFFu) | (info.scan_code << 16) |
                            (info.extended ? (1u << 24) : 0u) |
                            (raw & 0xFE000000u);
  return static_cast<LPARAM>(static_cast<UINT_PTR>(normalized));
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  const HWND view = flutter_controller_->view()->GetNativeWindow();
  // SetChildContent 把键盘焦点交给子窗口；顶层消息处理器看不到它的按键。
  if (!::SetWindowSubclass(view, ViewProc, 0, reinterpret_cast<DWORD_PTR>(this))) {
    return false;
  }
  SetChildContent(view);
  // 所有页面共用同一个 HWND，实际接收键盘事件的控件由 Flutter 决定。
  flutter::BasicMessageChannel<> terminal_focus(
      flutter_controller_->engine()->messenger(), kTerminalFocusChannel,
      &flutter::StandardMessageCodec::GetInstance());
  terminal_focus.SetMessageHandler(
      [this](const flutter::EncodableValue& message, const auto& reply) {
        const auto* focused = std::get_if<bool>(&message);
        simulated_copy_gate_.SetTerminalFocused(focused && *focused);
        reply(flutter::EncodableValue());
      });

  // 剪贴板写入通道：一次原子写入纯文本与 HTML（见 clipboard_writer.h）。
  clipboard_writer_ = std::make_unique<ClipboardWriter>(
      flutter_controller_->engine()->messenger(), view);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  clipboard_writer_ = nullptr;
  if (flutter_controller_ && flutter_controller_->engine()) {
    flutter_controller_->engine()->messenger()->SetMessageHandler(
        kTerminalFocusChannel, nullptr);
  }
  flutter_controller_ = nullptr;

  Win32Window::OnDestroy();
}

LPARAM FlutterWindow::NormalizeKeyboardMessage(UINT const message,
                                               WPARAM const wparam,
                                               LPARAM const lparam) {
  switch (message) {
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN: {
      pending_char_scan_code_ = 0;
      const std::optional<ScanCodeInfo> info =
          ResolveMissingScanCode(wparam, lparam);
      if (!info.has_value()) {
        return lparam;
      }
      // 字母等按键的按下在 Flutter 里会被延后到紧随的 WM_CHAR 才派发，
      // WM_CHAR 的 lParam 是这次按下 lParam 的拷贝，同样缺扫描码，先记下。
      pending_char_scan_code_ = info->scan_code;
      pending_char_extended_ = info->extended;
      return ApplyScanCode(lparam, *info);
    }
    case WM_KEYUP:
    case WM_SYSKEYUP: {
      pending_char_scan_code_ = 0;
      const std::optional<ScanCodeInfo> info =
          ResolveMissingScanCode(wparam, lparam);
      return info.has_value() ? ApplyScanCode(lparam, *info) : lparam;
    }
    case WM_CHAR:
    case WM_SYSCHAR:
    case WM_DEADCHAR:
    case WM_SYSDEADCHAR: {
      const UINT scan_code =
          (static_cast<UINT>(static_cast<UINT_PTR>(lparam)) >> 16) & 0xFF;
      if (scan_code != 0) {
        pending_char_scan_code_ = 0;
        return lparam;
      }
      if (pending_char_scan_code_ == 0) {
        return lparam;
      }
      const ScanCodeInfo info{pending_char_scan_code_,
                              pending_char_extended_};
      pending_char_scan_code_ = 0;
      return ApplyScanCode(lparam, info);
    }
    default:
      return lparam;
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                       lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

bool FlutterWindow::ShouldDropSimulatedCopy(UINT const message,
                                            WPARAM const wparam) {
  const bool copy_key_down = message == WM_KEYDOWN &&
                             (wparam == 'C' || wparam == VK_INSERT);
  const bool control_only = copy_key_down && ::GetKeyState(VK_CONTROL) < 0 &&
                            ::GetKeyState(VK_SHIFT) >= 0 &&
                            ::GetKeyState(VK_MENU) >= 0 &&
                            ::GetKeyState(VK_LWIN) >= 0 &&
                            ::GetKeyState(VK_RWIN) >= 0;
  INPUT_MESSAGE_SOURCE source = {};
  const bool injected = control_only && ::GetCurrentInputMessageSource(&source) &&
                        source.originId == IMO_INJECTED;
  return simulated_copy_gate_.ShouldDrop(message, wparam, control_only, injected);
}

LRESULT CALLBACK FlutterWindow::ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                         LPARAM lparam, UINT_PTR id,
                                         DWORD_PTR ref_data) {
  if (message == WM_NCDESTROY) {
    ::RemoveWindowSubclass(hwnd, ViewProc, id);
  }
  if ((message >= WM_KEYFIRST && message <= WM_KEYLAST) ||
      message == WM_KILLFOCUS) {
    auto* self = reinterpret_cast<FlutterWindow*>(ref_data);
    if (self->ShouldDropSimulatedCopy(message, wparam)) return 0;
    lparam = self->NormalizeKeyboardMessage(message, wparam, lparam);
  }
  return ::DefSubclassProc(hwnd, message, wparam, lparam);
}
