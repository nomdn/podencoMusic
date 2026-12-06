#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <shellapi.h>

#include <string>

#include "bili_login_window.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

// `--bili-login-host`：同一个 exe 的第二人格 —— 不再启动 Flutter，只把
// B站登录窗口跑起来，结果写到 stdout。主进程通过管道拉它，这样 WebView2
// 就活在另一个进程里，不会再把主窗口的 ANGLE 设备拖死。
//
// 返回 false 表示当前不是这个模式。
bool TryRunBiliLoginHost(int* exit_code) {
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return false;
  }
  bool is_host = false;
  std::wstring user_agent;
  DWORD parent_pid = 0;
  for (int i = 1; i < argc; ++i) {
    const std::wstring argument(argv[i]);
    if (argument == L"--bili-login-host") {
      is_host = true;
    } else if (argument == L"--ua" && i + 1 < argc) {
      user_agent = argv[++i];
    } else if (argument == L"--parent-pid" && i + 1 < argc) {
      parent_pid = static_cast<DWORD>(::wcstoul(argv[++i], nullptr, 10));
    }
  }
  ::LocalFree(argv);
  if (!is_host) {
    return false;
  }
  *exit_code = RunBiliLoginHost(user_agent, parent_pid);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  int host_exit_code = 0;
  if (TryRunBiliLoginHost(&host_exit_code)) {
    return host_exit_code;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  // Disable Impeller and render with Skia. This machine has GameViewer /
  // MuMu virtual display adapters installed, where Impeller falls into the
  // OpenGLES software path (see "OpenGLESSDF" in the run log) with frame
  // times slow enough that the whole UI feels frozen and taps time out.
  // Skia is far smoother on virtual display / software rendering paths.
  // Remove this line to try Impeller again on healthy hardware.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  // The side-by-side player layout only looks right above ~1100 px wide.
  Win32Window::Size size(1360, 820);
  if (!window.Create(L"Podenco Music", origin, size)) {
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
