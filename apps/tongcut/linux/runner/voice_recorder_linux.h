#ifndef RUNNER_VOICE_RECORDER_LINUX_H_
#define RUNNER_VOICE_RECORDER_LINUX_H_

#include <flutter_linux/flutter_linux.h>

// Registers the `au.parmtech.tongcut/voice_recorder` method
// channel (audio slice 3): Linux microphone capture via ALSA
// (libasound loaded with dlopen at record time, so the app still
// runs where ALSA is absent and refuses honestly instead) to a
// 44.1 kHz mono 16-bit WAV in the temp directory. Contract
// shared with Android/iOS/macOS/Windows:
// start -> null, stop -> {path, durationMs}, cancel -> null;
// errors carry a user-readable message (no microphone, ALSA
// unavailable). Real-microphone proof on Linux hardware:
// NOT RUN. The returned channel must be kept alive by the caller.
FlMethodChannel* voice_recorder_linux_register(FlBinaryMessenger* messenger);

#endif  // RUNNER_VOICE_RECORDER_LINUX_H_
