#include "../runner/input_gate.h"

#include <cassert>
#include <initializer_list>

// 可单独用 C++17 编译运行，不向桌面发送按键或读写系统剪贴板。
int main() {
  SimulatedCopyGate gate;
  for (const WPARAM key : {WPARAM('C'), WPARAM(VK_INSERT)}) {
    assert(!gate.ShouldDrop(WM_KEYDOWN, key, true, true));
    assert(!gate.ShouldDrop(WM_KEYUP, key, true, true));

    gate.SetTerminalFocused(true);
    assert(!gate.ShouldDrop(WM_KEYDOWN, key, true, false));
    assert(!gate.ShouldDrop(WM_KEYUP, key, true, false));
    assert(!gate.ShouldDrop(WM_KEYDOWN, key, false, true));
    assert(!gate.ShouldDrop(WM_KEYUP, key, false, true));
    assert(gate.ShouldDrop(WM_KEYDOWN, key, true, true));
    assert(gate.ShouldDrop(WM_CHAR, 3, true, false) == (key == 'C'));
    assert(gate.ShouldDrop(WM_KEYUP, key, false, true));

    // 终端和普通页面共用窗口，切换焦点不一定收到 WM_KILLFOCUS。
    assert(gate.ShouldDrop(WM_KEYDOWN, key, true, true));
    gate.SetTerminalFocused(false);
    assert(!gate.ShouldDrop(WM_CHAR, 3, true, false));
    assert(!gate.ShouldDrop(WM_KEYUP, key, true, true));
    assert(!gate.ShouldDrop(WM_KEYDOWN, key, true, true));
    assert(!gate.ShouldDrop(WM_KEYUP, key, true, true));
  }
  gate.SetTerminalFocused(true);
  assert(!gate.ShouldDrop(WM_KEYDOWN, VK_NUMPAD3, true, true));
  assert(gate.ShouldDrop(WM_KEYDOWN, 'C', true, true));
  assert(!gate.ShouldDrop(WM_KILLFOCUS, 0, false, false));
  assert(!gate.ShouldDrop(WM_CHAR, 3, true, false));
  assert(!gate.ShouldDrop(WM_KEYUP, 'C', false, false));
  return 0;
}
