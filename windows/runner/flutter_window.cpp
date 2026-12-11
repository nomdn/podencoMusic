#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "bili_login_client.h"
#include "flutter/generated_plugin_registrant.h"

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // B站网页登录：Dart 侧调 login，这里拉起子进程开窗，登录完成后把 cookie
  // 串回传。通道名和 Android 端一样，两边是同一套 Dart 代码。
  //
  // 为什么开子进程：WebView2 和 Flutter 的 ANGLE 设备同住一个进程时，登录
  // 窗口一开就会把主窗口的 EGL 上下文弄丢（实测，见 bili_login_window.h）。
  bili_login_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.mint.podencomusic/bili_login",
          &flutter::StandardMethodCodec::GetInstance());
  bili_login_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "login") {
          result->NotImplemented();
          return;
        }
        if (pending_bili_login_) {
          result->Error("busy", "登录窗口已经打开了",
                        flutter::EncodableValue());
          return;
        }

        // Dart 把应用统一使用的 UA 一起送过来了，登录窗口照抄一份 ——
        // 两边各写一份的话，改了一边另一边就悄悄漂移了。
        std::string user_agent;
        const flutter::EncodableValue* arguments = call.arguments();
        if (arguments != nullptr) {
          if (const auto* fields =
                  std::get_if<flutter::EncodableMap>(arguments)) {
            const auto found = fields->find(flutter::EncodableValue("ua"));
            if (found != fields->end()) {
              if (const auto* text = std::get_if<std::string>(&found->second)) {
                user_agent = *text;
              }
            }
          }
        }

        if (!StartBiliLoginProcess(GetHandle(), user_agent)) {
          result->Error("webview2", "登录进程没能启动",
                        flutter::EncodableValue());
          return;
        }
        pending_bili_login_ = std::move(result);
      });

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
  // 子进程可能还在跑，结果回来时通道已经没了，先放掉这次调用。
  pending_bili_login_.reset();

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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

    case kMsgBiliLoginResult: {
      std::unique_ptr<BiliLoginResult> payload(
          reinterpret_cast<BiliLoginResult*>(lparam));
      if (!pending_bili_login_) {
        return 0;  // 那次调用已经作废，结果丢掉即可
      }
      auto result = std::move(pending_bili_login_);
      const std::wstring output = payload->output;
      const DWORD exit_code = payload->exit_code;
      payload.reset();

      // 子进程的 stdout 和 stderr 共用一条管道，输出里可能混着杂讯。
      // 只认独占一行、以 "OK " / "ERR " 开头的那行；其余内容一律不回显 ——
      // 原样当错误信息显示出去，里面可能就带着 Cookie。
      std::wstring ok_line;
      std::wstring err_line;
      bool has_ok = false;
      size_t start = 0;
      while (start <= output.size()) {
        size_t end = output.find(L'\n', start);
        if (end == std::wstring::npos) {
          end = output.size();
        }
        std::wstring line = output.substr(start, end - start);
        while (!line.empty() && (line.back() == L'\r' || line.back() == L' ')) {
          line.pop_back();
        }
        if (line.rfind(L"OK ", 0) == 0) {
          ok_line = line.substr(3);
          has_ok = true;
        } else if (line.rfind(L"ERR ", 0) == 0) {
          err_line = line.substr(4);
        }
        start = end + 1;
      }

      if (exit_code == 2) {
        // 用户主动关窗：当作放弃，不是失败
        result->Success(flutter::EncodableValue());
      } else if (exit_code == 0 && has_ok && !ok_line.empty()) {
        result->Success(flutter::EncodableValue(WideToUtf8(ok_line)));
      } else {
        std::string text = WideToUtf8(err_line);
        if (text.empty()) {
          text = "登录窗口异常退出";
        }
        result->Error("webview2", text, flutter::EncodableValue());
      }
      return 0;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
