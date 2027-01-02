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
    if let registrar = engine.registrar(forPlugin: "Wakelock") {
      Wakelock.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "Appearance") {
      Appearance.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "Duo") {
      Duo.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "YouTubeSignIn") {
      YouTubeSignIn.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "Notifications") {
      Notifications.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "BackgroundRefresh") {
      BackgroundRefresh.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "Transfers") {
      Transfers.register(with: registrar)
    }
    if let registrar = engine.registrar(forPlugin: "Pushes") {
      Pushes.register(with: registrar)
    }
    return engine
  }()

  /// A tap on a notification or a background refresh may be what iOS launches
  /// the app for: it wants both taken before the launch is over.
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    Notifications.start()
    // With no window Flutter says the app is `detached`, which lib/analytics.dart
    // doesn't count as opened.
    BackgroundRefresh.start { _ = Self.engine }
    Transfers.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// iOS is done with transfers it went on with, and may have started the app to
  /// say so: with no scene, nothing else has the engine run. The plugins' own
  /// (background_downloader's) go to them.
  override func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    _ = Self.engine
    if Transfers.woke(for: identifier, then: completionHandler) { return }
    super.application(
      application, handleEventsForBackgroundURLSession: identifier, completionHandler: completionHandler)
  }

  override func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Pushes.answer(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    Pushes.answer(error)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  /// By name, as Swift on Linux has no `#selector` (tool/swift-check).
  private static let pushed = NSSelectorFromString("application:didReceiveRemoteNotification:fetchCompletionHandler:")

  /// Flutter's own answers iOS that the app takes no pushes unless a plugin
  /// does, and iOS asks as it launches the app, maybe with no engine yet.
  override func responds(to selector: Selector!) -> Bool {
    selector == Self.pushed || super.responds(to: selector)
  }

  /// A push that shows nothing, which iOS may have started the app for. None of
  /// the plugins takes any.
  override func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    guard let feeds = Pushes.feeds(in: userInfo) else { return completionHandler(.noData) }
    _ = Self.engine
    BackgroundRefresh.bring(feeds) { completionHandler(.newData) }
  }

  /// What a scene shows (SceneDelegate.swift): the engine has one at a time.
  static func viewController() -> FlutterViewController {
    engine.viewController = nil
    return AppViewController(engine: engine, nibName: nil, bundle: nil)
  }
}

/// Keeps the screen on while a video plays full screen, for
/// lib/wakelock.dart: the idle timer is off meanwhile. On the main thread, as
/// every method call is.
enum Wakelock {
  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterMethodChannel(name: "listenjar/wakelock", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "keep" else { return result(FlutterMethodNotImplemented) }
        UIApplication.shared.isIdleTimerDisabled = call.arguments as? Bool ?? false
        result(nil)
      }
  }
}

/// The mode chosen in Settings, for lib/appearance.dart: every window takes
/// it, with the system's sheets, menus and keyboard in it, and so does the next
/// launch's. Flutter hears the window's own mode, which is the device's again
/// under System.
enum Appearance {
  private static let key = "appearance"

  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterMethodChannel(name: "listenjar/appearance", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "set", let args = call.arguments as? [String: Any] else {
          return result(FlutterMethodNotImplemented)
        }
        UserDefaults.standard.set(args["appearance"] as? String, forKey: key)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
          scene.windows.forEach(dress)
        }
        result(nil)
      }
  }

  static func dress(_ window: UIWindow) {
    window.overrideUserInterfaceStyle =
      switch UserDefaults.standard.string(forKey: key) {
      case "light": .light
      case "dark": .dark
      default: .unspecified
      }
  }
}

/// Hands links opened with Listenjar, a $(LISTENJAR_URL_SCHEME)://open?url=…
/// link or one of the app's addresses, $(LISTENJAR_URL_SCHEME)://podcasts/…
/// (Info.plist; lib/links.dart), to SharedLinks.swift. Sign-in links are left
/// to signin.dart.
final class LinkScenes: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  // The registrar may hold its scene delegates weakly.
  private static let shared = LinkScenes()

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.addSceneDelegate(shared)
  }

  // A link or Universal Link that launched the app.
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    connectionOptions?.urlContexts.filter { Self.forDart($0.url) }.forEach { SharedLinks.add($0.url.absoluteString) }
    connectionOptions?.userActivities.compactMap(Self.universalLink).forEach { SharedLinks.add($0.absoluteString) }
    return false
  }

  // A link while it runs.
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    let links = URLContexts.filter { Self.forDart($0.url) }
    links.forEach { SharedLinks.add($0.url.absoluteString) }
    return !links.isEmpty
  }

  // A Universal Link (https://listenjar.com/podcasts/…) while it runs.
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool {
    guard let url = Self.universalLink(userActivity) else { return false }
    SharedLinks.add(url.absoluteString)
    return true
  }

  private static func universalLink(_ activity: NSUserActivity) -> URL? {
    guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL else { return nil }
    return url
  }

  /// Every link of the scheme but sign-in's: lib/shared_links.dart opens what
  /// it names.
  private static func forDart(_ url: URL) -> Bool {
    url.host != "sign-in"
  }
}
