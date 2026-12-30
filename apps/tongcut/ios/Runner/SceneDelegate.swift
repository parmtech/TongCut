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
    AppDelegate.writeSmokeSidecar(
      ".scene",
      extra: "activationState=\(scene.activationState.rawValue)"
    )
    // Round 2 residual: if the scene never becomes active on
    // the headless simulator, no frame draws and the Dart
    // watchdog may be frozen with the isolate. A `.active`
    // sidecar (or its absence next to `.started`) names that
    // exactly. Observer, not an override: FlutterSceneDelegate
    // may not declare sceneDidBecomeActive.
    NotificationCenter.default.addObserver(
      forName: UIScene.didActivateNotification,
      object: scene, queue: .main
    ) { _ in
      AppDelegate.writeSmokeSidecar(".active")
    }
    // Slice 8: iPad file drag-drop onto the Flutter view.
    if let view = window?.rootViewController?.view {
      IosMediaBridge.shared?.attachDropInteraction(to: view)
    }
  }
}
