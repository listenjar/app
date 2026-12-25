import Flutter
import UIKit

/// The window, whose scene comes and goes with the app's engine going on
/// (AppDelegate.swift).
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let scene = scene as? UIWindowScene {
      let window = UIWindow(windowScene: scene)
      window.rootViewController = AppDelegate.viewController()
      Appearance.dress(window)
      window.makeKeyAndVisible()
      self.window = window
    }
    // Plugins hear of the links it was opened with.
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  // Not passed on: a plugin takes it for the end of its engine
  // (webview_flutter lets go of everything it has).
  override func sceneDidDisconnect(_ scene: UIScene) {
    window?.rootViewController = nil
    window = nil
  }
}
