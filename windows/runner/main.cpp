#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shellapi.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Started with files ("Send to -> Ozily" in File Explorer) while Ozily is
  // already open: hand them to that window and leave, so they go into the
  // Ozily you're signed in to ("Where should this go?"). (Its window was
  // titled "Aluta" before the rename.)
  if (!command_line_arguments.empty()) {
    HWND running = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Ozily");
    if (!running) {
      running = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Aluta");
    }
    if (running) {
      int argc = 0;
      wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
      std::wstring joined;
      for (int i = 1; argv && i < argc; i++) {
        joined += argv[i];
        joined += L'\n';
      }
      if (argv) ::LocalFree(argv);
      COPYDATASTRUCT cds{};
      cds.dwData = kAlutaFilesCopyData;
      cds.cbData = static_cast<DWORD>((joined.size() + 1) * sizeof(wchar_t));
      cds.lpData = const_cast<wchar_t*>(joined.c_str());
      DWORD_PTR answer = 0;
      ::SendMessageTimeoutW(running, WM_COPYDATA, 0,
                            reinterpret_cast<LPARAM>(&cds), SMTO_ABORTIFHUNG,
                            5000, &answer);
      if (::IsIconic(running)) ::ShowWindow(running, SW_RESTORE);
      ::SetForegroundWindow(running);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Ozily", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
