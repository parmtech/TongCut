import AVFoundation
import CoreVideo
import Foundation
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

/// iOS/macOS decoder-texture preview (preview parity II, slice 10).
///
/// Channel `au.parmtech.tongcut/decoder_texture` — the same contract
/// as Android `DecoderTextureBridge.kt` (Dart side:
/// lib/preview/frame_source.dart):
///  - open {path, positionMs} -> {textureId, width, height}:
///    an AVPlayer (hardware decode underneath) with an
///    AVPlayerItemVideoOutput; frames are pulled as CVPixelBuffers
///    (32BGRA) through the FlutterTexture protocol and shown by
///    Dart with the Texture widget. Audio is muted — preview audio
///    is the separate rendered mix, never the decoder's own track.
///  - seek {textureId, positionMs}: zero-tolerance seek; the new
///    frame is pushed via textureFrameAvailable on completion.
///  - dispose {textureId}: pause, unregister, release. Idempotent.
///  - compositorCapabilities -> honest capability map for the
///    native-compositor seam (lib/preview/native_compositor.dart):
///    identity decoder texture yes, effected live preview NO —
///    there is no Metal compositor yet, and effected graphs must
///    keep the labelled FFmpeg-still path (preview = export).
///
/// Honest limits: Dart selection only uses this texture for
/// visually-identity graphs, because Flutter fragment shaders
/// cannot sample an external texture. A clip whose video track
/// carries non-identity rotation metadata (preferredTransform)
/// fails open with an error so Dart falls back to the still path,
/// which applies rotation exactly as export does — a sideways
/// texture is never shown as the result. This bridge is
/// compile/CI evidence only until a real-device run is recorded
/// in docs/DEVICE_MATRIX.md — device playback, seek accuracy and
/// rotation behaviour are NOT RUN.
final class DecoderTextureBridge: NSObject {
  static let channelName = "au.parmtech.tongcut/decoder_texture"

  private let channel: FlutterMethodChannel
  private weak var textureRegistry: FlutterTextureRegistry?
  private var sessions: [Int64: DecoderTextureSession] = [:]

  init(
    messenger: FlutterBinaryMessenger,
    textureRegistry: FlutterTextureRegistry
  ) {
    channel = FlutterMethodChannel(
      name: Self.channelName, binaryMessenger: messenger
    )
    self.textureRegistry = textureRegistry
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "open":
        self.open(
          path: args["path"] as? String,
          positionMs: (args["positionMs"] as? NSNumber)?.int64Value ?? 0,
          result: result
        )
      case "seek":
        guard let id = (args["textureId"] as? NSNumber)?.int64Value,
          let session = self.sessions[id]
        else {
          result(
            FlutterError(
              code: "decoder_texture",
              message: "No decoder texture session",
              details: nil
            )
          )
          return
        }
        let positionMs =
          (args["positionMs"] as? NSNumber)?.int64Value ?? 0
        session.seek(positionMs: positionMs)
        // Fire-and-forget like Android: the frame arrives via
        // textureFrameAvailable when the seek lands; an
        // interrupted scrub seek is not a decoder failure.
        result(nil)
      case "dispose":
        if let id = (args["textureId"] as? NSNumber)?.int64Value {
          self.release(textureId: id)
        }
        result(nil)
      case "compositorCapabilities":
        result([
          "identityDecoderTexture": true,
          "effectedLivePreview": false,
          "backend": "AVPlayerItemVideoOutput/CVPixelBuffer",
          "reason":
            "No Metal compositor yet: effected graphs use the "
            + "labelled FFmpeg-still shader path (preview = export).",
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func open(
    path: String?, positionMs: Int64, result: @escaping FlutterResult
  ) {
    guard let path, !path.isEmpty else {
      result(
        FlutterError(
          code: "decoder_texture", message: "No path given", details: nil
        )
      )
      return
    }
    guard FileManager.default.fileExists(atPath: path) else {
      result(
        FlutterError(
          code: "decoder_texture",
          message: "File does not exist: \(path)",
          details: nil
        )
      )
      return
    }
    guard let textureRegistry else {
      result(
        FlutterError(
          code: "decoder_texture",
          message: "Texture registry unavailable",
          details: nil
        )
      )
      return
    }

    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let item = AVPlayerItem(asset: asset)
    let output = AVPlayerItemVideoOutput(
      pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String:
          Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
    )
    item.add(output)
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.automaticallyWaitsToMinimizeStalling = false

    var replied = false
    var registeredId: Int64?
    func fail(_ message: String) {
      if replied { return }
      replied = true
      if let registeredId {
        release(textureId: registeredId)
      }
      player.pause()
      player.replaceCurrentItem(with: nil)
      result(
        FlutterError(
          code: "decoder_texture", message: message, details: nil
        )
      )
    }

    // Never hang the Dart open() forever on a broken asset.
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
      fail("Decoder texture open timed out")
    }

    asset.loadValuesAsynchronously(forKeys: ["tracks", "duration"]) {
      DispatchQueue.main.async {
        if replied { return }
        var loadError: NSError?
        let status = asset.statusOfValue(
          forKey: "tracks", error: &loadError
        )
        guard status == .loaded else {
          fail(
            "Could not load video tracks: "
              + "\(loadError?.localizedDescription ?? "unknown error")"
          )
          return
        }
        guard
          let track = asset.tracks(withMediaType: .video).first
        else {
          fail("No video track in \(path)")
          return
        }
        // Rotation metadata: AVPlayerItemVideoOutput hands back
        // buffers in natural orientation. Rather than risk a
        // sideways preview that export would not produce, fail
        // open — Dart falls back to the still path, which applies
        // rotation exactly. (Device rotation proof NOT RUN.)
        let transform = track.preferredTransform
        let isIdentityTransform =
          abs(transform.a - 1) < 0.001 && abs(transform.b) < 0.001
          && abs(transform.c) < 0.001 && abs(transform.d - 1) < 0.001
          && abs(transform.tx) < 0.5 && abs(transform.ty) < 0.5
        guard isIdentityTransform else {
          fail(
            "Clip carries rotation metadata; decoder texture "
              + "would not match export orientation"
          )
          return
        }
        let size = track.naturalSize
        guard size.width > 0, size.height > 0 else {
          fail("Video track has no size")
          return
        }
        if item.status == .failed {
          fail(
            "Decoder failed: "
              + "\(item.error?.localizedDescription ?? "unknown error")"
          )
          return
        }

        let session = DecoderTextureSession(
          player: player, item: item, output: output,
          textureRegistry: textureRegistry
        )
        let textureId = textureRegistry.register(session)
        session.textureId = textureId
        registeredId = textureId
        self.sessions[textureId] = session

        session.seek(positionMs: positionMs) { finished in
          if replied { return }
          guard finished else {
            self.release(textureId: textureId)
            fail("Initial decoder seek did not finish")
            return
          }
          replied = true
          textureRegistry.textureFrameAvailable(textureId)
          result([
            "textureId": textureId,
            "width": Int(size.width),
            "height": Int(size.height),
          ])
        }
      }
    }
  }

  private func release(textureId: Int64) {
    guard let session = sessions.removeValue(forKey: textureId) else {
      return
    }
    session.dispose()
    textureRegistry?.unregisterTexture(textureId)
  }

  /// Releases every session (engine/app teardown).
  func releaseAll() {
    for id in Array(sessions.keys) {
      release(textureId: id)
    }
  }
}

/// One open decoder-texture session. `copyPixelBuffer` is called
/// by the engine on the raster thread; the cached last buffer is
/// lock-guarded and re-served until a newer frame is pulled, so a
/// paused scrub frame never blanks.
private final class DecoderTextureSession: NSObject, FlutterTexture {
  var textureId: Int64 = 0

  private let player: AVPlayer
  private let item: AVPlayerItem
  private let output: AVPlayerItemVideoOutput
  private weak var textureRegistry: FlutterTextureRegistry?
  private let lock = NSLock()
  private var lastBuffer: CVPixelBuffer?
  private var disposed = false
  private var emptyRetries = 0

  init(
    player: AVPlayer,
    item: AVPlayerItem,
    output: AVPlayerItemVideoOutput,
    textureRegistry: FlutterTextureRegistry
  ) {
    self.player = player
    self.item = item
    self.output = output
    self.textureRegistry = textureRegistry
    super.init()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    let isDisposed = disposed
    lock.unlock()
    if isDisposed { return nil }
    let time = item.currentTime()
    if output.hasNewPixelBuffer(forItemTime: time),
      let buffer = output.copyPixelBuffer(
        forItemTime: time, itemTimeForDisplay: nil
      )
    {
      lock.lock()
      lastBuffer = buffer
      lock.unlock()
      return Unmanaged.passRetained(buffer)
    }
    lock.lock()
    let cached = lastBuffer
    if cached == nil, emptyRetries < 20 {
      // The decoder may not have produced the seeked frame yet;
      // ask the engine to pull again shortly (bounded, so a
      // broken asset cannot spin). A new seek resets the budget.
      emptyRetries += 1
      let id = textureId
      lock.unlock()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
        [weak self] in
        if id != 0 {
          self?.textureRegistry?.textureFrameAvailable(id)
        }
      }
      return nil
    }
    lock.unlock()
    guard let cached else { return nil }
    return Unmanaged.passRetained(cached)
  }

  func seek(positionMs: Int64, completion: ((Bool) -> Void)? = nil) {
    lock.lock()
    emptyRetries = 0
    lock.unlock()
    var targetMs = max(positionMs, 0)
    let duration = item.duration
    if duration.isNumeric, duration.seconds.isFinite {
      let durationMs = Int64(duration.seconds * 1000)
      if durationMs > 0 {
        targetMs = min(targetMs, durationMs)
      }
    }
    let target = CMTime(
      value: CMTimeValue(targetMs), timescale: 1000
    )
    player.seek(
      to: target, toleranceBefore: .zero, toleranceAfter: .zero
    ) { [weak self] finished in
      if let self, finished, self.textureId != 0 {
        self.textureRegistry?.textureFrameAvailable(self.textureId)
      }
      completion?(finished)
    }
  }

  func dispose() {
    lock.lock()
    disposed = true
    lastBuffer = nil
    lock.unlock()
    player.pause()
    item.remove(output)
    player.replaceCurrentItem(with: nil)
  }
}
