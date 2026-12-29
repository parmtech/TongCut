// Windows native share UI (slice 15, blueprint 9.10).
//
// TongCut is an unpackaged Win32 app, so the packaged-app
// DataTransferManager::GetForCurrentView() does not apply. The
// supported desktop route is IDataTransferManagerInterop:
// GetForWindow(hwnd) gives the DataTransferManager bound to our
// window and ShowShareUIForWindow(hwnd) presents the system
// share UI (Windows 10 1809+). The file itself is handed over as
// a StorageFile in the DataRequested handler, with a deferral
// while GetFileFromPathAsync completes.
//
// Failure honesty: every step can fail (old Windows, no share
// targets registered, file vanished). Any failure returns an
// error to Dart, which then runs the Explorer-select + clipboard
// fallback and tells the user the sheet did not open. Success
// means only "the share UI was shown" -- never that the file
// was sent anywhere.

// MSVC 14.52 STL hard-errors on <experimental/coroutine>, which
// the C++/WinRT headers pull in at C++17; silence that specific
// deprecation (Microsoft's own documented switch) before any
// WinRT header. Long-term fix is C++20, a runner-wide change.
#define _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS

#include "share_windows.h"

#include <roapi.h>
#include <shobjidl.h>  // IDataTransferManagerInterop (shobjidl_core.h)

#include <memory>
#include <string>
#include <variant>
#include <vector>

// MethodChannel/EncodableMap/StandardMethodCodec are NOT pulled
// in by binary_messenger.h (share_windows.h) -- include them
// explicitly, same as voice_recorder_windows.cpp.
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.h>

namespace {

using winrt::Windows::ApplicationModel::DataTransfer::DataPackage;
using winrt::Windows::ApplicationModel::DataTransfer::DataRequestedEventArgs;
using winrt::Windows::ApplicationModel::DataTransfer::DataTransferManager;
using winrt::Windows::Storage::IStorageItem;
using winrt::Windows::Storage::StorageFile;

// The manager + DataRequested registration must stay alive until
// the share UI has asked for the data (which happens after
// ShowShareUIForWindow returns). One share at a time: a new
// shareFile call revokes the previous registration first.
DataTransferManager g_manager{nullptr};
winrt::event_token g_token{};

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int length = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                   static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                      static_cast<int>(utf8.size()), wide.data(), length);
  return wide;
}

std::string StringArg(const flutter::EncodableMap& args, const char* key) {
  auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return std::string();
  if (const auto* value = std::get_if<std::string>(&it->second)) {
    return *value;
  }
  return std::string();
}

// Fills the DataPackage under the request's deferral while
// GetFileFromPathAsync completes. Completion-callback style (no
// coroutines: the runner builds as C++17).
void FillShareData(
    winrt::Windows::ApplicationModel::DataTransfer::DataRequest request,
    std::wstring path) {
  auto deferral = request.GetDeferral();
  auto operation =
      StorageFile::GetFileFromPathAsync(winrt::hstring{path});
  operation.Completed(
      [request, deferral](
          winrt::Windows::Foundation::IAsyncOperation<StorageFile> const& op,
          winrt::Windows::Foundation::AsyncStatus status) {
        try {
          if (status ==
              winrt::Windows::Foundation::AsyncStatus::Completed) {
            std::vector<IStorageItem> items;
            items.push_back(op.GetResults());
            request.Data().SetStorageItems(items);
          }
        } catch (...) {
          // The share UI shows the title/text with no file rather
          // than hang on an uncompleted deferral; Dart already
          // verified the file exists and is non-empty.
        }
        deferral.Complete();
      });
}

// Returns an empty string once the share UI is shown, else a
// user-readable reason it could not be.
std::string ShowShareUi(HWND window, const std::string& path,
                        const std::string& subject,
                        const std::string& text) {
  if (window == nullptr || !IsWindow(window)) {
    return "no window to anchor the share UI to";
  }
  // main() already CoInitializeEx(STA); RoInitialize on the same
  // thread/model returns S_FALSE, a different model returns
  // RPC_E_CHANGED_MODE -- both mean COM/WinRT is usable as-is.
  HRESULT hr = RoInitialize(RO_INIT_SINGLETHREADED);
  if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) {
    return "WinRT could not be initialized";
  }
  try {
    // IDataTransferManagerInterop has a cloaked IID: fetch the
    // activation factory as IUnknown/IActivationFactory first,
    // then QueryInterface for the interop interface (asking
    // RoGetActivationFactory for the interop IID directly fails).
    auto interop =
        winrt::get_activation_factory<DataTransferManager>()
            .as<IDataTransferManagerInterop>();
    DataTransferManager manager{nullptr};
    hr = interop->GetForWindow(
        window, winrt::guid_of<DataTransferManager>(),
        winrt::put_abi(manager));
    if (FAILED(hr) || !manager) {
      return "Windows share is not available for this window";
    }
    if (g_manager) {
      g_manager.DataRequested(g_token);
      g_manager = nullptr;
    }
    std::wstring wide_path = Utf8ToWide(path);
    std::wstring title = Utf8ToWide(subject);
    if (title.empty()) {
      size_t slash = wide_path.find_last_of(L"\\/");
      title = slash == std::wstring::npos ? wide_path
                                           : wide_path.substr(slash + 1);
    }
    std::wstring body = Utf8ToWide(text);
    g_token = manager.DataRequested(
        [wide_path, title, body](DataTransferManager const&,
                                 DataRequestedEventArgs const& args) {
          auto request = args.Request();
          request.Data().Properties().Title(winrt::hstring{title});
          if (!body.empty()) {
            request.Data().SetText(winrt::hstring{body});
          }
          FillShareData(request, wide_path);
        });
    g_manager = manager;
    hr = interop->ShowShareUIForWindow(window);
    if (FAILED(hr)) {
      g_manager.DataRequested(g_token);
      g_manager = nullptr;
      return "the Windows share UI could not be shown";
    }
    return std::string();
  } catch (const winrt::hresult_error& error) {
    return "Windows share failed: " +
           std::string(winrt::to_string(error.message()));
  } catch (...) {
    return "Windows share failed";
  }
}

}  // namespace

void RegisterShareChannel(flutter::BinaryMessenger* messenger, HWND window) {
  auto channel = std::make_shared<flutter::MethodChannel<>>(
      messenger, "au.parmtech.tongcut/share",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [window](const flutter::MethodCall<>& call,
               std::unique_ptr<flutter::MethodResult<>> result) {
        if (call.method_name() != "shareFile") {
          result->NotImplemented();
          return;
        }
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (args == nullptr) {
          result->Error("share", "shareFile needs a file path");
          return;
        }
        std::string path = StringArg(*args, "path");
        if (path.empty()) {
          result->Error("share", "shareFile needs a file path");
          return;
        }
        std::string error = ShowShareUi(window, path,
                                        StringArg(*args, "subject"),
                                        StringArg(*args, "text"));
        if (error.empty()) {
          result->Success(flutter::EncodableValue(true));
        } else {
          result->Error("share", error);
        }
      });
  // Keep the channel alive for the process lifetime (same
  // pattern as the voice recorder channel).
  static std::shared_ptr<flutter::MethodChannel<>> keep_alive;
  keep_alive = channel;
}
