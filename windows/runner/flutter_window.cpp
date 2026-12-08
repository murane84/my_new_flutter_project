#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include <shellapi.h>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"
#include "vocal_profile.h"

namespace {

// A finished song analysis, posted from the worker thread back to the
// window's thread (Flutter replies must be sent on the platform thread).
constexpr UINT kVocalDoneMessage = WM_APP + 0x51;

struct VocalJob {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  std::vector<double> data;
};

std::wstring WideFromUtf8(const std::string& s) {
  if (s.empty()) return std::wstring();
  const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                    static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                      w.data(), n);
  return w;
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

  vocal_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aluta/vocal",
          &flutter::StandardMethodCodec::GetInstance());
  HWND hwnd = GetHandle();
  vocal_channel_->SetMethodCallHandler(
      [hwnd](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "vocalProfile") {
          result->NotImplemented();
          return;
        }
        std::string path;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          const auto it = args->find(flutter::EncodableValue("path"));
          if (it != args->end()) {
            if (const auto* s = std::get_if<std::string>(&it->second)) {
              path = *s;
            }
          }
        }
        if (path.empty()) {
          result->Success();
          return;
        }
        auto* job = new VocalJob{std::move(result), {}};
        std::thread([hwnd, job, path]() {
          job->data = AnalyzeVocalProfile(WideFromUtf8(path));
          if (!PostMessage(hwnd, kVocalDoneMessage, 0,
                           reinterpret_cast<LPARAM>(job))) {
            delete job;
          }
        }).detach();
      });
  incoming_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aluta/incoming",
          &flutter::StandardMethodCodec::GetInstance());
  // A wallet or a secret heart on screen: keep the window out of
  // screenshots, screen recording and screen sharing (HeartLock.dart).
  privacy_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "aluta/privacy",
          &flutter::StandardMethodCodec::GetInstance());
  privacy_channel_->SetMethodCallHandler(
      [hwnd](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "setSecure") {
          result->NotImplemented();
          return;
        }
        bool on = false;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          const auto it = args->find(flutter::EncodableValue("on"));
          if (it != args->end()) {
            if (const auto* b = std::get_if<bool>(&it->second)) on = *b;
          }
        }
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif
        // Windows 10 2004+: left out of captures. Older: shown black.
        if (on) {
          if (!::SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)) {
            ::SetWindowDisplayAffinity(hwnd, WDA_MONITOR);
          }
        } else {
          ::SetWindowDisplayAffinity(hwnd, WDA_NONE);
        }
        result->Success();
      });
  // Files can be dragged onto the window (from File Explorer, a download,
  // an email...): they arrive as WM_DROPFILES below.
  ::DragAcceptFiles(hwnd, TRUE);

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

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
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SendIncomingFiles(const std::vector<std::wstring>& paths) {
  if (!incoming_channel_ || paths.empty()) return;
  flutter::EncodableList list;
  for (const auto& p : paths) {
    if (!p.empty()) list.push_back(flutter::EncodableValue(Utf8FromUtf16(p.c_str())));
  }
  if (list.empty()) return;
  incoming_channel_->InvokeMethod(
      "files", std::make_unique<flutter::EncodableValue>(std::move(list)));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Files dropped on the window.
  if (message == WM_DROPFILES) {
    HDROP drop = reinterpret_cast<HDROP>(wparam);
    std::vector<std::wstring> paths;
    const UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count; i++) {
      const UINT len = ::DragQueryFileW(drop, i, nullptr, 0);
      std::vector<wchar_t> buf(len + 1, L'\0');
      ::DragQueryFileW(drop, i, buf.data(), len + 1);
      paths.emplace_back(buf.data());
    }
    ::DragFinish(drop);
    SendIncomingFiles(paths);
    return 0;
  }
  // Files handed over by a second Aluta ("Send to -> Aluta", main.cpp).
  if (message == WM_COPYDATA) {
    const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (cds && cds->dwData == kAlutaFilesCopyData && cds->lpData) {
      const std::wstring all(static_cast<const wchar_t*>(cds->lpData),
                             cds->cbData / sizeof(wchar_t));
      std::vector<std::wstring> paths;
      size_t start = 0;
      while (start < all.size()) {
        size_t end = all.find(L'\n', start);
        if (end == std::wstring::npos) end = all.size();
        std::wstring p = all.substr(start, end - start);
        while (!p.empty() && p.back() == L'\0') p.pop_back();
        if (!p.empty()) paths.push_back(p);
        start = end + 1;
      }
      SendIncomingFiles(paths);
      return TRUE;
    }
  }
  if (message == kVocalDoneMessage) {
    auto* job = reinterpret_cast<VocalJob*>(lparam);
    if (job) {
      if (job->data.empty()) {
        job->result->Success();
      } else {
        job->result->Success(flutter::EncodableValue(job->data));
      }
      delete job;
    }
    return 0;
  }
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
