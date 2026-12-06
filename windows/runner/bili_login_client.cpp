#include "bili_login_client.h"

#include <string>
#include <thread>
#include <vector>

namespace {

// 当前 exe 的完整路径。子进程就是拿它自己再拉一遍，不带第二个可执行文件，
// 也就不需要在发布包里多塞东西。
std::wstring ModulePath() {
  std::wstring path(MAX_PATH, L'\0');
  for (;;) {
    const DWORD written =
        ::GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (written == 0) {
      return std::wstring();
    }
    if (written < path.size()) {
      path.resize(written);
      return path;
    }
    path.resize(path.size() * 2);
  }
}

std::wstring Quoted(const std::wstring& text) {
  return L"\"" + text + L"\"";
}

// 管道读取线程：读到 EOF 为止，等子进程退出拿到退出码，然后把整包结果
// 丢回主线程。读管道是阻塞的，绝不能在平台线程上做。
void PumpOutput(HANDLE pipe, HANDLE process, HWND notify_window) {
  std::string text;
  char buffer[4096];
  DWORD read = 0;
  while (::ReadFile(pipe, buffer, sizeof(buffer), &read, nullptr) && read > 0) {
    text.append(buffer, read);
  }
  ::CloseHandle(pipe);

  ::WaitForSingleObject(process, 60000);
  DWORD exit_code = 1;
  if (!::GetExitCodeProcess(process, &exit_code) || exit_code == STILL_ACTIVE) {
    exit_code = 1;
  }
  ::CloseHandle(process);

  auto* payload = new BiliLoginResult{exit_code, Utf8ToWide(text)};
  if (!::PostMessage(notify_window, kMsgBiliLoginResult, 0,
                     reinterpret_cast<LPARAM>(payload))) {
    delete payload;  // 窗口已经没了，别漏
  }
}

}  // namespace

std::string WideToUtf8(const std::wstring& text) {
  if (text.empty()) {
    return std::string();
  }
  const int source_length = static_cast<int>(text.size());
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, text.c_str(), source_length,
                                         nullptr, 0, nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string out(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, text.c_str(), source_length, out.data(), size,
                        nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) {
    return std::wstring();
  }
  const int source_length = static_cast<int>(text.size());
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, text.c_str(), source_length,
                                         nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.c_str(), source_length, out.data(), size);
  return out;
}

bool StartBiliLoginProcess(HWND notify_window, const std::string& user_agent) {
  const std::wstring exe = ModulePath();
  if (exe.empty() || notify_window == nullptr) {
    return false;
  }

  // 管道：写端留给子进程（必须可继承），读端只给自己。
  SECURITY_ATTRIBUTES attributes = {};
  attributes.nLength = sizeof(attributes);
  attributes.bInheritHandle = TRUE;

  HANDLE read_end = nullptr;
  HANDLE write_end = nullptr;
  if (!::CreatePipe(&read_end, &write_end, &attributes, 0)) {
    return false;
  }
  ::SetHandleInformation(read_end, HANDLE_FLAG_INHERIT, 0);

  std::wstring command_line = Quoted(exe) + L" --bili-login-host --ua " +
                              Quoted(Utf8ToWide(user_agent)) +
                              L" --parent-pid " +
                              std::to_wstring(::GetCurrentProcessId());
  std::vector<wchar_t> mutable_line(command_line.begin(), command_line.end());
  mutable_line.push_back(L'\0');

  STARTUPINFOW startup = {};
  startup.cb = sizeof(startup);
  startup.dwFlags = STARTF_USESTDHANDLES;
  startup.hStdOutput = write_end;
  startup.hStdError = write_end;  // 出错也走同一条管道，别弹控制台

  PROCESS_INFORMATION info = {};
  const BOOL started = ::CreateProcessW(
      exe.c_str(), mutable_line.data(), nullptr, nullptr,
      /*bInheritHandles=*/TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &startup,
      &info);
  // 写端交出去之后本进程必须关掉，否则读端永远等不到 EOF。
  ::CloseHandle(write_end);
  if (!started) {
    ::CloseHandle(read_end);
    return false;
  }
  ::CloseHandle(info.hThread);

  std::thread(PumpOutput, read_end, info.hProcess, notify_window).detach();
  return true;
}
