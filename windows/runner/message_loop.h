#ifndef RUNNER_MESSAGE_LOOP_H_
#define RUNNER_MESSAGE_LOOP_H_

#include <windows.h>

// The window's message loop, with your clicks and keys first.
//
// Flutter runs Ozily's code on this same thread, and wakes it with a posted
// message for every bit of work. Windows hands out posted messages before
// mouse and keyboard ones, so while Ozily had work waiting all the time, a
// click never got its turn: the screen kept moving but nothing could be
// pressed. Here, one of each kind of input goes ahead of every other message.
//
// Keys go by their whole range (WM_CHAR is posted, and has to stay between
// its key-down and the next key).
inline bool DispatchOneOf(UINT first, UINT last) {
  ::MSG msg;
  if (!::PeekMessage(&msg, nullptr, first, last, PM_REMOVE)) return false;
  if (msg.message == WM_QUIT) {  // comes through whatever the range
    ::PostQuitMessage(static_cast<int>(msg.wParam));
    return false;
  }
  ::TranslateMessage(&msg);
  ::DispatchMessage(&msg);
  return true;
}

inline void RunMessageLoop() {
  ::MSG msg;
  for (;;) {
    DispatchOneOf(WM_KEYFIRST, WM_KEYLAST);
    DispatchOneOf(WM_NCMOUSEMOVE, WM_NCXBUTTONDBLCLK);  // title bar, X
    DispatchOneOf(WM_MOUSEFIRST, WM_MOUSELAST);
    DispatchOneOf(0x0240 /* WM_TOUCH */, 0x0257 /* WM_POINTER... */);
    if (::GetMessage(&msg, nullptr, 0, 0) <= 0) return;
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }
}

#endif  // RUNNER_MESSAGE_LOOP_H_
