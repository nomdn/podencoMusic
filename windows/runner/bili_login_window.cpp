#include "bili_login_window.h"

#include <windows.h>

#include <shellapi.h>

#pragma warning(push, 0)
#include <WebView2.h>
#include <wrl.h>
#pragma warning(pop)

#include <cstdio>
#include <functional>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "win32_window.h"
#include "resource.h"

namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

constexpr wchar_t kWindowTitle[] = L"哔哩哔哩登录";
constexpr wchar_t kLoginUrl[] = L"https://passport.bilibili.com/login";

// 必须和 lib/bili_api.dart 里的 userAgent 一致。Dart 会把自己的那份传过来，
// 这里只是拿不到参数时的兜底。
//
// WebView2 默认报的是 Edge 的 UA（末尾带 `Edg/158.0.4370.61`）。登录时浏览器
// 留下的设备手印和之后应用自己发请求用的手印不一致，是最容易被风控盯上的
// 特征之一；统一成同一个串，登录拿到的 cookie 才能接着用。
constexpr wchar_t kDefaultUserAgent[] =
    L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    L"(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
constexpr UINT_PTR kCookieTimerId = 0xB111;
constexpr UINT kCookieIntervalMs = 700;
// cookie 取到之后不能就地关窗：那是在 WebView2 自己的回调栈里，
// 这时候销毁 controller 容易把它卡住。转成一条窗口消息，回到消息循环再收尾。
constexpr UINT kMsgLoginDone = WM_APP + 21;

// B站 cookie 挂在 .bilibili.com 下，但 GetCookies 是按 URI 匹配域名的，
// 三个主域各问一遍才不漏。轮着问，一次请求只有一个在飞。
constexpr const wchar_t* kCookieDomains[] = {
    L"https://www.bilibili.com/",
    L"https://api.bilibili.com/",
    L"https://passport.bilibili.com/",
};
constexpr size_t kCookieDomainCount =
    sizeof(kCookieDomains) / sizeof(kCookieDomains[0]);

std::string Utf16ToUtf8(const std::wstring& text) {
  if (text.empty()) {
    return std::string();
  }
  const int source_length = static_cast<int>(text.size());
  const int size = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), source_length,
                                       nullptr, 0, nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.c_str(), source_length, out.data(), size,
                      nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) {
    return std::wstring();
  }
  const int source_length = static_cast<int>(text.size());
  const int size = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), source_length,
                                      nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), source_length, out.data(), size);
  return out;
}

// 递归删目录。WebView2 的配置目录每次开窗都要是空的，否则上次的登录态
// 会留在里面 —— 用户想换个号，进去发现已经是别人了。
void RemoveFolderTree(const std::wstring& path) {
  if (path.empty()) {
    return;
  }
  std::wstring from = path;
  from.push_back(L'\0');  // SHFileOperation 要双 null 结尾
  SHFILEOPSTRUCTW op = {};
  op.wFunc = FO_DELETE;
  op.pFrom = from.c_str();
  op.fFlags = FOF_NOCONFIRMATION | FOF_NOERRORUI | FOF_SILENT;
  SHFileOperationW(&op);
}

// 诊断日志：%TEMP%\podenco-bili-login.log。
// 内嵌浏览器出问题时窗口只是一片白，没有日志等于抓瞎 —— 用户能截一张
// 干巴巴的白板，只有日志能说清是环境没起来、页面没导航，还是渲染进程崩了。
void Trace(const std::string& line) {
  wchar_t temp_path[MAX_PATH];
  const DWORD length = GetTempPathW(MAX_PATH, temp_path);
  if (length == 0 || length >= MAX_PATH) {
    return;
  }
  std::wstring path(temp_path, length);
  path += L"podenco-bili-login.log";

  HANDLE file = CreateFileW(path.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ,
                            nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }
  SetFilePointer(file, 0, nullptr, FILE_END);
  const std::string text = line + "\r\n";
  DWORD written = 0;
  WriteFile(file, text.data(), static_cast<DWORD>(text.size()), &written,
            nullptr);
  CloseHandle(file);
}

void TraceHr(const char* step, HRESULT result) {
  char buffer[256];
  std::snprintf(buffer, sizeof(buffer), "%s -> hr=0x%08lX", step,
                static_cast<unsigned long>(result));
  Trace(buffer);
}

class LoginWindow : public Win32Window {
 public:
  // 收尾回调：拿到 cookie 时 |cookie| 非空；失败时 |error| 非空；用户主动
  // 关窗时两者都空。只会被调用一次。
  using DoneCallback =
      std::function<void(const std::wstring* cookie, const std::string& error)>;

  LoginWindow() = default;
  ~LoginWindow() override = default;

  // 准备一扇新窗口：把上一轮残留的 cookie / 状态清干净。
  void Prepare(const std::wstring& user_agent, DoneCallback done) {
    done_ = std::move(done);
    user_agent_ = user_agent;
    if (user_agent_.empty()) {
      user_agent_ = kDefaultUserAgent;
    }
    jar_.clear();
    next_domain_ = 0;
    failed_ = false;
    closing_ = false;
    user_data_dir_.clear();
    controller_.Reset();
    webview_.Reset();
    cookie_manager_.Reset();
  }

  bool Begin();

  // 这扇窗用的 WebView2 配置目录（里面有登录后的 Cookie），关窗后由调用方清掉。
  const std::wstring& user_data_dir() const { return user_data_dir_; }

  // 以错误兑现这次请求并关窗。窗口没能创建时由外面直接调。
  void Fail(const char* message);

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void StartEnvironment();
  void OnControllerReady(HRESULT error, ICoreWebView2Controller* controller);
  void ResizeWebView();
  void PollNextCookieDomain();
  void OnCookies(HRESULT error, ICoreWebView2CookieList* list);
  void MergeCookie(const std::wstring& name, const std::wstring& value);
  void Evaluate();
  void Complete(const std::wstring* cookie_header, const std::string& error);

  DoneCallback done_;
  std::wstring user_data_dir_;
  std::wstring user_agent_;

  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> webview_;
  ComPtr<ICoreWebView2CookieManager> cookie_manager_;

  std::vector<std::pair<std::wstring, std::wstring>> jar_;
  size_t next_domain_ = 0;
  bool failed_ = false;
  bool closing_ = false;
};

bool LoginWindow::Begin() {
  const int screen_width = GetSystemMetrics(SM_CXSCREEN);
  const int screen_height = GetSystemMetrics(SM_CYSCREEN);
  // B站登录页是居中窄栏，1060 够宽了；小屏（1366x768 之类）上按屏幕留边，
  // 不然窗口底边会跑到屏幕外面去。
  int width = 1060;
  int height = 780;
  const int max_width = screen_width * 9 / 10;
  const int max_height = screen_height * 9 / 10;
  if (max_width > 0 && width > max_width) {
    width = max_width;
  }
  if (max_height > 0 && height > max_height) {
    height = max_height;
  }
  int left = (screen_width - width) / 2;
  int top = (screen_height - height) / 3;
  if (left < 0) {
    left = 0;
  }
  if (top < 0) {
    top = 0;
  }

  if (!Create(kWindowTitle, Point(static_cast<unsigned int>(left),
                                  static_cast<unsigned int>(top)),
              Size(static_cast<unsigned int>(width),
                   static_cast<unsigned int>(height)))) {
    return false;
  }

  // 标题栏用主程序的图标，不要 Windows 默认那个空白窗框
  HICON icon = static_cast<HICON>(
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON)));
  if (icon != nullptr) {
    SendMessage(GetHandle(), WM_SETICON, ICON_SMALL,
                reinterpret_cast<LPARAM>(icon));
    SendMessage(GetHandle(), WM_SETICON, ICON_BIG,
                reinterpret_cast<LPARAM>(icon));
  }

  Show();

  // 等窗口真的显示出来再挂 WebView2。controller 挂在一扇还没显示的窗口上，
  // 浏览器进程有可能一直等不到可见信号，页面就永远不渲染 —— 表现正是一片白。
  if (user_data_dir_.empty()) {
    Fail("取不到临时目录，登录窗口没法初始化");
    return true;
  }
  StartEnvironment();
  return true;
}

bool LoginWindow::OnCreate() {
  wchar_t temp_path[MAX_PATH];
  const DWORD length = GetTempPathW(MAX_PATH, temp_path);
  if (length == 0 || length >= MAX_PATH) {
    return true;  // Begin 里会发现目录是空的，再报错
  }
  user_data_dir_ = std::wstring(temp_path, length) + L"podenco-bili-login";
  RemoveFolderTree(user_data_dir_);
  Trace("window created, user data dir = " + Utf16ToUtf8(user_data_dir_));
  return true;
}

void LoginWindow::StartEnvironment() {
  // 这台机器装过 GameViewer / MuMu 的虚拟显示适配器，Flutter 在上面连
  // Impeller 都跑不动（见 main.cpp 里的说明）。WebView2 的 GPU 进程同样会
  // 栽在这种适配器上，症状就是白屏。登录页是纯文本表单，不需要 GPU。
  //
  // 走环境变量而不是 ICoreWebView2EnvironmentOptions：runner 编译时关掉了
  // 异常（_HAS_EXCEPTIONS=0），WRL 的 Make<T>(参数) 在这套配置下编不过，
  // 而 WebView2 本来就读这个变量。
  ::SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS",
                            L"--disable-gpu");
  Trace("creating WebView2 environment ...");

  const HRESULT started = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, user_data_dir_.c_str(), nullptr,
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [this](HRESULT error,
                 ICoreWebView2Environment* environment) -> HRESULT {
            TraceHr("environment ready", error);
            if (FAILED(error) || environment == nullptr) {
              Fail("WebView2 运行时没能启动。Windows 10/11 一般自带，缺失时请安装 Microsoft Edge WebView2 Runtime");
              return S_OK;
            }
            const HRESULT created = environment->CreateCoreWebView2Controller(
                GetHandle(),
                Callback<
                    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [this](HRESULT result,
                           ICoreWebView2Controller* controller) -> HRESULT {
                      OnControllerReady(result, controller);
                      return S_OK;
                    })
                    .Get());
            if (FAILED(created)) {
              TraceHr("CreateCoreWebView2Controller", created);
              Fail("WebView2 控制器没能挂到窗口上");
            }
            return S_OK;
          })
          .Get());

  TraceHr("CreateCoreWebView2EnvironmentWithOptions", started);
  if (FAILED(started)) {
    Fail("WebView2 环境创建失败");
  }
}

void LoginWindow::OnControllerReady(HRESULT error,
                                    ICoreWebView2Controller* controller) {
  TraceHr("controller ready", error);
  if (FAILED(error) || controller == nullptr) {
    Fail("WebView2 控制器创建失败");
    return;
  }
  // 必须用赋值（会 AddRef），不能用 Attach：WebView2 在回调里给的是借用
  // 指针，回调返回后它自己就把那份引用放掉了。Attach 只是接管、不加计数，
  // 结果就是一个在回调内还能用、出了回调就悬空的 controller —— 表现为
  // Navigate 成功、随后的 WM_SIZE 一调 put_Bounds 就访问违例。
  controller_ = controller;
  controller_->put_IsVisible(TRUE);
  ResizeWebView();

  ComPtr<ICoreWebView2> webview;
  if (FAILED(controller_->get_CoreWebView2(&webview)) || !webview) {
    Fail("WebView2 页面对象拿不到");
    return;
  }
  webview_ = webview;

  // UA 要在 Navigate 之前盖掉，否则第一个请求带的就是 Edge 的手印。
  // 这个属性挂在 ICoreWebView2Settings2 上（方法名就叫 put_UserAgent），
  // 得先 As 过去。
  ComPtr<ICoreWebView2Settings> settings;
  if (SUCCEEDED(webview_->get_Settings(&settings)) && settings != nullptr) {
    ComPtr<ICoreWebView2Settings2> newer;
    if (SUCCEEDED(settings.As(&newer)) && newer != nullptr) {
      const HRESULT applied = newer->put_UserAgent(user_agent_.c_str());
      TraceHr("override user agent", applied);
    } else {
      Trace("WebView2 runtime too old to override user agent");
    }
  } else {
    Trace("failed to get WebView2 settings");
  }

  // ICoreWebView2_2 才有 CookieManager。缺了它就读不出 HttpOnly 的 SESSDATA，
  // 等于白开这个窗口 —— 直接说清楚，别让用户对着登录页干等。
  ComPtr<ICoreWebView2_2> with_cookies;
  if (FAILED(webview_.As(&with_cookies)) || !with_cookies) {
    Fail("WebView2 版本过低，读不到 Cookie。请更新系统的 WebView2 运行时");
    return;
  }
  if (FAILED(with_cookies->get_CookieManager(&cookie_manager_)) ||
      !cookie_manager_) {
    Fail("WebView2 的 Cookie 管理器不可用");
    return;
  }

  // 导航结果和渲染进程状态都记进日志：白屏到底是"没连上"还是"连上了但
  // 渲染进程崩了"，这两种在窗口上都长一个样。
  EventRegistrationToken token = {};
  webview_->add_NavigationCompleted(
      Callback<ICoreWebView2NavigationCompletedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs* args)
              -> HRESULT {
            BOOL succeeded = FALSE;
            args->get_IsSuccess(&succeeded);
            COREWEBVIEW2_WEB_ERROR_STATUS status =
                COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
            args->get_WebErrorStatus(&status);
            char buffer[160];
            std::snprintf(buffer, sizeof(buffer),
                          "navigation completed ok=%d web_error=%d",
                          succeeded ? 1 : 0, static_cast<int>(status));
            Trace(buffer);
            return S_OK;
          })
          .Get(),
      &token);

  webview_->add_ProcessFailed(
      Callback<ICoreWebView2ProcessFailedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs* args)
              -> HRESULT {
            COREWEBVIEW2_PROCESS_FAILED_KIND kind =
                COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED;
            args->get_ProcessFailedKind(&kind);
            char buffer[160];
            std::snprintf(buffer, sizeof(buffer),
                          "process failed kind=%d", static_cast<int>(kind));
            Trace(buffer);
            return S_OK;
          })
          .Get(),
      &token);

  SetTimer(GetHandle(), kCookieTimerId, kCookieIntervalMs, nullptr);
  const HRESULT navigated = webview_->Navigate(kLoginUrl);
  TraceHr("Navigate", navigated);
}

void LoginWindow::ResizeWebView() {
  if (!controller_) {
    return;
  }
  RECT bounds;
  if (!GetClientRect(GetHandle(), &bounds)) {
    return;
  }
  if (bounds.right <= bounds.left || bounds.bottom <= bounds.top) {
    return;
  }
  controller_->put_Bounds(bounds);
}

void LoginWindow::PollNextCookieDomain() {
  if (!cookie_manager_ || !done_ || closing_) {
    return;
  }
  const wchar_t* uri = kCookieDomains[next_domain_];
  next_domain_ = (next_domain_ + 1) % kCookieDomainCount;
  const HRESULT queried = cookie_manager_->GetCookies(
      uri,
      Callback<ICoreWebView2GetCookiesCompletedHandler>(
          [this](HRESULT error, ICoreWebView2CookieList* list) -> HRESULT {
            OnCookies(error, list);
            return S_OK;
          })
          .Get());
  if (FAILED(queried)) {
    // 这一轮没问成就算了，下一轮换下一个域，别让定时器停摆
    return;
  }
}

void LoginWindow::OnCookies(HRESULT error, ICoreWebView2CookieList* list) {
  if (FAILED(error) || list == nullptr) {
    return;
  }
  UINT count = 0;
  if (FAILED(list->get_Count(&count))) {
    return;
  }

  bool has_sessdata = false;
  for (UINT index = 0; index < count; ++index) {
    ComPtr<ICoreWebView2Cookie> cookie;
    if (FAILED(list->GetValueAtIndex(index, &cookie)) || !cookie) {
      continue;
    }
    LPWSTR name = nullptr;
    LPWSTR value = nullptr;
    if (FAILED(cookie->get_Name(&name)) || name == nullptr) {
      if (name != nullptr) {
        CoTaskMemFree(name);
      }
      continue;
    }
    if (FAILED(cookie->get_Value(&value)) || value == nullptr) {
      CoTaskMemFree(name);
      if (value != nullptr) {
        CoTaskMemFree(value);
      }
      continue;
    }
    const std::wstring cookie_name(name);
    const std::wstring cookie_value(value);
    CoTaskMemFree(name);
    CoTaskMemFree(value);

    MergeCookie(cookie_name, cookie_value);
    // 游客态下 B站也会给一堆 cookie，只有带了 SESSDATA 才叫登进来了
    if (cookie_name == L"SESSDATA" && cookie_value.size() > 8) {
      has_sessdata = true;
    }
  }

  if (has_sessdata) {
    char buffer[96];
    std::snprintf(buffer, sizeof(buffer), "SESSDATA found, %u cookies this batch",
                  count);
    Trace(buffer);
    Evaluate();
  }
}

void LoginWindow::MergeCookie(const std::wstring& name,
                              const std::wstring& value) {
  for (auto& entry : jar_) {
    if (entry.first == name) {
      entry.second = value;
      return;
    }
  }
  jar_.emplace_back(name, value);
}

void LoginWindow::Evaluate() {
  if (closing_ || !done_) {
    return;
  }
  closing_ = true;
  std::wstring header;
  for (const auto& entry : jar_) {
    if (!header.empty()) {
      header += L"; ";
    }
    header += entry.first;
    header += L"=";
    header += entry.second;
  }
  char buffer[96];
  std::snprintf(buffer, sizeof(buffer), "handing over %zu cookie pairs",
                jar_.size());
  Trace(buffer);
  KillTimer(GetHandle(), kCookieTimerId);
  auto* payload = new std::wstring(std::move(header));
  PostMessage(GetHandle(), kMsgLoginDone, 0,
              reinterpret_cast<LPARAM>(payload));
}

void LoginWindow::Complete(const std::wstring* cookie_header,
                           const std::string& error) {
  if (!done_) {
    return;  // 只兑现一次，重复回调会把调用方搞乱
  }
  // 先摘下来再调：回调里可能又要关窗，避免重入时重复兑现。
  DoneCallback done = std::move(done_);
  done_ = nullptr;
  done(cookie_header, error);
}

void LoginWindow::Fail(const char* message) {
  if (failed_) {
    return;
  }
  failed_ = true;
  closing_ = true;
  KillTimer(GetHandle(), kCookieTimerId);
  Complete(nullptr, message);
  if (GetHandle() != nullptr) {
    PostMessage(GetHandle(), WM_CLOSE, 0, 0);
  }
}

void LoginWindow::OnDestroy() {
  KillTimer(GetHandle(), kCookieTimerId);
  cookie_manager_.Reset();
  webview_.Reset();
  if (controller_) {
    controller_->Close();
    controller_.Reset();
  }
  Win32Window::OnDestroy();
}

LRESULT LoginWindow::MessageHandler(HWND hwnd, UINT const message,
                                    WPARAM const wparam,
                                    LPARAM const lparam) noexcept {
  switch (message) {
    case kMsgLoginDone: {
      std::unique_ptr<std::wstring> header(
          reinterpret_cast<std::wstring*>(lparam));
      Complete(header.get(), std::string());
      Destroy();
      return 0;
    }

    case WM_TIMER:
      if (wparam == kCookieTimerId) {
        PollNextCookieDomain();
        return 0;
      }
      break;

    case WM_CLOSE:
      KillTimer(hwnd, kCookieTimerId);
      // 用户主动关窗：两个参数都空，调用方当作"放弃"，不是失败
      Complete(nullptr, std::string());
      Destroy();
      return 0;

    case WM_SIZE:
      ResizeWebView();
      break;

    default:
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

}  // namespace

namespace {

// 结果写 stdout：父进程用管道接着，按 UTF-8 解。
// 前后各补一个换行，保证 "OK …" / "ERR …" 总是独占一行：stderr 也接在同一条
// 管道上，WebView2 / CRT 偶尔往里吐的杂讯不会和结果粘成一行。
void WriteStdout(const std::wstring& text) {
  const std::string utf8 = "\n" + Utf16ToUtf8(text) + "\n";
  const HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
  if (out == nullptr || out == INVALID_HANDLE_VALUE) {
    return;
  }
  DWORD written = 0;
  WriteFile(out, utf8.data(), static_cast<DWORD>(utf8.size()), &written,
            nullptr);
  FlushFileBuffers(out);
}

// 主程序一退出，这扇窗就没人负责了，得自己收摊。
void WatchParent(DWORD parent_pid, HWND window) {
  if (parent_pid == 0 || window == nullptr) {
    return;
  }
  HANDLE parent = ::OpenProcess(SYNCHRONIZE, FALSE, parent_pid);
  if (parent == nullptr) {
    return;
  }
  ::WaitForSingleObject(parent, INFINITE);
  ::CloseHandle(parent);
  ::PostMessage(window, WM_CLOSE, 0, 0);
}

}  // namespace

int RunBiliLoginHost(const std::wstring& user_agent, DWORD parent_pid) {
  // WebView2 要按 STA 起来，独立进程里这一套得自己初始化。
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  int exit_code = 1;
  std::wstring data_dir;
  {
    LoginWindow window;
    window.Prepare(user_agent,
                   [&exit_code](const std::wstring* cookie,
                                const std::string& error) {
                     if (cookie != nullptr) {
                       WriteStdout(L"OK " + *cookie);
                       exit_code = 0;
                     } else if (error.empty()) {
                       exit_code = 2;  // 用户主动关窗：不带结果
                     } else {
                       WriteStdout(L"ERR " + Utf8ToWide(error));
                       exit_code = 1;
                     }
                     ::PostQuitMessage(0);
                   });
    if (!window.Begin()) {
      WriteStdout(L"ERR 登录窗口没能创建");
      exit_code = 1;
    } else {
      if (parent_pid != 0) {
        std::thread(WatchParent, parent_pid, window.GetHandle()).detach();
      }
      ::MSG msg;
      while (::GetMessage(&msg, nullptr, 0, 0)) {
        ::TranslateMessage(&msg);
        ::DispatchMessage(&msg);
      }
    }
    data_dir = window.user_data_dir();
  }

  ::CoUninitialize();

  // 登录完 WebView2 目录里就是一份有效的 SESSDATA，别留在 %TEMP% 等下次开窗
  // 才删。浏览器子进程在控制器关掉后还要一小会儿才退、才放开文件句柄，
  // 所以删不干净就稍等再试几次。上限约 1.5 秒：父进程要等本进程退出才拿到
  // 退出码，等太久登录弹层会晚回来；真删不掉下次开窗时 OnCreate 还会再删。
  if (!data_dir.empty()) {
    for (int attempt = 0; attempt < 6; ++attempt) {
      RemoveFolderTree(data_dir);
      if (::GetFileAttributesW(data_dir.c_str()) == INVALID_FILE_ATTRIBUTES) {
        break;
      }
      ::Sleep(250);
    }
  }
  return exit_code;
}
