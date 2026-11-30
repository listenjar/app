import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  /// The app's one Flutter engine, from the first scene until the process
  /// ends. iOS takes the scene of an app in the background, and a view
  /// controller's own engine ends with it: the sound, the lock screen's
  /// controls and the downloads, with the Dart that native code would still
  /// call, in the middle of what it plays.
  private static let engine: FlutterEngine = {
    let engine = FlutterEngine(name: "listenjar", project: nil, allowHeadlessExecution: true)
    engine.run()
    GeneratedPluginRegistrant.register(with: engine)
    if let registrar = engine.registrar(forPlugin: "LinkScenes") {
      LinkScenes.register(with: registrar)
    }
    return engine
  }()

  /// What a scene shows (SceneDelegate.swift): the engine has one at a time.
  static func viewController() -> FlutterViewController {
    engine.viewController = nil
    return FlutterViewController(engine: engine, nibName: nil, bundle: nil)
  }
}

/// Hands links opened with Listenjar, a $(LISTENJAR_URL_SCHEME)://open?url=…
/// link (Info.plist), to SharedLinks.swift. Sign-in links are left to
/// signin.dart.
final class LinkScenes: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  // The registrar may hold its scene delegates weakly.
  private static let shared = LinkScenes()

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.addSceneDelegate(shared)
  }

  // A link that launched the app.
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    connectionOptions?.urlContexts.filter { $0.url.host == "open" }.forEach { SharedLinks.add($0.url.absoluteString) }
    return false
  }

  // A link while it runs.
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    let links = URLContexts.filter { $0.url.host == "open" }
    links.forEach { SharedLinks.add($0.url.absoluteString) }
    return !links.isEmpty
  }
}
