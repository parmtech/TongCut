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
    // Slice 15 launch-smoke diagnostics: proves the scene
    // connected (implicit Flutter engine start) even if the
    // Dart first-frame marker never appears. See AppDelegate.
    AppDelegate.writeSmokeSidecar(".scene")
    // Slice 8: iPad file drag-drop onto the Flutter view.
    if let view = window?.rootViewController?.view {
      IosMediaBridge.shared?.attachDropInteraction(to: view)
    }
  }
}
