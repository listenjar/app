// Stub: the Flutter iOS embedder API the runner uses, as Swift imports it
// (engine/src/flutter/shell/platform/darwin/ios/framework/Headers).
import Foundation
import UIKit

public typealias FlutterResult = (Any?) -> Void
public typealias FlutterMethodCallHandler = (FlutterMethodCall, @escaping FlutterResult) -> Void
public let FlutterMethodNotImplemented = NSObject()

open class FlutterError: NSObject {
  public init(code: String, message: String?, details: Any?) {}
}

open class FlutterMethodCall: NSObject {
  public var method: String { "" }
  public var arguments: Any? { nil }
}

public protocol FlutterBinaryMessenger: AnyObject {}

open class FlutterMethodChannel: NSObject {
  public init(name: String, binaryMessenger messenger: FlutterBinaryMessenger) {}
  open func setMethodCallHandler(_ handler: FlutterMethodCallHandler?) {}
  open func invokeMethod(_ method: String, arguments: Any?) {}
  open func invokeMethod(_ method: String, arguments: Any?, result callback: FlutterResult?) {}
}

// Optional in Objective-C.
public protocol FlutterSceneLifeCycleDelegate: AnyObject {
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool
}
extension FlutterSceneLifeCycleDelegate {
  public func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool { false }
  public func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool { false }
  public func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool { false }
}

public protocol FlutterPluginRegistrar: AnyObject {
  func messenger() -> FlutterBinaryMessenger
  func addSceneDelegate(_ delegate: FlutterSceneLifeCycleDelegate)
}

public protocol FlutterPlugin: AnyObject {
  static func register(with registrar: FlutterPluginRegistrar)
}

public protocol FlutterPluginRegistry: AnyObject {
  func registrar(forPlugin pluginKey: String) -> FlutterPluginRegistrar?
}

open class FlutterDartProject: NSObject {}

open class FlutterEngine: NSObject, FlutterPluginRegistry {
  public init(name: String, project: FlutterDartProject?, allowHeadlessExecution: Bool) {}
  @discardableResult open func run() -> Bool { true }
  open weak var viewController: FlutterViewController?
  open func registrar(forPlugin pluginKey: String) -> FlutterPluginRegistrar? { nil }
}

open class FlutterViewController: UIViewController {
  public init(engine: FlutterEngine, nibName: String?, bundle: Bundle?) {}
}

open class FlutterAppDelegate: UIResponder {
  public required override init() {}
  open func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool { true }
  open func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {}
  open func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {}
  open func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {}
  open func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {}
  open func responds(to selector: Selector!) -> Bool { false }
  // @main's entry point, which UIApplicationMain provides on iOS.
  public static func main() {}
}

open class FlutterSceneDelegate: UIResponder {
  open var window: UIWindow?
  open func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {}
  open func sceneDidDisconnect(_ scene: UIScene) {}
}

// Generated into ios/Runner by flutter.
public enum GeneratedPluginRegistrant {
  public static func register(with registry: FlutterPluginRegistry) {}
}
