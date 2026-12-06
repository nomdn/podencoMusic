#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>

#include <memory>

#include "win32_window.h"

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

  // B站应用内网页登录的通道。登录窗口跑在独立子进程里（见
  // bili_login_client.h），这里只负责拉起进程、把结果交回 Dart。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      bili_login_channel_;

  // 正在等子进程回话的那次 login 调用。同一时刻只允许一个。
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
      pending_bili_login_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
