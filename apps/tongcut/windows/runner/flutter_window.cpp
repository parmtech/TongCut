#include "flutter_window.h"

#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>

#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "process_control_windows.h"
#include "native_crash_windows.h"
#include "share_windows.h"
#include "voice_recorder_windows.h"

namespace {

// Slice 8: minimal IDropTarget so files dragged from Explorer
// onto the Flutter view reach Dart as real paths
// (au.parmtech.tongcut/file_drop). Dart probes/validates and
// refuses honestly; nothing is imported natively.
class FileDropTarget : public IDropTarget {
 public:
  explicit FileDropTarget(
      std::shared_ptr<flutter::MethodChannel<>> channel)
      : channel_(std::move(channel)) {}

  // IUnknown
  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (riid == IID_IUnknown || riid == IID_IDropTarget) {
      *ppv = static_cast<IDropTarget*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }
  STDMETHODIMP_(ULONG) AddRef() override {
    return InterlockedIncrement(&ref_count_);
  }
  STDMETHODIMP_(ULONG) Release() override {
    ULONG count = InterlockedDecrement(&ref_count_);
    if (count == 0) delete this;
    return count;
  }

  STDMETHODIMP DragEnter(IDataObject* data, DWORD /*key_state*/,
                         POINTL /*point*/, DWORD* effect) override {
    FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1,
                        TYMED_HGLOBAL};
    if (data->QueryGetData(&format) != S_OK) {
      *effect = DROPEFFECT_NONE;
      return S_OK;
    }
    *effect = DROPEFFECT_COPY;
    InvokeDragState(true);
    return S_OK;
  }

  STDMETHODIMP DragOver(DWORD /*key_state*/, POINTL /*point*/,
                        DWORD* effect) override {
    *effect = DROPEFFECT_COPY;
    return S_OK;
  }

  STDMETHODIMP DragLeave() override {
    InvokeDragState(false);
    return S_OK;
  }

  STDMETHODIMP Drop(IDataObject* data, DWORD /*key_state*/,
                    POINTL /*point*/, DWORD* effect) override {
    *effect = DROPEFFECT_COPY;
    FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1,
                        TYMED_HGLOBAL};
    STGMEDIUM medium;
    if (data->GetData(&format, &medium) != S_OK) return S_OK;
    HDROP drop = static_cast<HDROP>(medium.hGlobal);
    UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    flutter::EncodableList paths;
    for (UINT i = 0; i < count; i++) {
      UINT length = DragQueryFileW(drop, i, nullptr, 0);
      std::vector<wchar_t> buffer(length + 1);
      if (DragQueryFileW(drop, i, buffer.data(), length + 1) == 0) {
        continue;
      }
      int utf8_length = WideCharToMultiByte(
          CP_UTF8, 0, buffer.data(), -1, nullptr, 0, nullptr, nullptr);
      if (utf8_length <= 1) continue;
      std::vector<char> utf8(utf8_length);
      WideCharToMultiByte(CP_UTF8, 0, buffer.data(), -1, utf8.data(),
                          utf8_length, nullptr, nullptr);
      paths.push_back(flutter::EncodableValue(std::string(utf8.data())));
    }
    ReleaseStgMedium(&medium);
    channel_->InvokeMethod(
        "filesDropped",
        std::make_unique<flutter::EncodableValue>(
            flutter::EncodableMap{
                {flutter::EncodableValue("paths"),
                 flutter::EncodableValue(paths)},
                {flutter::EncodableValue("nativeRefused"),
                 flutter::EncodableValue(0)},
            }));
    return S_OK;
  }

 private:
  void InvokeDragState(bool active) {
    channel_->InvokeMethod(
        "dragState",
        std::make_unique<flutter::EncodableValue>(
            flutter::EncodableMap{
                {flutter::EncodableValue("active"),
                 flutter::EncodableValue(active)},
            }));
  }

  std::shared_ptr<flutter::MethodChannel<>> channel_;
  LONG ref_count_ = 1;
};

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterVoiceRecorderChannel(
      flutter_controller_->engine()->messenger());
  // Slice C (9.4) native crash capture; Dart arms it only with
  // the user's opt-in consent.
  RegisterNativeCrashChannel(flutter_controller_->engine()->messenger());
  // Slice 15 native share UI (au.parmtech.tongcut/share): WinRT
  // DataTransferManager interop anchored to this window.
  RegisterShareChannel(flutter_controller_->engine()->messenger(),
                       GetHandle());
  // Slice B running-export pause/resume (thread suspension of
  // the FFmpeg child; Windows has no SIGSTOP).
  RegisterProcessControlChannel(
      flutter_controller_->engine()->messenger());
  // Slice 8 file drag-drop: OLE drop target on the Flutter view.
  file_drop_channel_ = std::make_shared<flutter::MethodChannel<>>(
      flutter_controller_->engine()->messenger(),
      "au.parmtech.tongcut/file_drop",
      &flutter::StandardMethodCodec::GetInstance());
  auto* drop_target = new FileDropTarget(file_drop_channel_);
  file_drop_target_ = drop_target;
  RegisterDragDrop(flutter_controller_->view()->GetNativeWindow(),
                   drop_target);
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    RevokeDragDrop(flutter_controller_->view()->GetNativeWindow());
  }
  if (file_drop_target_ != nullptr) {
    static_cast<FileDropTarget*>(file_drop_target_)->Release();
    file_drop_target_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
