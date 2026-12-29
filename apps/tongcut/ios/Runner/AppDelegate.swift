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
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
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
