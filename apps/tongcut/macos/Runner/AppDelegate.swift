import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // Slice 15 launch-smoke native diagnostic (PR #142 macOS exit
  // 124, no Dart .started sidecar): when the smoke env is set,
  // drop a file in Application Support (sandbox-redirected into
  // the app container) as soon as AppKit finishes launching.
  // CI reads it to tell "native app never launched" (sandbox /
  // signing / Gatekeeper stall before any user code) apart from
  // "native launched, Dart main never ran" (engine/plugin stall)
  // and "Dart ran, no first frame". Diagnostic only: the proof
  // bar stays the Dart first-frame marker + exit 0. Normal
  // launches (env unset) write nothing.
  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    let env = ProcessInfo.processInfo.environment
    guard env["TONGCUT_HEADLESS_SMOKE"] == "1" else { return }
    let marker = env["TONGCUT_SMOKE_MARKER_FILE"] ?? "(unset)"
    let line = "TONGCUT_SMOKE_NATIVE_LAUNCHED bundle="
      + (Bundle.main.bundleIdentifier ?? "(none)")
      + " marker=\(marker)\n"
    NSLog("%@", line)
    if let support = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first {
      try? FileManager.default.createDirectory(
        at: support, withIntermediateDirectories: true
      )
      try? line.write(
        to: support.appendingPathComponent("tongcut-smoke-native.txt"),
        atomically: true, encoding: .utf8
      )
    }
  }
}
