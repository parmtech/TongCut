#include "voice_recorder_windows.h"

#include <windows.h>
#include <mmsystem.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

namespace {

constexpr int kSampleRate = 44100;
constexpr int kChannels = 1;
constexpr int kBitsPerSample = 16;
constexpr int kBufferCount = 4;
constexpr int kBufferBytes = 16384;

// One recording session. waveIn callbacks run on a system thread;
// completed buffers are appended under a mutex and re-queued
// until Stop() flips `stopping`.
struct Session {
  HWAVEIN wave_in = nullptr;
  FILE* file = nullptr;
  std::string path;
  std::mutex mutex;
  bool stopping = false;
  uint64_t data_bytes = 0;
  WAVEHDR headers[kBufferCount]{};
  std::vector<char> buffers[kBufferCount];

  ~Session() {
    if (wave_in) {
      waveInStop(wave_in);
      waveInReset(wave_in);
      for (auto& header : headers) {
        if (header.dwFlags & WHDR_PREPARED) {
          waveInUnprepareHeader(wave_in, &header, sizeof(WAVEHDR));
        }
      }
      waveInClose(wave_in);
    }
    if (file) {
      fclose(file);
    }
  }
};

std::unique_ptr<Session> g_session;

void WriteWavHeader(FILE* file, uint32_t data_bytes) {
  const uint32_t byte_rate = static_cast<uint32_t>(
      kSampleRate * kChannels * kBitsPerSample / 8);
  const uint16_t block_align =
      static_cast<uint16_t>(kChannels * kBitsPerSample / 8);
  auto u32 = [&](uint32_t v) { fwrite(&v, 4, 1, file); };
  auto u16 = [&](uint16_t v) { fwrite(&v, 2, 1, file); };
  fwrite("RIFF", 1, 4, file);
  u32(36 + data_bytes);
  fwrite("WAVE", 1, 4, file);
  fwrite("fmt ", 1, 4, file);
  u32(16);
  u16(1);  // PCM
  u16(static_cast<uint16_t>(kChannels));
  u32(static_cast<uint32_t>(kSampleRate));
  u32(byte_rate);
  u16(block_align);
  u16(static_cast<uint16_t>(kBitsPerSample));
  fwrite("data", 1, 4, file);
  u32(data_bytes);
}

void CALLBACK WaveInProc(HWAVEIN, UINT message, DWORD_PTR instance,
                         DWORD_PTR param1, DWORD_PTR) {
  if (message != WIM_DATA) return;
  auto* session = reinterpret_cast<Session*>(instance);
  auto* header = reinterpret_cast<WAVEHDR*>(param1);
  std::lock_guard<std::mutex> lock(session->mutex);
  if (session->file && header->dwBytesRecorded > 0) {
    fwrite(header->lpData, 1, header->dwBytesRecorded, session->file);
    session->data_bytes += header->dwBytesRecorded;
  }
  if (!session->stopping && session->wave_in) {
    header->dwBytesRecorded = 0;
    header->dwFlags = 0;
    waveInPrepareHeader(session->wave_in, header, sizeof(WAVEHDR));
    waveInAddBuffer(session->wave_in, header, sizeof(WAVEHDR));
  }
}

std::string TempVoicePath() {
  char dir[MAX_PATH]{};
  DWORD length = GetTempPathA(MAX_PATH, dir);
  std::string base = length > 0 ? std::string(dir, length) : ".\\";
  char name[128];
  snprintf(name, sizeof(name), "tongcut-voiceover-%llu.wav",
           static_cast<unsigned long long>(GetTickCount64()));
  return base + name;
}

std::string MmError(MMRESULT result) {
  char text[MAXERRORLENGTH]{};
  if (waveInGetErrorTextA(result, text, sizeof(text)) == MMSYSERR_NOERROR &&
      text[0] != '\0') {
    return text;
  }
  return "Windows audio error " + std::to_string(result);
}

// Returns "" on success, else a user-readable reason.
std::string StartRecording() {
  if (g_session) return "";  // already recording
  if (waveInGetNumDevs() == 0) {
    return "No microphone was found on this Windows PC. Connect "
           "one, or import a voice file instead.";
  }
  auto session = std::make_unique<Session>();
  session->path = TempVoicePath();
  if (fopen_s(&session->file, session->path.c_str(), "wb") != 0) {
    session->file = nullptr;
  }
  if (!session->file) {
    return "Could not create the voiceover file in the temp "
           "directory.";
  }
  WriteWavHeader(session->file, 0);  // patched on stop

  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = static_cast<WORD>(kChannels);
  format.nSamplesPerSec = static_cast<DWORD>(kSampleRate);
  format.wBitsPerSample = static_cast<WORD>(kBitsPerSample);
  format.nBlockAlign =
      static_cast<WORD>(kChannels * kBitsPerSample / 8);
  format.nAvgBytesPerSec =
      static_cast<DWORD>(kSampleRate) * format.nBlockAlign;
  MMRESULT result = waveInOpen(
      &session->wave_in, WAVE_MAPPER, &format,
      reinterpret_cast<DWORD_PTR>(&WaveInProc),
      reinterpret_cast<DWORD_PTR>(session.get()), CALLBACK_FUNCTION);
  if (result != MMSYSERR_NOERROR) {
    std::string reason = MmError(result);
    fclose(session->file);
    session->file = nullptr;
    DeleteFileA(session->path.c_str());
    if (result == MMSYSERR_ALLOCATED || result == MMSYSERR_NODRIVER) {
      return "Windows could not open the microphone (" + reason +
             "). Check microphone privacy settings, or import a "
             "voice file instead.";
    }
    return "Windows could not open the microphone: " + reason;
  }
  for (int i = 0; i < kBufferCount; i++) {
    session->buffers[i].assign(kBufferBytes, 0);
    WAVEHDR& header = session->headers[i];
    header.lpData = session->buffers[i].data();
    header.dwBufferLength = static_cast<DWORD>(kBufferBytes);
    waveInPrepareHeader(session->wave_in, &header, sizeof(WAVEHDR));
    waveInAddBuffer(session->wave_in, &header, sizeof(WAVEHDR));
  }
  result = waveInStart(session->wave_in);
  if (result != MMSYSERR_NOERROR) {
    std::string reason = MmError(result);
    session.reset();  // destructor closes device + file
    return "Windows could not start microphone capture: " + reason;
  }
  g_session = std::move(session);
  return "";
}

struct StopResult {
  std::string error;
  std::string path;
  int64_t duration_ms = 0;
};

StopResult StopRecording(bool discard) {
  if (!g_session) {
    return {"Voiceover recording was not started.", "", 0};
  }
  auto session = std::move(g_session);
  {
    std::lock_guard<std::mutex> lock(session->mutex);
    session->stopping = true;
  }
  waveInStop(session->wave_in);
  waveInReset(session->wave_in);  // flushes queued buffers
  for (auto& header : session->headers) {
    if (header.dwFlags & WHDR_PREPARED) {
      waveInUnprepareHeader(session->wave_in, &header, sizeof(WAVEHDR));
    }
  }
  waveInClose(session->wave_in);
  session->wave_in = nullptr;

  uint64_t data_bytes;
  {
    std::lock_guard<std::mutex> lock(session->mutex);
    data_bytes = session->data_bytes;
    if (session->file) {
      fseek(session->file, 0, SEEK_SET);
      WriteWavHeader(session->file, static_cast<uint32_t>(data_bytes));
      fclose(session->file);
      session->file = nullptr;
    }
  }
  if (discard) {
    DeleteFileA(session->path.c_str());
    return {"", "", 0};
  }
  if (data_bytes == 0) {
    DeleteFileA(session->path.c_str());
    return {"Voiceover recording captured no audio; nothing was "
            "added. Check the microphone and try again.",
            "", 0};
  }
  const int64_t duration_ms = static_cast<int64_t>(
      data_bytes * 1000 /
      static_cast<uint64_t>(kSampleRate * kChannels * kBitsPerSample / 8));
  return {"", session->path, duration_ms};
}

}  // namespace

void RegisterVoiceRecorderChannel(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_shared<flutter::MethodChannel<>>(
      messenger, "au.parmtech.tongcut/voice_recorder",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<>& call,
         std::unique_ptr<flutter::MethodResult<>> result) {
        if (call.method_name() == "start") {
          std::string error = StartRecording();
          if (error.empty()) {
            result->Success();
          } else {
            result->Error("voice_recorder", error);
          }
        } else if (call.method_name() == "stop") {
          StopResult stopped = StopRecording(false);
          if (!stopped.error.empty()) {
            result->Error("voice_recorder", stopped.error);
          } else {
            result->Success(flutter::EncodableValue(
                flutter::EncodableMap{
                    {flutter::EncodableValue("path"),
                     flutter::EncodableValue(stopped.path)},
                    {flutter::EncodableValue("durationMs"),
                     flutter::EncodableValue(stopped.duration_ms)},
                }));
          }
        } else if (call.method_name() == "cancel") {
          if (g_session) StopRecording(true);
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
  // The channel must outlive this call; the engine owns the
  // messenger for the process lifetime, so leak one reference
  // deliberately (same pattern as generated plugin registrants
  // that keep channels in static storage).
  static std::shared_ptr<flutter::MethodChannel<>> keep_alive;
  keep_alive = channel;
}
