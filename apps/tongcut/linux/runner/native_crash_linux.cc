#include "native_crash_linux.h"

#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

#include <string>

// Slice C (9.4) Linux native crash capture; slice K adds the
// symbolication-ready raw contract (signal=/fault=/frame=
// <module>+0x<offset>). The signal handler uses only
// async-signal-safe calls (open/write/close, manual integer/hex
// formatting): no malloc, no stdio, no backtrace library
// (backtrace() is not async-signal-safe). The module table is
// parsed from /proc/self/maps at arm time (normal context), so
// the handler only does a linear lookup over fixed storage; the
// PC offset is ASLR-independent and symbolicates offline against
// the symbol archive matching the report's buildId. Grouping is
// local in Dart (crash_reports.dart); no backend, no upload.
namespace {

char g_crash_dir[1024] = {0};
volatile sig_atomic_t g_armed = 0;
volatile sig_atomic_t g_in_handler = 0;
struct sigaction g_previous[NSIG];

constexpr int kMaxModules = 256;
struct ModuleRange {
  uintptr_t start;
  uintptr_t end;
  char name[64];
};
ModuleRange g_modules[kMaxModules];
int g_module_count = 0;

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

void AppendStr(char* buf, size_t cap, const char* text) {
  size_t len = strlen(buf);
  while (*text != '\0' && len + 1 < cap) buf[len++] = *text++;
  buf[len] = '\0';
}

void AppendHex(char* buf, size_t cap, uintptr_t value) {
  AppendStr(buf, cap, "0x");
  char digits[20];
  int d = 0;
  if (value == 0) digits[d++] = '0';
  while (value > 0 && d < 19) {
    int nibble = static_cast<int>(value & 0xf);
    digits[d++] = static_cast<char>(nibble < 10 ? '0' + nibble
                                                : 'a' + nibble - 10);
    value >>= 4;
  }
  char tmp[21];
  int t = 0;
  while (d > 0) tmp[t++] = digits[--d];
  tmp[t] = '\0';
  AppendStr(buf, cap, tmp);
}

uintptr_t ProgramCounter(void* context) {
  auto* uc = static_cast<ucontext_t*>(context);
  if (uc == nullptr) return 0;
#if defined(__x86_64__)
  return static_cast<uintptr_t>(uc->uc_mcontext.gregs[REG_RIP]);
#elif defined(__aarch64__)
  return static_cast<uintptr_t>(uc->uc_mcontext.pc);
#else
  return 0;
#endif
}

void CrashSignalHandler(int sig, siginfo_t* info, void* context) {
  if (g_armed && !g_in_handler && g_crash_dir[0] != '\0') {
    g_in_handler = 1;
    char path[1200];
    path[0] = '\0';
    strncat(path, g_crash_dir, sizeof(path) - 1);
    strncat(path, "/native-crash-", sizeof(path) - strlen(path) - 1);
    AppendInt(path, sizeof(path), static_cast<long>(time(nullptr)));
    strncat(path, ".txt", sizeof(path) - strlen(path) - 1);
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd >= 0) {
      char line[512];
      line[0] = '\0';
      AppendStr(line, sizeof(line), "kind=signal-");
      AppendInt(line, sizeof(line), sig);
      AppendStr(line, sizeof(line), "\nsignal=");
      AppendInt(line, sizeof(line), sig);
      AppendStr(line, sizeof(line), "\n");
      if (info != nullptr && info->si_addr != nullptr) {
        AppendStr(line, sizeof(line), "fault=");
        AppendHex(line, sizeof(line),
                  reinterpret_cast<uintptr_t>(info->si_addr));
        AppendStr(line, sizeof(line), "\n");
      }
      uintptr_t pc = ProgramCounter(context);
      if (pc != 0) {
        for (int i = 0; i < g_module_count; i++) {
          if (pc >= g_modules[i].start && pc < g_modules[i].end) {
            AppendStr(line, sizeof(line), "frame=");
            AppendStr(line, sizeof(line), g_modules[i].name);
            AppendStr(line, sizeof(line), "+");
            AppendHex(line, sizeof(line), pc - g_modules[i].start);
            AppendStr(line, sizeof(line), "\n");
            break;
          }
        }
      }
      AppendStr(line, sizeof(line),
                "Native signal captured by TongCut native crash handler.\n");
      WriteAll(fd, line);
      close(fd);
    }
    g_in_handler = 0;
  }
  // Restore previous handler and re-raise: crash semantics (core
  // dump, exit status) stay exactly as without TongCut capture.
  sigaction(sig, &g_previous[sig], nullptr);
  raise(sig);
}

// Parses /proc/self/maps into the fixed module table. Normal
// context only (arm time); the handler never parses.
void RefreshModuleTable() {
  g_module_count = 0;
  FILE* maps = fopen("/proc/self/maps", "r");
  if (maps == nullptr) return;
  char line[1024];
  while (fgets(line, sizeof(line), maps) != nullptr &&
         g_module_count < kMaxModules) {
    unsigned long long start = 0, end = 0;
    char perms[8] = {0};
    char path[512] = {0};
    if (sscanf(line, "%llx-%llx %7s %*s %*s %*s %511[^\n]", &start, &end,
               perms, path) < 3) {
      continue;
    }
    if (perms[2] != 'x') continue;
    const char* name = strrchr(path, '/');
    name = name != nullptr ? name + 1 : path;
    size_t name_len = strlen(name);
    while (name_len > 0 && name[name_len - 1] == ' ') name_len--;
    if (name_len == 0 || name[0] == '[') continue;
    ModuleRange& module = g_modules[g_module_count];
    module.start = static_cast<uintptr_t>(start);
    module.end = static_cast<uintptr_t>(end);
    size_t copy = name_len < sizeof(module.name) - 1
                      ? name_len
                      : sizeof(module.name) - 1;
    memcpy(module.name, name, copy);
    module.name[copy] = '\0';
    g_module_count++;
  }
  fclose(maps);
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
  RefreshModuleTable();
  for (int sig : kSignals) {
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = CrashSignalHandler;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_SIGINFO;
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
