#ifndef RUNNER_INPUT_GATE_H_
#define RUNNER_INPUT_GATE_H_

#include <windows.h>

// 丢弃软件模拟的复制按键。
//
// 外部划词翻译、取词词典靠「替用户按一次复制」把选中文字放进剪贴板：多数通过
// SendInput 注入 Ctrl+C。Flutter 的快捷键链认不出来源，时机凑巧就真的复制一次，
// 外部工具于是「有时取得到、有时取不到」，拿到的还常常只有跨块选区落在最后一个
// 块的那一段。编辑器不向外部提供取词能力，这类注入的复制手势统一丢弃：硬件键盘
// 的 Ctrl+C 照常进入 Flutter，编辑器自己的复制（工具栏、右键菜单、真实按键、
// 拖选期间接管）全部不受影响。
//
// 按键来源用 GetCurrentInputMessageSource 判定，它把 SendInput 注入标成
// IMO_INJECTED。两种注入不在拦截范围：带 UIAccess 签名的程序注入的输入被系统
// 报成 IMO_HARDWARE，与真实键盘区分不开；直接向窗口投递按键消息的也没有来源
// 信息。两者都不在拦截范围。
class SimulatedCopyGate {
 public:
  // 返回 true 表示这条消息应当丢弃，不再交给 Flutter。
  bool ShouldDrop(UINT message, WPARAM wparam, bool control_down,
                  bool injected) {
    switch (message) {
      case WM_KEYDOWN:
      case WM_SYSKEYDOWN: {
        const bool copy_gesture = injected && control_down && IsCopyKey(wparam);
        dropping_following_char_ = copy_gesture;
        return copy_gesture;
      }
      case WM_CHAR:
      case WM_SYSCHAR: {
        if (!dropping_following_char_) {
          return false;
        }
        // 注入的 Ctrl+C 会紧随一条字符消息：Ctrl 按住时它被译成 0x03（ETX）。
        // 丢掉它之后立刻解除状态，绝不能让它吃掉用户随后真正敲下的字符。
        dropping_following_char_ = false;
        return injected || (wparam & 0xFFFF) == 0x03;
      }
      case WM_KEYUP:
      case WM_SYSKEYUP: {
        if (!dropping_following_char_ || !IsCopyKey(wparam)) {
          return false;
        }
        dropping_following_char_ = false;
        return true;
      }
      default:
        return false;
    }
  }

 private:
  static bool IsCopyKey(WPARAM wparam) {
    return wparam == 'C' || wparam == 'c';
  }

  bool dropping_following_char_ = false;
};

#endif  // RUNNER_INPUT_GATE_H_