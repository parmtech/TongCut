// Windows encoder pause/resume (slice B): thread suspension.
//
// Windows has no SIGSTOP, so the POSIX pause path cannot work
// here. The documented Win32 equivalent for a child process we
// own is suspending each of its threads: enumerate with a
// Toolhelp snapshot (CreateToolhelp32Snapshot / Thread32First /
// Thread32Next, filtered by owner pid), OpenThread with
// THREAD_SUSPEND_RESUME, then SuspendThread once per thread.
// ResumeThread once per thread we suspended. We record the
// exact thread ids suspended per pid; a second suspend of the
// same pid is a no-op success, and resume only touches the
// recorded ids, so counts can never drift (a thread suspended
// twice would need two resumes and would look like a hang).
//
// Threads created after the snapshot (FFmpeg spawns its codec
// threads up front; a late thread would run until the next
// pause) and threads that die while suspended are handled
// honestly: suspend re-snapshots and suspends any newcomers
// not yet recorded; resume forgets dead threads.

#include "process_control_windows.h"

#include <windows.h>
#include <tlhelp32.h>

#include <map>
#include <memory>
#include <set>
#include <string>
#include <variant>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

namespace {

// pid -> thread ids this runner has suspended (exactly once).
std::map<DWORD, std::set<DWORD>> g_suspended;

std::set<DWORD> ThreadIdsOf(DWORD pid) {
  std::set<DWORD> ids;
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return ids;
  THREADENTRY32 entry{};
  entry.dwSize = sizeof(entry);
  if (Thread32First(snapshot, &entry)) {
    do {
      if (entry.th32OwnerProcessID == pid) {
        ids.insert(entry.th32ThreadID);
      }
      entry.dwSize = sizeof(entry);
    } while (Thread32Next(snapshot, &entry));
  }
  CloseHandle(snapshot);
  return ids;
}

bool SuspendProcess(DWORD pid, std::string* error) {
  if (pid == 0 || pid == GetCurrentProcessId()) {
    *error = "refusing to suspend an invalid/self pid";
    return false;
  }
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (process == nullptr) {
    *error = "encoder process is gone";
    return false;
  }
  DWORD exit_code = 0;
  bool alive = GetExitCodeProcess(process, &exit_code) &&
               exit_code == STILL_ACTIVE;
  CloseHandle(process);
  if (!alive) {
    *error = "encoder process already exited";
    return false;
  }
  auto& recorded = g_suspended[pid];
  // Two passes: threads spawned during the first pass are
  // caught by the second snapshot.
  for (int pass = 0; pass < 2; pass++) {
    for (DWORD tid : ThreadIdsOf(pid)) {
      if (recorded.count(tid) != 0) continue;
      HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME, FALSE, tid);
      if (thread == nullptr) continue;  // died meanwhile
      DWORD previous = SuspendThread(thread);
      CloseHandle(thread);
      if (previous == static_cast<DWORD>(-1)) {
        *error = "a thread refused suspension";
        return false;
      }
      recorded.insert(tid);
    }
  }
  if (recorded.empty()) {
    *error = "no encoder threads found to suspend";
    g_suspended.erase(pid);
    return false;
  }
  return true;
}

bool ResumeProcess(DWORD pid) {
  auto it = g_suspended.find(pid);
  if (it == g_suspended.end()) return true;  // nothing held
  for (DWORD tid : it->second) {
    HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME, FALSE, tid);
    if (thread == nullptr) continue;  // died while suspended
    ResumeThread(thread);
    CloseHandle(thread);
  }
  g_suspended.erase(it);
  return true;
}

DWORD PidArg(const flutter::EncodableValue* args) {
  if (args == nullptr) return 0;
  const auto* map = std::get_if<flutter::EncodableMap>(args);
  if (map == nullptr) return 0;
  auto it = map->find(flutter::EncodableValue("pid"));
  if (it == map->end()) return 0;
  if (const auto* value = std::get_if<int32_t>(&it->second)) {
    return *value > 0 ? static_cast<DWORD>(*value) : 0;
  }
  if (const auto* value = std::get_if<int64_t>(&it->second)) {
    return *value > 0 ? static_cast<DWORD>(*value) : 0;
  }
  return 0;
}

}  // namespace

void RegisterProcessControlChannel(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_shared<flutter::MethodChannel<>>(
      messenger, "au.parmtech.tongcut/process_control",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<>& call,
         std::unique_ptr<flutter::MethodResult<>> result) {
        DWORD pid = PidArg(call.arguments());
        if (call.method_name() == "suspendProcess") {
          std::string error;
          if (SuspendProcess(pid, &error)) {
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Error("suspend_failed", error);
          }
        } else if (call.method_name() == "resumeProcess") {
          result->Success(flutter::EncodableValue(ResumeProcess(pid)));
        } else {
          result->NotImplemented();
        }
      });
  // Channel must outlive registration: leak intentionally for
  // the process lifetime, same pattern as the other runners'
  // static channels.
  static auto* keep_alive = new std::shared_ptr<flutter::MethodChannel<>>();
  *keep_alive = channel;
}
