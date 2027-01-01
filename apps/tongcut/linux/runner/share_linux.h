// Linux share/reveal channel (slice B, blueprint 6.13/9.10).
//
// Linux has no OS share sheet and xdg-desktop-portal has no
// share interface. What the desktop DOES offer, in order:
//   1. org.freedesktop.FileManager1.ShowItems — opens the
//      user's file manager with the exported file SELECTED
//      (Nautilus/Dolphin/Thunar/... implement it), so the
//      user can share/send it from there. This is strictly
//      better than xdg-open on the folder.
//   2. org.freedesktop.portal.OpenURI.OpenFile with ask=true
//      — the portal "open with" chooser for the file, when no
//      file manager answers ShowItems.
// Both are attempted over the session D-Bus with a short
// timeout; the result map says which one actually happened
// ({outcome: fileManager|portalOpenWith|failed, message}).
// Dart keeps the folder+clipboard fallback for total failure
// and never claims a share sheet appeared. Real-desktop
// proof: NOT RUN here (host compile + unit tests only; CI
// builds the Linux bundle).
#ifndef RUNNER_SHARE_LINUX_H_
#define RUNNER_SHARE_LINUX_H_

#include <flutter_linux/flutter_linux.h>

// Registers au.parmtech.tongcut/share on [messenger]; the
// returned channel is kept alive by the caller for the
// process lifetime.
FlMethodChannel* share_linux_register(FlBinaryMessenger* messenger);

#endif  // RUNNER_SHARE_LINUX_H_
