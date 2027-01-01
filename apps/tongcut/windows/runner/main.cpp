#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // MediaPipe metrics dead-proxy block, set at process start
  // before Flutter/Dart or the MediaPipe runtime loads: the
  // Dart-side block (face_landmarker_service.dart) runs before
  // FaceLandmarker.create, but the slice C Windows capture
  // showed external metrics connections on some runs, so the
  // proxy environment must already be dead before anything
  // native can cache it. TongCut has no network features, so
  // nothing else in the process needs a proxy. Both the Win32
  // environment block and the CRT environment are set.
  for (const wchar_t* key : {L"https_proxy", L"http_proxy",
                             L"HTTPS_PROXY", L"HTTP_PROXY",
                             L"ALL_PROXY", L"all_proxy"}) {
    ::SetEnvironmentVariableW(key, L"http://127.0.0.1:9");
    _wputenv_s(key, L"http://127.0.0.1:9");
  }
  ::SetEnvironmentVariableW(L"no_proxy", L"");
  ::SetEnvironmentVariableW(L"NO_PROXY", L"");
  _wputenv_s(L"no_proxy", L"");
  _wputenv_s(L"NO_PROXY", L"");
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"tongcut", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
