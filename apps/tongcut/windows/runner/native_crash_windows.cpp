#include "native_crash_windows.h"

#include <windows.h>

#include <cstdio>
#include <cstring>
#include <cstdint>
#include <memory>
#include <string>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

// Slice C (9.4) Windows native crash capture via
// SetUnhandledExceptionFilter. The filter does minimal work
// (CreateFile/WriteFile with a preformatted bounded line: no
// heap-heavy formatting, no minidump) and returns
// EXCEPTION_CONTINUE_SEARCH so Windows Error Reporting / exit
// behaviour is unchanged. Slice K adds the symbolication-ready
// raw contract (fault= + frame=<module>+0x<offset>, ASLR-
// independent); grouping is local in Dart, no backend/upload.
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
      // Module + offset for the exception address (slice K):
      // VirtualQuery gives the allocation base (module load
      // base); the basename comes from the module file name.
      char module_name[MAX_PATH] = "unknown";
      unsigned long long module_offset = 0;
      MEMORY_BASIC_INFORMATION mbi;
      if (VirtualQuery(info->ExceptionRecord->ExceptionAddress, &mbi,
                       sizeof(mbi)) != 0 &&
          mbi.AllocationBase != nullptr) {
        module_offset = static_cast<unsigned long long>(
            reinterpret_cast<uintptr_t>(
                info->ExceptionRecord->ExceptionAddress) -
            reinterpret_cast<uintptr_t>(mbi.AllocationBase));
        char module_path[MAX_PATH];
        DWORD path_len = GetModuleFileNameA(
            static_cast<HMODULE>(mbi.AllocationBase), module_path,
            MAX_PATH);
        if (path_len > 0) {
          const char* base = strrchr(module_path, '\\');
          strncpy_s(module_name, sizeof(module_name),
                    base != nullptr ? base + 1 : module_path, _TRUNCATE);
        }
      }
      char line[640];
      int len = _snprintf_s(
          line, sizeof(line), _TRUNCATE,
          "kind=seh-0x%08lx\n"
          "fault=0x%p\n"
          "frame=%s+0x%llx\n"
          "Windows structured exception 0x%08lx captured by TongCut "
          "native crash handler.\n",
          info->ExceptionRecord->ExceptionCode,
          info->ExceptionRecord->ExceptionAddress, module_name,
          module_offset, info->ExceptionRecord->ExceptionCode);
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
