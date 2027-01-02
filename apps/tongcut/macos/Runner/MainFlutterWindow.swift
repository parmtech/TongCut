import AVFoundation
import Cocoa
import FlutterMacOS


// Slice 15 round 5: shared smoke-stage writer (file scope so the
// FlutterViewController subclass below can report appearance
// callbacks). Smoke env only; normal launches write nothing.
func tongCutSmokeStage(_ stage: String) {
  let env = ProcessInfo.processInfo.environment
  guard env["TONGCUT_HEADLESS_SMOKE"] != nil
    || env["TONGCUT_SMOKE_MARKER_FILE"] != nil
  else { return }
  NSLog("TONGCUT_SMOKE_NATIVE stage=%@", stage)
  let line = "TONGCUT_SMOKE_NATIVE stage=\(stage)\n"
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

/// Round 5 diagnostic: FlutterMacOS starts the engine / Dart
/// isolate from the view controller's appearance lifecycle.
/// Native stages all fired but Dart main never ran, so record
/// whether loadView/viewWillAppear/viewDidAppear ever fire.
/// Diagnostic only; behaviour is super's, unchanged.
class TongCutFlutterViewController: FlutterViewController {
  override func loadView() {
    tongCutSmokeStage("flutterVC-loadView-enter")
    super.loadView()
    tongCutSmokeStage("flutterVC-loadView-exit")
  }
  override func viewDidLoad() {
    super.viewDidLoad()
    tongCutSmokeStage("flutterVC-viewDidLoad")
  }
  override func viewWillAppear() {
    tongCutSmokeStage("flutterVC-viewWillAppear")
    super.viewWillAppear()
  }
  override func viewDidAppear() {
    super.viewDidAppear()
    tongCutSmokeStage("flutterVC-viewDidAppear")
  }
}

class MainFlutterWindow: NSWindow {
  // M1 preview audio: plays the rendered preview mix WAV
  // (au.parmtech.tongcut/preview_audio, same contract as iOS).
  private var previewPlayer: AVAudioPlayer?
  private var previewAudioChannel: FlutterMethodChannel?
  // N4e voiceover recorder (au.parmtech.tongcut/voice_recorder).
  private var voiceRecorder: AVAudioRecorder?
  private var voiceFile: URL?
  private var voiceRecorderChannel: FlutterMethodChannel?
  // Share sheet (au.parmtech.tongcut/share): NSSharingServicePicker
  // for a finished export/template file.
  private var shareChannel: FlutterMethodChannel?
  // Slice 8 OS file drag-drop (au.parmtech.tongcut/file_drop):
  // files dropped on the window are copied into app-support
  // imports (sandbox-safe real paths for FFmpeg) and reported
  // to Dart, which probes/validates like a picked import.
  private var fileDropChannel: FlutterMethodChannel?
  // Slice 10 decoder-texture preview (identity graphs only;
  // DecoderTextureBridge.swift). Retained for the window's life.
  private var decoderTextureBridge: DecoderTextureBridge?
  private var nativeCrashChannel: FlutterMethodChannel?


  // Slice 15 launch-smoke stage diagnostic (round 4): native
  // willFinish+didFinish fired on the macOS runner but Dart
  // .started never appeared, so the stall is in awakeFromNib /
  // engine startup / isolate spawn. Append a stage line to the
  // same native diag file AppDelegate writes, smoke env only.
  private func smokeStage(_ stage: String) {
    tongCutSmokeStage(stage)
  }

  override func awakeFromNib() {
    smokeStage("awakeFromNib-enter")
    let flutterViewController = TongCutFlutterViewController()
    smokeStage("flutterViewController-created")
    let windowFrame = self.frame
    // contentViewController is set ONCE below, to the drag-drop
    // container controller that properly contains this VC
    // (round 5: setting it here and later replacing contentView
    // with the container can suppress the Flutter VC's
    // appearance callbacks, and FlutterMacOS starts the engine /
    // Dart isolate from that lifecycle -- native launch
    // completed, app became active, Dart main never ran).
    self.setFrame(windowFrame, display: true)

    smokeStage("before-registerPlugins")
    RegisterGeneratedPlugins(registry: flutterViewController)
    smokeStage("after-registerPlugins")

    smokeStage("before-decoderBridge")
    // FlutterMacOS: registrar is non-optional, messenger/textures
    // are properties (unlike iOS). Slice 10 API; do not regress.
    let registrar = flutterViewController.registrar(
      forPlugin: "DecoderTextureBridge"
    )
    decoderTextureBridge = DecoderTextureBridge(
      messenger: registrar.messenger,
      textureRegistry: registrar.textures
    )

    smokeStage("after-decoderBridge")
    let channel = FlutterMethodChannel(
      name: "au.parmtech.tongcut/preview_audio",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    previewAudioChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "play":
        let args = call.arguments as? [String: Any] ?? [:]
        guard let path = args["path"] as? String, !path.isEmpty else {
          result(
            FlutterError(
              code: "preview_audio", message: "No path given",
              details: nil
            )
          )
          return
        }
        do {
          self.previewPlayer?.stop()
          self.previewPlayer = nil
          let player = try AVAudioPlayer(
            contentsOf: URL(fileURLWithPath: path)
          )
          player.prepareToPlay()
          guard player.play() else {
            result(
              FlutterError(
                code: "preview_audio",
                message: "AVAudioPlayer refused to play",
                details: nil
              )
            )
            return
          }
          self.previewPlayer = player
          result(nil)
        } catch {
          result(
            FlutterError(
              code: "preview_audio", message: "\(error)", details: nil
            )
          )
        }
      case "stop":
        self.previewPlayer?.stop()
        self.previewPlayer = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // N4e voiceover: microphone capture to app-private AAC .m4a.
    // Permission is requested only on `start` (the Record tap).
    let voiceChannel = FlutterMethodChannel(
      name: "au.parmtech.tongcut/voice_recorder",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    voiceRecorderChannel = voiceChannel
    voiceChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "start":
        guard self.voiceRecorder == nil else {
          result(
            FlutterError(
              code: "voice_recorder",
              message: "A voiceover recording is already in progress.",
              details: nil
            )
          )
          return
        }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
          DispatchQueue.main.async {
            guard granted else {
              result(
                FlutterError(
                  code: "voice_recorder",
                  message: "Microphone permission was denied, so nothing "
                    + "was recorded. Allow microphone access or import a "
                    + "voice file instead.",
                  details: nil
                )
              )
              return
            }
            do {
              let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
              )[0].appendingPathComponent("voiceover", isDirectory: true)
              try FileManager.default.createDirectory(
                at: support, withIntermediateDirectories: true
              )
              let file = support.appendingPathComponent(
                "voiceover-\(UUID().uuidString).m4a"
              )
              let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128000,
              ]
              let recorder = try AVAudioRecorder(
                url: file, settings: settings
              )
              recorder.prepareToRecord()
              guard recorder.record() else {
                result(
                  FlutterError(
                    code: "voice_recorder",
                    message: "Microphone recording failed to start.",
                    details: nil
                  )
                )
                return
              }
              self.voiceRecorder = recorder
              self.voiceFile = file
              result(nil)
            } catch {
              result(
                FlutterError(
                  code: "voice_recorder",
                  message: "Microphone recording failed to start: \(error)",
                  details: nil
                )
              )
            }
          }
        }
      case "stop":
        guard let recorder = self.voiceRecorder, let file = self.voiceFile
        else {
          result(
            FlutterError(
              code: "voice_recorder",
              message: "No voiceover recording is in progress.",
              details: nil
            )
          )
          return
        }
        let durationMs = Int(recorder.currentTime * 1000)
        recorder.stop()
        self.voiceRecorder = nil
        self.voiceFile = nil
        let size =
          (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]
            as? Int) ?? 0
        guard size > 0 else {
          result(
            FlutterError(
              code: "voice_recorder",
              message: "Voiceover recording produced no audio; "
                + "nothing was added.",
              details: nil
            )
          )
          return
        }
        result(["path": file.path, "durationMs": durationMs])
      case "cancel":
        self.voiceRecorder?.stop()
        if let file = self.voiceFile {
          try? FileManager.default.removeItem(at: file)
        }
        self.voiceRecorder = nil
        self.voiceFile = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Share sheet: NSSharingServicePicker anchored to the content
    // view. Result is true once the picker is shown (the user may
    // dismiss it — that is not claimed as a completed share).
    let share = FlutterMethodChannel(
      name: "au.parmtech.tongcut/share",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    shareChannel = share
    share.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard call.method == "shareFile" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      guard let path = args["path"] as? String, !path.isEmpty else {
        result(
          FlutterError(
            code: "share", message: "No file path given", details: nil
          )
        )
        return
      }
      let size =
        (try? FileManager.default.attributesOfItem(atPath: path)[.size]
          as? Int) ?? 0
      guard FileManager.default.fileExists(atPath: path), size > 0 else {
        result(
          FlutterError(
            code: "share",
            message: "File does not exist or is empty: \(path)",
            details: nil
          )
        )
        return
      }
      guard let view = self.contentView else {
        result(
          FlutterError(
            code: "share",
            message: "No window content view to anchor the share picker",
            details: nil
          )
        )
        return
      }
      var items: [Any] = [URL(fileURLWithPath: path)]
      if let text = args["text"] as? String, !text.isEmpty {
        items.append(text)
      }
      let picker = NSSharingServicePicker(items: items)
      picker.show(
        relativeTo: view.bounds, of: view, preferredEdge: .minY
      )
      result(true)
    }

    let drop = FlutterMethodChannel(
      name: "au.parmtech.tongcut/file_drop",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    fileDropChannel = drop
    // Wrap the Flutter view in a drop container: AppKit finds
    // the dragging destination by walking ancestors of the hit
    // view, and NSView (not NSWindow) carries the destination
    // methods in Swift.
    let flutterView = flutterViewController.view
    let container = FileDropContainerView(frame: flutterView.frame)
    container.channel = drop
    container.autoresizingMask = [.width, .height]
    flutterView.autoresizingMask = [.width, .height]
    flutterView.frame = container.bounds
    container.registerForDraggedTypes([.fileURL])
    // Proper view-controller containment (round 5 fix): the
    // container gets its own controller, the Flutter VC is its
    // child, and the window's contentViewController is set once
    // to the container controller. The previous shape set
    // contentViewController = flutterViewController, then
    // replaced self.contentView with the container and manually
    // reparented the Flutter view -- AppKit appearance callbacks
    // (viewWillAppear/viewDidAppear) for the Flutter VC can be
    // suppressed by that, and FlutterMacOS starts the engine /
    // Dart isolate from that lifecycle. That fits every round
    // 1-4 observation: awakeFromNib/willFinish/didFinish/
    // didBecomeActive all fired, Dart main never ran, and
    // iOS/Windows/Linux (no such wrapping) pass. Drag-drop is
    // unchanged: AppKit still walks ancestors of the hit view
    // and finds the container's dragging destination.
    let containerController = NSViewController()
    containerController.view = container
    containerController.addChild(flutterViewController)
    container.addSubview(flutterView)
    self.contentViewController = containerController
    smokeStage("after-containment")

    // Round 5: is the Dart snapshot/framework actually in the
    // bundle the engine must load? (Universal merge only lipo'd
    // FFmpeg/deps -- make-universal-macos.sh never touches
    // App.framework; flutter build macos --release produces the
    // universal app itself. This records presence either way.)
    let frameworksDir = Bundle.main.bundleURL
      .appendingPathComponent("Contents/Frameworks")
    for rel in [
      "App.framework/App",
      "App.framework/Resources/flutter_assets",
      "FlutterMacOS.framework/FlutterMacOS",
    ] {
      let present = FileManager.default.fileExists(
        atPath: frameworksDir.appendingPathComponent(rel).path
      )
      smokeStage("bundle-\(rel)-\(present ? "present" : "MISSING")")
    }
    smokeStage("before-superAwakeFromNib")
    // Slice C (9.4) native crash capture channel.
    let crash = FlutterMethodChannel(
      name: "au.parmtech.tongcut/native_crash",
      binaryMessenger: flutterViewController.engine.binaryMessenger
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

    super.awakeFromNib()
    smokeStage("after-superAwakeFromNib")
  }

}

/// Slice 8 drop container: wraps the Flutter view, registers
/// for file URLs, copies dropped files into app-support imports
/// (sandbox-safe paths) and reports them to Dart.
class FileDropContainerView: NSView {
  var channel: FlutterMethodChannel?

  override func draggingEntered(
    _ sender: NSDraggingInfo
  ) -> NSDragOperation {
    channel?.invokeMethod(
      "dragState", arguments: ["active": true]
    )
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    channel?.invokeMethod(
      "dragState", arguments: ["active": false]
    )
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let urls =
      sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL] ?? []
    var paths: [String] = []
    var refused = 0
    let imports = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    )[0].appendingPathComponent("imports", isDirectory: true)
    try? FileManager.default.createDirectory(
      at: imports, withIntermediateDirectories: true
    )
    for url in urls {
      var destination = imports.appendingPathComponent(
        url.lastPathComponent
      )
      var counter = 1
      while FileManager.default.fileExists(atPath: destination.path) {
        let base = url.deletingPathExtension().lastPathComponent
        destination = imports.appendingPathComponent(
          "\(base)-\(counter)"
        ).appendingPathExtension(url.pathExtension)
        counter += 1
      }
      do {
        try FileManager.default.copyItem(at: url, to: destination)
        paths.append(destination.path)
      } catch {
        refused += 1
      }
    }
    channel?.invokeMethod(
      "filesDropped",
      arguments: ["paths": paths, "nativeRefused": refused]
    )
    return !paths.isEmpty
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
