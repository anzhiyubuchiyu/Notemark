#ifndef RUNNER_INPUT_GATE_H_
#define RUNNER_INPUT_GATE_H_

#include <windows.h>

// 外部划词工具注入的 Ctrl+C 使用等价的 Ctrl+Insert。它走正常复制逻辑，
// 在终端没有选区时也不会被解释为中断。来源未知或硬件按键保留原行为。
class CopyShortcut {
 public:
  enum class Action { kPass, kInsert, kConsume };

  Action Translate(UINT message, WPARAM key, bool injected_ctrl_only) {
    switch (message) {
      case WM_KEYDOWN:
      case WM_SYSKEYDOWN:
        pending_etx_ = false;
        if (key == 'C') {
          remapped_ = message == WM_KEYDOWN && injected_ctrl_only;
          pending_etx_ = remapped_;
          if (remapped_) return Action::kInsert;
        }
        break;
      case WM_CHAR:
      case WM_SYSCHAR:
        // TranslateMessage 已经按原键生成了 ETX，只消费这一条控制字符。
        if (pending_etx_) {
          pending_etx_ = false;
          if (key == 0x03) return Action::kConsume;
        }
        break;
      case WM_KEYUP:
      case WM_SYSKEYUP:
        // Ctrl 可能先于 C 抬起，配对不能再依赖修饰键状态。
        if (key == 'C' && remapped_) {
          remapped_ = false;
          return Action::kInsert;
        }
        break;
      case WM_KILLFOCUS:
        remapped_ = false;
        pending_etx_ = false;
        break;
    }
    return Action::kPass;
  }

 private:
  bool remapped_ = false;
  bool pending_etx_ = false;
};

#endif  // RUNNER_INPUT_GATE_H_
