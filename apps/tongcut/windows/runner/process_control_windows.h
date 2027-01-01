#ifndef RUNNER_PROCESS_CONTROL_WINDOWS_H_
#define RUNNER_PROCESS_CONTROL_WINDOWS_H_

#include <flutter/binary_messenger.h>

// Registers the `au.parmtech.tongcut/process_control` method
// channel (slice B, blueprint 1.11/6.11): real running-export
// pause/resume on Windows, which has no SIGSTOP. The runner
// enumerates every thread of the FFmpeg child pid (Toolhelp
// snapshot) and SuspendThread/ResumeThread's each exactly
// once, tracking what it suspended so suspend counts cannot
// drift across pause/resume cycles or a cancelled encode.
//   suspendProcess {pid} -> true when every live thread of
//     the pid was suspended (or already suspended by us);
//     false/error when the pid is gone or a thread refused.
//   resumeProcess {pid} -> true when every thread we
//     suspended was resumed (threads that died meanwhile are
//     forgotten, not an error).
// Only pids Dart hands us (our own FFmpeg children) are ever
// touched. Real-device pause proof on Windows: NOT RUN (CI
// compiles this and launch-smokes the app binary only).
void RegisterProcessControlChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_PROCESS_CONTROL_WINDOWS_H_
