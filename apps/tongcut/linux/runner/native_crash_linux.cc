#include "native_crash_linux.h"

#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <string>

// Slice C (9.4) Linux native crash capture. The signal handler
// uses only async-signal-safe calls (open/write/close, manual
// integer formatting): no malloc, no stdio, no backtrace library
// (backtrace() is not async-signal-safe). It records the signal
// number; symbolication/grouping remains NOT RUN (no backend).
namespace {

char g_crash_dir[1024] = {0};
volatile sig_atomic_t g_armed = 0;
struct sigaction g_previous[NSIG];

const int kSignals[] = {SIGSEGV, SIGABRT, SIGBUS, SIGFPE, SIGILL};

void WriteAll(int fd, const char* text) {
  size_t len = strlen(text);
  while (len > 0) {
    ssize_t n = write(fd, text, len);
    if (n <= 0) return;
    text += n;
    len -= static_cast<size_t>(n);
  }
}

void AppendInt(char* buf, size_t cap, long value) {
  size_t len = strlen(buf);
  char digits[24];
  int d = 0;
  if (value == 0) digits[d++] = '0';
  while (value > 0 && d < 23) {
    digits[d++] = static_cast<char>('0' + (value % 10));
    value /= 10;
  }
  while (d > 0 && len + 1 < cap) buf[len++] = digits[--d];
  buf[len] = '\0';
}

void CrashSignalHandler(int sig) {
  if (g_armed && g_crash_dir[0] != '\0') {
    char path[1200];
    path[0] = '\0';
    strncat(path, g_crash_dir, sizeof(path) - 1);
    strncat(path, "/native-crash-", sizeof(path) - strlen(path) - 1);
    AppendInt(path, sizeof(path), static_cast<long>(time(nullptr)));
    strncat(path, ".txt", sizeof(path) - strlen(path) - 1);
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd >= 0) {
      char line[128];
      line[0] = '\0';
      strncat(line, "kind=signal-", sizeof(line) - 1);
      AppendInt(line, sizeof(line), sig);
      strncat(line, "\nNative signal ", sizeof(line) - strlen(line) - 1);
      AppendInt(line, sizeof(line), sig);
      strncat(line, " captured by TongCut native crash handler.\n",
              sizeof(line) - strlen(line) - 1);
      WriteAll(fd, line);
      close(fd);
    }
  }
  // Restore previous handler and re-raise: crash semantics (core
  // dump, exit status) stay exactly as without TongCut capture.
  sigaction(sig, &g_previous[sig], nullptr);
  raise(sig);
}

bool Arm(const std::string& directory, bool enabled) {
  if (!enabled) {
    g_armed = 0;
    return true;
  }
  if (directory.empty() || directory.size() >= sizeof(g_crash_dir)) {
    return false;
  }
  mkdir(directory.c_str(), 0700);
  strncpy(g_crash_dir, directory.c_str(), sizeof(g_crash_dir) - 1);
  g_crash_dir[sizeof(g_crash_dir) - 1] = '\0';
  for (int sig : kSignals) {
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = CrashSignalHandler;
    sigemptyset(&action.sa_mask);
    action.sa_flags = 0;
    if (sigaction(sig, &action, &g_previous[sig]) != 0) return false;
  }
  g_armed = 1;
  return true;
}

void MethodCallHandler(FlMethodChannel* /*channel*/,
                       FlMethodCall* method_call, gpointer /*user_data*/) {
  const gchar* method = fl_method_call_get_name(method_call);
  if (strcmp(method, "install") != 0) {
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(method_call);
  std::string directory;
  bool enabled = false;
  if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* dir = fl_value_lookup_string(args, "directory");
    if (dir != nullptr && fl_value_get_type(dir) == FL_VALUE_TYPE_STRING) {
      directory = fl_value_get_string(dir);
    }
    FlValue* en = fl_value_lookup_string(args, "enabled");
    if (en != nullptr && fl_value_get_type(en) == FL_VALUE_TYPE_BOOL) {
      enabled = fl_value_get_bool(en);
    }
  }
  bool ok = Arm(directory, enabled);
  g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
      fl_method_success_response_new(fl_value_new_bool(ok)));
  fl_method_call_respond(method_call, response, nullptr);
}

}  // namespace

FlMethodChannel* native_crash_linux_register(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, "au.parmtech.tongcut/native_crash",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, MethodCallHandler,
                                            nullptr, nullptr);
  return channel;
}
