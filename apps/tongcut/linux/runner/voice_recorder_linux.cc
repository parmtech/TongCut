#include "voice_recorder_linux.h"

#include <dlfcn.h>
#include <gio/gio.h>
#include <glib.h>
#include <glib/gstdio.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

// Minimal ALSA PCM declarations (opaque handle + the simple
// snd_pcm_set_params API) so the runner needs no ALSA headers or
// link dependency: libasound.so.2 is dlopen()ed when the user
// taps Record, and a missing library/device is an honest error,
// never a fake recording.
typedef struct snd_pcm_s snd_pcm_t;
typedef long snd_pcm_sframes_t;
typedef unsigned long snd_pcm_uframes_t;
enum {
  SND_PCM_STREAM_CAPTURE = 1,
  SND_PCM_FORMAT_S16_LE = 2,
  SND_PCM_ACCESS_RW_INTERLEAVED = 3,
};

typedef int (*snd_pcm_open_fn)(snd_pcm_t**, const char*, int, int);
typedef int (*snd_pcm_set_params_fn)(snd_pcm_t*, int, int, unsigned int,
                                     unsigned int, int, unsigned int);
typedef snd_pcm_sframes_t (*snd_pcm_readi_fn)(snd_pcm_t*, void*,
                                              snd_pcm_uframes_t);
typedef int (*snd_pcm_close_fn)(snd_pcm_t*);
typedef const char* (*snd_strerror_fn)(int);

static const int kSampleRate = 44100;
static const int kChannels = 1;
static const int kBitsPerSample = 16;

typedef struct {
  void* library;
  snd_pcm_t* pcm;
  snd_pcm_readi_fn readi;
  snd_pcm_close_fn close_pcm;
  FILE* file;
  char* path;
  GThread* thread;
  volatile gboolean stopping;
  uint64_t data_bytes;
} VoiceSession;

static VoiceSession* g_session = NULL;

static void write_wav_header(FILE* file, uint32_t data_bytes) {
  uint32_t byte_rate = kSampleRate * kChannels * kBitsPerSample / 8;
  uint16_t block_align = kChannels * kBitsPerSample / 8;
  uint32_t riff_size = 36 + data_bytes;
  uint32_t fmt_size = 16;
  uint16_t format = 1;  // PCM
  uint16_t channels = kChannels;
  uint32_t rate = kSampleRate;
  uint16_t bits = kBitsPerSample;
  fwrite("RIFF", 1, 4, file);
  fwrite(&riff_size, 4, 1, file);
  fwrite("WAVE", 1, 4, file);
  fwrite("fmt ", 1, 4, file);
  fwrite(&fmt_size, 4, 1, file);
  fwrite(&format, 2, 1, file);
  fwrite(&channels, 2, 1, file);
  fwrite(&rate, 4, 1, file);
  fwrite(&byte_rate, 4, 1, file);
  fwrite(&block_align, 2, 1, file);
  fwrite(&bits, 2, 1, file);
  fwrite("data", 1, 4, file);
  fwrite(&data_bytes, 4, 1, file);
}

static gpointer capture_thread(gpointer data) {
  VoiceSession* session = (VoiceSession*)data;
  // 100 ms of mono s16 audio per read.
  int16_t buffer[kSampleRate / 10];
  while (!session->stopping) {
    snd_pcm_sframes_t frames =
        session->readi(session->pcm, buffer, kSampleRate / 10);
    if (frames < 0) {
      // Overrun or device error: brief pause, keep going until
      // the user stops (snd_pcm_recover needs more of the API;
      // a dropped 100 ms chunk beats a dead recorder).
      g_usleep(10000);
      continue;
    }
    if (frames > 0 && session->file != NULL) {
      size_t bytes = (size_t)frames * kChannels * kBitsPerSample / 8;
      fwrite(buffer, 1, bytes, session->file);
      session->data_bytes += bytes;
    }
  }
  return NULL;
}

static void session_free(VoiceSession* session, gboolean discard) {
  if (session->thread != NULL) {
    session->stopping = TRUE;
    g_thread_join(session->thread);
    session->thread = NULL;
  }
  if (session->pcm != NULL && session->close_pcm != NULL) {
    session->close_pcm(session->pcm);
    session->pcm = NULL;
  }
  if (session->file != NULL) {
    if (!discard) {
      fseek(session->file, 0, SEEK_SET);
      write_wav_header(session->file, (uint32_t)session->data_bytes);
    }
    fclose(session->file);
    session->file = NULL;
  }
  if (discard && session->path != NULL) {
    g_unlink(session->path);
  }
  if (session->library != NULL) {
    dlclose(session->library);
  }
  g_free(session->path);
  g_free(session);
}

// Returns NULL on success, else a user-readable reason (g_free).
static char* start_recording(void) {
  if (g_session != NULL) return NULL;  // already recording
  void* library = dlopen("libasound.so.2", RTLD_NOW);
  if (library == NULL) {
    return g_strdup(
        "ALSA (libasound) is not available on this Linux system, "
        "so TongCut cannot record here. Import a voice file "
        "instead.");
  }
  snd_pcm_open_fn pcm_open =
      (snd_pcm_open_fn)dlsym(library, "snd_pcm_open");
  snd_pcm_set_params_fn set_params =
      (snd_pcm_set_params_fn)dlsym(library, "snd_pcm_set_params");
  snd_pcm_readi_fn readi =
      (snd_pcm_readi_fn)dlsym(library, "snd_pcm_readi");
  snd_pcm_close_fn close_pcm =
      (snd_pcm_close_fn)dlsym(library, "snd_pcm_close");
  snd_strerror_fn strerror_fn =
      (snd_strerror_fn)dlsym(library, "snd_strerror");
  if (pcm_open == NULL || set_params == NULL || readi == NULL ||
      close_pcm == NULL) {
    dlclose(library);
    return g_strdup(
        "The ALSA library on this system is incomplete, so "
        "TongCut cannot record here. Import a voice file instead.");
  }
  snd_pcm_t* pcm = NULL;
  int result = pcm_open(&pcm, "default", SND_PCM_STREAM_CAPTURE, 0);
  if (result < 0 || pcm == NULL) {
    char* reason = g_strdup_printf(
        "Linux could not open the default microphone (%s). Check "
        "a microphone is connected and not muted, or import a "
        "voice file instead.",
        strerror_fn != NULL ? strerror_fn(result) : "ALSA error");
    dlclose(library);
    return reason;
  }
  result = set_params(pcm, SND_PCM_FORMAT_S16_LE,
                      SND_PCM_ACCESS_RW_INTERLEAVED, kChannels,
                      kSampleRate, 1 /* soft resample */,
                      500000 /* latency us */);
  if (result < 0) {
    char* reason = g_strdup_printf(
        "Linux microphone does not accept 44.1 kHz mono capture "
        "(%s). Import a voice file instead.",
        strerror_fn != NULL ? strerror_fn(result) : "ALSA error");
    close_pcm(pcm);
    dlclose(library);
    return reason;
  }
  VoiceSession* session = g_new0(VoiceSession, 1);
  session->library = library;
  session->pcm = pcm;
  session->readi = readi;
  session->close_pcm = close_pcm;
  session->path = g_strdup_printf(
      "%s/tongcut-voiceover-%" G_GINT64_FORMAT ".wav", g_get_tmp_dir(),
      g_get_real_time());
  session->file = fopen(session->path, "wb");
  if (session->file == NULL) {
    session_free(session, TRUE);
    return g_strdup(
        "Could not create the voiceover file in the temp "
        "directory.");
  }
  write_wav_header(session->file, 0);  // patched on stop
  session->thread =
      g_thread_new("tongcut-voiceover", capture_thread, session);
  g_session = session;
  return NULL;
}

static void method_call_handler(FlMethodChannel* /*channel*/,
                                FlMethodCall* method_call,
                                gpointer /*user_data*/) {
  const char* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = NULL;
  if (strcmp(method, "start") == 0) {
    char* error = start_recording();
    if (error == NULL) {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(NULL));
    } else {
      response = FL_METHOD_RESPONSE(
          fl_method_error_response_new("voice_recorder", error, NULL));
      g_free(error);
    }
  } else if (strcmp(method, "stop") == 0) {
    if (g_session == NULL) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "voice_recorder", "Voiceover recording was not started.",
          NULL));
    } else {
      VoiceSession* session = g_session;
      g_session = NULL;
      char* path = g_strdup(session->path);
      session_free(session, FALSE);
      // data_bytes was consumed by session_free's header patch;
      // duration comes from the finished file size.
      gint64 size = 0;
      g_autoptr(GFile) file = g_file_new_for_path(path);
      g_autoptr(GFileInfo) info = g_file_query_info(
          file, G_FILE_ATTRIBUTE_STANDARD_SIZE, G_FILE_QUERY_INFO_NONE,
          NULL, NULL);
      if (info != NULL) size = g_file_info_get_size(info);
      if (size <= 44) {
        g_unlink(path);
        response = FL_METHOD_RESPONSE(fl_method_error_response_new(
            "voice_recorder",
            "Voiceover recording captured no audio; nothing was "
            "added. Check the microphone and try again.",
            NULL));
      } else {
        int64_t duration_ms =
            (size - 44) * 1000 /
            (kSampleRate * kChannels * kBitsPerSample / 8);
        g_autoptr(FlValue) map = fl_value_new_map();
        fl_value_set_string_take(map, "path", fl_value_new_string(path));
        fl_value_set_string_take(map, "durationMs",
                                 fl_value_new_int(duration_ms));
        response =
            FL_METHOD_RESPONSE(fl_method_success_response_new(map));
      }
      g_free(path);
    }
  } else if (strcmp(method, "cancel") == 0) {
    if (g_session != NULL) {
      VoiceSession* session = g_session;
      g_session = NULL;
      session_free(session, TRUE);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(NULL));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, NULL);
}

FlMethodChannel* voice_recorder_linux_register(
    FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, "au.parmtech.tongcut/voice_recorder",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_handler,
                                            NULL, NULL);
  return channel;
}
