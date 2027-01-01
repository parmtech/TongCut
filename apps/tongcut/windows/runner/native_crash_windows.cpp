#include "native_crash_windows.h"

#include <windows.h>

#include <cstdio>
#include <memory>
#include <string>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

// Slice C (9.4) Windows native crash capture via
// SetUnhandledExceptionFilter. The filter does minimal work
// (CreateFile/WriteFile with a preformatted bounded line: no
// heap-heavy formatting, no minidump) and returns
// EXCEPTION_CONTINUE_SEARCH so Windows Error Reporting / exit
// behaviour is unchanged. Symbolication/grouping: NOT RUN.
namespace {

std::wstring g_crash_dir;
volatile LONG g_armed = 0;
LPTOP_LEVEL_EXCEPTION_FILTER g_previous = nullptr;

LONG WINAPI CrashFilter(EXCEPTION_POINTERS* info) {
  if (g_armed && !g_crash_dir.empty() && info != nullptr &&
      info->ExceptionRecord != nullptr) {
    SYSTEMTIME now;
    GetSystemTime(&now);
    wchar_t path[MAX_PATH];
    _snwprintf_s(path, MAX_PATH, _TRUNCATE,
                 L"%s\\native-crash-%04d%02d%02d%02d%02d%02d.txt",
                 g_crash_dir.c_str(), now.wYear, now.wMonth, now.wDay,
                 now.wHour, now.wMinute, now.wSecond);
    HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
    if (file != INVALID_HANDLE_VALUE) {
      char line[256];
      int len = _snprintf_s(
          line, sizeof(line), _TRUNCATE,
          "kind=seh-0x%08lx\nWindows structured exception 0x%08lx at "
          "0x%p captured by TongCut native crash handler.\n",
          info->ExceptionRecord->ExceptionCode,
          info->ExceptionRecord->ExceptionCode,
          info->ExceptionRecord->ExceptionAddress);
      if (len > 0) {
        DWORD written = 0;
        WriteFile(file, line, static_cast<DWORD>(len), &written,
                  nullptr);
      }
      CloseHandle(file);
    }
  }
  if (g_previous != nullptr) return g_previous(info);
  return EXCEPTION_CONTINUE_SEARCH;
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  int len = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, nullptr, 0);
  if (len <= 1) return std::wstring();
  std::wstring out(static_cast<size_t>(len - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, out.data(), len);
  return out;
}

bool Arm(const std::string& directory, bool enabled) {
  if (!enabled) {
    InterlockedExchange(&g_armed, 0);
    return true;
  }
  std::wstring wide = Utf8ToWide(directory);
  if (wide.empty()) return false;
  CreateDirectoryW(wide.c_str(), nullptr);
  g_crash_dir = wide;
  g_previous = SetUnhandledExceptionFilter(CrashFilter);
  InterlockedExchange(&g_armed, 1);
  return true;
}

}  // namespace

void RegisterNativeCrashChannel(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_shared<flutter::MethodChannel<>>(
      messenger, "au.parmtech.tongcut/native_crash",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<>& call,
         std::unique_ptr<flutter::MethodResult<>> result) {
        if (call.method_name() != "install") {
          result->NotImplemented();
          return;
        }
        std::string directory;
        bool enabled = false;
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (args != nullptr) {
          auto dir_it = args->find(flutter::EncodableValue("directory"));
          if (dir_it != args->end()) {
            if (const auto* s =
                    std::get_if<std::string>(&dir_it->second)) {
              directory = *s;
            }
          }
          auto en_it = args->find(flutter::EncodableValue("enabled"));
          if (en_it != args->end()) {
            if (const auto* b = std::get_if<bool>(&en_it->second)) {
              enabled = *b;
            }
          }
        }
        result->Success(flutter::EncodableValue(Arm(directory, enabled)));
      });
  static std::shared_ptr<flutter::MethodChannel<>> keep_alive;
  keep_alive = channel;
}
