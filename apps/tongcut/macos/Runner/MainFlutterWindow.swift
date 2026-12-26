import AVFoundation
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  // M1 preview audio: plays the rendered preview mix WAV
  // (au.parmtech.tongcut/preview_audio, same contract as iOS).
  private var previewPlayer: AVAudioPlayer?
  private var previewAudioChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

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

    super.awakeFromNib()
  }
}
