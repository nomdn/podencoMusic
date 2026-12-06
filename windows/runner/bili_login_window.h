#ifndef RUNNER_BILI_LOGIN_WINDOW_H_
#define RUNNER_BILI_LOGIN_WINDOW_H_

#include <windows.h>

#include <string>

// 在**独立进程**里跑 B站登录窗口。
//
// 为什么非得拆进程：WebView2 和 Flutter 的 ANGLE 设备住在同一个进程里时，
// 只要这扇窗一开，主窗口的 EGL 上下文就会被销毁且再也拿不回来 —— 表现为
// `EGL_CONTEXT_LOST (12302)` 刷屏、界面定格。实测把同一个网页交给独立进程
// （哪怕 GPU 全开的 Edge）对主窗口毫无影响，所以矛盾出在同一进程内的资源
// 冲突上，不在显卡或驱动。
//
// |user_agent| 为空时退回内置的桌面 Chrome UA。
// |parent_pid| 是主程序进程号：主程序退出时子进程要自己跟着关窗，否则
// 桌面上会留下一个没人管的登录窗口。
//
// 结果写到 stdout（UTF-8、单行、不带换行）：
//   `OK name=value; name=value`  拿到 Cookie
//   `ERR <原因>`                  失败
//   空字符串                      用户主动关窗
// 退出码：0 成功、2 放弃、1 失败。
int RunBiliLoginHost(const std::wstring& user_agent, DWORD parent_pid);

#endif  // RUNNER_BILI_LOGIN_WINDOW_H_
