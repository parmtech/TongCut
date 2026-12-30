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
  }
}
