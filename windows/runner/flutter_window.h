#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <vector>

#include "win32_window.h"

// WM_COPYDATA tag: a second Aluta started with files ("Send to -> Aluta")
// hands them to the open window (main.cpp), newline-separated UTF-16 paths.
constexpr ULONG_PTR kAlutaFilesCopyData = 0xA1A7F11E;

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
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "aluta/vocal": where the singing is in a song (lyrics auto timing).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      vocal_channel_;

  // "aluta/incoming": files dropped on the window or sent to Aluta from
  // File Explorer ("Send to -> Aluta"), for "Where should this go?".
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      incoming_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      privacy_channel_;

  void SendIncomingFiles(const std::vector<std::wstring>& paths);
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
