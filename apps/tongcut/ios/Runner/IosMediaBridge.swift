import AVFoundation
import Flutter
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// iOS side of the `au.parmtech.tongcut/native_media` channel (K1,
/// M2): bundled in-process FFmpeg, Photos picker import, Files
/// picker import, Photos export save (video + photo), and the
/// app-support drafts directory. Dart contract: ios_media.dart.
///
/// Import copies picked media into app-private Documents/imports —
/// FFmpeg always gets a real filesystem path and no Photos read
/// permission is requested (PHPicker runs out-of-process). Export
/// save uses add-only Photos authorization
/// (NSPhotoLibraryAddUsageDescription); the finished file is only
/// handed here after a successful encode, so a partial export can
/// never reach Photos.
final class IosMediaBridge: NSObject {
  static let channelName = "au.parmtech.tongcut/native_media"

  /// SceneDelegate attaches the slice-8 drop interaction to the
  /// Flutter view once the scene connects.
  static weak var shared: IosMediaBridge?

  // Slice 8 OS file drag-drop (au.parmtech.tongcut/file_drop):
  // iPad drag from Files/Photos; dropped items are copied into
  // app-private imports and reported to Dart, which probes and
  // validates like a picked import.
  private let fileDropChannel: FlutterMethodChannel

  private let channel: FlutterMethodChannel
  // M1 preview audio: plays the rendered preview mix WAV.
  private let previewAudioChannel: FlutterMethodChannel
  private var previewPlayer: AVAudioPlayer?
  // N4e voiceover recorder (au.parmtech.tongcut/voice_recorder).
  private let voiceRecorderChannel: FlutterMethodChannel
  // Share sheet (au.parmtech.tongcut/share): UIActivityViewController
  // for a finished export/template file.
  private let shareChannel: FlutterMethodChannel

  /// Held while the Dart export queue is active (grace period).
  private var exportBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  private func endExportBackgroundTask() {
    if exportBackgroundTask != .invalid {
      UIApplication.shared.endBackgroundTask(exportBackgroundTask)
      exportBackgroundTask = .invalid
    }
  }
  private var voiceRecorder: AVAudioRecorder?
  private var voiceFile: URL?
  private weak var presenter: UIViewController?
  private var pendingPick: FlutterResult?
  private var pickIsGallery = true
  // Slice B link/copy pick state.
  private var pendingPickDetailed = false
  private var pendingPickLinked = false
  // Security-scoped URLs we hold access to for linked media;
  // released never (bounded by linked imports per session) —
  // stopping access would break in-flight probe/export.
  private var linkedAccessURLs: [URL] = []

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: Self.channelName, binaryMessenger: messenger
    )
    previewAudioChannel = FlutterMethodChannel(
      name: "au.parmtech.tongcut/preview_audio",
      binaryMessenger: messenger
    )
    voiceRecorderChannel = FlutterMethodChannel(
      name: "au.parmtech.tongcut/voice_recorder",
      binaryMessenger: messenger
    )
    shareChannel = FlutterMethodChannel(
      name: "au.parmtech.tongcut/share",
      binaryMessenger: messenger
    )
    fileDropChannel = FlutterMethodChannel(
      name: "au.parmtech.tongcut/file_drop",
      binaryMessenger: messenger
    )
    super.init()
    Self.shared = self
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    previewAudioChannel.setMethodCallHandler { [weak self] call, result in
      self?.handlePreviewAudio(call, result: result)
    }
    voiceRecorderChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleVoiceRecorder(call, result: result)
    }
    shareChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleShare(call, result: result)
    }
  }

  /// The view controller pickers are presented from. Resolved at
  /// call time from the key window so scene changes cannot strand
  /// a stale controller.
  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
      ?? scenes.first?.windows.first
    var controller = window?.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "nativePaths":
      result(nativePaths())
    case "runFfmpeg", "runFfprobe":
      runFfmpeg(
        args: args, ffprobe: call.method == "runFfprobe", result: result
      )
    case "cancelFfmpeg":
      if let id = args["id"] as? String {
        TongCutFFmpegRunner.shared.cancel(id: id)
      }
      result(nil)
    case "pickMedia":
      pickMedia(gallery: args["gallery"] as? Bool ?? true, result: result)
    case "pickMediaDetailed":
      pickMedia(
        gallery: args["gallery"] as? Bool ?? true,
        linked: (args["mode"] as? String) == "linked",
        detailed: true,
        result: result
      )
    case "resolveLinkedMedia":
      result(resolveLinkedMedia(bookmark: args["linkBookmark"] as? String))
    case "publishExport":
      publishExport(args: args, result: result)
    case "publishPhoto":
      publishPhoto(args: args, result: result)
    case "exportBackgroundStart":
      // Export-completion: iOS grants only a short grace period
      // (beginBackgroundTask, typically ~30s) — enough to finish
      // a nearly-done export, NOT indefinite background
      // encoding. The Dart label says so honestly.
      if exportBackgroundTask == .invalid {
        exportBackgroundTask = UIApplication.shared.beginBackgroundTask(
          withName: "TongCut export"
        ) { [weak self] in
          self?.endExportBackgroundTask()
        }
      }
      result(nil)
    case "exportBackgroundUpdate":
      // No progress notification on iOS; assertion already held.
      result(nil)
    case "exportBackgroundStop":
      endExportBackgroundTask()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Share sheet

  /// Presents UIActivityViewController for one finished file.
  /// Result is true once presented (the user may cancel — that is
  /// not claimed as a completed share). iPad gets a popover anchor
  /// on the presenter view, without which presentation crashes.
  private func handleShare(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard call.method == "shareFile" else {
      result(FlutterMethodNotImplemented)
      return
    }
    let args = call.arguments as? [String: Any] ?? [:]
    guard let path = args["path"] as? String, !path.isEmpty else {
      result(
        FlutterError(code: "share", message: "No file path given", details: nil)
      )
      return
    }
    let url = URL(fileURLWithPath: path)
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
    guard let presenter = topViewController() else {
      result(
        FlutterError(
          code: "share",
          message: "No view controller to present the share sheet from",
          details: nil
        )
      )
      return
    }
    var items: [Any] = [url]
    if let text = args["text"] as? String, !text.isEmpty {
      items.append(text)
    }
    let sheet = UIActivityViewController(
      activityItems: items, applicationActivities: nil
    )
    if let subject = args["subject"] as? String, !subject.isEmpty {
      sheet.setValue(subject, forKey: "subject")
    }
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(
        x: presenter.view.bounds.midX,
        y: presenter.view.bounds.midY,
        width: 0,
        height: 0
      )
      popover.permittedArrowDirections = []
    }
    presenter.present(sheet, animated: true) {
      result(true)
    }
  }

  // MARK: - Preview audio (M1)

  private func handlePreviewAudio(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    switch call.method {
    case "play":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let path = args["path"] as? String, !path.isEmpty else {
        result(
          FlutterError(
            code: "preview_audio", message: "No path given", details: nil
          )
        )
        return
      }
      do {
        previewPlayer?.stop()
        previewPlayer = nil
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback)
        try session.setActive(true)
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
        previewPlayer = player
        result(nil)
      } catch {
        result(
          FlutterError(
            code: "preview_audio", message: "\(error)", details: nil
          )
        )
      }
    case "stop":
      previewPlayer?.stop()
      previewPlayer = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Voiceover recorder (N4e)

  /// Microphone capture to app-private AAC .m4a. Permission is
  /// requested only on `start` (the user's Record tap); denial is
  /// an honest error, never a silent empty take.
  private func handleVoiceRecorder(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    switch call.method {
    case "start":
      guard voiceRecorder == nil else {
        result(
          FlutterError(
            code: "voice_recorder",
            message: "A voiceover recording is already in progress.",
            details: nil
          )
        )
        return
      }
      AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
        DispatchQueue.main.async {
          guard let self else { return }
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
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default)
            try session.setActive(true)
            let dir = self.stagingDir("voiceover")
            let file = dir.appendingPathComponent(
              "voiceover-\(UUID().uuidString).m4a"
            )
            let settings: [String: Any] = [
              AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
              AVSampleRateKey: 48000,
              AVNumberOfChannelsKey: 1,
              AVEncoderBitRateKey: 128000,
            ]
            let recorder = try AVAudioRecorder(url: file, settings: settings)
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
      guard let recorder = voiceRecorder, let file = voiceFile else {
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
      voiceRecorder = nil
      voiceFile = nil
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
      voiceRecorder?.stop()
      if let file = voiceFile {
        try? FileManager.default.removeItem(at: file)
      }
      voiceRecorder = nil
      voiceFile = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Paths

  private func documentsDir() -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  private func stagingDir(_ name: String) -> URL {
    let dir = documentsDir().appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true
    )
    return dir
  }

  /// `Library/Application Support` (M2): persistent, backed up,
  /// not user-visible, and never purged like Caches/tmp. Created
  /// on access (iOS does not create it for us).
  func appSupportDir() -> URL {
    let dir = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    )[0]
    try? FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true
    )
    return dir
  }

  /// Drafts inside app-support (M2). There is deliberately no
  /// Documents/Caches/tmp fallback: drafts must survive and must
  /// not be user-visible files.
  func draftsDir() -> URL {
    let dir = appSupportDir()
      .appendingPathComponent("drafts", isDirectory: true)
    try? FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true
    )
    return dir
  }

  private func nativePaths() -> [String: Any] {
    [
      "documentsDir": documentsDir().path,
      "cacheDir": FileManager.default.urls(
        for: .cachesDirectory, in: .userDomainMask
      )[0].path,
      "importsDir": stagingDir("imports").path,
      "exportsDir": stagingDir("exports").path,
      "appSupportDir": appSupportDir().path,
      "draftsDir": draftsDir().path,
      "bundledFfmpeg": TongCutFFmpegRunner.shared.isBundled,
    ]
  }

  // MARK: - FFmpeg

  private func runFfmpeg(
    args: [String: Any], ffprobe: Bool, result: @escaping FlutterResult
  ) {
    guard let id = args["id"] as? String,
      let argv = args["args"] as? [String]
    else {
      result(
        FlutterError(
          code: "bad_args", message: "runFfmpeg needs {id, args}",
          details: nil
        )
      )
      return
    }
    TongCutFFmpegRunner.shared.run(
      id: id, args: argv, ffprobe: ffprobe,
      onProgressUs: { [weak self] outTimeUs in
        DispatchQueue.main.async {
          self?.channel.invokeMethod(
            "ffmpegProgress",
            arguments: ["id": id, "outTimeMs": outTimeUs]
          )
        }
      },
      completion: { outcome in
        DispatchQueue.main.async {
          switch outcome {
          case .success(let run):
            result([
              "exitCode": run.exitCode,
              "stdout": FlutterStandardTypedData(bytes: run.stdout),
              "stderr": run.stderr,
            ])
          case .failure(let error):
            result(
              FlutterError(
                code: "ffmpeg_unavailable",
                message: String(describing: error), details: nil
              )
            )
          }
        }
      }
    )
  }

  // MARK: - Picker import

  /// Resolves a stored security-scoped bookmark to a usable
  /// path, starting access. Nil = broken link (file moved
  /// beyond the bookmark / deleted / stale) — Dart surfaces
  /// missing-media + relink, never a placeholder.
  private func resolveLinkedMedia(bookmark: String?) -> String? {
    guard let bookmark, let data = Data(base64Encoded: bookmark) else {
      return nil
    }
    var stale = false
    guard let url = try? URL(
      resolvingBookmarkData: data,
      options: [.withoutUI],
      relativeTo: nil,
      bookmarkDataIsStale: &stale
    ) else {
      return nil
    }
    guard url.startAccessingSecurityScopedResource() else {
      return nil
    }
    linkedAccessURLs.append(url)
    guard FileManager.default.fileExists(atPath: url.path) else {
      return nil
    }
    return url.path
  }

  private func pickMedia(
    gallery: Bool,
    linked: Bool = false,
    detailed: Bool = false,
    result: @escaping FlutterResult
  ) {
    guard pendingPick == nil else {
      result(
        FlutterError(
          code: "picker_busy", message: "A picker is already open",
          details: nil
        )
      )
      return
    }
    guard let presenter = topViewController() else {
      result(
        FlutterError(
          code: "no_presenter",
          message: "No view controller to present the picker from",
          details: nil
        )
      )
      return
    }
    pendingPick = result
    pickIsGallery = gallery
    pendingPickDetailed = detailed
    pendingPickLinked = linked
    // PHPicker cannot hand out a durable file link, so a
    // linked gallery pick uses the document picker over
    // visual media instead (labelled in Dart/UI).
    if gallery && !linked {
      var configuration = PHPickerConfiguration(photoLibrary: .shared())
      configuration.filter = .any(of: [.videos, .images])
      configuration.selectionLimit = 0
      // Current representation: the file as stored, no transcoding
      // surprises; FFmpeg probes whatever arrives.
      configuration.preferredAssetRepresentationMode = .current
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      presenter.present(picker, animated: true)
    } else {
      let types: [UTType] = gallery
        ? [.movie, .video, .image]
        : [.movie, .video, .image, .audio]
      let picker = UIDocumentPickerViewController(
        forOpeningContentTypes: types, asCopy: !linked
      )
      picker.delegate = self
      picker.allowsMultipleSelection = true
      presenter.present(picker, animated: true)
    }
  }

  private func finishPick(paths: [String]) {
    let result = pendingPick
    let detailed = pendingPickDetailed
    pendingPick = nil
    pendingPickDetailed = false
    pendingPickLinked = false
    if detailed {
      result?(
        paths.map {
          [
            "path": $0,
            "mode": "copied",
            "linkUri": nil,
            "linkBookmark": nil,
            "displayName": ($0 as NSString).lastPathComponent,
          ] as [String: Any?]
        }
      )
    } else {
      result?(paths)
    }
  }

  private func finishPickDetailed(items: [[String: Any?]]) {
    let result = pendingPick
    pendingPick = nil
    pendingPickDetailed = false
    pendingPickLinked = false
    result?(items)
  }

  private func failPick(_ message: String) {
    let result = pendingPick
    pendingPick = nil
    result?(
      FlutterError(code: "pick_failed", message: message, details: nil)
    )
  }

  /// Unique destination in imports/ for a picked file, preserving
  /// its extension so probe/validation see the real container.
  static func importDestination(
    in dir: URL, suggestedName: String?, type: UTType?
  ) -> URL {
    var base = "picked-\(UUID().uuidString)"
    if let suggestedName, !suggestedName.isEmpty {
      base = (suggestedName as NSString).deletingPathExtension
      if base.isEmpty { base = "picked-\(UUID().uuidString)" }
    }
    var ext = (suggestedName as NSString?)?.pathExtension ?? ""
    if ext.isEmpty {
      ext = type?.preferredFilenameExtension ?? "bin"
    }
    var destination = dir.appendingPathComponent(base)
      .appendingPathExtension(ext)
    var counter = 1
    while FileManager.default.fileExists(atPath: destination.path) {
      destination = dir.appendingPathComponent("\(base)-\(counter)")
        .appendingPathExtension(ext)
      counter += 1
    }
    return destination
  }

  private func copyIntoImports(_ source: URL) throws -> String {
    let destination = Self.importDestination(
      in: stagingDir("imports"),
      suggestedName: source.lastPathComponent, type: nil
    )
    try FileManager.default.copyItem(at: source, to: destination)
    return destination.path
  }

  // MARK: - Photos export save

  private func publishExport(
    args: [String: Any], result: @escaping FlutterResult
  ) {
    publish(args: args, photo: false, result: result)
  }

  private func publishPhoto(
    args: [String: Any], result: @escaping FlutterResult
  ) {
    publish(args: args, photo: true, result: result)
  }

  private func publish(
    args: [String: Any], photo: Bool, result: @escaping FlutterResult
  ) {
    guard let path = args["path"] as? String, !path.isEmpty else {
      result(
        FlutterError(
          code: "bad_args",
          message: "\(photo ? "publishPhoto" : "publishExport") needs {path}",
          details: nil
        )
      )
      return
    }
    let completion: (Result<String, Error>) -> Void = { outcome in
      switch outcome {
      case .success(let identifier):
        result(identifier)
      case .failure(let error):
        result(
          FlutterError(
            code: "photos_save_failed",
            message: error.localizedDescription, details: nil
          )
        )
      }
    }
    if photo {
      savePhotoToPhotos(path: path, completion: completion)
    } else {
      saveExportToPhotos(path: path, completion: completion)
    }
  }

  /// Image extensions photo export may publish (M2). Anything else
  /// is refused instead of guessed: a PNG saved through the video
  /// creation request (or vice versa) would fail or corrupt.
  static func isImagePath(_ path: String) -> Bool {
    ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif"]
      .contains((path as NSString).pathExtension.lowercased())
  }

  /// Saves a finished photo export to Photos as an image asset
  /// (M2, add-only authorization). Internal so RunnerTests can
  /// prove the exact code path the channel uses, on a simulator.
  func savePhotoToPhotos(
    path: String,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    guard Self.isImagePath(path) else {
      completion(
        .failure(
          NSError(
            domain: "au.parmtech.tongcut.photos", code: 4,
            userInfo: [
              NSLocalizedDescriptionKey:
                "Photo export must be an image file, got: \(path)"
            ]
          )
        )
      )
      return
    }
    saveToPhotos(path: path, photo: true, completion: completion)
  }

  /// Saves a finished export video to Photos (add-only
  /// authorization). Internal so RunnerTests can prove the exact
  /// code path the channel uses, on a simulator.
  func saveExportToPhotos(
    path: String,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    saveToPhotos(path: path, photo: false, completion: completion)
  }

  private func saveToPhotos(
    path: String, photo: Bool,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: path) else {
      completion(
        .failure(
          NSError(
            domain: "au.parmtech.tongcut.photos", code: 1,
            userInfo: [
              NSLocalizedDescriptionKey:
                "Export file does not exist: \(path)"
            ]
          )
        )
      )
      return
    }
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          completion(
            .failure(
              NSError(
                domain: "au.parmtech.tongcut.photos", code: 2,
                userInfo: [
                  NSLocalizedDescriptionKey:
                    "Photos add permission was not granted "
                    + "(status \(status.rawValue)); the export file "
                    + "is kept in the app exports folder."
                ]
              )
            )
          )
        }
        return
      }
      var placeholder: PHObjectPlaceholder?
      PHPhotoLibrary.shared().performChanges({
        let request = photo
          ? PHAssetCreationRequest
            .creationRequestForAssetFromImage(atFileURL: url)
          : PHAssetCreationRequest
            .creationRequestForAssetFromVideo(atFileURL: url)
        placeholder = request?.placeholderForCreatedAsset
      }) { success, error in
        DispatchQueue.main.async {
          if success, let identifier = placeholder?.localIdentifier {
            completion(.success(identifier))
          } else {
            completion(
              .failure(
                error
                  ?? NSError(
                    domain: "au.parmtech.tongcut.photos", code: 3,
                    userInfo: [
                      NSLocalizedDescriptionKey:
                        "Photos save failed without an error"
                    ]
                  )
              )
            )
          }
        }
      }
    }
  }
}

// MARK: - PHPickerViewControllerDelegate

extension IosMediaBridge: PHPickerViewControllerDelegate {
  func picker(
    _ picker: PHPickerViewController,
    didFinishPicking results: [PHPickerResult]
  ) {
    picker.dismiss(animated: true)
    if results.isEmpty {
      finishPick(paths: [])
      return
    }
    let imports = stagingDir("imports")
    let group = DispatchGroup()
    let lock = NSLock()
    var paths: [String] = []
    var failures: [String] = []
    for item in results {
      let provider = item.itemProvider
      // Prefer a movie representation, then image; loadFileRepresentation
      // hands us a temporary file that must be copied before returning.
      let type: UTType = provider.hasItemConformingToTypeIdentifier(
        UTType.movie.identifier
      ) ? .movie : .image
      group.enter()
      provider.loadFileRepresentation(
        forTypeIdentifier: type.identifier
      ) { url, error in
        defer { group.leave() }
        guard let url else {
          lock.lock()
          failures.append(error?.localizedDescription ?? "unknown load error")
          lock.unlock()
          return
        }
        do {
          let destination = Self.importDestination(
            in: imports, suggestedName: url.lastPathComponent, type: type
          )
          try FileManager.default.copyItem(at: url, to: destination)
          lock.lock()
          paths.append(destination.path)
          lock.unlock()
        } catch {
          lock.lock()
          failures.append(error.localizedDescription)
          lock.unlock()
        }
      }
    }
    group.notify(queue: .main) { [weak self] in
      guard let self else { return }
      if paths.isEmpty, !failures.isEmpty {
        self.failPick(
          "Could not import picked media: \(failures.joined(separator: "; "))"
        )
      } else {
        self.finishPick(paths: paths)
      }
    }
  }
}

// MARK: - UIDocumentPickerDelegate

extension IosMediaBridge: UIDocumentPickerDelegate {
  func documentPicker(
    _ controller: UIDocumentPickerViewController,
    didPickDocumentsAt urls: [URL]
  ) {
    if pendingPickLinked {
      // asCopy: false — security-scoped originals. Bookmark
      // each one so the link survives relaunch; a file whose
      // bookmark cannot be created falls back to an honest
      // copy and reports mode copied.
      var items: [[String: Any?]] = []
      for url in urls {
        let accessing = url.startAccessingSecurityScopedResource()
        if accessing { linkedAccessURLs.append(url) }
        if let bookmark = try? url.bookmarkData(
          options: [.minimalBookmark],
          includingResourceValuesForKeys: nil,
          relativeTo: nil
        ) {
          items.append([
            "path": url.path,
            "mode": "linked",
            "linkUri": url.absoluteString,
            "linkBookmark": bookmark.base64EncodedString(),
            "displayName": url.lastPathComponent,
          ])
        } else if let copied = try? copyIntoImports(url) {
          items.append([
            "path": copied,
            "mode": "copied",
            "linkUri": nil,
            "linkBookmark": nil,
            "displayName": url.lastPathComponent,
          ])
        }
      }
      if items.isEmpty {
        failPick("Could not import picked files as linked media.")
      } else {
        finishPickDetailed(items: items)
      }
      return
    }
    do {
      // asCopy: true already gave us app-owned copies; move them
      // into imports/ so staging cleanup has one home.
      let paths = try urls.map { try copyIntoImports($0) }
      finishPick(paths: paths)
    } catch {
      failPick("Could not import picked files: \(error.localizedDescription)")
    }
  }

  func documentPickerWasCancelled(
    _ controller: UIDocumentPickerViewController
  ) {
    finishPick(paths: [])
  }
}


extension IosMediaBridge: UIDropInteractionDelegate {
  /// Attaches the drop interaction to the Flutter view (called
  /// from SceneDelegate when the scene connects).
  func attachDropInteraction(to view: UIView) {
    view.addInteraction(UIDropInteraction(delegate: self))
  }

  func dropInteraction(
    _ interaction: UIDropInteraction,
    canHandle session: UIDropSession
  ) -> Bool {
    session.hasItemsConforming(toTypeIdentifiers: [
      UTType.fileURL.identifier,
      UTType.movie.identifier,
      UTType.audio.identifier,
      UTType.image.identifier,
    ])
  }

  func dropInteraction(
    _ interaction: UIDropInteraction,
    sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    fileDropChannel.invokeMethod("dragState", arguments: ["active": true])
    return UIDropProposal(operation: .copy)
  }

  func dropInteraction(
    _ interaction: UIDropInteraction,
    sessionDidExit session: UIDropSession
  ) {
    fileDropChannel.invokeMethod("dragState", arguments: ["active": false])
  }

  func dropInteraction(
    _ interaction: UIDropInteraction,
    sessionDidEnd session: UIDropSession
  ) {
    fileDropChannel.invokeMethod("dragState", arguments: ["active": false])
  }

  func dropInteraction(
    _ interaction: UIDropInteraction,
    performDrop session: UIDropSession
  ) {
    let providers = session.items.map { $0.itemProvider }
    let group = DispatchGroup()
    let lock = NSLock()
    var paths: [String] = []
    var refused = 0
    for provider in providers {
      // Prefer a concrete media type so the copied file keeps a
      // real extension for probe/validation.
      let type =
        [UTType.movie, UTType.audio, UTType.image, UTType.data]
        .first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        ?? UTType.data
      group.enter()
      provider.loadFileRepresentation(
        forTypeIdentifier: type.identifier
      ) { [weak self] url, _ in
        defer { group.leave() }
        guard let self, let url else {
          lock.lock()
          refused += 1
          lock.unlock()
          return
        }
        // The representation URL is temporary: copy now, inside
        // the completion, into app-private imports.
        do {
          let copied = try self.copyIntoImports(url)
          lock.lock()
          paths.append(copied)
          lock.unlock()
        } catch {
          lock.lock()
          refused += 1
          lock.unlock()
        }
      }
    }
    group.notify(queue: .main) { [weak self] in
      self?.fileDropChannel.invokeMethod(
        "filesDropped",
        arguments: ["paths": paths, "nativeRefused": refused]
      )
    }
  }
}
