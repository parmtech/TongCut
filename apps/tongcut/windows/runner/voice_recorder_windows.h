#ifndef RUNNER_VOICE_RECORDER_WINDOWS_H_
#define RUNNER_VOICE_RECORDER_WINDOWS_H_

#include <flutter/binary_messenger.h>

// Registers the `au.parmtech.tongcut/voice_recorder` method
// channel (audio slice 3): Windows microphone capture via WinMM
// waveIn to a 44.1 kHz mono 16-bit WAV in the temp directory.
// Contract shared with Android/iOS/macOS/Linux:
// start -> null, stop -> {path, durationMs}, cancel -> null;
// errors carry a user-readable message (no microphone, access
// denied). Real-microphone proof on Windows hardware: NOT RUN.
void RegisterVoiceRecorderChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_VOICE_RECORDER_WINDOWS_H_
