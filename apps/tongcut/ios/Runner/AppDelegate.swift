import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // K1 iOS media bridge (bundled FFmpeg + Photos picker/save).
  // Retained for the app's lifetime; the channel handler is
  // registered in its initializer.
  private var iosMediaBridge: IosMediaBridge?
  // Slice 10 decoder-texture preview (identity graphs only;
  // DecoderTextureBridge.swift). Retained for the app's lifetime.
  private var decoderTextureBridge: DecoderTextureBridge?
  private var nativeCrashChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Slice 15 iOS simulator launch smoke diagnostics (PR #142):
    // the smoke timed out (exit 124) with no first-frame marker
    // and no Dart watchdog line, which cannot distinguish env
    // vars not reaching the process from the Dart isolate never
    // starting. CI therefore also passes the marker path as a
    // launch argument (delivered by launchd, independent of
    // SIMCTL_CHILD_ env forwarding); native startup drops a
    // `.native` sidecar next to it, SceneDelegate a `.scene`
    // sidecar. Diagnostics only -- the proof marker is still
    // written by Dart after the first frame, never here.
    // Record the pre-setenv environment in the sidecar: this is
    // the only evidence of whether SIMCTL_CHILD_ forwarding
    // delivered the smoke vars to the native process at all
    // (round 2 could not distinguish that from Dart not seeing
    // them). Key names + the smoke value only.
    let preEnv = ProcessInfo.processInfo.environment
    let tongcutKeys = preEnv.keys
      .filter { $0.hasPrefix("TONGCUT_") }.sorted()
    // Round 3: also record the Documents path written to, so it
    // can be compared with the documentsDir Dart reports in its
    // `.started` sidecar (they must be the same directory: both
    // are FileManager .documentDirectory).
    let documentsDir = FileManager.default.urls(
      for: .documentDirectory, in: .userDomainMask
    ).first
    AppDelegate.writeSmokeSidecar(
      ".native",
      extra: "envBeforeSetenv smoke="
        + (preEnv["TONGCUT_HEADLESS_SMOKE"] ?? "(unset)")
        + " marker="
        + (preEnv["TONGCUT_SMOKE_MARKER_FILE"] ?? "(unset)")
        + " tongcutKeys=" + tongcutKeys.joined(separator: ",")
        + " documents=" + (documentsDir?.path ?? "(none)")
    )
    // Arm the Dart smoke hook from the launch argument itself:
    // if SIMCTL_CHILD_ env forwarding failed, Dart's
    // Platform.environment would never see the smoke vars and
    // the app would idle until the CI timeout (observed twice,
    // PR #142). setenv before the implicit engine starts makes
    // the launch argument authoritative; normal launches have
    // no such argument and are untouched.
    if let markerPath = AppDelegate.smokeMarkerPath {
      setenv("TONGCUT_HEADLESS_SMOKE", "1", 1)
      setenv("TONGCUT_SMOKE_MARKER_FILE", markerPath, 1)
      // Rounds 2-3: setenv before super still did not arm the
      // Dart hook, and the `.native` sidecar proved the native
      // process received the SIMCTL_CHILD_ env -- Dart's
      // Platform.environment snapshot simply never contains it
      // (nor a usable HOME: round 2's $HOME/Documents config
      // read never found this file). Dart now locates Documents
      // via the nativePaths channel instead, which reports this
      // same .documentDirectory. Drop the marker path in a
      // config file there; Dart reads it consume-once at
      // startup. Written only when CI passes the launch
      // argument; normal launches write nothing. The proof
      // marker is still written only by Dart after frame one.
      if let documents = documentsDir {
        try? (markerPath + "\n").write(
          to: documents.appendingPathComponent(
            "tongcut-smoke-config.txt"
          ),
          atomically: true, encoding: .utf8
        )
      }
    }
    // Slice C (9.7): binary edit/export e2e arming, same
    // launch-argument + config-file channel as the smoke hook
    // (env never reaches Dart on iOS simulator). CI passes
    // --tongcut-binary-e2e-marker=<path>; Dart consumes the
    // config once and runs the self-test after first frame.
    for argument in ProcessInfo.processInfo.arguments
    where argument.hasPrefix("--tongcut-binary-e2e-marker=") {
      let marker = String(
        argument.dropFirst("--tongcut-binary-e2e-marker=".count))
      if !marker.isEmpty, let documents = documentsDir {
        try? (marker + "\n").write(
          to: documents.appendingPathComponent(
            "tongcut-binary-e2e-config.txt"
          ),
          atomically: true, encoding: .utf8
        )
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Marker path from `--tongcut-smoke-marker=<path>` launch
  /// argument, else the TONGCUT_SMOKE_MARKER_FILE environment
  /// variable. Nil in every normal launch.
  static var smokeMarkerPath: String? {
    for argument in ProcessInfo.processInfo.arguments
    where argument.hasPrefix("--tongcut-smoke-marker=") {
      let path = String(argument.dropFirst("--tongcut-smoke-marker=".count))
      if !path.isEmpty { return path }
    }
    if let path = ProcessInfo.processInfo.environment[
      "TONGCUT_SMOKE_MARKER_FILE"
    ], !path.isEmpty {
      return path
    }
    return nil
  }

  static func writeSmokeSidecar(_ suffix: String, extra: String = "") {
    guard let markerPath = smokeMarkerPath else { return }
    try? "TONGCUT_SMOKE_SIDECAR \(suffix) \(extra)\n".write(
      toFile: markerPath + suffix, atomically: true, encoding: .utf8
    )
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "IosMediaBridge"
    ) {
      iosMediaBridge = IosMediaBridge(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "DecoderTextureBridge"
    ) {
      decoderTextureBridge = DecoderTextureBridge(
        messenger: registrar.messenger(),
        textureRegistry: registrar.textures()
      )
    }
    // Slice C (9.4) native crash capture channel.
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "NativeCrash"
    ) {
      let crash = FlutterMethodChannel(
        name: "au.parmtech.tongcut/native_crash",
        binaryMessenger: registrar.messenger()
      )
      nativeCrashChannel = crash
      crash.setMethodCallHandler { call, result in
        guard call.method == "install" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let args = call.arguments as? [String: Any] ?? [:]
        result(installNativeCrashHandler(
          directory: args["directory"] as? String ?? "",
          enabled: args["enabled"] as? Bool ?? false))
      }
    }
  }
}

// Slice C (9.4) native crash capture
// (au.parmtech.tongcut/native_crash, contract in
// lib/settings/native_crash.dart). Dart arms it with the
// crash-log directory only when the user opted in. Captures
// NSExceptions and POSIX signals: writes one bounded raw file,
// then re-raises / chains so crash behaviour is unchanged.
// Dart redacts/bounds at next launch. No upload, no minidump.
private var nativeCrashSignalPath: [CChar] = []
private var nativeCrashPendingPath: [CChar] = []
private var nativeCrashFd: Int32 = -1
private var nativeCrashFileHandle: FileHandle?
private var nativeCrashArmed = false
private var nativeCrashDirectory: String?

private func nativeCrashSignalHandler(_ sig: Int32) {
  if nativeCrashArmed && !nativeCrashPendingPath.isEmpty {
    // Swift cannot call open(2) at all (variadic, unavailable),
    // so the pending file is pre-created (0600) and pre-opened
    // at install time under a .tmp name Dart ingest ignores;
    // the handler lseek/write/close/rename(2)s it to the final
    // .txt name (all async-signal-safe). No crash -> no .txt.
    let fd = nativeCrashFd
    if fd >= 0 {
      _ = lseek(fd, 0, SEEK_SET)
      let line = "kind=signal-\(sig)\nsignal=\(sig)\nNative signal \(sig) captured by TongCut native crash handler.\n"
      line.withCString { ptr in _ = write(fd, ptr, strlen(ptr)) }
      close(fd)
      nativeCrashPendingPath.withUnsafeBufferPointer { pending in
        nativeCrashSignalPath.withUnsafeBufferPointer { final in
          _ = rename(pending.baseAddress, final.baseAddress)
        }
      }
    }
  }
  signal(sig, SIG_DFL)
  raise(sig)
}

private func installNativeCrashHandler(directory: String, enabled: Bool) -> Bool {
  if !enabled {
    nativeCrashArmed = false
    return true
  }
  if directory.isEmpty { return false }
  try? FileManager.default.createDirectory(
    atPath: directory, withIntermediateDirectories: true)
  nativeCrashDirectory = directory
  let stamp = Int(Date().timeIntervalSince1970)
  nativeCrashSignalPath = Array(
    "\(directory)/native-crash-\(stamp).txt".utf8CString)
  let pendingPath = "\(directory)/native-crash-pending-\(stamp).tmp"
  nativeCrashPendingPath = Array(pendingPath.utf8CString)
  FileManager.default.createFile(
    atPath: pendingPath, contents: nil,
    attributes: [.posixPermissions: 0o600])
  nativeCrashFileHandle = FileHandle(forWritingAtPath: pendingPath)
  nativeCrashFd = nativeCrashFileHandle?.fileDescriptor ?? -1
  NSSetUncaughtExceptionHandler { exception in
    guard nativeCrashArmed, let dir = nativeCrashDirectory else { return }
    let detail = "kind=nsexception\n\(exception.name.rawValue): "
      + "\(exception.reason ?? "")\n"
      + exception.callStackSymbols.prefix(40).joined(separator: "\n")
    let file = "\(dir)/native-crash-\(Int(Date().timeIntervalSince1970)).txt"
    try? String(detail.prefix(16384)).write(
      toFile: file, atomically: true, encoding: .utf8)
  }
  for sig in [SIGSEGV, SIGABRT, SIGBUS, SIGFPE, SIGILL] {
    signal(sig, nativeCrashSignalHandler)
  }
  nativeCrashArmed = true
  return true
}
