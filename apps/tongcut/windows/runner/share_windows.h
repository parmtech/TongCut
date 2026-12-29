#ifndef RUNNER_SHARE_WINDOWS_H_
#define RUNNER_SHARE_WINDOWS_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// Registers the `au.parmtech.tongcut/share` method channel
// (slice 15, blueprint 9.10): the real Windows share UI via WinRT
// DataTransferManager interop for unpackaged desktop apps
// (IDataTransferManagerInterop::GetForWindow +
// ShowShareUIForWindow). Contract shared with Android/iOS/macOS
// (lib/share/share_sheet.dart):
//   shareFile {path, mimeType, subject, text} -> true once the
//   share UI has been shown; an error (or false) when it cannot
//   be shown, so Dart runs the honest Explorer+clipboard
//   fallback and says so. Whether the user then sent the file
//   anywhere is the system's business and is not claimed.
// Real share-destination proof on Windows hardware: NOT RUN
// (CI compiles this and launch-smokes the app binary only).
void RegisterShareChannel(flutter::BinaryMessenger* messenger, HWND window);

#endif  // RUNNER_SHARE_WINDOWS_H_
