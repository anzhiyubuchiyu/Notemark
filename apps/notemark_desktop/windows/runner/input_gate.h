#ifndef RUNNER_INPUT_GATE_H_
#define RUNNER_INPUT_GATE_H_

#include <windows.h>

// 仅终端持焦时拦截划词工具模拟的复制，避免触发复制提示或把 Ctrl+C
// 当作中断发给终端。其他区域需要这些按键来提供选中文字。
class SimulatedCopyGate {
 public:
  void SetTerminalFocused(bool focused) {
    terminal_focused_ = focused;
    if (!focused) Reset();
  }

  bool ShouldDrop(UINT message, WPARAM wparam, bool control_down,
                  bool injected) {
    if (!terminal_focused_) return false;
    switch (message) {
      case WM_KEYDOWN:
      case WM_SYSKEYDOWN: {
        if (!injected || !control_down) return false;
        const WPARAM key = CopyKey(wparam);
        if (key == 0) return false;
        pending_keyup_ = key;
        awaiting_etx_ = key == 'C';
        return true;
      }
      case WM_CHAR:
      case WM_SYSCHAR: {
        if (awaiting_etx_ && (wparam & 0xFFFF) == 0x03) {
          awaiting_etx_ = false;
          return true;
        }
        // 这次按键没有产生预期的 ETX（例如布局变化）；后续字符不能误伤。
        awaiting_etx_ = false;
        return false;
      }
      case WM_KEYUP:
      case WM_SYSKEYUP: {
        const WPARAM key = CopyKey(wparam);
        if (pending_keyup_ != 0 && key == pending_keyup_) {
          Reset();
          return true;
        }
        return false;
      }
      case WM_KILLFOCUS:
        Reset();
        return false;
      default:
        return false;
    }
  }

 private:
  void Reset() {
    pending_keyup_ = 0;
    awaiting_etx_ = false;
  }

  static WPARAM CopyKey(WPARAM wparam) {
    return wparam == 'C' || wparam == VK_INSERT ? wparam : 0;
  }

  bool terminal_focused_ = false;
  WPARAM pending_keyup_ = 0;
  bool awaiting_etx_ = false;
};

#endif  // RUNNER_INPUT_GATE_H_
