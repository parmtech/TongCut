#ifndef RUNNER_NATIVE_CRASH_LINUX_H_
#define RUNNER_NATIVE_CRASH_LINUX_H_

#include <flutter_linux/flutter_linux.h>

// Slice C (9.4): native crash capture channel
// (au.parmtech.tongcut/native_crash, contract in
// lib/settings/native_crash.dart). Registers the method channel;
// Dart arms it with the crash-log directory only when the user
// opted in. Signal handler writes one bounded raw file, then
// re-raises so OS crash behaviour is unchanged. No upload.
FlMethodChannel* native_crash_linux_register(FlBinaryMessenger* messenger);

#endif  // RUNNER_NATIVE_CRASH_LINUX_H_
