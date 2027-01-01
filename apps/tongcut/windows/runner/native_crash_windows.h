#ifndef RUNNER_NATIVE_CRASH_WINDOWS_H_
#define RUNNER_NATIVE_CRASH_WINDOWS_H_

#include <flutter/binary_messenger.h>

// Slice C (9.4): native crash capture channel
// (au.parmtech.tongcut/native_crash, contract in
// lib/settings/native_crash.dart). Dart arms it with the
// crash-log directory only when the user opted in. The SEH
// filter writes one bounded raw file, then lets the OS handle
// the crash as usual. No upload, no minidump (privacy/size).
void RegisterNativeCrashChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_NATIVE_CRASH_WINDOWS_H_
