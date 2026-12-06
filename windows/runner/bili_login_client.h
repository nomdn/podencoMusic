#ifndef RUNNER_BILI_LOGIN_CLIENT_H_
#define RUNNER_BILI_LOGIN_CLIENT_H_

#include <windows.h>

#include <string>

// 登录窗口的子进程跑完之后，把结果 PostMessage 到主窗口。
// lParam 是一个 new 出来的 BiliLoginResult*，收到的人负责 delete。
constexpr UINT kMsgBiliLoginResult = WM_APP + 31;

struct BiliLoginResult {
  // 子进程退出码：0 拿到 Cookie、2 用户放弃、其它为失败。
  DWORD exit_code = 1;
  // 子进程的 stdout（已从 UTF-8 转成宽字符），单行、不带换行。
  std::wstring output;
};

// 拉起 `podenco_music.exe --bili-login-host`，在独立进程里打开登录窗口。
//
// 为什么不用同一进程：WebView2 和 Flutter 的 ANGLE 设备同住一个进程时，
// 登录窗口一开主窗口的 EGL 上下文就没了（详见 bili_login_window.h 的说明）。
// 子进程通过 stdout 管道回传 cookie，读完再 PostMessage 给 |notify_window|。
//
// 返回 false 表示子进程压根没起来，调用方应当立刻报错；返回 true 之后
// 结果一律走消息，不会再有同步回调。
bool StartBiliLoginProcess(HWND notify_window, const std::string& user_agent);

std::string WideToUtf8(const std::wstring& text);
std::wstring Utf8ToWide(const std::string& text);

#endif  // RUNNER_BILI_LOGIN_CLIENT_H_
