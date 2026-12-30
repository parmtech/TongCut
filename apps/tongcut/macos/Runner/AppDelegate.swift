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
  // 124, no Dart .started sidecar, round 3): drop a file in
  // Application Support (sandbox-redirected into the app
  // container) at BOTH will-finish and did-finish launching,
  // before super, whenever either smoke env var is present.
  // Round 2 wrote only in didFinishLaunching and only when
  // TONGCUT_HEADLESS_SMOKE == "1", and CI saw no native file at
  // all -- which could not distinguish "env never reached the
  // app" from "didFinishLaunching never fired" from "super
  // blocked". Now env key NAMES seen (never values, except the
  // marker path CI itself set) go to NSLog unconditionally, and
  // the file records each stage. Diagnostic only: proof bar
  // stays Dart first-frame marker + process self-exit. Normal
  // launches (both env vars unset) write no file.
  private func smokeDiagnostic(stage: String) {
    let env = ProcessInfo.processInfo.environment
    let tongcutKeys = env.keys.filter { $0.hasPrefix("TONGCUT_") }.sorted()
    NSLog(
      "TONGCUT_SMOKE_NATIVE stage=%@ tongcutEnvKeys=%@",
      stage, tongcutKeys.joined(separator: ",")
    )
    guard env["TONGCUT_HEADLESS_SMOKE"] != nil
      || env["TONGCUT_SMOKE_MARKER_FILE"] != nil
    else { return }
    let line = "TONGCUT_SMOKE_NATIVE stage=\(stage)"
      + " bundle=" + (Bundle.main.bundleIdentifier ?? "(none)")
      + " smoke=" + (env["TONGCUT_HEADLESS_SMOKE"] ?? "(unset)")
      + " marker=" + (env["TONGCUT_SMOKE_MARKER_FILE"] ?? "(unset)")
      + " tongcutEnvKeys=" + tongcutKeys.joined(separator: ",")
      + "\n"
    guard let support = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first else { return }
    try? FileManager.default.createDirectory(
      at: support, withIntermediateDirectories: true
    )
    let file = support.appendingPathComponent("tongcut-smoke-native.txt")
    if let handle = try? FileHandle(forWritingTo: file) {
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
      try? handle.close()
    } else {
      try? line.write(to: file, atomically: true, encoding: .utf8)
    }
  }

  override func applicationWillFinishLaunching(_ notification: Notification) {
    smokeDiagnostic(stage: "willFinishLaunching")
    super.applicationWillFinishLaunching(notification)
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    smokeDiagnostic(stage: "didFinishLaunching")
    super.applicationDidFinishLaunching(notification)
  }

  // Round 4: didFinish fired but Dart main never ran. If
  // didBecomeActive also fires, AppKit activation completed and
  // the stall is purely engine/isolate; if it never fires, the
  // runner GUI session never activates the app (window-server /
  // TCC / session stall) and the engine may be waiting on that.
  override func applicationDidBecomeActive(_ notification: Notification) {
    smokeDiagnostic(stage: "didBecomeActive")
    // Round 5: record the window/VC shape at activation. If the
    // Flutter VC is not in the containment tree or its view is
    // not in a window, appearance callbacks (engine start) can
    // be suppressed even though the app is active.
    let windows = NSApplication.shared.windows
    let first = windows.first
    let vc = first?.contentViewController
    let childClasses = (vc?.children ?? [])
      .map { String(describing: type(of: $0)) }
      .joined(separator: ",")
    smokeDiagnostic(
      stage: "windowShape windows=\(windows.count)"
        + " visible=\(first?.isVisible ?? false)"
        + " contentVC=\(vc.map { String(describing: type(of: $0)) } ?? "none")"
        + " children=[\(childClasses)]"
        + " contentViewInWindow=\(first?.contentView?.window != nil)"
    )
    super.applicationDidBecomeActive(notification)
  }
}
