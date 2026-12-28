import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(
      scene, willConnectTo: session, options: connectionOptions
    )
    // Slice 8: iPad file drag-drop onto the Flutter view.
    if let view = window?.rootViewController?.view {
      IosMediaBridge.shared?.attachDropInteraction(to: view)
    }
  }
}
