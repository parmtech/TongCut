// Slice K (9.4) Android NDK signal capture.
//
// Slice C captured uncaught Kotlin/Java exceptions only; a crash
// inside native code (bundled FFmpeg, MediaPipe, the Flutter
// engine) killed the process with no local report. This small
// library installs SA_SIGINFO handlers for SIGSEGV/SIGABRT/
// SIGBUS/SIGFPE/SIGILL under the same opt-in consent: Dart arms
// it via MainActivity only while the toggle is on.
//
// On a signal the handler writes one bounded raw file in the
// shared contract (docs/CRASH_REPORTING.md):
//   kind=signal-<n>
//   signal=<n>
//   fault=0x<faulting address>
//   frame=<module>+0x<pc offset within module>
// using only async-signal-safe calls (open/write/close, manual
// integer/hex formatting, no malloc/stdio/backtrace). The module
// table is parsed from /proc/self/maps at install time (normal
// context), so the handler only does a linear lookup over fixed
// storage; the PC offset is ASLR-independent and symbolicates
// offline against the symbol archive matching the report's
// buildId. Then the previous handler is restored and the signal
// re-raised, so OS crash behaviour (tombstone, exit status) is
// unchanged. Dart redacts/bounds/groups at next launch; nothing
// is uploaded. No minidump is written.
#include <fcntl.h>
#include <jni.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

#include <cstdio>
#include <string>

namespace {

constexpr int kSignals[] = {SIGSEGV, SIGABRT, SIGBUS, SIGFPE, SIGILL};
constexpr int kMaxModules = 256;

struct ModuleRange {
  uintptr_t start;
  uintptr_t end;
  char name[64];
};

ModuleRange g_modules[kMaxModules];
int g_module_count = 0;
char g_crash_dir[1024] = {0};
volatile sig_atomic_t g_armed = 0;
volatile sig_atomic_t g_in_handler = 0;
struct sigaction g_previous[NSIG];
bool g_installed = false;

void WriteAll(int fd, const char* text) {
  size_t len = strlen(text);
  while (len > 0) {
    ssize_t n = write(fd, text, len);
    if (n <= 0) return;
    text += n;
    len -= static_cast<size_t>(n);
  }
}

void AppendStr(char* buf, size_t cap, const char* text) {
  size_t len = strlen(buf);
  while (*text != '\0' && len + 1 < cap) buf[len++] = *text++;
  buf[len] = '\0';
}

void AppendInt(char* buf, size_t cap, long value) {
  char digits[24];
  int d = 0;
  if (value == 0) digits[d++] = '0';
  while (value > 0 && d < 23) {
    digits[d++] = static_cast<char>('0' + (value % 10));
    value /= 10;
  }
  char tmp[25];
  int t = 0;
  while (d > 0) tmp[t++] = digits[--d];
  tmp[t] = '\0';
  AppendStr(buf, cap, tmp);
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
#if defined(__aarch64__)
  return static_cast<uintptr_t>(uc->uc_mcontext.pc);
#elif defined(__x86_64__)
  return static_cast<uintptr_t>(uc->uc_mcontext.gregs[REG_RIP]);
#elif defined(__arm__)
  return static_cast<uintptr_t>(uc->uc_mcontext.arm_pc);
#elif defined(__i386__)
  return static_cast<uintptr_t>(uc->uc_mcontext.gregs[REG_EIP]);
#else
  return 0;
#endif
}

void CrashSignalHandler(int sig, siginfo_t* info, void* context) {
  if (g_armed && !g_in_handler && g_crash_dir[0] != '\0') {
    g_in_handler = 1;
    char path[1200];
    path[0] = '\0';
    AppendStr(path, sizeof(path), g_crash_dir);
    AppendStr(path, sizeof(path), "/native-crash-");
    AppendInt(path, sizeof(path), static_cast<long>(time(nullptr)));
    AppendStr(path, sizeof(path), ".txt");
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
                "Native signal captured by TongCut NDK crash handler.\n");
      WriteAll(fd, line);
      close(fd);
    }
    g_in_handler = 0;
  }
  // Restore previous handler and re-raise: crash semantics stay
  // exactly as without TongCut capture.
  sigaction(sig, &g_previous[sig], nullptr);
  raise(sig);
}

// Parses /proc/self/maps into the fixed module table. Normal
// context only (install time); the handler never parses.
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
    // addr perms offset dev inode pathname
    if (sscanf(line, "%llx-%llx %7s %*s %*s %*s %511[^\n]", &start, &end,
               perms, path) < 3) {
      continue;
    }
    if (perms[2] != 'x') continue;  // executable mappings only
    const char* name = strrchr(path, '/');
    name = name != nullptr ? name + 1 : path;
    // Trim trailing spaces sscanf may keep from the pathname field.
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
  if (!g_installed) {
    for (int sig : kSignals) {
      struct sigaction action;
      memset(&action, 0, sizeof(action));
      action.sa_sigaction = CrashSignalHandler;
      sigemptyset(&action.sa_mask);
      action.sa_flags = SA_SIGINFO;
      if (sigaction(sig, &action, &g_previous[sig]) != 0) return false;
    }
    g_installed = true;
  }
  g_armed = 1;
  return true;
}

}  // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_au_parmtech_tongcut_MainActivity_nativeCrashInstall(
    JNIEnv* env, jobject /*thiz*/, jstring directory, jboolean enabled) {
  std::string dir;
  if (directory != nullptr) {
    const char* chars = env->GetStringUTFChars(directory, nullptr);
    if (chars != nullptr) {
      dir = chars;
      env->ReleaseStringUTFChars(directory, chars);
    }
  }
  return Arm(dir, enabled == JNI_TRUE) ? JNI_TRUE : JNI_FALSE;
}
